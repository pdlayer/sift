import AppKit
import Foundation
import SwiftUI

enum HTTPDownloadState: String, Codable {
    case downloading
    case paused
    case completed
    case error
}

struct HTTPDownloadItem: Identifiable, Codable, Equatable {
    let id: String
    let urlString: String
    var fileName: String
    var destinationPath: String
    var progressBytes: UInt64
    var totalBytes: UInt64
    var state: HTTPDownloadState
    var error: String?
    var createdAt: Date

    var downloadSpeed: UInt64 = 0
    var etaSeconds: UInt64?

    var finished: Bool { state == .completed }

    enum CodingKeys: String, CodingKey {
        case id, urlString, fileName, destinationPath, progressBytes, totalBytes, state, error, createdAt
    }

    var destinationURL: URL {
        URL(fileURLWithPath: destinationPath)
    }

    var sourceURL: URL? {
        URL(string: urlString)
    }
}

@MainActor
final class HTTPDownloadManager: NSObject, ObservableObject {
    static let shared = HTTPDownloadManager()

    @Published private(set) var items: [HTTPDownloadItem] = []

    private var session: URLSession!
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var taskToID: [Int: String] = [:]
    private var resumeDataMap: [String: Data] = [:]
    private var lastBytesSample: [String: (bytes: UInt64, time: TimeInterval)] = [:]
    private var speedTimer: Timer?

    private let storeURL: URL
    private let resumeDir: URL

    private override init() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Sift", isDirectory: true)
        storeURL = support.appendingPathComponent("http-downloads.json")
        resumeDir = support.appendingPathComponent("http-resume", isDirectory: true)
        super.init()

        try? fm.createDirectory(at: support, withIntermediateDirectories: true)
        try? fm.createDirectory(at: resumeDir, withIntermediateDirectories: true)

        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 30
        session = URLSession(configuration: config, delegate: self, delegateQueue: .main)

        load()
        speedTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateSpeeds() }
        }
    }

    func add(urlString raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return false
        }

        let id = "http-\(UUID().uuidString)"
        let suggested = sanitizeFileName(url.lastPathComponent.isEmpty ? "download" : url.lastPathComponent)
        let dest = uniqueDestinationURL(for: suggested)

        let item = HTTPDownloadItem(
            id: id,
            urlString: trimmed,
            fileName: dest.lastPathComponent,
            destinationPath: dest.path,
            progressBytes: 0,
            totalBytes: 0,
            state: .downloading,
            error: nil,
            createdAt: Date()
        )
        items.insert(item, at: 0)
        startTask(for: id, url: url)
        save()
        return true
    }

    func pause(id: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }),
              items[idx].state == .downloading else { return }

        items[idx].state = .paused
        items[idx].downloadSpeed = 0
        items[idx].etaSeconds = nil

        if let task = tasks.removeValue(forKey: id) {
            taskToID.removeValue(forKey: task.taskIdentifier)
            task.cancel { [weak self] data in
                Task { @MainActor in
                    guard let self else { return }
                    if let data {
                        self.resumeDataMap[id] = data
                        try? data.write(to: self.resumeFileURL(for: id))
                    }
                    self.save()
                }
            }
        }
        save()
    }

    func resume(id: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }),
              items[idx].state == .paused || items[idx].state == .error,
              let url = items[idx].sourceURL else { return }

        items[idx].state = .downloading
        items[idx].error = nil
        lastBytesSample[id] = (items[idx].progressBytes, Date().timeIntervalSinceReferenceDate)

        let resumeData = resumeDataMap[id] ?? (try? Data(contentsOf: resumeFileURL(for: id)))
        let task: URLSessionDownloadTask
        if let resumeData {
            task = session.downloadTask(withResumeData: resumeData)
            resumeDataMap.removeValue(forKey: id)
            try? FileManager.default.removeItem(at: resumeFileURL(for: id))
        } else {
            task = session.downloadTask(with: url)
        }
        tasks[id] = task
        taskToID[task.taskIdentifier] = id
        task.resume()
        save()
    }

    func remove(id: String, deleteFile: Bool) {
        if let task = tasks.removeValue(forKey: id) {
            taskToID.removeValue(forKey: task.taskIdentifier)
            task.cancel()
        }
        resumeDataMap.removeValue(forKey: id)
        try? FileManager.default.removeItem(at: resumeFileURL(for: id))
        lastBytesSample.removeValue(forKey: id)

        if let item = items.first(where: { $0.id == id }), deleteFile {
            try? FileManager.default.removeItem(at: item.destinationURL)
        }
        items.removeAll { $0.id == id }
        save()
    }

    func openInFinder(id: String) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        if FileManager.default.fileExists(atPath: item.destinationPath) {
            NSWorkspace.shared.activateFileViewerSelecting([item.destinationURL])
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([item.destinationURL.deletingLastPathComponent()])
        }
    }

    func copyURL(id: String) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.urlString, forType: .string)
    }

    private func startTask(for id: String, url: URL) {
        let task = session.downloadTask(with: url)
        tasks[id] = task
        taskToID[task.taskIdentifier] = id
        lastBytesSample[id] = (0, Date().timeIntervalSinceReferenceDate)
        task.resume()
    }

    private func updateSpeeds() {
        let now = Date().timeIntervalSinceReferenceDate
        for i in items.indices where items[i].state == .downloading {
            let id = items[i].id
            let current = items[i].progressBytes
            if let prev = lastBytesSample[id] {
                let dt = now - prev.time
                if dt >= 0.4 {
                    let delta = current > prev.bytes ? current - prev.bytes : 0
                    let instant = UInt64(Double(delta) / dt)
                    let prevSpeed = items[i].downloadSpeed
                    let smoothed = prevSpeed == 0 ? instant : UInt64(Double(prevSpeed) * 0.65 + Double(instant) * 0.35)
                    items[i].downloadSpeed = smoothed
                    if smoothed > 0 && items[i].totalBytes > current {
                        items[i].etaSeconds = (items[i].totalBytes - current) / smoothed
                    } else {
                        items[i].etaSeconds = nil
                    }
                    lastBytesSample[id] = (current, now)
                }
            } else {
                lastBytesSample[id] = (current, now)
            }
        }
    }

    private func uniqueDestinationURL(for fileName: String) -> URL {
        let dir = AppSettings.shared.resolvedDownloadDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fm = FileManager.default
        let baseURL = dir.appendingPathComponent(fileName)
        guard fm.fileExists(atPath: baseURL.path) else { return baseURL }

        let stem = baseURL.deletingPathExtension().lastPathComponent
        let ext = baseURL.pathExtension
        for n in 2...999 {
            let candidateName = ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)"
            let candidate = dir.appendingPathComponent(candidateName)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return baseURL
    }

    private func sanitizeFileName(_ name: String) -> String {
        let cleaned = name.removingPercentEncoding ?? name
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let safe = cleaned.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return safe.isEmpty ? "download" : safe
    }

    private func resumeFileURL(for id: String) -> URL {
        resumeDir.appendingPathComponent("\(id).resume")
    }

    private func load() {
        guard let data = try? Data(contentsOf: storeURL),
              var decoded = try? JSONDecoder().decode([HTTPDownloadItem].self, from: data) else {
            return
        }
        for i in decoded.indices where decoded[i].state == .downloading {
            decoded[i].state = .paused
        }
        items = decoded
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: storeURL)
        }
    }
}

extension HTTPDownloadManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let taskID = downloadTask.taskIdentifier
        let suggested = downloadTask.response?.suggestedFilename
        Task { @MainActor in
            guard let id = self.taskToID[taskID],
                  let idx = self.items.firstIndex(where: { $0.id == id }) else { return }
            self.items[idx].progressBytes = UInt64(max(0, totalBytesWritten))
            if totalBytesExpectedToWrite > 0 {
                self.items[idx].totalBytes = UInt64(totalBytesExpectedToWrite)
            }
            if let suggested, !suggested.isEmpty, self.items[idx].progressBytes == UInt64(max(0, bytesWritten)) {
                let safe = self.sanitizeFileName(suggested)
                if safe != self.items[idx].fileName {
                    let dest = self.uniqueDestinationURL(for: safe)
                    self.items[idx].fileName = dest.lastPathComponent
                    self.items[idx].destinationPath = dest.path
                }
            }
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let taskID = downloadTask.taskIdentifier
        let tempCopy = FileManager.default.temporaryDirectory.appendingPathComponent("sift-\(UUID().uuidString)")
        try? FileManager.default.moveItem(at: location, to: tempCopy)

        Task { @MainActor in
            guard let id = self.taskToID.removeValue(forKey: taskID) else {
                try? FileManager.default.removeItem(at: tempCopy)
                return
            }
            self.tasks.removeValue(forKey: id)
            guard let idx = self.items.firstIndex(where: { $0.id == id }) else {
                try? FileManager.default.removeItem(at: tempCopy)
                return
            }

            let dest = self.items[idx].destinationURL
            try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: dest.path) {
                try? FileManager.default.removeItem(at: dest)
            }
            do {
                try FileManager.default.moveItem(at: tempCopy, to: dest)
                let finalSize = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? UInt64)
                    ?? self.items[idx].progressBytes
                self.items[idx].progressBytes = finalSize
                self.items[idx].totalBytes = max(self.items[idx].totalBytes, finalSize)
                self.items[idx].state = .completed
                self.items[idx].downloadSpeed = 0
                self.items[idx].etaSeconds = nil
                self.items[idx].error = nil
                self.save()
            } catch {
                try? FileManager.default.removeItem(at: tempCopy)
                self.items[idx].state = .error
                self.items[idx].error = error.localizedDescription
                self.items[idx].downloadSpeed = 0
                self.save()
            }
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled { return }
        let taskID = task.taskIdentifier

        Task { @MainActor in
            guard let id = self.taskToID.removeValue(forKey: taskID) else { return }
            self.tasks.removeValue(forKey: id)
            guard let idx = self.items.firstIndex(where: { $0.id == id }) else { return }
            if let data = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
                self.resumeDataMap[id] = data
                try? data.write(to: self.resumeFileURL(for: id))
            }
            self.items[idx].state = .error
            self.items[idx].error = error.localizedDescription
            self.items[idx].downloadSpeed = 0
            self.items[idx].etaSeconds = nil
            self.save()
        }
    }
}
