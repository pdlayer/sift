import Foundation

private let byteFormatter: ByteCountFormatter = {
    let f = ByteCountFormatter()
    f.countStyle = .binary
    f.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
    f.includesUnit = true
    return f
}()

func formatBytes(_ bytes: UInt64) -> String {
    byteFormatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))))
}

func formatSpeed(_ bytesPerSecond: UInt64) -> String {
    "\(formatBytes(bytesPerSecond))\(L("unit.per_second"))"
}

func formatETA(_ seconds: UInt64?) -> String {
    guard let seconds, seconds > 0 else { return "" }
    let formatter = DateComponentsFormatter()
    formatter.allowedUnits = [.day, .hour, .minute, .second]
    formatter.unitsStyle = .abbreviated
    formatter.maximumUnitCount = 2
    formatter.zeroFormattingBehavior = .dropAll
    return formatter.string(from: TimeInterval(seconds)) ?? ""
}

func describeError(_ error: Error) -> String {
    if let engineError = error as? EngineError {
        switch engineError {
        case .Internal(let message):
            return message
        case .UnsupportedV2Only:
            return L("error.v2_only")
        }
    }
    return error.localizedDescription
}

func formatUptime(_ seconds: UInt64) -> String {
    guard seconds > 0 else { return String(format: L("unit.seconds_format"), 0) }
    let formatter = DateComponentsFormatter()
    formatter.allowedUnits = [.day, .hour, .minute, .second]
    formatter.unitsStyle = .abbreviated
    formatter.maximumUnitCount = 2
    formatter.zeroFormattingBehavior = .dropAll
    return formatter.string(from: TimeInterval(seconds)) ?? String(format: L("unit.seconds_format"), Int(seconds))
}
