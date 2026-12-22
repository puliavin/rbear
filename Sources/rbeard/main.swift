import Foundation
import RBearCore

// rbeard — the rbear helper daemon. Started only by launchd (as root) with
// `--daemon`; the RBear app talks to it over RB.socketPath.

if CommandLine.arguments.dropFirst().first == "--wifi-login-proxy" { WiFiLogin.execProxy() }   // started by the daemon
guard CommandLine.arguments.dropFirst().first == "--daemon" else {
    FileHandle.standardError.write(Data("rbeard is the rbear helper; it is started by launchd. Use the RBear app.\n".utf8))
    exit(2)
}
guard getuid() == 0 else { FileHandle.standardError.write(Data("rbeard must run as root\n".utf8)); exit(1) }
signal(SIGPIPE, SIG_IGN)

// Single instance: a second copy would fight over pf, DNS and mihomo.
let pidFD = open(RB.pidFile, O_CREAT | O_RDWR, 0o644)
guard pidFD >= 0, flock(pidFD, LOCK_EX | LOCK_NB) == 0 else {
    FileHandle.standardError.write(Data("rbeard is already running\n".utf8)); exit(1)
}
ftruncate(pidFD, 0)
_ = "\(getpid())\n".withCString { write(pidFD, $0, strlen($0)) }

let controller = Controller()
controller.boot()

let server = SocketServer { controller.handle($0) }
do { try server.start() } catch { Log.info("FATAL: socket: \(error)"); Log.flush(); sleep(2); exit(1) }
Log.info("Listening on \(RB.socketPath)")

for sig in [SIGTERM, SIGINT] {
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .global())
    src.setEventHandler { server.stop(); controller.shutdown(); Log.flush(); exit(0) }
    src.resume()
    _ = Unmanaged.passRetained(src)
}
dispatchMain()
