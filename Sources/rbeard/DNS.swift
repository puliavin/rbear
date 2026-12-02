import Foundation
import RBearCore

/// Points every network service's DNS into the tunnel (the LAN router's
/// resolver is otherwise reachable directly) and restores it afterwards.
enum DNS {
    static let ns = "/usr/sbin/networksetup"

    static func services() -> [String] {
        sh(ns, ["-listallnetworkservices"]).out.lines.dropFirst().map {
            $0.hasPrefix("*") ? String($0.dropFirst()) : $0
        }.filter { !$0.isEmpty }
    }

    static func servers(_ svc: String) -> String? {
        let r = sh(ns, ["-getdnsservers", svc])
        guard r.ok else { return nil }
        if r.out.contains("aren't any") { return "" }
        return r.out.lines.joined(separator: " ")
    }

    static func snapshot() -> [DNSServiceInfo] {
        services().map { DNSServiceInfo(name: $0, servers: servers($0) ?? "?") }
    }

    private static func loadBackup() -> [String: String] {
        var m: [String: String] = [:]
        for l in (readFile(RB.dnsBackupFile) ?? "").lines {
            let parts = l.split(separator: "\t", maxSplits: 1).map(String.init)
            if parts.count == 2, m[parts[0]] == nil { m[parts[0]] = parts[1] }
        }
        return m
    }

    /// Idempotent: backs up services not seen yet and redirects any that aren't on TUN_DNS.
    @discardableResult
    static func redirect() -> Bool {
        var backup = loadBackup()
        var todo: [String] = []
        for svc in services() {
            guard let cur = servers(svc), !cur.contains(RB.tunDNS) else { continue }
            if backup[svc] == nil { backup[svc] = (cur.isEmpty || cur.contains("198.18.")) ? "Empty" : cur }
            todo.append(svc)
        }
        guard !todo.isEmpty else { return false }
        // Save originals BEFORE changing anything, so a crash can't lose them.
        _ = writeFile(RB.dnsBackupFile, backup.map { "\($0.key)\t\($0.value)" }.joined(separator: "\n") + "\n")
        for svc in todo { sh(ns, ["-setdnsservers", svc, RB.tunDNS]) }
        flush()
        Log.info("System DNS -> \(RB.tunDNS) (tunnel): \(todo.joined(separator: ", "))")
        return true
    }

    static func anyRedirected() -> Bool {
        services().contains { (servers($0) ?? "").contains(RB.tunDNS) }
    }

    /// Restores every service still pointing into the tunnel.
    static func restore() {
        let backup = loadBackup()
        for svc in services() {
            guard let cur = servers(svc), cur.contains(RB.tunDNS) else { continue }
            var orig = backup[svc] ?? "Empty"
            if orig.contains("198.18.") || orig.isEmpty { orig = "Empty" }
            sh(ns, ["-setdnsservers", svc] + orig.split(separator: " ").map(String.init))
            Log.info("DNS restored: \(svc) -> \(orig == "Empty" ? "automatic" : orig)")
        }
        try? FileManager.default.removeItem(atPath: RB.dnsBackupFile)
        flush()
    }

    static func flush() {
        sh("/usr/bin/dscacheutil", ["-flushcache"])
        sh("/usr/bin/killall", ["-HUP", "mDNSResponder"])
    }
}
