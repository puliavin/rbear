import Foundation

/// Russian-language formatting helpers.
enum Fmt {
    static let nbsp = "\u{00A0}"
    static let ru = Locale(identifier: "ru_RU")

    /// Guarded by `lock`.
    nonisolated(unsafe) private static var formatters: [Int: NumberFormatter] = [:]
    private static let lock = NSLock()

    static func num(_ v: Double, digits: Int) -> String {
        lock.lock(); defer { lock.unlock() }
        let f: NumberFormatter
        if let cached = formatters[digits] { f = cached } else {
            f = NumberFormatter()
            f.locale = ru
            f.numberStyle = .decimal
            f.minimumFractionDigits = digits
            f.maximumFractionDigits = digits
            formatters[digits] = f
        }
        return f.string(from: NSNumber(value: v)) ?? String(format: "%.\(digits)f", v)
    }

    /// 1536 -> "1,5 КБ"
    static func bytes(_ b: Int64) -> String { bytes(Double(b)) }
    static func bytes(_ b: Double) -> String {
        let units = ["Б", "КБ", "МБ", "ГБ", "ТБ"]
        var v = max(0, b), i = 0
        while v >= 1024, i < units.count - 1 { v /= 1024; i += 1 }
        if i == 0 { return "\(Int(v))\(nbsp)Б" }
        return "\(num(v, digits: v < 10 ? 1 : 0))\(nbsp)\(units[i])"
    }

    /// Bytes per second -> "12,3 Мбит/с"
    static func rate(_ bytesPerSec: Double) -> String { bits(bytesPerSec * 8) }

    static func bits(_ bps: Double) -> String {
        let v = max(0, bps)
        if v < 1_000 { return "\(Int(v))\(nbsp)бит/с" }
        if v < 1_000_000 { return "\(num(v / 1e3, digits: v < 10_000 ? 1 : 0))\(nbsp)Кбит/с" }
        if v < 1_000_000_000 { return "\(num(v / 1e6, digits: v < 10_000_000 ? 1 : 0))\(nbsp)Мбит/с" }
        return "\(num(v / 1e9, digits: 2))\(nbsp)Гбит/с"
    }

    static func mbps(_ m: Double?) -> String {
        guard let m else { return "—" }
        return "\(num(m, digits: m < 10 ? 1 : 0))\(nbsp)Мбит/с"
    }

    static func ms(_ v: Double?) -> String {
        guard let v else { return "—" }
        return "\(Int(v.rounded()))\(nbsp)мс"
    }
    static func ms(_ v: Int?) -> String { ms(v.map(Double.init)) }

    static func percent(_ f: Double?) -> String {
        guard let f else { return "—" }
        let p = f * 100
        return "\(num(p, digits: p >= 99.95 || p < 10 ? (p >= 99.995 ? 0 : 2) : 1))\(nbsp)%"
    }

    /// 8040 -> "2 ч 14 мин"
    static func duration(_ t: TimeInterval) -> String {
        let s = Int(max(0, t))
        let d = s / 86_400, h = (s % 86_400) / 3_600, m = (s % 3_600) / 60, sec = s % 60
        if d > 0 { return h > 0 ? "\(d)\(nbsp)д \(h)\(nbsp)ч" : "\(d)\(nbsp)д" }
        if h > 0 { return m > 0 ? "\(h)\(nbsp)ч \(m)\(nbsp)мин" : "\(h)\(nbsp)ч" }
        if m > 0 { return (m < 10 && sec > 0) ? "\(m)\(nbsp)мин \(sec)\(nbsp)с" : "\(m)\(nbsp)мин" }
        return "\(sec)\(nbsp)с"
    }

    static func time(_ d: Date) -> String {
        d.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(ru))
    }

    static func dateTime(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "сегодня, \(time(d))" }
        if cal.isDateInYesterday(d) { return "вчера, \(time(d))" }
        return d.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(ru))
    }
}

import RBearCore
/// Disambiguates from SwiftUI's `Settings` scene.
typealias RBSettings = RBearCore.Settings
