import Foundation

struct ResolvedYouTubeStream {
    let title: String
    let videoURL: URL
    let audioURL: URL?
    let userAgent: String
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
            return L("error.youtube.invalid_id")
        case .unplayable(let reason):
            return reason
        case .noDirectStream:
            return L("error.youtube.no_stream")
        }
    }
}

/// Native, zero-dependency YouTube InnerTube player resolver.
/// Extracts either a progressive MP4 or a direct (video, audio) pair from `adaptiveFormats`
/// (remuxed locally with AVFoundation — no yt-dlp, no ffmpeg, no login required).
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

        let clients: [(name: String, version: String, userAgent: String, extra: [String: Any])] = [
            (
                "IOS",
                "20.03.02",
                "com.google.ios.youtube/20.03.02 (iPhone16,2; U; CPU iOS 18_2_1 like Mac OS X)",
                ["deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.2.1.22C161"]
            ),
            (
                "ANDROID",
                "20.10.38",
                "com.google.android.youtube/20.10.38 (Linux; U; Android 15) gzip",
                ["androidSdkVersion": 35, "osName": "Android", "osVersion": "15"]
            ),
        ]

        let cookieHeader = await MainActor.run { YouTubeAuthManager.shared.cookieHeader }
        var lastError: Error = YouTubeExtractorError.noDirectStream
        for client in clients {
            do {
                let resolved = try await fetchPlayer(videoID: videoID, client: client, cookieHeader: cookieHeader, session: session)
                let status = await probeStream(url: resolved.videoURL, userAgent: resolved.userAgent, cookieHeader: cookieHeader, session: session)
                AppLog.info("yt", "client=\(client.name) video=\(videoID) auth=\(cookieHeader != nil) probe=\(status) title=\(resolved.title)")
                if status == 200 || status == 206 {
                    return resolved
                }
                lastError = NSError(domain: "SiftYT", code: status, userInfo: [NSLocalizedDescriptionKey: String(format: L("error.http.status_client"), Int(status), client.name)])
            } catch {
                AppLog.error("yt", "client=\(client.name) video=\(videoID) failed: \(error.localizedDescription)")
                lastError = error
            }
        }
        throw lastError
    }

    private static func probeStream(url: URL, userAgent: String, cookieHeader: String?, session: URLSession) async -> Int {
        var req = URLRequest(url: url)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let cookieHeader, YouTubeCookieScope.allows(url) {
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        req.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        req.timeoutInterval = 8
        do {
            let (_, resp) = try await session.data(for: req)
            return (resp as? HTTPURLResponse)?.statusCode ?? -1
        } catch {
            AppLog.error("yt", "probe error: \(error.localizedDescription)")
            return -1
        }
    }

    private static func fetchPlayer(
        videoID: String,
        client: (name: String, version: String, userAgent: String, extra: [String: Any]),
        cookieHeader: String?,
        session: URLSession
    ) async throws -> ResolvedYouTubeStream {
        let endpoint = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        if let cookieHeader, YouTubeCookieScope.allows(endpoint) {
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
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
            let reason = (playability["reason"] as? String) ?? String(format: L("error.youtube.status"), status)
            throw YouTubeExtractorError.unplayable(reason)
        }

        let videoDetails = json["videoDetails"] as? [String: Any]
        let title = (videoDetails?["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (title?.isEmpty == false) ? title! : videoID

        guard let streamingData = json["streamingData"] as? [String: Any] else {
            throw YouTubeExtractorError.noDirectStream
        }

        // 1. Progressive muxed MP4 if YouTube still returns one.
        if let formats = streamingData["formats"] as? [[String: Any]] {
            let progressive = formats.compactMap { fmt -> (height: Int, bitrate: Int, url: URL, length: UInt64?)? in
                guard let urlStr = fmt["url"] as? String,
                      let streamURL = URL(string: urlStr) else {
                    return nil
                }
                let mime = (fmt["mimeType"] as? String ?? "").lowercased()
                guard mime.contains("mp4") else { return nil }
                return (
                    fmt["height"] as? Int ?? 0,
                    fmt["bitrate"] as? Int ?? 0,
                    streamURL,
                    (fmt["contentLength"] as? String).flatMap(UInt64.init)
                )
            }
            if let best = progressive.max(by: { $0.height != $1.height ? $0.height < $1.height : $0.bitrate < $1.bitrate }) {
                return ResolvedYouTubeStream(
                    title: resolvedTitle,
                    videoURL: best.url,
                    audioURL: nil,
                    userAgent: client.userAgent,
                    fileExtension: "mp4",
                    contentLength: best.length
                )
            }
        }

        // 2. Adaptive streams (standard in YouTube 2026): best H.264 video/mp4 + best AAC audio/mp4.
        guard let adaptive = streamingData["adaptiveFormats"] as? [[String: Any]] else {
            throw YouTubeExtractorError.noDirectStream
        }

        let videoCandidates = adaptive.compactMap { fmt -> (isH264: Bool, height: Int, bitrate: Int, url: URL, length: UInt64?)? in
            guard let urlStr = fmt["url"] as? String,
                  let streamURL = URL(string: urlStr) else {
                return nil
            }
            let mime = (fmt["mimeType"] as? String ?? "").lowercased()
            guard mime.hasPrefix("video/mp4") else { return nil }
            let isH264 = mime.contains("avc1")
            return (
                isH264,
                fmt["height"] as? Int ?? 0,
                fmt["bitrate"] as? Int ?? 0,
                streamURL,
                (fmt["contentLength"] as? String).flatMap(UInt64.init)
            )
        }

        let audioCandidates = adaptive.compactMap { fmt -> (isAAC: Bool, bitrate: Int, url: URL, length: UInt64?)? in
            guard let urlStr = fmt["url"] as? String,
                  let streamURL = URL(string: urlStr) else {
                return nil
            }
            let mime = (fmt["mimeType"] as? String ?? "").lowercased()
            guard mime.hasPrefix("audio/mp4") else { return nil }
            let isAAC = mime.contains("mp4a")
            return (
                isAAC,
                fmt["bitrate"] as? Int ?? 0,
                streamURL,
                (fmt["contentLength"] as? String).flatMap(UInt64.init)
            )
        }

        guard let bestVideo = videoCandidates.max(by: {
            if $0.isH264 != $1.isH264 { return !$0.isH264 }
            if $0.height != $1.height { return $0.height < $1.height }
            return $0.bitrate < $1.bitrate
        }) else {
            throw YouTubeExtractorError.noDirectStream
        }

        let bestAudio = audioCandidates.max(by: {
            if $0.isAAC != $1.isAAC { return !$0.isAAC }
            return $0.bitrate < $1.bitrate
        })

        let totalLen: UInt64? = {
            switch (bestVideo.length, bestAudio?.length) {
            case (let v?, let a?): return v + a
            case (let v?, nil): return v
            default: return nil
            }
        }()

        return ResolvedYouTubeStream(
            title: resolvedTitle,
            videoURL: bestVideo.url,
            audioURL: bestAudio?.url,
            userAgent: client.userAgent,
            fileExtension: "mp4",
            contentLength: totalLen
        )
    }
}
