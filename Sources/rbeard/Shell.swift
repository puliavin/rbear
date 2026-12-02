import Foundation

struct ShellResult {
    var status: Int32
    var out: String
    var err: String
    var ok: Bool { status == 0 }
}

/// Runs a program (no shell) with a timeout; never throws.
@discardableResult
func sh(_ exe: String, _ args: [String], input: String? = nil, timeout: TimeInterval = 30) -> ShellResult {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    p.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": "/var/root", "LANG": "en_US.UTF-8"]
    let outPipe = Pipe(), errPipe = Pipe()
    p.standardOutput = outPipe
    p.standardError = errPipe
    let inPipe = Pipe()
    p.standardInput = input == nil ? FileHandle.nullDevice : inPipe

    // Drain pipes concurrently so a chatty child can't block on a full pipe.
    var outData = Data(), errData = Data()
    let group = DispatchGroup()
    group.enter(); DispatchQueue.global().async { outData = outPipe.fileHandleForReading.readDataToEndOfFile(); group.leave() }
    group.enter(); DispatchQueue.global().async { errData = errPipe.fileHandleForReading.readDataToEndOfFile(); group.leave() }

    do { try p.run() } catch {
        try? outPipe.fileHandleForWriting.close(); try? errPipe.fileHandleForWriting.close()
        group.wait()
        return ShellResult(status: -1, out: "", err: "cannot run \(exe): \(error.localizedDescription)")
    }
    if let input {
        // `try write(contentsOf:)`: the child may exit before reading (EPIPE)
        // — the non-throwing write() would raise an ObjC exception and crash.
        try? inPipe.fileHandleForWriting.write(contentsOf: input.data(using: .utf8) ?? Data())
        try? inPipe.fileHandleForWriting.close()
    }
    let deadline = Date().addingTimeInterval(timeout)
    while p.isRunning && Date() < deadline { usleep(20_000) }
    if p.isRunning {
        p.terminate(); usleep(300_000)
        if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        let hard = Date().addingTimeInterval(2)
        while p.isRunning && Date() < hard { usleep(20_000) }
    }
    // A grandchild may still hold the pipes open; don't wait for it forever.
    if group.wait(timeout: .now() + 2) == .timedOut {
        try? outPipe.fileHandleForReading.close()
        try? errPipe.fileHandleForReading.close()
        _ = group.wait(timeout: .now() + 1)
    }
    if p.isRunning {
        return ShellResult(status: -1, out: String(decoding: outData, as: UTF8.self), err: "timeout")
    }
    return ShellResult(status: p.terminationStatus,
                       out: String(decoding: outData, as: UTF8.self),
                       err: String(decoding: errData, as: UTF8.self))
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var lines: [String] { split(separator: "\n", omittingEmptySubsequences: true).map(String.init) }
}

func readFile(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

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

/// Atomic write via temp file + rename.
func writeFile(_ path: String, _ s: String, mode: Int = 0o600) -> Bool {
    let tmp = path + ".tmp"
    guard FileManager.default.createFile(atPath: tmp, contents: Data(s.utf8),
                                         attributes: [.posixPermissions: mode]) else { return false }
    return rename(tmp, path) == 0
}

func fileExists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
