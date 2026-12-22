import Foundation

/// While the VPN is locked on, brings the app back if it crashes or is killed,
/// so the padlock is always at hand. (Protection itself never depends on the
/// app: it lives in the root service, which launchd restarts, and in pf.)
/// A tiny shell process waits for this one to disappear and re-opens the app.
/// A normal quit stops it first.
@MainActor
enum AppGuard {
    static let script = "while kill -0 \"$1\" 2>/dev/null; do sleep 1; done; sleep 1; exec /usr/bin/open -g \"$2\""
    private static var watcher: Process?

    static func set(_ on: Bool) {
        guard on else { stop(); return }
        guard watcher?.isRunning != true, Bundle.main.bundlePath.hasSuffix(".app") else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "rbear-guard", "\(getpid())", Bundle.main.bundlePath]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run(); watcher = p } catch { watcher = nil }   // retried on the next status poll
    }

    static func stop() {
        if let w = watcher, w.isRunning { w.terminate() }
        watcher = nil
    }
}
