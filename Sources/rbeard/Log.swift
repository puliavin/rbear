import Foundation
import RBearCore

/// Daemon log: one open handle, root-only permissions (it names destinations),
/// size-based rotation (rbear.log -> rbear.log.0), and repeated lines collapsed.
enum Log {
    private static let q = DispatchQueue(label: "rbear.log")
    private static let fmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()
    private static var handle: FileHandle?
    private static var writes = 0
    private static var last = ""
    private static var repeats = 0

    static func info(_ msg: String) { write("\(fmt.string(from: Date())) \(msg)", key: msg) }
    static func raw(_ line: String) { write(line, key: nil) }

    /// Blocks until every queued line is on disk (call before exit).
    static func flush() { q.sync { try? handle?.synchronize() } }

    private static func open() -> FileHandle? {
        if let handle { return handle }
        let path = RB.logFile
        if !fileExists(path) {
            FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        chmod(path, 0o600)          // older versions left it world-readable
        chown(path, 0, 0)
        chmod(path + ".0", 0o600)
        handle = FileHandle(forWritingAtPath: path)
        _ = try? handle?.seekToEnd()
        return handle
    }

    private static func write(_ line: String, key: String?) {
        q.async {
            // Collapse identical consecutive daemon messages ("… re-applying" every tick).
            if let key {
                if key == last { repeats += 1; return }
                if repeats > 0 { emit("\(fmt.string(from: Date())) (previous message repeated \(repeats)×)") }
                last = key; repeats = 0
            }
            emit(line)
        }
    }

    private static func emit(_ line: String) {
        writes += 1
        if writes % 200 == 0, let size = try? FileManager.default.attributesOfItem(atPath: RB.logFile)[.size] as? Int,
           size > RB.logMaxBytes {
            try? handle?.close(); handle = nil
            _ = try? FileManager.default.removeItem(atPath: RB.logFile + ".0")
            _ = try? FileManager.default.moveItem(atPath: RB.logFile, toPath: RB.logFile + ".0")
        }
        guard let h = open() else { return }
        if (try? h.write(contentsOf: Data((line + "\n").utf8))) == nil { try? h.close(); handle = nil }
    }

    /// Last `n` lines, reading only the end of the file(s).
    static func tail(_ n: Int) -> [String] {
        let n = max(1, min(n, 5000))
        func tailOf(_ path: String) -> [String] {
            guard let h = FileHandle(forReadingAtPath: path) else { return [] }
            defer { try? h.close() }
            let size = (try? h.seekToEnd()) ?? 0
            let start = size > 512_000 ? size - 512_000 : 0
            try? h.seek(toOffset: start)
            var lines = String(decoding: h.readDataToEndOfFile(), as: UTF8.self).lines
            if start > 0, !lines.isEmpty { lines.removeFirst() }   // partial first line
            return lines
        }
        flush()
        var lines = tailOf(RB.logFile)
        if lines.count < n { lines = tailOf(RB.logFile + ".0") + lines }
        return Array(lines.suffix(n))
    }
}
