import Foundation
import RBearCore

/// Append-only log with size-based rotation (rbear.log -> rbear.log.0).
enum Log {
    private static let q = DispatchQueue(label: "rbear.log")
    private static let fmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()
    static func info(_ msg: String) { write("\(fmt.string(from: Date())) \(msg)") }
    static func raw(_ line: String) { write(line) }

    private static func write(_ line: String) {
        q.async {
            let path = RB.logFile
            if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
               let size = attrs[.size] as? Int, size > RB.logMaxBytes {
                _ = try? FileManager.default.removeItem(atPath: path + ".0")
                _ = try? FileManager.default.moveItem(atPath: path, toPath: path + ".0")
            }
            appendLine(path, line, mode: 0o640)   // root:wheel; destinations are private
        }
    }

    static func tail(_ n: Int) -> [String] {
        let cur = readFile(RB.logFile) ?? ""
        var lines = cur.lines
        if lines.count < n, let old = readFile(RB.logFile + ".0") { lines = old.lines + lines }
        return Array(lines.suffix(max(1, min(n, 5000))))
    }
}
