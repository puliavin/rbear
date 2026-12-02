import Foundation

/// English formatting helpers.
enum Fmt {
    static let nbsp = "\u{00A0}"
    static let locale = Locale(identifier: "en_US_POSIX")

    /// Guarded by `lock`.
    nonisolated(unsafe) private static var formatters: [Int: NumberFormatter] = [:]
    nonisolated(unsafe) private static var dateFormatters: [String: DateFormatter] = [:]
    private static let lock = NSLock()

    static func num(_ v: Double, digits: Int) -> String {
        lock.lock(); defer { lock.unlock() }
        let f: NumberFormatter
        if let cached = formatters[digits] { f = cached } else {
            f = NumberFormatter()
            f.locale = Locale(identifier: "en_US")
            f.numberStyle = .decimal
            f.minimumFractionDigits = digits
            f.maximumFractionDigits = digits
            formatters[digits] = f
        }
        return f.string(from: NSNumber(value: v)) ?? String(format: "%.\(digits)f", v)
    }

    /// Fixed-pattern date formatting (e.g. "HH:mm", "MMM d") in the English locale.
    static func date(_ d: Date, _ pattern: String) -> String {
        lock.lock(); defer { lock.unlock() }
        let f: DateFormatter
        if let cached = dateFormatters[pattern] { f = cached } else {
            f = DateFormatter()
            f.locale = locale
            f.dateFormat = pattern
            dateFormatters[pattern] = f
        }
        return f.string(from: d)
    }

    /// 1536 -> "1.5 KB"
    static func bytes(_ b: Int64) -> String { bytes(Double(b)) }
    static func bytes(_ b: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = max(0, b), i = 0
        while v >= 1024, i < units.count - 1 { v /= 1024; i += 1 }
        if i == 0 { return "\(Int(v))\(nbsp)B" }
        return "\(num(v, digits: v < 10 ? 1 : 0))\(nbsp)\(units[i])"
    }

    /// Bytes per second -> "12.3 Mbit/s"
    static func rate(_ bytesPerSec: Double) -> String { bits(bytesPerSec * 8) }

    static func bits(_ bps: Double) -> String {
        let v = max(0, bps)
        if v < 1_000 { return "\(Int(v))\(nbsp)bit/s" }
        if v < 1_000_000 { return "\(num(v / 1e3, digits: v < 10_000 ? 1 : 0))\(nbsp)kbit/s" }
        if v < 1_000_000_000 { return "\(num(v / 1e6, digits: v < 10_000_000 ? 1 : 0))\(nbsp)Mbit/s" }
        return "\(num(v / 1e9, digits: 2))\(nbsp)Gbit/s"
    }

    static func mbps(_ m: Double?) -> String {
        guard let m else { return "—" }
        return "\(num(m, digits: m < 10 ? 1 : 0))\(nbsp)Mbit/s"
    }

    static func ms(_ v: Double?) -> String {
        guard let v else { return "—" }
        return "\(Int(v.rounded()))\(nbsp)ms"
    }
    static func ms(_ v: Int?) -> String { ms(v.map(Double.init)) }

    static func percent(_ f: Double?) -> String {
        guard let f else { return "—" }
        let p = f * 100
        return "\(num(p, digits: p >= 99.95 || p < 10 ? (p >= 99.995 ? 0 : 2) : 1))%"
    }

    /// 8040 -> "2 h 14 min"
    static func duration(_ t: TimeInterval) -> String {
        let s = Int(max(0, t))
        let d = s / 86_400, h = (s % 86_400) / 3_600, m = (s % 3_600) / 60, sec = s % 60
        if d > 0 { return h > 0 ? "\(d)\(nbsp)d \(h)\(nbsp)h" : "\(d)\(nbsp)d" }
        if h > 0 { return m > 0 ? "\(h)\(nbsp)h \(m)\(nbsp)min" : "\(h)\(nbsp)h" }
        if m > 0 { return (m < 10 && sec > 0) ? "\(m)\(nbsp)min \(sec)\(nbsp)s" : "\(m)\(nbsp)min" }
        return "\(sec)\(nbsp)s"
    }

    /// "14:05"
    static func time(_ d: Date) -> String { date(d, "HH:mm") }

    /// "today, 14:05" / "yesterday, 09:12" / "Dec 2, 14:05"
    static func dateTime(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "today, \(time(d))" }
        if cal.isDateInYesterday(d) { return "yesterday, \(time(d))" }
        return date(d, "MMM d, HH:mm")
    }
}

import RBearCore
/// Disambiguates from SwiftUI's `Settings` scene.
typealias RBSettings = RBearCore.Settings
