import Foundation
import SwiftUI

enum MediaPlatform: String, Codable, CaseIterable, Equatable {
    case youtube
    case vimeo
    case rutube
    case dailymotion
    case streamable
    case coub
    case reddit
    case twitter
    case tiktok
    case instagram
    case vkVideo
    case twitch
    case soundcloud
    case bilibili
    case kick
    case facebook
    case pinterest
    case imgur
    case hls
    case directFile

    var badgeTitle: String? {
        switch self {
        case .youtube: return "YT"
        case .vimeo: return "VIMEO"
        case .rutube: return "RUTUBE"
        case .dailymotion: return "DM"
        case .streamable: return "STRM"
        case .coub: return "COUB"
        case .reddit: return "RDDT"
        case .twitter: return "X"
        case .tiktok: return "TT"
        case .instagram: return "IG"
        case .vkVideo: return "VK"
        case .twitch: return "TWITCH"
        case .soundcloud: return "SC"
        case .bilibili: return "BILI"
        case .kick: return "KICK"
        case .facebook: return "FB"
        case .pinterest: return "PIN"
        case .imgur: return "IMGUR"
        case .hls: return "HLS"
        case .directFile: return nil
        }
    }

    var badgeColor: Color {
        switch self {
        case .youtube, .pinterest: return .red
        case .vimeo, .bilibili: return .cyan
        case .rutube: return .indigo
        case .dailymotion, .vkVideo, .facebook: return .blue
        case .streamable: return .teal
        case .coub, .reddit, .soundcloud: return .orange
        case .twitter: return .secondary
        case .tiktok, .instagram: return .pink
        case .twitch, .hls: return .purple
        case .kick, .imgur: return .green
        case .directFile: return .accentColor
        }
    }

    var hasNativeExtractor: Bool {
        switch self {
        case .youtube, .vimeo, .rutube, .dailymotion, .streamable, .coub, .reddit, .twitter:
            return true
        case .hls, .directFile:
            return false
        default:
            return false
        }
    }

    var isVideoPage: Bool {
        self != .directFile && self != .hls
    }

    static func detect(from url: URL) -> MediaPlatform {
        if HLSPlaylistParser.isHLSURL(url) { return .hls }
        if YouTubeExtractor.isYouTubeURL(url) { return .youtube }
        guard let host = url.host?.lowercased() else { return .directFile }
        let h = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host

        if h == "vimeo.com" || h == "player.vimeo.com" { return .vimeo }
        if h == "rutube.ru" { return .rutube }
        if h == "dailymotion.com" || h == "dai.ly" { return .dailymotion }
        if h == "streamable.com" { return .streamable }
        if h == "coub.com" { return .coub }
        if h.hasSuffix("reddit.com") || h == "v.redd.it" || h == "redd.it" { return .reddit }
        if h == "x.com" || h == "twitter.com" || h == "mobile.twitter.com" { return .twitter }
        if h.hasSuffix("tiktok.com") { return .tiktok }
        if h.hasSuffix("instagram.com") { return .instagram }
        if h == "vk.com" || h == "vkvideo.ru" || h == "m.vk.com" { return .vkVideo }
        if h.hasSuffix("twitch.tv") { return .twitch }
        if h.hasSuffix("soundcloud.com") || h == "on.soundcloud.com" { return .soundcloud }
        if h.hasSuffix("bilibili.com") || h == "b23.tv" { return .bilibili }
        if h == "kick.com" { return .kick }
        if h.hasSuffix("facebook.com") || h == "fb.watch" { return .facebook }
        if h.hasSuffix("pinterest.com") || h == "pin.it" { return .pinterest }
        if h == "imgur.com" { return .imgur }
        return .directFile
    }
}

enum ResolvedMedia {
    case direct(title: String, url: URL, ext: String, length: UInt64?, userAgent: String?)
    case hls(title: String, playlistURL: URL)
    case adaptivePair(title: String, videoURL: URL, audioURL: URL, userAgent: String, length: UInt64?)
}

enum MediaExtractorError: LocalizedError {
    case unsupportedPlatform(MediaPlatform)
    case invalidURL
    case noStream(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedPlatform(let p):
            let name = p.badgeTitle ?? p.rawValue
            return "Площадка \(name) пока не поддерживается встроенным экстрактором."
        case .invalidURL:
            return "Не удалось распознать ссылку на видео."
        case .noStream(let reason):
            return reason
        }
    }
}

/// Pure-Swift native media extractors inspired by public Unlicense APIs (zero Python, zero yt-dlp).
enum MediaExtractor {
    private static let browserUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15"

    static func resolve(url: URL, platform: MediaPlatform, session: URLSession) async throws -> ResolvedMedia {
        switch platform {
        case .youtube:
            let yt = try await YouTubeExtractor.resolve(url: url, session: session)
            if let audioURL = yt.audioURL {
                return .adaptivePair(
                    title: yt.title,
                    videoURL: yt.videoURL,
                    audioURL: audioURL,
                    userAgent: yt.userAgent,
                    length: yt.contentLength
                )
            }
            return .direct(title: yt.title, url: yt.videoURL, ext: yt.fileExtension, length: yt.contentLength, userAgent: yt.userAgent)
        case .vimeo:
            return try await resolveVimeo(url: url, session: session)
        case .rutube:
            return try await resolveRutube(url: url, session: session)
        case .dailymotion:
            return try await resolveDailymotion(url: url, session: session)
        case .streamable:
            return try await resolveStreamable(url: url, session: session)
        case .coub:
            return try await resolveCoub(url: url, session: session)
        case .reddit:
            return try await resolveReddit(url: url, session: session)
        case .twitter:
            return try await resolveTwitter(url: url, session: session)
        default:
            throw MediaExtractorError.unsupportedPlatform(platform)
        }
    }

    // MARK: - Vimeo (`https://player.vimeo.com/video/<id>/config`)
    private static func resolveVimeo(url: URL, session: URLSession) async throws -> ResolvedMedia {
        let digits = url.pathComponents.reversed().first { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
        guard let videoID = digits else { throw MediaExtractorError.invalidURL }
        let configURL = URL(string: "https://player.vimeo.com/video/\(videoID)/config")!
        var req = URLRequest(url: configURL)
        req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://vimeo.com/", forHTTPHeaderField: "Referer")
        let (data, _) = try await session.data(for: req)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaExtractorError.noStream("Vimeo вернул неожиданный ответ.")
        }
        let title = ((json["video"] as? [String: Any])?["title"] as? String) ?? "vimeo-\(videoID)"
        let files = (json["request"] as? [String: Any])?["files"] as? [String: Any] ?? [:]

        if let progressive = files["progressive"] as? [[String: Any]], !progressive.isEmpty {
            let best = progressive.max { ($0["height"] as? Int ?? 0) < ($1["height"] as? Int ?? 0) }
            if let urlStr = best?["url"] as? String, let direct = URL(string: urlStr) {
                return .direct(title: title, url: direct, ext: "mp4", length: nil, userAgent: browserUA)
            }
        }
        if let hls = files["hls"] as? [String: Any],
           let cdns = hls["cdns"] as? [String: [String: Any]] {
            let defaultCDN = hls["default_cdn"] as? String ?? ""
            let picked = cdns[defaultCDN] ?? cdns.values.first
            if let urlStr = picked?["url"] as? String, let m3u8 = URL(string: urlStr) {
                return .hls(title: title, playlistURL: m3u8)
            }
        }
        throw MediaExtractorError.noStream("Vimeo не отдал доступный поток (возможно, приватное видео).")
    }

    // MARK: - Rutube (`https://rutube.ru/api/play/options/<id>/`)
    private static func resolveRutube(url: URL, session: URLSession) async throws -> ResolvedMedia {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let videoID = parts.last(where: { $0.count >= 16 }) else {
            throw MediaExtractorError.invalidURL
        }
        let apiURL = URL(string: "https://rutube.ru/api/play/options/\(videoID)/?no_404=true&referer=https://rutube.ru")!
        var req = URLRequest(url: apiURL)
        req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        let (data, _) = try await session.data(for: req)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaExtractorError.noStream("Rutube вернул неожиданный ответ.")
        }
        let title = (json["title"] as? String) ?? "rutube-\(videoID)"
        if let balancer = json["video_balancer"] as? [String: Any],
           let m3u8Str = balancer["m3u8"] as? String,
           let m3u8URL = URL(string: m3u8Str) {
            return .hls(title: title, playlistURL: m3u8URL)
        }
        throw MediaExtractorError.noStream("Rutube не отдал HLS-поток.")
    }

    // MARK: - Dailymotion (`https://www.dailymotion.com/player/metadata/video/<id>`)
    private static func resolveDailymotion(url: URL, session: URLSession) async throws -> ResolvedMedia {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let videoID = parts.last?.split(separator: "_").first.map(String.init), !videoID.isEmpty else {
            throw MediaExtractorError.invalidURL
        }
        let apiURL = URL(string: "https://www.dailymotion.com/player/metadata/video/\(videoID)")!
        var req = URLRequest(url: apiURL)
        req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        let (data, _) = try await session.data(for: req)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaExtractorError.noStream("Dailymotion вернул неожиданный ответ.")
        }
        let title = (json["title"] as? String) ?? "dailymotion-\(videoID)"
        if let qualities = json["qualities"] as? [String: Any],
           let auto = qualities["auto"] as? [[String: Any]],
           let urlStr = auto.first?["url"] as? String,
           let m3u8URL = URL(string: urlStr) {
            return .hls(title: title, playlistURL: m3u8URL)
        }
        throw MediaExtractorError.noStream("Dailymotion не отдал HLS-поток.")
    }

    // MARK: - Streamable (`https://api.streamable.com/videos/<id>`)
    private static func resolveStreamable(url: URL, session: URLSession) async throws -> ResolvedMedia {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let shortcode = parts.last, !shortcode.isEmpty else {
            throw MediaExtractorError.invalidURL
        }
        let apiURL = URL(string: "https://api.streamable.com/videos/\(shortcode)")!
        var req = URLRequest(url: apiURL)
        req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        let (data, _) = try await session.data(for: req)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let files = json["files"] as? [String: [String: Any]] else {
            throw MediaExtractorError.noStream("Streamable вернул неожиданный ответ.")
        }
        let rawTitle = (json["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (rawTitle?.isEmpty == false) ? rawTitle! : "streamable-\(shortcode)"
        let mp4Dict = files["mp4"] ?? files["original"]
        guard var urlStr = mp4Dict?["url"] as? String else {
            throw MediaExtractorError.noStream("Streamable не отдал MP4-ссылку.")
        }
        // Fix Streamable's occasional malformed "https:https://..." or "//cdn..." URLs.
        if urlStr.hasPrefix("https:https://") {
            urlStr = String(urlStr.dropFirst(6))
        } else if urlStr.hasPrefix("//") {
            urlStr = "https:" + urlStr
        }
        guard let directURL = URL(string: urlStr) else {
            throw MediaExtractorError.noStream("Некорректный URL от Streamable.")
        }
        let size = (mp4Dict?["size"] as? NSNumber)?.uint64Value
        return .direct(title: title, url: directURL, ext: "mp4", length: size, userAgent: browserUA)
    }

    // MARK: - Coub (`https://coub.com/api/v2/coubs/<id>.json`)
    private static func resolveCoub(url: URL, session: URLSession) async throws -> ResolvedMedia {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let coubID = parts.last, !coubID.isEmpty else {
            throw MediaExtractorError.invalidURL
        }
        let apiURL = URL(string: "https://coub.com/api/v2/coubs/\(coubID).json")!
        var req = URLRequest(url: apiURL)
        req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        let (data, _) = try await session.data(for: req)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let html5 = (json["file_versions"] as? [String: Any])?["html5"] as? [String: Any],
              let video = html5["video"] as? [String: [String: Any]] else {
            throw MediaExtractorError.noStream("Coub не отдал видеопоток.")
        }
        let title = (json["title"] as? String) ?? "coub-\(coubID)"
        let vStr = (video["higher"]?["url"] as? String) ?? (video["high"]?["url"] as? String) ?? (video["med"]?["url"] as? String)
        guard let vStr, let vURL = URL(string: vStr) else {
            throw MediaExtractorError.noStream("Coub: ссылка на видео отсутствует.")
        }
        let audio = html5["audio"] as? [String: [String: Any]]
        if let aStr = (audio?["high"]?["url"] as? String) ?? (audio?["med"]?["url"] as? String),
           let aURL = URL(string: aStr) {
            return .adaptivePair(title: title, videoURL: vURL, audioURL: aURL, userAgent: browserUA, length: nil)
        }
        return .direct(title: title, url: vURL, ext: "mp4", length: nil, userAgent: browserUA)
    }

    // MARK: - Reddit (`<url>.json`)
    private static func resolveReddit(url: URL, session: URLSession) async throws -> ResolvedMedia {
        var jsonURLString = url.absoluteString.split(separator: "?").first.map(String.init) ?? url.absoluteString
        if jsonURLString.hasSuffix("/") { jsonURLString.removeLast() }
        if !jsonURLString.hasSuffix(".json") { jsonURLString += ".json" }
        guard let apiURL = URL(string: jsonURLString) else { throw MediaExtractorError.invalidURL }
        var req = URLRequest(url: apiURL)
        req.setValue("Sift/0.1 (macOS BitTorrent & download manager)", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw MediaExtractorError.noStream("Reddit вернул HTTP \(http.statusCode).")
        }
        guard let arr = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let listing = arr.first?["data"] as? [String: Any],
              let children = listing["children"] as? [[String: Any]],
              let post = children.first?["data"] as? [String: Any] else {
            throw MediaExtractorError.noStream("Reddit: не удалось прочитать пост.")
        }
        let title = (post["title"] as? String) ?? "reddit-video"
        let media = (post["secure_media"] as? [String: Any]) ?? (post["media"] as? [String: Any])
        guard let rv = media?["reddit_video"] as? [String: Any] else {
            throw MediaExtractorError.noStream("В этом посте Reddit нет видео.")
        }
        if let hlsStr = rv["hls_url"] as? String, let hlsURL = URL(string: hlsStr) {
            return .hls(title: title, playlistURL: hlsURL)
        }
        if let fbStr = rv["fallback_url"] as? String, let fbURL = URL(string: fbStr) {
            return .direct(title: title, url: fbURL, ext: "mp4", length: nil, userAgent: browserUA)
        }
        throw MediaExtractorError.noStream("Reddit не отдал поток.")
    }

    // MARK: - X / Twitter (`cdn.syndication.twimg.com/tweet-result`)
    private static func resolveTwitter(url: URL, session: URLSession) async throws -> ResolvedMedia {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let statusIdx = parts.firstIndex(of: "status"), statusIdx + 1 < parts.count else {
            throw MediaExtractorError.invalidURL
        }
        let tweetID = parts[statusIdx + 1]
        let apiURL = URL(string: "https://cdn.syndication.twimg.com/tweet-result?id=\(tweetID)&lang=en&token=a")!
        var req = URLRequest(url: apiURL)
        req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw MediaExtractorError.noStream("X/Twitter вернул HTTP \(http.statusCode).")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaExtractorError.noStream("X/Twitter вернул неожиданный ответ.")
        }
        let mediaDetails = (json["mediaDetails"] as? [[String: Any]]) ?? []
        let video = mediaDetails.first { ($0["type"] as? String) == "video" || ($0["type"] as? String) == "animated_gif" }
        guard let variants = (video?["video_info"] as? [String: Any])?["variants"] as? [[String: Any]] else {
            throw MediaExtractorError.noStream("В этом посте X/Twitter нет видео.")
        }
        let mp4s = variants.filter { ($0["content_type"] as? String) == "video/mp4" }
        let best = mp4s.max { ($0["bitrate"] as? Int ?? 0) < ($1["bitrate"] as? Int ?? 0) }
        guard let urlStr = best?["url"] as? String, let directURL = URL(string: urlStr) else {
            throw MediaExtractorError.noStream("X/Twitter не отдал MP4-ссылку.")
        }
        let rawText = (json["text"] as? String)?.split(separator: "\n").first.map(String.init) ?? "x-\(tweetID)"
        let title = String(rawText.prefix(64))
        return .direct(title: title, url: directURL, ext: "mp4", length: nil, userAgent: browserUA)
    }
}
