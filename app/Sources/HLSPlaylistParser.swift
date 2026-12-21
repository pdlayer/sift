import Foundation

struct HLSMediaPlaylist {
    let initSegmentURL: URL?
    let segmentURLs: [URL]
    var isFMP4: Bool { initSegmentURL != nil }
}

enum HLSPlaylistParser {
    static func isHLSURL(_ url: URL) -> Bool {
        let lower = url.path.lowercased()
        return lower.hasSuffix(".m3u8") || lower.hasSuffix(".m3u")
    }

    static func parseMasterBestVariant(text: String, baseURL: URL) -> URL? {
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        var bestBandwidth = -1
        var bestURL: URL?
        var pendingBandwidth: Int?

        for line in lines {
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                if let range = line.range(of: "BANDWIDTH=") {
                    let rest = line[range.upperBound...]
                    let numStr = rest.prefix { $0.isNumber }
                    pendingBandwidth = Int(numStr) ?? 0
                } else {
                    pendingBandwidth = 0
                }
            } else if !line.isEmpty && !line.hasPrefix("#"), let bw = pendingBandwidth {
                if let url = URL(string: line, relativeTo: baseURL)?.absoluteURL, bw >= bestBandwidth {
                    bestBandwidth = bw
                    bestURL = url
                }
                pendingBandwidth = nil
            }
        }
        return bestURL
    }

    static func parseMediaPlaylist(text: String, baseURL: URL) -> HLSMediaPlaylist {
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        var initURL: URL?
        var segments: [URL] = []

        for line in lines {
            if line.hasPrefix("#EXT-X-MAP:") {
                if let range = line.range(of: "URI=\"") {
                    let rest = line[range.upperBound...]
                    if let endQuote = rest.firstIndex(of: "\"") {
                        let uriStr = String(rest[..<endQuote])
                        initURL = URL(string: uriStr, relativeTo: baseURL)?.absoluteURL
                    }
                }
            } else if !line.isEmpty && !line.hasPrefix("#") {
                if let segURL = URL(string: line, relativeTo: baseURL)?.absoluteURL {
                    segments.append(segURL)
                }
            }
        }

        return HLSMediaPlaylist(initSegmentURL: initURL, segmentURLs: segments)
    }
}
