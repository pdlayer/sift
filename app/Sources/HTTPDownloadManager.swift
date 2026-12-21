import AppKit
import AVFoundation
import Foundation
import SwiftUI

enum HTTPDownloadState: String, Codable {
    case downloading
    case paused
    case completed
    case error
}

struct HTTPDownloadSegment: Codable, Equatable {
    let index: Int
    let start: UInt64
    let end: UInt64
    var downloaded: UInt64

    var length: UInt64 { end >= start ? (end - start + 1) : 0 }
    var isComplete: Bool { downloaded >= length }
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
    var segments: [HTTPDownloadSegment]?
    var isHLS: Bool = false
    var isYouTube: Bool = false
    var platform: MediaPlatform?
    var hlsDoneSegments: Int?
    var hlsTotalSegments: Int?

    var effectivePlatform: MediaPlatform {
        if let platform { return platform }
        if isYouTube { return .youtube }
        if isHLS { return .hls }
        if let url = sourceURL { return MediaPlatform.detect(from: url) }
        return .directFile
    }

    var downloadSpeed: UInt64 = 0
    var etaSeconds: UInt64?

    var finished: Bool { state == .completed }

    enum CodingKeys: String, CodingKey {
        case id, urlString, fileName, destinationPath, progressBytes, totalBytes, state, error, createdAt, segments, isHLS, isYouTube, platform, hlsDoneSegments, hlsTotalSegments
    }

    var destinationURL: URL {
        URL(fileURLWithPath: destinationPath)
    }

    var sourceURL: URL? {
        URL(string: urlString)
    }

    var isSegmented: Bool {
        guard let segments else { return false }
        return segments.count > 1
    }
}

@MainActor
final class HTTPDownloadManager: NSObject, ObservableObject {
    static let shared = HTTPDownloadManager()

    @Published private(set) var items: [HTTPDownloadItem] = []

    private let minSegmentedSize: UInt64 = 4 * 1024 * 1024 // 4 MiB
    private let maxSegmentCount = 8

    private var session: URLSession!
    private var downloadTasks: [String: URLSessionDownloadTask] = [:]
    private var downloadTaskToID: [Int: String] = [:]
    private var segmentTasks: [String: [Int: URLSessionDataTask]] = [:]
    private var segmentTaskLookup: [Int: (id: String, segIndex: Int)] = [:]
    private var segmentHandles: [String: [Int: FileHandle]] = [:]
    private var hlsTasks: [String: Task<Void, Never>] = [:]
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
        config.httpMaximumConnectionsPerHost = 8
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

        let platform = MediaPlatform.detect(from: url)
        let isHLS = platform == .hls
        let isYouTube = platform == .youtube
        let id = "http-\(UUID().uuidString)"
        let rawName = url.lastPathComponent.isEmpty ? "download" : url.lastPathComponent
        let baseName: String
        if platform.isVideoPage {
            let fallback = YouTubeExtractor.extractVideoID(from: url) ?? rawName
            let stem = (fallback as NSString).deletingPathExtension
            baseName = (stem.isEmpty ? platform.rawValue : stem) + ".mp4"
        } else if isHLS {
            baseName = ((rawName as NSString).deletingPathExtension.isEmpty ? "video" : (rawName as NSString).deletingPathExtension) + ".ts"
        } else {
            baseName = rawName
        }
        let suggested = sanitizeFileName(baseName)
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
            createdAt: Date(),
            segments: nil,
            isHLS: isHLS,
            isYouTube: isYouTube,
            platform: platform
        )
        items.insert(item, at: 0)
        save()
        if platform.isVideoPage {
            startMedia(id: id, url: url, platform: platform)
        } else if isHLS {
            startHLS(id: id, url: url)
        } else {
            probeAndStart(id: id, url: url)
        }
        return true
    }

    func pause(id: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }),
              items[idx].state == .downloading else { return }

        items[idx].state = .paused
        items[idx].downloadSpeed = 0
        items[idx].etaSeconds = nil

        if let hlsTask = hlsTasks.removeValue(forKey: id) {
            hlsTask.cancel()
            save()
            return
        }

        if let segTasks = segmentTasks.removeValue(forKey: id) {
            for (segIdx, task) in segTasks {
                segmentTaskLookup.removeValue(forKey: task.taskIdentifier)
                task.cancel()
                closeSegmentHandle(id: id, segIndex: segIdx)
            }
            save()
            return
        }

        if let task = downloadTasks.removeValue(forKey: id) {
            downloadTaskToID.removeValue(forKey: task.taskIdentifier)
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

        let plat = items[idx].effectivePlatform
        if plat.isVideoPage {
            items[idx].progressBytes = 0
            startMedia(id: id, url: url, platform: plat)
            save()
            return
        }

        if plat == .hls {
            startHLS(id: id, url: url)
            save()
            return
        }

        if let segments = items[idx].segments, segments.count > 1 {
            startSegments(id: id, url: url, segments: segments)
            save()
            return
        }

        let resumeData = resumeDataMap[id] ?? (try? Data(contentsOf: resumeFileURL(for: id)))
        let task: URLSessionDownloadTask
        if let resumeData {
            task = session.downloadTask(withResumeData: resumeData)
            resumeDataMap.removeValue(forKey: id)
            try? FileManager.default.removeItem(at: resumeFileURL(for: id))
        } else {
            task = session.downloadTask(with: url)
        }
        downloadTasks[id] = task
        downloadTaskToID[task.taskIdentifier] = id
        task.resume()
        save()
    }

    func remove(id: String, deleteFile: Bool) {
        if let hlsTask = hlsTasks.removeValue(forKey: id) {
            hlsTask.cancel()
        }
        if let segTasks = segmentTasks.removeValue(forKey: id) {
            for (segIdx, task) in segTasks {
                segmentTaskLookup.removeValue(forKey: task.taskIdentifier)
                task.cancel()
                closeSegmentHandle(id: id, segIndex: segIdx)
            }
        }
        if let task = downloadTasks.removeValue(forKey: id) {
            downloadTaskToID.removeValue(forKey: task.taskIdentifier)
            task.cancel()
        }
        resumeDataMap.removeValue(forKey: id)
        try? FileManager.default.removeItem(at: resumeFileURL(for: id))
        cleanupSegmentFiles(for: id)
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

    private func startMedia(id: String, url: URL, platform: MediaPlatform) {
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let resolved = try await MediaExtractor.resolve(url: url, platform: platform, session: self.session)
                guard !Task.isCancelled,
                      let idx = self.items.firstIndex(where: { $0.id == id }) else { return }

                switch resolved {
                case let .direct(title, directURL, ext, length, _):
                    let safeName = self.sanitizeFileName("\(title).\(ext)")
                    let dest = self.uniqueDestinationURL(for: safeName)
                    self.items[idx].fileName = dest.lastPathComponent
                    self.items[idx].destinationPath = dest.path
                    if let length, length > 0 {
                        self.items[idx].totalBytes = length
                    }
                    self.save()
                    self.hlsTasks.removeValue(forKey: id)
                    AppLog.info("media", "platform=\(platform.rawValue) direct title=\(title)")
                    self.probeAndStart(id: id, url: directURL)

                case let .hls(title, playlistURL):
                    let safeName = self.sanitizeFileName("\(title).ts")
                    let dest = self.uniqueDestinationURL(for: safeName)
                    self.items[idx].fileName = dest.lastPathComponent
                    self.items[idx].destinationPath = dest.path
                    self.items[idx].isHLS = true
                    self.save()
                    self.hlsTasks.removeValue(forKey: id)
                    AppLog.info("media", "platform=\(platform.rawValue) hls title=\(title)")
                    self.startHLS(id: id, url: playlistURL)

                case let .adaptivePair(title, videoURL, audioURL, userAgent, length):
                    let safeName = self.sanitizeFileName("\(title).mp4")
                    let dest = self.uniqueDestinationURL(for: safeName)
                    self.items[idx].fileName = dest.lastPathComponent
                    self.items[idx].destinationPath = dest.path
                    if let length, length > 0 {
                        self.items[idx].totalBytes = length
                    }
                    self.save()

                    let fm = FileManager.default
                    let tempDir = self.resumeDir.appendingPathComponent("media-\(id)", isDirectory: true)
                    try? fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
                    let videoFile = tempDir.appendingPathComponent("video.mp4")
                    let audioFile = tempDir.appendingPathComponent("audio.m4a")

                    async let vData = self.downloadAdaptiveTrack(id: id, url: videoURL, to: videoFile, userAgent: userAgent)
                    async let aData = self.downloadAdaptiveTrack(id: id, url: audioURL, to: audioFile, userAgent: userAgent)
                    let (vBytes, aBytes) = try await (vData, aData)
                    try Task.checkCancellation()

                    if let i = self.items.firstIndex(where: { $0.id == id }) {
                        self.items[i].progressBytes = vBytes + aBytes
                        self.items[i].totalBytes = max(self.items[i].totalBytes, vBytes + aBytes)
                    }

                    try await Self.remuxMP4(videoURL: videoFile, audioURL: audioFile, outputURL: dest)
                    try? fm.removeItem(at: tempDir)

                    guard let finalIdx = self.items.firstIndex(where: { $0.id == id }) else { return }
                    let finalSize = (try? fm.attributesOfItem(atPath: dest.path)[.size] as? UInt64) ?? (vBytes + aBytes)
                    self.items[finalIdx].progressBytes = finalSize
                    self.items[finalIdx].totalBytes = finalSize
                    self.items[finalIdx].state = .completed
                    self.items[finalIdx].downloadSpeed = 0
                    self.items[finalIdx].etaSeconds = nil
                    self.items[finalIdx].error = nil
                    self.hlsTasks.removeValue(forKey: id)
                    self.save()
                }
            } catch is CancellationError {
                self.hlsTasks.removeValue(forKey: id)
            } catch {
                self.hlsTasks.removeValue(forKey: id)
                AppLog.error("media", "platform=\(platform.rawValue) failed: \(error.localizedDescription)")
                if let idx = self.items.firstIndex(where: { $0.id == id }) {
                    self.items[idx].state = .error
                    self.items[idx].error = error.localizedDescription
                    self.items[idx].downloadSpeed = 0
                    self.save()
                }
            }
        }
        hlsTasks[id] = task
    }

    private func downloadAdaptiveTrack(id: String, url: URL, to dest: URL, userAgent: String) async throws -> UInt64 {
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path) {
            try? fm.removeItem(at: dest)
        }
        fm.createFile(atPath: dest.path, contents: nil)
        let handle = try FileHandle(forWritingTo: dest)
        defer { try? handle.close() }

        let chunkSize: UInt64 = 256 * 1024 // 256 KiB avoids YouTube's >256KB Range cap on some streams
        var offset: UInt64 = 0
        var totalSize: UInt64?

        while true {
            try Task.checkCancellation()
            var req = URLRequest(url: url)
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            if let cookieHeader = YouTubeAuthManager.shared.cookieHeader {
                req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            }
            let end = totalSize.map { min(offset + chunkSize - 1, $0 - 1) } ?? (offset + chunkSize - 1)
            req.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
            req.timeoutInterval = 30

            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                throw NSError(domain: "SiftYT", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid HTTP response"])
            }
            guard http.statusCode == 206 || http.statusCode == 200 else {
                AppLog.error("yt", "track HTTP \(http.statusCode) offset=\(offset) host=\(url.host ?? "?")")
                let message = http.statusCode == 403
                    ? "YouTube ограничил поток на \(formatBytes(offset)) (HTTP 403 — требуется PO-токен)."
                    : "HTTP \(http.statusCode)"
                throw NSError(domain: "SiftYT", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: message])
            }

            try handle.write(contentsOf: data)
            let chunkBytes = UInt64(data.count)
            offset += chunkBytes

            if let idx = items.firstIndex(where: { $0.id == id }) {
                items[idx].progressBytes += chunkBytes
            }

            if http.statusCode == 200 {
                return offset
            }

            if totalSize == nil,
               let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
               let slashIdx = contentRange.lastIndex(of: "/") {
                let totalStr = contentRange[contentRange.index(after: slashIdx)...].trimmingCharacters(in: .whitespaces)
                totalSize = UInt64(totalStr)
            }

            if data.isEmpty { break }
            if let totalSize, offset >= totalSize { break }
        }
        return offset
    }

    private nonisolated static func remuxMP4(videoURL: URL, audioURL: URL, outputURL: URL) async throws {
        let composition = AVMutableComposition()
        let videoAsset = AVURLAsset(url: videoURL)
        let audioAsset = AVURLAsset(url: audioURL)

        let vDuration = try await videoAsset.load(.duration)
        if let vTrack = try await videoAsset.loadTracks(withMediaType: .video).first,
           let compV = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try compV.insertTimeRange(CMTimeRange(start: .zero, duration: vDuration), of: vTrack, at: .zero)
        }
        let aDuration = try await audioAsset.load(.duration)
        if let aTrack = try await audioAsset.loadTracks(withMediaType: .audio).first,
           let compA = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let dur = CMTimeMinimum(vDuration, aDuration)
            try compA.insertTimeRange(CMTimeRange(start: .zero, duration: dur), of: aTrack, at: .zero)
        }

        let fm = FileManager.default
        try? fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: outputURL.path) {
            try? fm.removeItem(at: outputURL)
        }

        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw NSError(domain: "SiftYT", code: 10, userInfo: [NSLocalizedDescriptionKey: "Could not create MP4 exporter"])
        }
        exporter.outputURL = outputURL
        exporter.outputFileType = .mp4

        await exporter.export()
        if let error = exporter.error {
            throw error
        }
    }

    private func startHLS(id: String, url: URL) {
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let (playlistData, _) = try await self.session.data(from: url)
                guard !Task.isCancelled,
                      let playlistText = String(data: playlistData, encoding: .utf8) else { return }

                var mediaURL = url
                var mediaText = playlistText
                if playlistText.contains("#EXT-X-STREAM-INF:") {
                    guard let bestVariant = HLSPlaylistParser.parseMasterBestVariant(text: playlistText, baseURL: url) else {
                        throw NSError(domain: "SiftHLS", code: 1, userInfo: [NSLocalizedDescriptionKey: "No playable variant found in HLS playlist"])
                    }
                    let (varData, _) = try await self.session.data(from: bestVariant)
                    guard !Task.isCancelled,
                          let varText = String(data: varData, encoding: .utf8) else { return }
                    mediaURL = bestVariant
                    mediaText = varText
                }

                let media = HLSPlaylistParser.parseMediaPlaylist(text: mediaText, baseURL: mediaURL)
                guard !media.segmentURLs.isEmpty else {
                    throw NSError(domain: "SiftHLS", code: 2, userInfo: [NSLocalizedDescriptionKey: "HLS playlist has no media segments"])
                }

                guard let idx = self.items.firstIndex(where: { $0.id == id }) else { return }
                let desiredExt = media.isFMP4 ? "mp4" : "ts"
                let currentURL = self.items[idx].destinationURL
                if currentURL.pathExtension.lowercased() != desiredExt {
                    let renamed = currentURL.deletingPathExtension().lastPathComponent + ".\(desiredExt)"
                    let nextDest = self.uniqueDestinationURL(for: renamed)
                    self.items[idx].fileName = nextDest.lastPathComponent
                    self.items[idx].destinationPath = nextDest.path
                }

                let totalSegments = media.segmentURLs.count + (media.initSegmentURL != nil ? 1 : 0)
                self.items[idx].hlsTotalSegments = totalSegments
                self.items[idx].hlsDoneSegments = 0
                self.save()

                let fm = FileManager.default
                let tempFolder = self.resumeDir.appendingPathComponent("hls-\(id)", isDirectory: true)
                try? fm.createDirectory(at: tempFolder, withIntermediateDirectories: true)

                var orderedURLs: [URL] = []
                if let initURL = media.initSegmentURL {
                    orderedURLs.append(initURL)
                }
                orderedURLs.append(contentsOf: media.segmentURLs)

                let maxConcurrent = max(1, min(6, AppSettings.shared.effectiveHTTPConnections(for: 64 * 1024 * 1024)))
                var completedCount = 0
                var totalBytesDownloaded: UInt64 = 0
                var nextIndex = 0

                try await withThrowingTaskGroup(of: (Int, UInt64).self) { group in
                    func enqueueNext() {
                        guard nextIndex < orderedURLs.count else { return }
                        let i = nextIndex
                        let segURL = orderedURLs[i]
                        nextIndex += 1
                        let outPart = tempFolder.appendingPathComponent(String(format: "%06d.part", i))
                        group.addTask {
                            try Task.checkCancellation()
                            if fm.fileExists(atPath: outPart.path),
                               let sz = try? fm.attributesOfItem(atPath: outPart.path)[.size] as? UInt64,
                               sz > 0 {
                                return (i, sz)
                            }
                            let (data, _) = try await self.session.data(from: segURL)
                            try Task.checkCancellation()
                            try data.write(to: outPart)
                            return (i, UInt64(data.count))
                        }
                    }

                    for _ in 0..<min(maxConcurrent, orderedURLs.count) {
                        enqueueNext()
                    }

                    while let (_, bytes) = try await group.next() {
                        try Task.checkCancellation()
                        completedCount += 1
                        totalBytesDownloaded += bytes
                        if let i = self.items.firstIndex(where: { $0.id == id }) {
                            self.items[i].hlsDoneSegments = completedCount
                            self.items[i].progressBytes = totalBytesDownloaded
                        }
                        enqueueNext()
                    }
                }

                guard let finalIdx = self.items.firstIndex(where: { $0.id == id }) else { return }
                let dest = self.items[finalIdx].destinationURL
                try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: dest.path) {
                    try? fm.removeItem(at: dest)
                }
                fm.createFile(atPath: dest.path, contents: nil)
                let writer = try FileHandle(forWritingTo: dest)
                defer { try? writer.close() }
                for i in 0..<orderedURLs.count {
                    let part = tempFolder.appendingPathComponent(String(format: "%06d.part", i))
                    let chunk = try Data(contentsOf: part)
                    try writer.write(contentsOf: chunk)
                }
                try? fm.removeItem(at: tempFolder)

                let finalSize = (try? fm.attributesOfItem(atPath: dest.path)[.size] as? UInt64) ?? totalBytesDownloaded
                self.items[finalIdx].progressBytes = finalSize
                self.items[finalIdx].totalBytes = finalSize
                self.items[finalIdx].hlsDoneSegments = orderedURLs.count
                self.items[finalIdx].state = .completed
                self.items[finalIdx].downloadSpeed = 0
                self.items[finalIdx].etaSeconds = nil
                self.items[finalIdx].error = nil
                self.hlsTasks.removeValue(forKey: id)
                self.save()
            } catch is CancellationError {
                self.hlsTasks.removeValue(forKey: id)
            } catch {
                self.hlsTasks.removeValue(forKey: id)
                if let idx = self.items.firstIndex(where: { $0.id == id }) {
                    self.items[idx].state = .error
                    self.items[idx].error = error.localizedDescription
                    self.items[idx].downloadSpeed = 0
                    self.save()
                }
            }
        }
        hlsTasks[id] = task
    }

    private func probeAndStart(id: String, url: URL) {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 10

        Task {
            do {
                let (_, response) = try await session.data(for: request)
                guard let idx = self.items.firstIndex(where: { $0.id == id }),
                      self.items[idx].state == .downloading else { return }

                if let http = response as? HTTPURLResponse {
                    if let suggested = http.suggestedFilename, !suggested.isEmpty {
                        let safe = self.sanitizeFileName(suggested)
                        if safe != self.items[idx].fileName {
                            let dest = self.uniqueDestinationURL(for: safe)
                            self.items[idx].fileName = dest.lastPathComponent
                            self.items[idx].destinationPath = dest.path
                        }
                    }

                    let acceptsRanges = (http.value(forHTTPHeaderField: "Accept-Ranges") ?? "")
                        .lowercased()
                        .contains("bytes")
                    let contentLength = http.expectedContentLength > 0 ? UInt64(http.expectedContentLength) : 0

                    if contentLength > 0 {
                        self.items[idx].totalBytes = contentLength
                    }

                    if acceptsRanges && contentLength >= self.minSegmentedSize {
                        let count = AppSettings.shared.effectiveHTTPConnections(for: contentLength)
                        if count > 1 {
                            let segments = self.makeSegments(totalBytes: contentLength, count: count)
                            self.items[idx].segments = segments
                            self.save()
                            self.startSegments(id: id, url: url, segments: segments)
                            return
                        }
                    }
                }
                self.startSingleTask(for: id, url: url)
            } catch {
                guard let idx = self.items.firstIndex(where: { $0.id == id }),
                      self.items[idx].state == .downloading else { return }
                self.startSingleTask(for: id, url: url)
            }
        }
    }

    private func makeSegments(totalBytes: UInt64, count: Int) -> [HTTPDownloadSegment] {
        let chunk = totalBytes / UInt64(count)
        var result: [HTTPDownloadSegment] = []
        for i in 0..<count {
            let start = UInt64(i) * chunk
            let end = (i == count - 1) ? (totalBytes - 1) : (start + chunk - 1)
            result.append(HTTPDownloadSegment(index: i, start: start, end: end, downloaded: 0))
        }
        return result
    }

    private func startSegments(id: String, url: URL, segments: [HTTPDownloadSegment]) {
        var active: [Int: URLSessionDataTask] = [:]
        for seg in segments where !seg.isComplete {
            let rangeStart = seg.start + seg.downloaded
            let rangeEnd = seg.end
            var req = URLRequest(url: url)
            req.setValue("bytes=\(rangeStart)-\(rangeEnd)", forHTTPHeaderField: "Range")
            req.timeoutInterval = 30

            let task = session.dataTask(with: req)
            active[seg.index] = task
            segmentTaskLookup[task.taskIdentifier] = (id, seg.index)
            task.resume()
        }
        segmentTasks[id] = active
        lastBytesSample[id] = (
            segments.reduce(0) { $0 + $1.downloaded },
            Date().timeIntervalSinceReferenceDate
        )
    }

    private func startSingleTask(for id: String, url: URL) {
        let task = session.downloadTask(with: url)
        downloadTasks[id] = task
        downloadTaskToID[task.taskIdentifier] = id
        lastBytesSample[id] = (0, Date().timeIntervalSinceReferenceDate)
        task.resume()
    }

    private func segmentFileURL(for id: String, segIndex: Int) -> URL {
        resumeDir.appendingPathComponent("\(id).part\(segIndex)")
    }

    private func handleForSegment(id: String, segIndex: Int, append: Bool) -> FileHandle? {
        if let existing = segmentHandles[id]?[segIndex] {
            return existing
        }
        let url = segmentFileURL(for: id, segIndex: segIndex)
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return nil }
        if append {
            _ = try? handle.seekToEnd()
        } else {
            try? handle.truncate(atOffset: 0)
        }
        var map = segmentHandles[id] ?? [:]
        map[segIndex] = handle
        segmentHandles[id] = map
        return handle
    }

    private func closeSegmentHandle(id: String, segIndex: Int) {
        if let handle = segmentHandles[id]?.removeValue(forKey: segIndex) {
            try? handle.close()
        }
        if segmentHandles[id]?.isEmpty == true {
            segmentHandles.removeValue(forKey: id)
        }
    }

    private func cleanupSegmentFiles(for id: String) {
        let fm = FileManager.default
        for i in 0..<maxSegmentCount {
            closeSegmentHandle(id: id, segIndex: i)
            try? fm.removeItem(at: segmentFileURL(for: id, segIndex: i))
        }
    }

    private func finalizeSegmentedDownload(id: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }),
              let segments = items[idx].segments else { return }

        let dest = items[idx].destinationURL
        let fm = FileManager.default
        try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: dest.path) {
            try? fm.removeItem(at: dest)
        }
        fm.createFile(atPath: dest.path, contents: nil)

        do {
            let out = try FileHandle(forWritingTo: dest)
            defer { try? out.close() }
            for seg in segments.sorted(by: { $0.index < $1.index }) {
                closeSegmentHandle(id: id, segIndex: seg.index)
                let partURL = segmentFileURL(for: id, segIndex: seg.index)
                let reader = try FileHandle(forReadingFrom: partURL)
                defer { try? reader.close() }
                while true {
                    let chunk = try reader.read(upToCount: 1024 * 1024) ?? Data()
                    if chunk.isEmpty { break }
                    try out.write(contentsOf: chunk)
                }
            }
            cleanupSegmentFiles(for: id)
            let finalSize = (try? fm.attributesOfItem(atPath: dest.path)[.size] as? UInt64) ?? items[idx].progressBytes
            items[idx].progressBytes = finalSize
            items[idx].totalBytes = max(items[idx].totalBytes, finalSize)
            items[idx].state = .completed
            items[idx].downloadSpeed = 0
            items[idx].etaSeconds = nil
            items[idx].error = nil
            save()
        } catch {
            items[idx].state = .error
            items[idx].error = error.localizedDescription
            items[idx].downloadSpeed = 0
            save()
        }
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

extension HTTPDownloadManager: URLSessionDownloadDelegate, URLSessionDataDelegate {
    // MARK: Segmented Data Tasks

    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let taskID = dataTask.taskIdentifier
        Task { @MainActor in
            guard let info = self.segmentTaskLookup[taskID],
                  let idx = self.items.firstIndex(where: { $0.id == info.id }),
                  var segments = self.items[idx].segments,
                  info.segIndex < segments.count else { return }

            let append = segments[info.segIndex].downloaded > 0
            guard let handle = self.handleForSegment(id: info.id, segIndex: info.segIndex, append: append) else {
                return
            }
            try? handle.write(contentsOf: data)
            segments[info.segIndex].downloaded += UInt64(data.count)
            self.items[idx].segments = segments
            self.items[idx].progressBytes = segments.reduce(0) { $0 + $1.downloaded }
        }
    }

    // MARK: Single-Stream Download Tasks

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
            guard let id = self.downloadTaskToID[taskID],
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
            guard let id = self.downloadTaskToID.removeValue(forKey: taskID) else {
                try? FileManager.default.removeItem(at: tempCopy)
                return
            }
            self.downloadTasks.removeValue(forKey: id)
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
        let taskID = task.taskIdentifier
        Task { @MainActor in
            // Handle segmented data task completion
            if let info = self.segmentTaskLookup.removeValue(forKey: taskID) {
                self.closeSegmentHandle(id: info.id, segIndex: info.segIndex)
                self.segmentTasks[info.id]?.removeValue(forKey: info.segIndex)
                if let error {
                    let nsError = error as NSError
                    if nsError.code == NSURLErrorCancelled { return }
                    if let idx = self.items.firstIndex(where: { $0.id == info.id }) {
                        self.items[idx].state = .error
                        self.items[idx].error = error.localizedDescription
                        self.items[idx].downloadSpeed = 0
                        self.save()
                    }
                    return
                }
                if let idx = self.items.firstIndex(where: { $0.id == info.id }),
                   let segments = self.items[idx].segments,
                   segments.allSatisfy(\.isComplete) {
                    self.finalizeSegmentedDownload(id: info.id)
                } else {
                    self.save()
                }
                return
            }

            // Handle single-stream download task error
            guard let error else { return }
            let nsError = error as NSError
            if nsError.code == NSURLErrorCancelled { return }
            guard let id = self.downloadTaskToID.removeValue(forKey: taskID) else { return }
            self.downloadTasks.removeValue(forKey: id)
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
