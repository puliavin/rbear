import Foundation
import RBearCore

/// Unix-socket server: one JSON request line in, one JSON reply line out.
/// Socket is root:admin 0660, so only administrators can talk to the daemon.
final class SocketServer {
    private let handler: (Request) -> Reply
    private var fd: Int32 = -1
    private let slots = DispatchSemaphore(value: 16)   // max concurrent clients

    init(handler: @escaping (Request) -> Reply) { self.handler = handler }

    func start() throws {
        unlink(RB.socketPath)
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw IPCError.daemonUnavailable("socket") }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = Array(RB.socketPath.utf8CString)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in path.enumerated() where i < buf.count { buf[i] = UInt8(bitPattern: b) }
        }
        let old = umask(0o177)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        umask(old)
        guard rc == 0 else { throw IPCError.daemonUnavailable("bind: \(String(cString: strerror(errno)))") }
        chown(RB.socketPath, 0, 80)      // group admin
        chmod(RB.socketPath, 0o660)
        guard listen(fd, 16) == 0 else { throw IPCError.daemonUnavailable("listen") }

        let t = Thread { [weak self] in self?.acceptLoop() }
        t.name = "rbear.accept"
        t.start()
    }

    func stop() { unlink(RB.socketPath) }

    private func acceptLoop() {
        while true {
            let c = accept(fd, nil, nil)
            if c < 0 { if errno == EINTR { continue }; usleep(100_000); continue }
            if slots.wait(timeout: .now() + 5) == .timedOut { close(c); continue }
            Thread.detachNewThread { [weak self] in
                self?.serve(c)
                self?.slots.signal()
            }
        }
    }

    private func serve(_ c: Int32) {
        defer { close(c) }
        var one: Int32 = 1
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var buf = [UInt8](repeating: 0, count: 65536)
        var data = Data()
        while data.count < 1_000_000 {
            let n = read(c, &buf, buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
            if data.last == 0x0A { break }
        }
        let reply: Reply
        if let req = try? JSON.decoder.decode(Request.self, from: data) {
            reply = handler(req)
        } else {
            reply = .fail("Непонятный запрос (версии приложения и службы VPN не совпадают?)")
        }
        guard var out = try? JSON.encoder.encode(reply) else { return }
        out.append(0x0A)
        out.withUnsafeBytes { p in
            var off = 0
            while off < out.count {
                let n = write(c, p.baseAddress! + off, out.count - off)
                if n <= 0 { break }
                off += n
            }
        }
    }
}
