import Foundation

/// App -> daemon request. One JSON object per line over the Unix socket.
public struct Request: Codable, Sendable {
    public enum Command: String, Codable, Sendable {
        case status, connect, disconnect, history, connections, logs
        case setLock               // locked: while locked on, disconnect is refused
        case startWiFiLogin, stopWiFiLogin   // -> wifiLogin: how the login window gets out
        case speedTest, leakCheck
        case saveSettings          // settings (server list, default, pools, LAN)
        case prepareSetup          // -> publicKey (creates the tunnel key if needed)
        case completeSetup         // server + hostKeys -> verifies forwarding, saves the server
    }
    public var cmd: Command
    public var settings: Settings?
    public var server: ServerProfile?   // prepareSetup / completeSetup target
    public var serverID: String?        // connect: use this server (default when nil)
    public var hostKeys: [String]?      // "type base64" lines
    public var rangeSeconds: Double?    // history
    public var lines: Int?              // logs
    public var locked: Bool?            // setLock
    public var loggedIn: Bool?          // stopWiFiLogin: the login succeeded

    public init(_ cmd: Command, settings: Settings? = nil, server: ServerProfile? = nil, serverID: String? = nil,
                hostKeys: [String]? = nil, rangeSeconds: Double? = nil, lines: Int? = nil,
                locked: Bool? = nil, loggedIn: Bool? = nil) {
        self.cmd = cmd; self.settings = settings; self.server = server; self.serverID = serverID
        self.hostKeys = hostKeys
        self.rangeSeconds = rangeSeconds; self.lines = lines; self.locked = locked; self.loggedIn = loggedIn
    }
}

public struct Reply: Codable, Sendable {
    public var ok: Bool
    public var error: String?
    public var status: DaemonStatus?
    public var history: HistoryReply?
    public var connections: [ConnectionInfo]?
    public var logs: [String]?
    public var publicKey: String?
    public var wifiLogin: WiFiLoginInfo?

    public init(ok: Bool = true, error: String? = nil) { self.ok = ok; self.error = error }
    public static func fail(_ e: String) -> Reply { Reply(ok: false, error: e) }
}

/// How the app's Wi-Fi login window reaches the network: a proxy on 127.0.0.1.
public struct WiFiLoginInfo: Codable, Sendable {
    public var url: String
    public var port: Int
    public var user: String
    public var password: String
    public init(url: String, port: Int, user: String, password: String) {
        self.url = url; self.port = port; self.user = user; self.password = password
    }
}

public enum IPCError: Error, LocalizedError {
    case daemonUnavailable(String)   // socket missing / refused
    case noPermission                // socket exists but this user isn't an administrator
    case timeout                     // helper alive but didn't answer in time
    case badReply                    // undecodable reply (likely a different helper version)
    case remote(String)              // the helper reported an error
    public var errorDescription: String? {
        switch self {
        case .daemonUnavailable(let s): return "The VPN service is not running (\(s))"
        case .noPermission: return "No permission to control the VPN: an administrator account is required"
        case .timeout: return "The VPN service did not answer in time"
        case .badReply: return "Unexpected reply from the VPN service"
        case .remote(let s): return s
        }
    }
}

public enum JSON {
    public static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return e
    }()
    public static let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d
    }()
}

/// Blocking client: connect, send one request line, read one reply line.
public enum DaemonClient {
    public static func send(_ req: Request, timeout: TimeInterval = 10) throws -> Reply {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw IPCError.daemonUnavailable("socket()") }
        defer { close(fd) }

        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = Array(RB.socketPath.utf8CString)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in path.enumerated() where i < buf.count { buf[i] = UInt8(bitPattern: b) }
        }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else {
            if errno == EACCES || errno == EPERM { throw IPCError.noPermission }
            throw IPCError.daemonUnavailable(String(cString: strerror(errno)))
        }

        var data = try JSON.encoder.encode(req)
        data.append(0x0A)
        let sent = data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) }
        guard sent == data.count else { throw IPCError.daemonUnavailable("write failed") }

        var buf = [UInt8](repeating: 0, count: 65536)
        var out = Data()
        while true {
            let n = read(fd, &buf, buf.count)
            if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) { throw IPCError.timeout }
            if n <= 0 { break }
            out.append(buf, count: n)
            if out.last == 0x0A { break }
        }
        guard out.last == 0x0A else { throw out.isEmpty ? IPCError.daemonUnavailable("connection closed") : IPCError.badReply }
        guard let reply = try? JSON.decoder.decode(Reply.self, from: out) else { throw IPCError.badReply }
        if !reply.ok { throw IPCError.remote(reply.error ?? "Unknown error") }
        return reply
    }
}
