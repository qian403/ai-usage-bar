import Foundation

public extension Int {
    /// 1.23K、45.6M、12.3B
    var compact: String {
        formatted(.number.notation(.compactName).precision(.significantDigits(1...3)).locale(Locale(identifier: "en_US")))
    }
}

/// 13m、2h 13m、3d 4h
public func shortDuration(_ interval: TimeInterval) -> String {
    let minutes = max(0, Int(interval / 60))
    if minutes >= 1440 { return "\(minutes / 1440)d \(minutes % 1440 / 60)h" }
    return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
}
