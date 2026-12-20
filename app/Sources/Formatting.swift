import Foundation

func formatBytes(_ bytes: UInt64) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var value = Double(bytes)
    var index = 0
    while value >= 1024 && index < units.count - 1 {
        value /= 1024
        index += 1
    }
    return index == 0 ? "\(Int(value)) \(units[index])" : String(format: "%.1f %@", value, units[index])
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
    guard seconds > 0 else { return "0 s" }
    let formatter = DateComponentsFormatter()
    formatter.allowedUnits = [.day, .hour, .minute, .second]
    formatter.unitsStyle = .abbreviated
    formatter.maximumUnitCount = 2
    formatter.zeroFormattingBehavior = .dropAll
    return formatter.string(from: TimeInterval(seconds)) ?? "\(seconds) s"
}
