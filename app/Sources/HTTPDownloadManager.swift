import AppKit
import AVFoundation
import Darwin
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
    var ifRangeValidator: String? = nil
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
        case id, urlString, fileName, destinationPath, progressBytes, totalBytes, state, error, createdAt, segments, ifRangeValidator, isHLS, isYouTube, platform, hlsDoneSegments, hlsTotalSegments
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
    private var cancelledSegmentTaskIDs: Set<Int> = []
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
                cancelledSegmentTaskIDs.insert(task.taskIdentifier)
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
                cancelledSegmentTaskIDs.insert(task.taskIdentifier)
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
                    let dest = self.uniqueDestinationURL(for: safeName, excludingID: id)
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
                    let dest = self.uniqueDestinationURL(for: safeName, excludingID: id)
                    self.items[idx].fileName = dest.lastPathComponent
                    self.items[idx].destinationPath = dest.path
                    self.items[idx].isHLS = true
                    self.save()
                    self.hlsTasks.removeValue(forKey: id)
                    AppLog.info("media", "platform=\(platform.rawValue) hls title=\(title)")
                    self.startHLS(id: id, url: playlistURL)

                case let .adaptivePair(title, videoURL, audioURL, userAgent, length):
                    let safeName = self.sanitizeFileName("\(title).mp4")
                    let dest = self.uniqueDestinationURL(for: safeName, excludingID: id)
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
                    self.applyQuarantine(to: dest)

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
        let cookieHeader = YouTubeCookieScope.allows(url) ? YouTubeAuthManager.shared.cookieHeader : nil
        var offset: UInt64 = 0
        var totalSize: UInt64?

        while true {
            try Task.checkCancellation()
            var req = URLRequest(url: url)
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            if let cookieHeader {
                req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            }
            let isFirstChunk = offset == 0
            let end = totalSize.map { min(offset + chunkSize - 1, $0 - 1) } ?? (offset + chunkSize - 1)
            req.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
            req.timeoutInterval = 30

            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                throw NSError(domain: "SiftYT", code: -1, userInfo: [NSLocalizedDescriptionKey: L("error.http.bad_response")])
            }
            try Task.checkCancellation()

            if http.statusCode == 403 {
                AppLog.error("yt", "track HTTP 403 offset=\(offset) host=\(url.host ?? "?")")
                throw NSError(domain: "SiftYT", code: 403, userInfo: [NSLocalizedDescriptionKey: L("error.youtube.throttled", formatBytes(offset))])
            }

            if http.statusCode == 200 {
                // A full response is only valid for the first chunk; later chunks must be 206.
                guard isFirstChunk, !data.isEmpty else {
                    throw NSError(domain: "SiftYT", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: L("error.http.bad_response")])
                }
                try handle.write(contentsOf: data)
                offset = UInt64(data.count)
                if let idx = items.firstIndex(where: { $0.id == id }) {
                    items[idx].progressBytes += UInt64(data.count)
                }
                return offset
            }

            guard http.statusCode == 206 else {
                AppLog.error("yt", "track HTTP \(http.statusCode) offset=\(offset) host=\(url.host ?? "?")")
                throw NSError(domain: "SiftYT", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: L("error.http.status", Int(http.statusCode))])
            }

            let contentRange = http.value(forHTTPHeaderField: "Content-Range") ?? ""
            guard let parsed = Self.parseContentRange(contentRange),
                  parsed.start == offset,
                  parsed.end >= parsed.start,
                  parsed.end <= end,
                  UInt64(data.count) == parsed.end - parsed.start + 1 else {
                throw NSError(domain: "SiftYT", code: 206, userInfo: [NSLocalizedDescriptionKey: L("error.http.bad_response")])
            }
            if let totalSize, let parsedTotal = parsed.total, parsedTotal != totalSize {
                throw NSError(domain: "SiftYT", code: 206, userInfo: [NSLocalizedDescriptionKey: L("error.http.bad_response")])
            }
            if let parsedTotal = parsed.total {
                totalSize = parsedTotal
            }

            try handle.write(contentsOf: data)
            let chunkBytes = UInt64(data.count)
            offset += chunkBytes
            if let idx = items.firstIndex(where: { $0.id == id }) {
                items[idx].progressBytes += chunkBytes
            }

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
            throw NSError(domain: "SiftYT", code: 10, userInfo: [NSLocalizedDescriptionKey: L("error.http.mp4_exporter")])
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
                let playlistData = try await Self.fetchCheckedData(session: self.session, url: url)
                guard !Task.isCancelled,
                      let playlistText = String(data: playlistData, encoding: .utf8) else { return }

                var mediaURL = url
                var mediaText = playlistText
                if playlistText.contains("#EXT-X-STREAM-INF:") {
                    guard let bestVariant = HLSPlaylistParser.parseMasterBestVariant(text: playlistText, baseURL: url) else {
                        throw NSError(domain: "SiftHLS", code: 1, userInfo: [NSLocalizedDescriptionKey: L("error.hls.no_variant")])
                    }
                    let varData = try await Self.fetchCheckedData(session: self.session, url: bestVariant)
                    guard !Task.isCancelled,
                          let varText = String(data: varData, encoding: .utf8) else { return }
                    mediaURL = bestVariant
                    mediaText = varText
                }

                let media = HLSPlaylistParser.parseMediaPlaylist(text: mediaText, baseURL: mediaURL)
                guard !media.segmentURLs.isEmpty else {
                    throw NSError(domain: "SiftHLS", code: 2, userInfo: [NSLocalizedDescriptionKey: L("error.hls.no_segments")])
                }

                guard let idx = self.items.firstIndex(where: { $0.id == id }) else { return }
                let desiredExt = media.isFMP4 ? "mp4" : "ts"
                let currentURL = self.items[idx].destinationURL
                if currentURL.pathExtension.lowercased() != desiredExt {
                    let renamed = currentURL.deletingPathExtension().lastPathComponent + ".\(desiredExt)"
                    let nextDest = self.uniqueDestinationURL(for: renamed, excludingID: id)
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
                            let data = try await Self.fetchCheckedData(session: self.session, url: segURL)
                            try Task.checkCancellation()
                            try data.write(to: outPart, options: .atomic)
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
                self.applyQuarantine(to: dest)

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
                    let status = http.statusCode
                    guard (200..<300).contains(status) else {
                        // Some servers reject HEAD (or sign only GET); let the GET task validate the real status.
                        self.startSingleTask(for: id, url: url)
                        return
                    }

                    if let suggested = http.suggestedFilename, !suggested.isEmpty {
                        let safe = self.sanitizeFileName(suggested)
                        if safe != self.items[idx].fileName {
                            let dest = self.uniqueDestinationURL(for: safe, excludingID: id)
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
                    self.items[idx].ifRangeValidator = Self.rangeValidator(from: http)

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

    private func startSegments(id: String, url: URL, segments initialSegments: [HTTPDownloadSegment]) {
        var segments = initialSegments
        if let idx = items.firstIndex(where: { $0.id == id }), var stored = items[idx].segments {
            let fm = FileManager.default
            for i in stored.indices {
                let partURL = segmentFileURL(for: id, segIndex: stored[i].index)
                let size = (try? fm.attributesOfItem(atPath: partURL.path)[.size] as? UInt64) ?? 0
                let validSize = min(size, stored[i].length)
                if validSize != stored[i].downloaded || size != validSize {
                    stored[i].downloaded = validSize
                    if validSize == 0 {
                        try? fm.removeItem(at: partURL)
                    } else if size > validSize, let handle = try? FileHandle(forWritingTo: partURL) {
                        try? handle.truncate(atOffset: validSize)
                        try? handle.close()
                    }
                }
            }
            segments = stored
            items[idx].segments = stored
            items[idx].progressBytes = stored.reduce(0) { $0 + $1.downloaded }
        }

        let validator = items.first(where: { $0.id == id })?.ifRangeValidator
        var active: [Int: URLSessionDataTask] = [:]
        for seg in segments where !seg.isComplete {
            let rangeStart = seg.start + seg.downloaded
            let rangeEnd = seg.end
            var req = URLRequest(url: url)
            req.setValue("bytes=\(rangeStart)-\(rangeEnd)", forHTTPHeaderField: "Range")
            if let validator, !validator.isEmpty {
                req.setValue(validator, forHTTPHeaderField: "If-Range")
            }
            req.timeoutInterval = 30

            let task = session.dataTask(with: req)
            active[seg.index] = task
            segmentTaskLookup[task.taskIdentifier] = (id, seg.index)
            task.resume()
        }
        if active.isEmpty {
            if segments.allSatisfy(\.isComplete) {
                finalizeSegmentedDownload(id: id)
            } else {
                failSegmentedDownload(id: id, message: L("error.http.incomplete"))
            }
            return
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
              items[idx].state == .downloading,
              let segments = items[idx].segments,
              segments.allSatisfy(\.isComplete) else { return }

        let fm = FileManager.default
        for seg in segments {
            closeSegmentHandle(id: id, segIndex: seg.index)
        }
        for seg in segments {
            let partURL = segmentFileURL(for: id, segIndex: seg.index)
            let size = (try? fm.attributesOfItem(atPath: partURL.path)[.size] as? UInt64) ?? 0
            guard size == seg.length else {
                failSegmentedDownload(id: id, message: L("error.http.incomplete"))
                return
            }
        }

        let dest = items[idx].destinationURL
        try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: dest.path) {
            try? fm.removeItem(at: dest)
        }
        fm.createFile(atPath: dest.path, contents: nil)

        do {
            let out = try FileHandle(forWritingTo: dest)
            defer { try? out.close() }
            for seg in segments.sorted(by: { $0.index < $1.index }) {
                let partURL = segmentFileURL(for: id, segIndex: seg.index)
                let reader = try FileHandle(forReadingFrom: partURL)
                defer { try? reader.close() }
                while true {
                    let chunk = try reader.read(upToCount: 1024 * 1024) ?? Data()
                    if chunk.isEmpty { break }
                    try out.write(contentsOf: chunk)
                }
            }
            applyQuarantine(to: dest)
            cleanupSegmentFiles(for: id)
            segmentTasks.removeValue(forKey: id)
            let finalSize = (try? fm.attributesOfItem(atPath: dest.path)[.size] as? UInt64) ?? items[idx].progressBytes
            items[idx].progressBytes = finalSize
            items[idx].totalBytes = max(items[idx].totalBytes, finalSize)
            items[idx].state = .completed
            items[idx].downloadSpeed = 0
            items[idx].etaSeconds = nil
            items[idx].error = nil
            save()
        } catch {
            try? fm.removeItem(at: dest)
            failSegmentedDownload(id: id, message: error.localizedDescription)
        }
    }

    private func cancelSegmentTasks(for id: String) {
        if let tasks = segmentTasks.removeValue(forKey: id) {
            for task in tasks.values {
                segmentTaskLookup.removeValue(forKey: task.taskIdentifier)
                cancelledSegmentTaskIDs.insert(task.taskIdentifier)
                task.cancel()
            }
        }
        for i in 0..<maxSegmentCount {
            closeSegmentHandle(id: id, segIndex: i)
        }
    }

    private func failItem(id: String, message: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }),
              items[idx].state == .downloading else { return }
        items[idx].state = .error
        items[idx].error = message
        items[idx].downloadSpeed = 0
        items[idx].etaSeconds = nil
        save()
    }

    private func failSegmentedDownload(id: String, message: String) {
        cancelSegmentTasks(for: id)
        guard let idx = items.firstIndex(where: { $0.id == id }),
              items[idx].state == .downloading else { return }
        items[idx].state = .error
        items[idx].error = message
        items[idx].downloadSpeed = 0
        items[idx].etaSeconds = nil
        save()
    }

    private func abandonSegmentsAndStartSingle(id: String, url: URL) {
        guard let idx = items.firstIndex(where: { $0.id == id }),
              items[idx].state == .downloading else { return }
        cancelSegmentTasks(for: id)
        cleanupSegmentFiles(for: id)
        items[idx].segments = nil
        items[idx].ifRangeValidator = nil
        items[idx].progressBytes = 0
        items[idx].totalBytes = 0
        items[idx].error = nil
        save()
        startSingleTask(for: id, url: url)
    }

    private func applyQuarantine(to url: URL) {
        let stamp = String(Int(Date().timeIntervalSince1970), radix: 16)
        let value = "0081;\(stamp);Sift;\(UUID().uuidString)"
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            value.withCString { valuePtr in
                _ = setxattr(path, "com.apple.quarantine", UnsafeRawPointer(valuePtr), strlen(valuePtr), 0, 0)
            }
        }
    }

    private nonisolated static func fetchCheckedData(session: URLSession, url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        try Task.checkCancellation()
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NSError(domain: "SiftHTTP", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: L("error.http.status", Int(http.statusCode))])
        }
        return data
    }

    private nonisolated static func parseContentRange(_ header: String) -> (start: UInt64, end: UInt64, total: UInt64?)? {
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("bytes ") else { return nil }
        let body = trimmed.dropFirst(6).trimmingCharacters(in: .whitespaces)
        let parts = body.split(separator: "/", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2 else { return nil }
        let bounds = parts[0].split(separator: "-", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard bounds.count == 2,
              let start = UInt64(bounds[0]),
              let end = UInt64(bounds[1]),
              end >= start else { return nil }
        let total: UInt64?
        if parts[1] == "*" {
            total = nil
        } else if let parsed = UInt64(parts[1]), parsed > 0, end < parsed {
            total = parsed
        } else {
            return nil
        }
        return (start, end, total)
    }

    private nonisolated static func rangeValidator(from http: HTTPURLResponse) -> String? {
        if let etag = http.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: .whitespaces),
           !etag.isEmpty,
           !etag.uppercased().hasPrefix("W/") {
            return etag
        }
        if let lastModified = http.value(forHTTPHeaderField: "Last-Modified")?.trimmingCharacters(in: .whitespaces),
           !lastModified.isEmpty {
            return lastModified
        }
        return nil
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

    private func uniqueDestinationURL(for fileName: String, excludingID: String? = nil) -> URL {
        let dir = AppSettings.shared.resolvedDownloadDir.standardizedFileURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fm = FileManager.default
        let reserved = Set(items.compactMap { item -> String? in
            guard item.id != excludingID else { return nil }
            return URL(fileURLWithPath: item.destinationPath).standardizedFileURL.path.lowercased()
        })
        func isTaken(_ url: URL) -> Bool {
            fm.fileExists(atPath: url.path) || reserved.contains(url.standardizedFileURL.path.lowercased())
        }
        let baseURL = dir.appendingPathComponent(fileName)
        guard isTaken(baseURL) else { return baseURL }

        let stem = baseURL.deletingPathExtension().lastPathComponent
        let ext = baseURL.pathExtension
        for n in 2...999 {
            let candidateName = ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)"
            let candidate = dir.appendingPathComponent(candidateName)
            if !isTaken(candidate) {
                return candidate
            }
        }
        let suffix = UUID().uuidString.prefix(8)
        let uniqueName = ext.isEmpty ? "\(stem) (\(suffix))" : "\(stem) (\(suffix)).\(ext)"
        return dir.appendingPathComponent(uniqueName)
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

    nonisolated func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        MainActor.assumeIsolated {
            let taskID = dataTask.taskIdentifier
            if self.cancelledSegmentTaskIDs.contains(taskID) {
                completionHandler(.cancel)
                return
            }
            guard let info = self.segmentTaskLookup[taskID] else {
                completionHandler(.allow)
                return
            }
            guard self.items.first(where: { $0.id == info.id })?.state == .downloading,
                  let idx = self.items.firstIndex(where: { $0.id == info.id }),
                  let segments = self.items[idx].segments,
                  info.segIndex < segments.count,
                  let http = response as? HTTPURLResponse else {
                completionHandler(.cancel)
                return
            }
            let seg = segments[info.segIndex]
            let expectedStart = seg.start + seg.downloaded
            let requestURL = dataTask.originalRequest?.url ?? self.items[idx].sourceURL
            let status = http.statusCode

            if status == 200 || status == 416 {
                // If-Range mismatch or range not satisfiable: discard partial data and fetch fresh.
                completionHandler(.cancel)
                if let requestURL {
                    self.abandonSegmentsAndStartSingle(id: info.id, url: requestURL)
                } else {
                    self.failSegmentedDownload(id: info.id, message: L("error.http.status", Int(status)))
                }
                return
            }

            guard status == 206 else {
                completionHandler(.cancel)
                self.failSegmentedDownload(id: info.id, message: L("error.http.status", Int(status)))
                return
            }

            let contentRange = http.value(forHTTPHeaderField: "Content-Range") ?? ""
            let remaining = seg.length - min(seg.downloaded, seg.length)
            let lengthOK = http.expectedContentLength < 0 || UInt64(http.expectedContentLength) <= remaining
            guard let parsed = Self.parseContentRange(contentRange),
                  parsed.start == expectedStart,
                  parsed.end >= parsed.start,
                  parsed.end <= seg.end,
                  let total = parsed.total,
                  total == self.items[idx].totalBytes,
                  lengthOK else {
                completionHandler(.cancel)
                self.failSegmentedDownload(id: info.id, message: L("error.http.bad_response"))
                return
            }
            if self.items[idx].ifRangeValidator == nil {
                self.items[idx].ifRangeValidator = Self.rangeValidator(from: http)
            }
            completionHandler(.allow)
        }
    }

    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        MainActor.assumeIsolated {
            let taskID = dataTask.taskIdentifier
            guard !self.cancelledSegmentTaskIDs.contains(taskID), !data.isEmpty else { return }
            guard let info = self.segmentTaskLookup[taskID],
                  let idx = self.items.firstIndex(where: { $0.id == info.id }),
                  self.items[idx].state == .downloading,
                  var segments = self.items[idx].segments,
                  info.segIndex < segments.count else { return }

            let seg = segments[info.segIndex]
            guard seg.downloaded < seg.length,
                  UInt64(data.count) <= seg.length - seg.downloaded else {
                dataTask.cancel()
                self.failSegmentedDownload(id: info.id, message: L("error.http.bad_response"))
                return
            }
            let append = seg.downloaded > 0
            guard let handle = self.handleForSegment(id: info.id, segIndex: info.segIndex, append: append) else {
                dataTask.cancel()
                self.failSegmentedDownload(id: info.id, message: L("error.http.incomplete"))
                return
            }
            do {
                try handle.write(contentsOf: data)
            } catch {
                dataTask.cancel()
                self.failSegmentedDownload(id: info.id, message: error.localizedDescription)
                return
            }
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
        MainActor.assumeIsolated {
            guard let id = self.downloadTaskToID[taskID],
                  let idx = self.items.firstIndex(where: { $0.id == id }),
                  self.items[idx].state == .downloading else { return }
            self.items[idx].progressBytes = UInt64(max(0, totalBytesWritten))
            if totalBytesExpectedToWrite > 0 {
                self.items[idx].totalBytes = UInt64(totalBytesExpectedToWrite)
            }
            if let suggested, !suggested.isEmpty, self.items[idx].progressBytes == UInt64(max(0, bytesWritten)) {
                let safe = self.sanitizeFileName(suggested)
                if safe != self.items[idx].fileName {
                    let dest = self.uniqueDestinationURL(for: safe, excludingID: id)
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
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode
        MainActor.assumeIsolated {
            guard let id = self.downloadTaskToID.removeValue(forKey: taskID) else { return }
            self.downloadTasks.removeValue(forKey: id)
            guard let idx = self.items.firstIndex(where: { $0.id == id }),
                  self.items[idx].state == .downloading else { return }

            if let status, !(200..<300).contains(status) {
                self.failItem(id: id, message: L("error.http.status", Int(status)))
                return
            }

            let fm = FileManager.default
            let dest = self.items[idx].destinationURL
            try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: dest.path) {
                try? fm.removeItem(at: dest)
            }
            do {
                try fm.moveItem(at: location, to: dest)
                self.applyQuarantine(to: dest)
                let finalSize = (try? fm.attributesOfItem(atPath: dest.path)[.size] as? UInt64) ?? self.items[idx].progressBytes
                self.items[idx].progressBytes = finalSize
                self.items[idx].totalBytes = max(self.items[idx].totalBytes, finalSize)
                self.items[idx].state = .completed
                self.items[idx].downloadSpeed = 0
                self.items[idx].etaSeconds = nil
                self.items[idx].error = nil
                self.save()
            } catch {
                self.failItem(id: id, message: error.localizedDescription)
            }
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        let taskID = task.taskIdentifier
        MainActor.assumeIsolated {
            if self.cancelledSegmentTaskIDs.remove(taskID) != nil {
                return
            }

            // Handle segmented data task completion
            if let info = self.segmentTaskLookup.removeValue(forKey: taskID) {
                self.closeSegmentHandle(id: info.id, segIndex: info.segIndex)
                if var tasks = self.segmentTasks[info.id] {
                    tasks.removeValue(forKey: info.segIndex)
                    if tasks.isEmpty {
                        self.segmentTasks.removeValue(forKey: info.id)
                    } else {
                        self.segmentTasks[info.id] = tasks
                    }
                }
                if let error {
                    let nsError = error as NSError
                    if nsError.code == NSURLErrorCancelled { return }
                    self.failSegmentedDownload(id: info.id, message: error.localizedDescription)
                    return
                }
                guard let idx = self.items.firstIndex(where: { $0.id == info.id }),
                      self.items[idx].state == .downloading,
                      let segments = self.items[idx].segments,
                      info.segIndex < segments.count else { return }
                if !segments[info.segIndex].isComplete {
                    self.failSegmentedDownload(id: info.id, message: L("error.http.incomplete"))
                    return
                }
                if segments.allSatisfy(\.isComplete) {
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
            guard let idx = self.items.firstIndex(where: { $0.id == id }),
                  self.items[idx].state == .downloading else { return }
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
