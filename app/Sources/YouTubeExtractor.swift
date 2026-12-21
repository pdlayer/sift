import Foundation

struct ResolvedYouTubeStream {
    let title: String
    let directURL: URL
    let fileExtension: String
    let contentLength: UInt64?
}

enum YouTubeExtractorError: LocalizedError {
    case invalidVideoID
    case unplayable(String)
    case noDirectStream

    var errorDescription: String? {
        switch self {
        case .invalidVideoID:
            return "Не удалось распознать ID видео YouTube."
        case .unplayable(let reason):
            return reason
        case .noDirectStream:
            return "YouTube не отдал прямой MP4-поток (возможно, ролик защищён или требует подписи)."
        }
    }
}

/// Native, zero-dependency YouTube InnerTube player resolver.
/// Resolves progressive MP4 streams directly from youtubei/v1/player without yt-dlp or external proxies.
enum YouTubeExtractor {
    static func isYouTubeURL(_ url: URL) -> Bool {
        extractVideoID(from: url) != nil
    }

    static func extractVideoID(from url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        if host == "youtu.be" {
            let id = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return id.count == 11 ? id : nil
        }
        guard host == "youtube.com"
                || host == "www.youtube.com"
                || host == "m.youtube.com"
                || host == "music.youtube.com" else {
            return nil
        }
        if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let v = comps.queryItems?.first(where: { $0.name == "v" })?.value,
           v.count == 11 {
            return v
        }
        let parts = url.pathComponents.filter { $0 != "/" }
        if parts.count >= 2, (parts[0] == "shorts" || parts[0] == "embed" || parts[0] == "live") {
            let id = parts[1]
            return id.count == 11 ? id : nil
        }
        return nil
    }

    static func resolve(url: URL, session: URLSession = .shared) async throws -> ResolvedYouTubeStream {
        guard let videoID = extractVideoID(from: url) else {
            throw YouTubeExtractorError.invalidVideoID
        }

        // Try Android first, then iOS client context — both often return direct progressive MP4 URLs.
        let clients: [(name: String, version: String, userAgent: String, extra: [String: Any])] = [
            (
                "ANDROID",
                "19.44.38",
                "com.google.android.youtube/19.44.38 (Linux; U; Android 14) gzip",
                ["androidSdkVersion": 34, "osName": "Android", "osVersion": "14"]
            ),
            (
                "IOS",
                "19.45.4",
                "com.google.ios.youtube/19.45.4 (iPhone16,2; U; CPU iOS 18_1 like Mac OS X)",
                ["deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.1.0.22B83"]
            ),
        ]

        var lastError: Error = YouTubeExtractorError.noDirectStream
        for client in clients {
            do {
                return try await fetchPlayer(videoID: videoID, client: client, session: session)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private static func fetchPlayer(
        videoID: String,
        client: (name: String, version: String, userAgent: String, extra: [String: Any]),
        session: URLSession
    ) async throws -> ResolvedYouTubeStream {
        let endpoint = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15

        var clientDict: [String: Any] = [
            "clientName": client.name,
            "clientVersion": client.version,
            "hl": "en",
            "gl": "US",
        ]
        for (k, v) in client.extra {
            clientDict[k] = v
        }

        let body: [String: Any] = [
            "videoId": videoID,
            "context": ["client": clientDict],
            "contentCheckOk": true,
            "racyCheckOk": true,
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, _) = try await session.data(for: req)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw YouTubeExtractorError.noDirectStream
        }

        if let playability = json["playabilityStatus"] as? [String: Any],
           let status = playability["status"] as? String,
           status != "OK" {
            let reason = (playability["reason"] as? String) ?? "YouTube: \(status)"
            throw YouTubeExtractorError.unplayable(reason)
        }

        let videoDetails = json["videoDetails"] as? [String: Any]
        let title = (videoDetails?["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (title?.isEmpty == false) ? title! : videoID

        guard let streamingData = json["streamingData"] as? [String: Any],
              let formats = streamingData["formats"] as? [[String: Any]] else {
            throw YouTubeExtractorError.noDirectStream
        }

        // Prefer highest-resolution progressive MP4 with a direct `url` (no cipher needed).
        let candidates = formats.compactMap { fmt -> (height: Int, bitrate: Int, url: URL, ext: String, length: UInt64?)? in
            guard let urlStr = fmt["url"] as? String,
                  let streamURL = URL(string: urlStr) else {
                return nil
            }
            let mime = (fmt["mimeType"] as? String ?? "").lowercased()
            let ext = mime.contains("webm") ? "webm" : "mp4"
            let height = fmt["height"] as? Int ?? 0
            let bitrate = fmt["bitrate"] as? Int ?? 0
            let length = (fmt["contentLength"] as? String).flatMap(UInt64.init)
            return (height, bitrate, streamURL, ext, length)
        }

        guard let best = candidates.max(by: {
            if $0.ext != $1.ext { return $0.ext != "mp4" }
            if $0.height != $1.height { return $0.height < $1.height }
            return $0.bitrate < $1.bitrate
        }) else {
            throw YouTubeExtractorError.noDirectStream
        }

        return ResolvedYouTubeStream(
            title: resolvedTitle,
            directURL: best.url,
            fileExtension: best.ext,
            contentLength: best.length
        )
    }
}
