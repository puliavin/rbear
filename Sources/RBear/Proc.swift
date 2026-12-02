import Foundation
import RBearCore

/// Runs a subprocess off the main thread (no shell involved).
///
/// The deadline is hard: output is read with readability handlers (never a
/// blocking read-to-EOF), so a grandchild that inherits the pipes and keeps
/// them open cannot stall us. On timeout (or Task cancellation) the child gets
/// SIGTERM, then SIGKILL, the read ends are closed and the call returns.
enum Proc {
    struct Result: Sendable {
        var status: Int32
        var stdout: String
        var stderr: String
        var timedOut = false
        var cancelled = false
        var ok: Bool { status == 0 && !timedOut && !cancelled }
    }

    /// - Parameters:
    ///   - input: written to the child's stdin, which is then closed (nil = /dev/null).
    ///   - terminateOnCancel: whether cancelling the calling Task kills the child.
    static func run(_ exe: String, _ args: [String], input: String? = nil,
                    timeout: TimeInterval = 60, terminateOnCancel: Bool = true) async -> Result {
        let job = Job(exe: exe, args: args, input: input.map { Data($0.utf8) }, timeout: timeout)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                job.start { cont.resume(returning: $0) }
            }
        } onCancel: {
            if terminateOnCancel { job.abort(cancelled: true) }
        }
    }

    /// One child process. All mutable state is guarded by `lock`.
    private final class Job: @unchecked Sendable {
        private let lock = NSLock()
        private let exe: String
        private let args: [String]
        private let input: Data?
        private let timeout: TimeInterval
        private let queue = DispatchQueue(label: "rbear.proc", qos: .userInitiated)

        private var process: Process?
        private var outPipe: Pipe?
        private var errPipe: Pipe?
        private var outData = Data()
        private var errData = Data()
        private var outEOF = false
        private var errEOF = false
        private var exited = false
        private var exitStatus: Int32 = -1
        private var timedOut = false
        private var cancelled = false
        private var aborting = false
        private var done = false
        private var pendingCancel = false
        private var completion: ((Result) -> Void)?

        init(exe: String, args: [String], input: Data?, timeout: TimeInterval) {
            self.exe = exe; self.args = args; self.input = input; self.timeout = timeout
        }

        func start(_ completion: @escaping (Result) -> Void) {
            lock.lock()
            self.completion = completion
            let cancelledEarly = pendingCancel
            lock.unlock()
            if cancelledEarly {
                finish(forced: true, overrideStatus: -1, cancelledEarly: true)
                return
            }

            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            var inPipe: Pipe?
            if input != nil {
                let ip = Pipe()
                // A child that exits without reading must not SIGPIPE the app.
                _ = fcntl(ip.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
                p.standardInput = ip
                inPipe = ip
            } else {
                p.standardInput = FileHandle.nullDevice
            }

            out.fileHandleForReading.readabilityHandler = { [weak self] h in self?.read(h, stderr: false) }
            err.fileHandleForReading.readabilityHandler = { [weak self] h in self?.read(h, stderr: true) }
            p.terminationHandler = { [weak self] proc in self?.didExit(proc.terminationStatus) }

            lock.lock()
            process = p; outPipe = out; errPipe = err
            lock.unlock()

            do {
                try p.run()
            } catch {
                lock.lock()
                errData.append(Data(error.localizedDescription.utf8))
                lock.unlock()
                finish(forced: true, overrideStatus: -1)
                return
            }
            lock.lock()
            let cancelledMeanwhile = pendingCancel
            lock.unlock()
            if cancelledMeanwhile { abort(cancelled: true) }

            if let inPipe, let input {
                queue.async {
                    let fd = inPipe.fileHandleForWriting.fileDescriptor
                    input.withUnsafeBytes { buf in
                        var off = 0
                        while off < buf.count {
                            let n = write(fd, buf.baseAddress! + off, buf.count - off)
                            if n <= 0 { if n < 0 && errno == EINTR { continue }; break }
                            off += n
                        }
                    }
                    try? inPipe.fileHandleForWriting.close()
                }
            }

            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.abort(cancelled: false) }
        }

        private func read(_ h: FileHandle, stderr: Bool) {
            let chunk = h.availableData
            lock.lock()
            if chunk.isEmpty {
                h.readabilityHandler = nil
                if stderr { errEOF = true } else { outEOF = true }
            } else if stderr {
                errData.append(chunk)
            } else {
                outData.append(chunk)
            }
            let complete = exited && outEOF && errEOF
            lock.unlock()
            if complete { finish(forced: false) }
        }

        private func didExit(_ status: Int32) {
            lock.lock()
            exited = true
            exitStatus = status
            let complete = outEOF && errEOF
            lock.unlock()
            if complete {
                finish(forced: false)
            } else {
                // The child is gone but something (a grandchild) still holds the
                // pipes: give the output a moment to drain, then stop waiting.
                queue.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.finish(forced: true) }
            }
        }

        /// Timeout or cancellation: SIGTERM, then SIGKILL, then return regardless.
        func abort(cancelled: Bool) {
            lock.lock()
            if cancelled { pendingCancel = true }
            if process == nil && !done {
                // Not started yet: start() picks up pendingCancel.
                lock.unlock()
                return
            }
            if done || aborting { lock.unlock(); return }
            aborting = true
            if cancelled { self.cancelled = true } else { timedOut = true }
            let p = process
            lock.unlock()

            if let p, p.isRunning { p.terminate() }
            queue.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self else { return }
                if let p, p.isRunning { kill(p.processIdentifier, SIGKILL) }
                self.queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.finish(forced: true) }
            }
        }

        private func finish(forced: Bool, overrideStatus: Int32? = nil, cancelledEarly: Bool = false) {
            lock.lock()
            if done { lock.unlock(); return }
            done = true
            if cancelledEarly { cancelled = true }
            let handlers = [outPipe?.fileHandleForReading, errPipe?.fileHandleForReading].compactMap { $0 }
            let result = Result(status: overrideStatus ?? (exited ? exitStatus : -1),
                                stdout: String(decoding: outData, as: UTF8.self),
                                stderr: String(decoding: errData, as: UTF8.self),
                                timedOut: timedOut, cancelled: cancelled)
            let done = completion
            completion = nil
            lock.unlock()

            if forced {
                for h in handlers {
                    h.readabilityHandler = nil
                    try? h.close()
                }
            }
            done?(result)
        }
    }
}

/// Async wrapper around the blocking `DaemonClient.send`.
enum Daemon {
    static func send(_ req: Request, timeout: TimeInterval = 10) async throws -> Reply {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                do { cont.resume(returning: try DaemonClient.send(req, timeout: timeout)) }
                catch { cont.resume(throwing: error) }
            }
        }
    }
}

/// Read-only network checks that need no root.
enum NetCheck {
    /// True when any network service still points its DNS into the tunnel
    /// (198.18.0.2) — i.e. internet is broken unless rbear is running.
    static func tunnelDNSInUse() async -> Bool {
        let ns = "/usr/sbin/networksetup"
        let list = await Proc.run(ns, ["-listallnetworkservices"], timeout: 10)
        guard list.ok else { return false }
        let services = list.stdout.split(whereSeparator: \.isNewline).dropFirst().map { line -> String in
            // A leading "*" marks a disabled service.
            var s = String(line)
            if s.hasPrefix("*") { s.removeFirst() }
            return s.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        for name in services {
            let r = await Proc.run(ns, ["-getdnsservers", name], timeout: 10)
            let servers = r.stdout.split(whereSeparator: { $0.isNewline || $0 == " " }).map(String.init)
            if servers.contains(RB.tunDNS) { return true }
        }
        return false
    }
}

/// Privileged actions via the native administrator prompt.
enum Helper {
    enum Failure: LocalizedError {
        case cancelled
        case missing(String)
        case failed(String)
        var errorDescription: String? {
            switch self {
            case .cancelled: return "Отменено"
            case .missing(let s): return s
            case .failed(let s): return s
            }
        }
    }

    /// POSIX shell single-quoting.
    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// AppleScript string literal.
    static func appleScriptLiteral(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func runAsAdmin(_ shellCommand: String) async throws {
        let script = "do shell script \(appleScriptLiteral(shellCommand)) with administrator privileges"
        // Never killed on Task cancellation: a privileged install/uninstall must not be cut in half.
        let r = await Proc.run("/usr/bin/osascript", ["-e", script], timeout: 900, terminateOnCancel: false)
        guard r.ok else {
            if r.stderr.contains("(-128)") { throw Failure.cancelled }
            if r.timedOut { throw Failure.failed("Превышено время ожидания") }
            var msg = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            // "0:123: execution error: <message> (1)" -> "<message>"
            if let range = msg.range(of: "execution error: ") { msg = String(msg[range.upperBound...]) }
            if let paren = msg.range(of: #"\s*\(-?\d+\)$"#, options: .regularExpression) { msg.removeSubrange(paren) }
            throw Failure.failed(msg.isEmpty ? "Команда завершилась с кодом \(r.status)" : msg)
        }
    }

    static var bundledInstaller: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("install.sh")
    }

    /// The standalone emergency switch: installed copy first, then the app's own.
    static var offScriptPath: String? {
        let fm = FileManager.default
        if fm.isExecutableFile(atPath: RB.offBin) { return RB.offBin }
        if let b = Bundle.main.resourceURL?.appendingPathComponent("rbear-off").path, fm.isExecutableFile(atPath: b) { return b }
        if fm.isExecutableFile(atPath: RB.offScript) { return RB.offScript }
        return nil
    }

    static func install() async throws {
        guard let url = bundledInstaller, FileManager.default.fileExists(atPath: url.path) else {
            throw Failure.missing("Не найден install.sh в ресурсах приложения. Запустите собранный RBear.app, а не голый бинарник.")
        }
        try await runAsAdmin(shellQuote(url.path))
    }

    /// Stops the helper, removes the kill switch and restores DNS without the helper's help.
    static func emergencyOff() async throws {
        guard let path = offScriptPath else {
            throw Failure.missing("Не найден rbear-off. Выполните в Терминале: sudo pfctl -a com.apple/rbear -F all, затем верните DNS в Системных настройках.")
        }
        try await runAsAdmin(shellQuote(path))
    }

    static func uninstall() async throws {
        guard let path = offScriptPath else {
            throw Failure.missing("Не найден rbear-off — похоже, rbear уже удалён.")
        }
        try await runAsAdmin(shellQuote(path) + " --uninstall")
    }
}
