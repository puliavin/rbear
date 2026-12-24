import Foundation
import SystemConfiguration
import RBearCore

/// Network measurements. All blocking; call off the control queue where slow.
enum Probes {
    /// One shared session (no per-request session churn); timeouts are per request.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        c.connectionProxyDictionary = [:]
        c.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: c)
    }()

    /// Synchronous request → (data, status, seconds, error). The task is
    /// cancelled on timeout and the result is lock-protected.
    static func fetch(_ req: URLRequest, timeout: TimeInterval) -> (Data?, Int, TimeInterval, String?) {
        var req = req
        req.timeoutInterval = timeout
        let sem = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var out: (Data?, Int, TimeInterval, String?) = (nil, 0, timeout, "timeout")
        let t0 = Date()
        let task = session.dataTask(with: req) { d, r, e in
            lock.lock()
            out = (d, (r as? HTTPURLResponse)?.statusCode ?? 0, Date().timeIntervalSince(t0), e?.localizedDescription)
            lock.unlock()
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + timeout + 2) == .timedOut { task.cancel(); return (nil, 0, timeout, "timeout") }
        lock.lock(); defer { lock.unlock() }
        return out
    }

    static func get(_ url: String, timeout: TimeInterval = 5) -> (Data?, Int, TimeInterval, String?) {
        fetch(URLRequest(url: URL(string: url)!, timeoutInterval: timeout), timeout: timeout)
    }

    /// Full HTTPS round trip through the tunnel, in ms (nil = failed). Falls back
    /// to a second provider so one blocked URL can't make the tunnel look dead.
    static func tunnelLatency() -> Int? {
        for (url, timeout) in [(RB.healthURL, 8.0), ("https://cp.cloudflare.com/generate_204", 4.0)] {
            let (_, code, t, _) = get(url, timeout: timeout)
            if code == 204 { return Int((t * 1000).rounded()) }
        }
        return nil
    }

    static func publicIP() -> String? {
        let (d, code, _, _) = get("https://api.ipify.org", timeout: 6)
        guard code == 200, let d else { return nil }
        let ip = String(decoding: d, as: UTF8.self).trimmed
        return ip.isEmpty ? nil : ip
    }

    /// The country websites see, asked through the tunnel.
    static func ipCountry() -> String? {
        let (d, code, _, _) = get("https://1.1.1.1/cdn-cgi/trace", timeout: 6)
        guard code == 200, let d else { return nil }
        return ExposureParse.trace(String(decoding: d, as: UTF8.self)).country
    }

    /// The physical interface carrying the default route (from SystemConfiguration).
    static func defaultInterface(ipv6: Bool = false) -> String? {
        guard let store = SCDynamicStoreCreate(nil, "rbeard" as CFString, nil, nil),
              let g = SCDynamicStoreCopyValue(store, "State:/Network/Global/\(ipv6 ? "IPv6" : "IPv4")" as CFString) as? [String: Any] else { return nil }
        return g["PrimaryInterface"] as? String
    }

    /// The interface that leads out: the primary one, else any Wi-Fi / wired one
    /// with a router. macOS doesn't make a Wi-Fi primary until its login page is
    /// passed (or its own check, which the kill switch blocks, times out).
    static func physicalInterface() -> String? {
        if let i = defaultInterface(), i != RB.tunDevice { return i }
        guard let store = SCDynamicStoreCreate(nil, "rbeard" as CFString, nil, nil),
              let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/[^/]+/IPv4" as CFString) as? [String] else { return nil }
        return keys.compactMap { key -> String? in
            guard let d = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                  let i = d["InterfaceName"] as? String, i.hasPrefix("en"), d["Router"] is String else { return nil }
            return i
        }.min()
    }

    /// The Mac's IPv4 address on the network it is connected to (which may still
    /// want a login); nil = no network.
    static func networkAddress() -> String? {
        guard let i = physicalInterface(), let store = SCDynamicStoreCreate(nil, "rbeard" as CFString, nil, nil),
              let d = SCDynamicStoreCopyValue(store, "State:/Network/Interface/\(i)/IPv4" as CFString) as? [String: Any] else { return nil }
        return (d["Addresses"] as? [String])?.first
    }

    /// The address is still assigned to this Mac (connections made from it can live on).
    static func ownsAddress(_ ip: String) -> Bool {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return true }
        defer { close(fd) }
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, ip, &a.sin_addr) == 1 else { return true }
        return withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        } == 0
    }

    /// ICMP RTT to the server via the physical interface (outside the tunnel).
    static func ping(_ ip: String) -> Double? {
        var args = ["-c", "1", "-t", "2", "-q"]
        if let iface = physicalInterface(), !iface.hasPrefix("utun") { args += ["-b", iface] }
        let r = sh("/sbin/ping", args + [ip], timeout: 4)
        guard let line = r.out.lines.first(where: { $0.contains("min/avg/max") }),
              let nums = line.split(separator: "=").last.map({ String($0).trimmed.split(separator: "/") }),
              let v = Double(nums.first ?? "") else { return nil }
        return v
    }

    static func speedTest() -> SpeedTestResult {
        var lat: [Double] = []
        for _ in 0..<5 {
            let (_, code, t, _) = get("https://speed.cloudflare.com/__down?bytes=0", timeout: 5)
            if code == 200 { lat.append(t * 1000) }
        }
        let down = 25_000_000
        let (d, dc, dt, derr) = get("https://speed.cloudflare.com/__down?bytes=\(down)", timeout: 60)
        let downMbps = (dc == 200 && (d?.count ?? 0) > 0) ? Double(d!.count) * 8 / 1e6 / dt : nil

        var req = URLRequest(url: URL(string: "https://speed.cloudflare.com/__up")!, timeoutInterval: 60)
        req.httpMethod = "POST"
        let upBytes = 10_000_000
        req.httpBody = Data(count: upBytes)
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (_, uc, ut, _) = fetch(req, timeout: 60)
        let upMbps = uc == 200 ? Double(upBytes) * 8 / 1e6 / ut : nil

        lat.sort()
        let median = lat.isEmpty ? nil : lat[lat.count / 2]
        let err = (downMbps == nil && upMbps == nil) ? "Speed test failed: \(derr ?? "no response")" : nil
        return SpeedTestResult(date: Date(), downloadMbps: downMbps, uploadMbps: upMbps, latencyMs: median, error: err)
    }

    static let leakServices: [(String, String)] = [
        ("ipify", "https://api.ipify.org"),
        ("icanhazip", "https://ipv4.icanhazip.com"),
        ("ident.me", "https://v4.ident.me"),
        ("Amazon", "https://checkip.amazonaws.com"),
        ("ipecho", "https://ipecho.net/plain"),
        ("Cloudflare", "https://1.1.1.1/cdn-cgi/trace"),
    ]

    /// /64 prefixes of this Mac's own global IPv6 addresses (excluding the tunnel).
    static func localIPv6Prefixes() -> Set<String> {
        var out = Set<String>()
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return out }
        defer { freeifaddrs(ifap) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let sa = p.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET6) else { continue }
            let name = String(cString: p.pointee.ifa_name)
            if name.hasPrefix("utun") || name == "lo0" { continue }
            var a = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
            let bytes = withUnsafeBytes(of: &a) { Array($0) }
            guard bytes[0] & 0xE0 == 0x20 else { continue }   // global unicast 2000::/3
            out.insert(stride(from: 0, to: 8, by: 2).map { String(format: "%x", UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1])) }.joined(separator: ":"))
        }
        return out
    }

    static func ipv6Prefix(_ s: String) -> String? {
        var a = in6_addr()
        guard inet_pton(AF_INET6, s, &a) == 1 else { return nil }
        let b = withUnsafeBytes(of: &a) { Array($0) }
        return stride(from: 0, to: 8, by: 2).map { String(format: "%x", UInt16(b[$0]) << 8 | UInt16(b[$0 + 1])) }.joined(separator: ":")
    }

    /// The server fetches pages on our behalf; a dual-stack server may reach a
    /// service over IPv6 and show ITS IPv6. That is fine. An address is a leak
    /// only if it is another IPv4, or an IPv6 from this Mac's own networks.
    static func leakCheck(expected: String) -> LeakCheckResult {
        let mine = localIPv6Prefixes()
        let probes = leakServices.map { (name, url) -> LeakCheckResult.Probe in
            let (d, code, _, err) = get(url, timeout: 8)
            guard code == 200, let d else { return .init(service: name, ip: nil, ok: false, error: err ?? "HTTP \(code)") }
            var text = String(decoding: d, as: UTF8.self)
            if url.hasSuffix("trace") {
                text = text.lines.first { $0.hasPrefix("ip=") }.map { String($0.dropFirst(3)) } ?? ""
            }
            let ip = text.trimmed
            if ip.contains(":"), let pfx = ipv6Prefix(ip) {
                return .init(service: name, ip: ip, ok: !mine.contains(pfx),
                             error: mine.contains(pfx) ? "this is your Mac's IPv6 — traffic bypasses the tunnel" : nil)
            }
            return .init(service: name, ip: ip, ok: ip == expected, error: nil)
        }
        // Real kill-switch test: a connection forced onto Wi-Fi/Ethernet must fail.
        let e = KillSwitch.directEgress()
        let direct = [("IPv4", e.v4), ("IPv6", e.v6)].map { fam, bypass in
            LeakCheckResult.Probe(service: "Direct connection \(fam) (kill switch)", ip: bypass ? "NOT blocked" : "blocked", ok: !bypass,
                                  error: bypass ? "\(fam) traffic can leave outside the tunnel!" : nil)
        }
        return LeakCheckResult(date: Date(), expectedIP: expected, probes: probes + direct)
    }

    /// As root with the tunnel key + the given pinned host keys: can we forward TCP?
    /// Ignores every ssh_config so nothing (ControlMaster, ProxyCommand…) interferes.
    static func verifyForwarding(_ s: ServerProfile, knownHosts: String) -> String? {
        let args = ["-F", "/dev/null", "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes", "-o", "ConnectTimeout=10",
                    "-o", "ControlMaster=no", "-o", "ControlPath=none",
                    "-o", "StrictHostKeyChecking=yes", "-o", "UserKnownHostsFile=\(knownHosts)",
                    "-i", RB.tunnelKey, "-p", String(s.port), "-W", "1.1.1.1:80", "\(s.user)@\(s.ip)"]
        let r = sh("/usr/bin/ssh", args, input: "HEAD / HTTP/1.0\r\nHost: one.one.one.one\r\nConnection: close\r\n\r\n", timeout: 25)
        if r.out.hasPrefix("HTTP/") { return nil }
        let e = r.err.trimmed
        return e.isEmpty ? "the server refused to forward (is AllowTcpForwarding enabled in sshd?)" : e
    }
}
