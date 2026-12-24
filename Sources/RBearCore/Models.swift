import Foundation

/// One SSH server the tunnel can use. `id` is stable; the endpoint
/// (user@ip:port) is what host keys and setup are bound to.
public struct ServerProfile: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String = UUID().uuidString
    public var name: String = ""
    public var ip: String = ""
    public var port: Int = 22
    public var user: String = "root"

    public init(id: String = UUID().uuidString, name: String = "", ip: String = "", port: Int = 22, user: String = "root") {
        self.id = id; self.name = name; self.ip = ip; self.port = port; self.user = user
    }

    enum CodingKeys: String, CodingKey { case id, name, ip, port, user }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        ip = try c.decodeIfPresent(String.self, forKey: .ip) ?? ""
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 22
        user = try c.decodeIfPresent(String.self, forKey: .user) ?? "root"
    }

    public var endpoint: String { "\(user)@\(ip):\(port)" }
    public var displayName: String { name.trimmingCharacters(in: .whitespaces).isEmpty ? ip : name }
    /// known_hosts host field
    public var hostSpec: String { port == 22 ? ip : "[\(ip)]:\(port)" }

    /// nil when valid, otherwise a problem description (shown in the UI).
    public func validationError() -> String? {
        if id.range(of: "^[A-Za-z0-9-]{1,64}$", options: .regularExpression) == nil { return "Invalid server ID" }
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        let ipOK = parts.count == 4 && parts.allSatisfy { p in
            guard let n = Int(p), String(n) == p else { return false }
            return (0...255).contains(n)
        }
        if !ipOK { return "The server address must be an IPv4 address" }
        if !(1...65535).contains(port) { return "The SSH port must be between 1 and 65535" }
        if user.isEmpty || user.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) == nil {
            return "Invalid SSH user name"
        }
        if name.count > 60 { return "The server name is too long" }
        return nil
    }
}

/// User-editable settings (stored by the daemon in settings.json).
public struct Settings: Codable, Equatable, Sendable {
    public var servers: [ServerProfile] = []
    public var defaultServerID: String?   // used by "Turn on"
    public var poolSize: Int = 6          // parallel SSH connections for general traffic
    public var realtimePoolSize: Int = 2  // dedicated to Zoom / Meet (0 = none)
    public var allowLAN: Bool = true

    public init() {}

    public func server(_ id: String?) -> ServerProfile? { servers.first { $0.id == id } }

    /// The server "Turn on" uses: the chosen default, else the first one.
    public var defaultServer: ServerProfile? { server(defaultServerID) ?? servers.first }

    // Tolerant decoding: a missing key (older/newer settings.json) takes its
    // default; the single-server format of 2.0.0 becomes one profile.
    enum CodingKeys: String, CodingKey {
        case servers, defaultServerID, poolSize, realtimePoolSize, allowLAN
        case serverIP, sshPort, sshUser   // 2.0.0
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        servers = try c.decodeIfPresent([ServerProfile].self, forKey: .servers) ?? []
        defaultServerID = try c.decodeIfPresent(String.self, forKey: .defaultServerID)
        poolSize = try c.decodeIfPresent(Int.self, forKey: .poolSize) ?? d.poolSize
        realtimePoolSize = try c.decodeIfPresent(Int.self, forKey: .realtimePoolSize) ?? d.realtimePoolSize
        allowLAN = try c.decodeIfPresent(Bool.self, forKey: .allowLAN) ?? d.allowLAN
        if servers.isEmpty, let ip = try c.decodeIfPresent(String.self, forKey: .serverIP), !ip.isEmpty {
            let p = ServerProfile(id: "legacy", name: "", ip: ip,
                                  port: try c.decodeIfPresent(Int.self, forKey: .sshPort) ?? 22,
                                  user: try c.decodeIfPresent(String.self, forKey: .sshUser) ?? "root")
            servers = [p]
            defaultServerID = p.id
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(servers, forKey: .servers)
        try c.encodeIfPresent(defaultServerID, forKey: .defaultServerID)
        try c.encode(poolSize, forKey: .poolSize)
        try c.encode(realtimePoolSize, forKey: .realtimePoolSize)
        try c.encode(allowLAN, forKey: .allowLAN)
    }

    /// nil when valid, otherwise a problem description (shown in the UI).
    /// An empty server list is valid (nothing to connect to yet).
    public func validationError() -> String? {
        if poolSize < 1 { return "At least one SSH connection is needed" }
        if realtimePoolSize < 0 { return "The number of call connections cannot be negative" }
        // sshd's default MaxStartups (10:30:100) refuses concurrent handshakes above 10
        if poolSize + realtimePoolSize > 10 { return "There can be at most 10 SSH connections in total" }
        if Set(servers.map(\.id)).count != servers.count { return "The server list has duplicates" }
        if servers.count > 20 { return "Too many servers" }
        for sv in servers { if let e = sv.validationError() { return "\(sv.displayName): \(e)" } }
        if let d = defaultServerID, server(d) == nil { return "The default server was not found" }
        return nil
    }

    /// Normalises server host keys ("type base64", or known_hosts / .pub lines)
    /// to "type base64", keeping only types the tunnel accepts.
    public static func normalizeHostKeys(_ lines: [String]) -> [String] {
        var seen = Set<String>()
        return lines.compactMap { line in
            let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let i = f.firstIndex(where: { RB.hostKeyTypes.contains($0) }), i + 1 < f.count,
                  f[i + 1].range(of: "^[A-Za-z0-9+/]+={0,2}$", options: .regularExpression) != nil else { return nil }
            let k = "\(f[i]) \(f[i + 1])"
            return seen.insert(k).inserted ? k : nil
        }
    }
}

public enum ProxyState: String, Codable, Sendable { case up, down, pending }
public enum ProxyGroup: String, Codable, Sendable { case bulk, realtime }

public enum Phase: String, Codable, Sendable {
    case off          // VPN off, direct internet
    case connecting   // turning on / reconnecting; kill switch up
    case connected    // tunnel healthy
    case degraded     // tunnel works but some SSH connections are down
    case error        // VPN should be on but the tunnel doesn't work; traffic blocked
    case notSetUp     // no server / tunnel key yet
}

public struct ProxyInfo: Codable, Sendable, Hashable, Identifiable {
    public var id: String { name }
    public var name: String
    public var group: ProxyGroup
    public var state: ProxyState
    public var delayMs: Int?
    public init(name: String, group: ProxyGroup, state: ProxyState, delayMs: Int?) {
        self.name = name; self.group = group; self.state = state; self.delayMs = delayMs
    }
}

public struct DNSServiceInfo: Codable, Sendable, Hashable, Identifiable {
    public var id: String { name }
    public var name: String
    public var servers: String
    public init(name: String, servers: String) { self.name = name; self.servers = servers }
}

public struct SpeedTestResult: Codable, Sendable, Hashable {
    public var date: Date
    public var downloadMbps: Double?
    public var uploadMbps: Double?
    public var latencyMs: Double?
    public var error: String?
    public init(date: Date, downloadMbps: Double?, uploadMbps: Double?, latencyMs: Double?, error: String?) {
        self.date = date; self.downloadMbps = downloadMbps; self.uploadMbps = uploadMbps
        self.latencyMs = latencyMs; self.error = error
    }
}

public struct LeakCheckResult: Codable, Sendable, Hashable {
    public struct Probe: Codable, Sendable, Hashable {
        public var service: String
        public var ip: String?
        public var ok: Bool
        public var error: String?
        public init(service: String, ip: String?, ok: Bool, error: String?) {
            self.service = service; self.ip = ip; self.ok = ok; self.error = error
        }
    }
    public var date: Date
    public var expectedIP: String
    public var probes: [Probe]
    public var leak: Bool { probes.contains { $0.ip != nil && !$0.ok } }
    public init(date: Date, expectedIP: String, probes: [Probe]) {
        self.date = date; self.expectedIP = expectedIP; self.probes = probes
    }
}

/// Live snapshot, refreshed by the daemon every few seconds.
public struct DaemonStatus: Codable, Sendable, Equatable {
    public var version: String = RB.version
    public var desiredOn = false
    public var locked = false               // locked on: turning off is refused until unlocked
    public var wifiLogin = false            // the Wi-Fi login window may use the network, nothing else
    public var loggedInToWiFi = false       // that login succeeded; the tunnel is connecting
    public var phase: Phase = .off
    public var message: String?
    public var phaseSince = Date()
    public var connectedSince: Date?

    public var settings = Settings()
    public var setupDone = false            // the active (or default) server is set up
    public var setUpServerIDs: [String] = [] // servers whose tunnel key + host keys are installed
    public var activeServerID: String?      // server in use while the VPN is on (else the default)

    public var killSwitch = false
    public var pfEnabled = false
    public var dnsServices: [DNSServiceInfo] = []

    /// What the lock did so that apps see the server's country (nil: not locked).
    public var place: PlaceStatus?
    /// Unlocked, and the user's settings are being put back right now.
    public var placeRestoring = false
    /// Settings that didn't come back after unlocking, in words.
    public var placeNotRestored: String?

    public var publicIP: String?
    public var tunnelLatencyMs: Int?    // HTTPS request through the tunnel
    public var serverPingMs: Double?    // ICMP to the server, outside the tunnel
    public var proxies: [ProxyInfo] = []
    public var callsVia: String?
    public var openConnections = 0
    public var uploadBytesPerSec: Double = 0
    public var downloadBytesPerSec: Double = 0
    public var sessionUpload: Int64 = 0     // bytes since the VPN was turned on
    public var sessionDownload: Int64 = 0

    public var speedTestRunning = false
    public var lastSpeedTest: SpeedTestResult?
    public var leakCheckRunning = false
    public var lastLeakCheck: LeakCheckResult?

    public init() {}

    // Tolerant decoding: a status from an older or newer VPN service still
    // decodes (missing fields take defaults), so the app can always show the
    // state and offer "Turn off" even when versions differ.
    enum CodingKeys: String, CodingKey {
        case version, desiredOn, locked, wifiLogin, loggedInToWiFi, phase, message, phaseSince, connectedSince, settings, setupDone, setUpServerIDs,
             activeServerID, killSwitch, pfEnabled, dnsServices, publicIP, tunnelLatencyMs, serverPingMs, proxies,
             callsVia, openConnections, uploadBytesPerSec, downloadBytesPerSec, sessionUpload, sessionDownload,
             speedTestRunning, lastSpeedTest, leakCheckRunning, lastLeakCheck, place, placeRestoring, placeNotRestored
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ d: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? d }
        func o<T: Decodable>(_ k: CodingKeys) -> T? { (try? c.decodeIfPresent(T.self, forKey: k)) ?? nil }
        version = v(.version, "?")
        desiredOn = v(.desiredOn, false)
        locked = v(.locked, false)
        wifiLogin = v(.wifiLogin, false)
        loggedInToWiFi = v(.loggedInToWiFi, false)
        phase = v(.phase, .off)
        message = o(.message)
        phaseSince = v(.phaseSince, Date())
        connectedSince = o(.connectedSince)
        settings = v(.settings, Settings())
        setupDone = v(.setupDone, false)
        setUpServerIDs = v(.setUpServerIDs, [])
        activeServerID = o(.activeServerID)
        killSwitch = v(.killSwitch, false)
        pfEnabled = v(.pfEnabled, false)
        dnsServices = v(.dnsServices, [])
        publicIP = o(.publicIP)
        tunnelLatencyMs = o(.tunnelLatencyMs)
        serverPingMs = o(.serverPingMs)
        proxies = v(.proxies, [])
        callsVia = o(.callsVia)
        openConnections = v(.openConnections, 0)
        uploadBytesPerSec = v(.uploadBytesPerSec, 0)
        downloadBytesPerSec = v(.downloadBytesPerSec, 0)
        sessionUpload = v(.sessionUpload, 0)
        sessionDownload = v(.sessionDownload, 0)
        speedTestRunning = v(.speedTestRunning, false)
        lastSpeedTest = o(.lastSpeedTest)
        leakCheckRunning = v(.leakCheckRunning, false)
        lastLeakCheck = o(.lastLeakCheck)
        place = o(.place)
        placeRestoring = v(.placeRestoring, false)
        placeNotRestored = o(.placeNotRestored)
    }
}

/// Whether what apps can read about the place agrees with the server's country.
public struct PlaceStatus: Codable, Sendable, Hashable {
    public var working = true          // not checked completely yet
    public var country: String?        // of the VPN's IP address
    public var wifiOff = false
    public var locationOff = false
    public var autoZoneOff = false
    public var timeZone = ""
    public var timeZoneFits = false
    public var fileClean = false       // macOS has no other country saved
    public var problem: String?
    public init() {}
    public var allGood: Bool { !working && problem == nil && wifiOff && locationOff && autoZoneOff && timeZoneFits && fileClean }
}

/// One history point (every 10 s while the daemon runs).
public struct Sample: Codable, Sendable, Hashable {
    public var t: Date
    public var phase: Phase
    public var tunnelMs: Int?
    public var pingMs: Double?
    public var up: Double       // bytes per second
    public var down: Double     // bytes per second
    public init(t: Date, phase: Phase, tunnelMs: Int?, pingMs: Double?, up: Double, down: Double) {
        self.t = t; self.phase = phase; self.tunnelMs = tunnelMs; self.pingMs = pingMs
        self.up = up; self.down = down
    }
}

/// An interruption: the VPN was supposed to be on but wasn't connected.
public struct Outage: Codable, Sendable, Hashable, Identifiable {
    public var id: Date { start }
    public var start: Date
    public var end: Date?
    public var reason: String
    public init(start: Date, end: Date?, reason: String) { self.start = start; self.end = end; self.reason = reason }
    public var duration: TimeInterval { (end ?? Date()).timeIntervalSince(start) }
}

public struct HistoryReply: Codable, Sendable {
    public var samples: [Sample]
    public var outages: [Outage]
    public var uptimeFraction: Double?   // connected time / time wanted on, over the range
    public init(samples: [Sample], outages: [Outage], uptimeFraction: Double?) {
        self.samples = samples; self.outages = outages; self.uptimeFraction = uptimeFraction
    }
}

public struct ConnectionInfo: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var host: String
    public var process: String?
    public var via: String
    public var upload: Int64
    public var download: Int64
    public var start: Date?
    public init(id: String, host: String, process: String?, via: String, upload: Int64, download: Int64, start: Date?) {
        self.id = id; self.host = host; self.process = process; self.via = via
        self.upload = upload; self.download = download; self.start = start
    }
}
