import Foundation

struct ShellResult {
    var status: Int32
    var out: String
    var err: String
    var ok: Bool { status == 0 }
}

/// Runs a program (no shell) with a hard timeout; never throws, never hangs on
/// a grandchild that keeps the pipes open.
@discardableResult
func sh(_ exe: String, _ args: [String], input: String? = nil, timeout: TimeInterval = 30) -> ShellResult {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    p.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": "/var/root", "LANG": "en_US.UTF-8"]
    let outPipe = Pipe(), errPipe = Pipe(), inPipe = Pipe()
    p.standardOutput = outPipe
    p.standardError = errPipe
    p.standardInput = input == nil ? FileHandle.nullDevice : inPipe

    // Drain pipes concurrently so a chatty child can't block on a full pipe.
    let lock = NSLock()
    var outData = Data(), errData = Data()
    let drained = DispatchGroup()
    for (pipe, isOut) in [(outPipe, true), (errPipe, false)] {
        drained.enter()
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; drained.leave(); return }
            lock.lock(); if isOut { outData.append(d) } else { errData.append(d) }; lock.unlock()
        }
    }
    let exited = DispatchSemaphore(value: 0)
    p.terminationHandler = { _ in exited.signal() }

    do { try p.run() } catch {
        for pipe in [outPipe, errPipe] { pipe.fileHandleForReading.readabilityHandler = nil }
        return ShellResult(status: -1, out: "", err: "cannot run \(exe): \(error.localizedDescription)")
    }
    // Close our copies of the write ends so EOF arrives when the child exits.
    try? outPipe.fileHandleForWriting.close()
    try? errPipe.fileHandleForWriting.close()
    if let input {
        // `try write(contentsOf:)`: the child may exit before reading (EPIPE) —
        // the non-throwing write() would raise an ObjC exception and crash.
        try? inPipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try? inPipe.fileHandleForWriting.close()
    }
    var timedOut = false
    if exited.wait(timeout: .now() + timeout) == .timedOut {
        timedOut = true
        p.terminate()
        if exited.wait(timeout: .now() + 1) == .timedOut {
            kill(p.processIdentifier, SIGKILL)
            _ = exited.wait(timeout: .now() + 2)
        }
    }
    // A grandchild may still hold the pipes; give it a moment, then stop reading.
    if drained.wait(timeout: .now() + 1) == .timedOut {
        for pipe in [outPipe, errPipe] {
            pipe.fileHandleForReading.readabilityHandler = nil
            try? pipe.fileHandleForReading.close()
        }
    }
    lock.lock(); defer { lock.unlock() }
    return ShellResult(status: timedOut ? -1 : p.terminationStatus,
                       out: String(decoding: outData, as: UTF8.self),
                       err: timedOut ? "timeout" : String(decoding: errData, as: UTF8.self))
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var lines: [String] { split(separator: "\n", omittingEmptySubsequences: true).map(String.init) }
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

func readFile(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

func fileExists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

/// Appends a line; never throws or crashes (disk full, I/O error).
func appendLine(_ path: String, _ line: String, mode: Int = 0o600) {
    if !fileExists(path) {
        FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: mode])
    }
    guard let h = FileHandle(forWritingAtPath: path) else { return }
    _ = try? h.seekToEnd()
    try? h.write(contentsOf: Data((line + "\n").utf8))
    try? h.close()
}

/// Durable atomic write: temp file, fsync, rename. Returns false on any failure
/// (e.g. disk full) so callers can report it instead of silently losing state.
@discardableResult
func writeFile(_ path: String, _ s: String, mode: mode_t = 0o600) -> Bool {
    let tmp = path + ".tmp"
    let fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, mode)
    guard fd >= 0 else { return false }
    let data = Array(s.utf8)
    var off = 0
    while off < data.count {
        let n = data.withUnsafeBytes { write(fd, $0.baseAddress! + off, data.count - off) }
        if n <= 0 { close(fd); unlink(tmp); return false }
        off += n
    }
    fchmod(fd, mode)
    let synced = fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0
    close(fd)
    guard synced, rename(tmp, path) == 0 else { unlink(tmp); return false }
    return true
}
