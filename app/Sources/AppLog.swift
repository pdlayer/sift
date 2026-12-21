import AppKit
import Foundation

enum AppLog {
    static let logFileURL: URL = {
        let fm = FileManager.default
        let dir = fm.urls(for: .libraryDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Logs/Sift", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("sift.log")
    }()

    private static let queue = DispatchQueue(label: "com.pdlayer.sift.log")
    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func info(_ tag: String, _ message: String) {
        write("INFO", tag, message)
    }

    static func error(_ tag: String, _ message: String) {
        write("ERROR", tag, message)
    }

    static func revealInFinder() {
        if !FileManager.default.fileExists(atPath: logFileURL.path) {
            info("log", "Log file created")
        }
        NSWorkspace.shared.activateFileViewerSelecting([logFileURL])
    }

    private static func write(_ level: String, _ tag: String, _ message: String) {
        let line = "[\(formatter.string(from: Date()))] [\(level)] [\(tag)] \(message)\n"
        queue.async {
            let fm = FileManager.default
            if let attrs = try? fm.attributesOfItem(atPath: logFileURL.path),
               let size = attrs[.size] as? UInt64,
               size > 5 * 1024 * 1024 {
                try? fm.removeItem(at: logFileURL)
            }
            if !fm.fileExists(atPath: logFileURL.path) {
                fm.createFile(atPath: logFileURL.path, contents: nil)
            }
            guard let data = line.data(using: .utf8),
                  let handle = try? FileHandle(forWritingTo: logFileURL) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        }
    }
}
