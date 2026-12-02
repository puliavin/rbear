import Foundation
import RBearCore

/// Network measurements. All blocking; call off the control queue where slow.
enum Probes {
    private static func session(_ timeout: TimeInterval) -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = timeout
        c.timeoutIntervalForResource = timeout
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        c.connectionProxyDictionary = [:]
        return URLSession(configuration: c)
    }

    /// Synchronous request → (data, status, seconds, error). The task is
    /// cancelled on timeout and the result is lock-protected.
    static func fetch(_ req: URLRequest, timeout: TimeInterval) -> (Data?, Int, TimeInterval, String?) {
        let s = session(timeout)
        defer { s.invalidateAndCancel() }
        let sem = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var out: (Data?, Int, TimeInterval, String?) = (nil, 0, timeout, "таймаут")
        let t0 = Date()
        let task = s.dataTask(with: req) { d, r, e in
            lock.lock()
            out = (d, (r as? HTTPURLResponse)?.statusCode ?? 0, Date().timeIntervalSince(t0), e?.localizedDescription)
            lock.unlock()
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + timeout + 2) == .timedOut { task.cancel(); return (nil, 0, timeout, "таймаут") }
        lock.lock(); defer { lock.unlock() }
        return out
    }

    static func get(_ url: String, timeout: TimeInterval = 5) -> (Data?, Int, TimeInterval, String?) {
        fetch(URLRequest(url: URL(string: url)!, timeoutInterval: timeout), timeout: timeout)
    }

    /// Full HTTPS round trip through the tunnel, in ms (nil = failed).
    static func tunnelLatency() -> Int? {
        let (_, code, t, _) = get(RB.healthURL, timeout: 5)
        return code == 204 ? Int((t * 1000).rounded()) : nil
    }

    static func publicIP() -> String? {
        let (d, code, _, _) = get("https://api.ipify.org", timeout: 6)
        guard code == 200, let d else { return nil }
        let ip = String(decoding: d, as: UTF8.self).trimmed
        return ip.isEmpty ? nil : ip
    }

    /// ICMP RTT to the server via the physical interface (outside the tunnel).
    static func ping(_ ip: String) -> Double? {
        let iface = sh("/sbin/route", ["-n", "get", "default"]).out.lines
            .first { $0.contains("interface:") }?.split(separator: ":").last.map { String($0).trimmed }
        var args = ["-c", "1", "-t", "2", "-q"]
        if let iface, !iface.isEmpty, !iface.hasPrefix("utun") { args += ["-b", iface] }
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
        let err = (downMbps == nil && upMbps == nil) ? "Замер не удался: \(derr ?? "нет ответа")" : nil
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

    static func leakCheck(expected: String) -> LeakCheckResult {
        let probes = leakServices.map { (name, url) -> LeakCheckResult.Probe in
            let (d, code, _, err) = get(url, timeout: 8)
            guard code == 200, let d else { return .init(service: name, ip: nil, ok: false, error: err ?? "ответ HTTP \(code)") }
            var text = String(decoding: d, as: UTF8.self)
            if url.hasSuffix("trace") {
                text = text.lines.first { $0.hasPrefix("ip=") }.map { String($0.dropFirst(3)) } ?? ""
            }
            let ip = text.trimmed
            return .init(service: name, ip: ip, ok: ip == expected, error: nil)
        }
        return LeakCheckResult(date: Date(), expectedIP: expected, probes: probes)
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
        return e.isEmpty ? "сервер не пропустил соединение (разрешён ли AllowTcpForwarding в sshd?)" : e
    }
}
