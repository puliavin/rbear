import Foundation
import SystemConfiguration
import RBearCore

/// Points every network service's DNS into the tunnel (the LAN router's
/// resolver is otherwise reachable directly) and restores it afterwards.
/// Reads go through the SystemConfiguration store (no child processes);
/// only changes use networksetup.
enum DNS {
    static let ns = "/usr/sbin/networksetup"
    private static let store = SCDynamicStoreCreate(nil, "rbeard" as CFString, nil, nil)

    /// (service name, manual DNS servers or "" for automatic), in service order.
    static func current() -> [(name: String, servers: String)] {
        guard let store,
              let keys = SCDynamicStoreCopyKeyList(store, "Setup:/Network/Service/[^/]+" as CFString) as? [String]
        else { return fallback() }
        let order = (SCDynamicStoreCopyValue(store, "Setup:/Network/Global/IPv4" as CFString) as? [String: Any])?["ServiceOrder"] as? [String] ?? []
        var out: [(String, String, Int)] = []
        for key in keys {
            let id = String(key.split(separator: "/").last ?? "")
            guard let svc = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                  let name = svc["UserDefinedName"] as? String else { continue }
            let dns = SCDynamicStoreCopyValue(store, "\(key)/DNS" as CFString) as? [String: Any]
            let servers = (dns?["ServerAddresses"] as? [String] ?? []).joined(separator: " ")
            out.append((name, servers, order.firstIndex(of: id) ?? Int.max))
        }
        if out.isEmpty { return fallback() }
        return out.sorted { $0.2 < $1.2 }.map { ($0.0, $0.1) }
    }

    /// networksetup-based reading, used only if the store is unavailable.
    private static func fallback() -> [(name: String, servers: String)] {
        sh(ns, ["-listallnetworkservices"]).out.lines.dropFirst()
            .map { $0.hasPrefix("*") ? String($0.dropFirst()) : $0 }.filter { !$0.isEmpty }
            .map { svc in
                let r = sh(ns, ["-getdnsservers", svc])
                return (svc, r.out.contains("aren't any") ? "" : r.out.lines.joined(separator: " "))
            }
    }

    static func snapshot() -> [DNSServiceInfo] { current().map { DNSServiceInfo(name: $0.name, servers: $0.servers) } }

    static func anyRedirected() -> Bool { current().contains { $0.servers.contains(RB.tunDNS) } }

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
        for (svc, cur) in current() where !cur.contains(RB.tunDNS) {
            if backup[svc] == nil { backup[svc] = (cur.isEmpty || cur.contains("198.18.")) ? "Empty" : cur }
            todo.append(svc)
        }
        guard !todo.isEmpty else { return false }
        // Save originals BEFORE changing anything, so a crash can't lose them.
        writeFile(RB.dnsBackupFile, backup.map { "\($0.key)\t\($0.value)" }.joined(separator: "\n") + "\n")
        for svc in todo { sh(ns, ["-setdnsservers", svc, RB.tunDNS]) }
        flush()
        Log.info("System DNS -> \(RB.tunDNS) (tunnel): \(todo.joined(separator: ", "))")
        return true
    }

    /// Restores every service still pointing into the tunnel.
    static func restore() {
        let backup = loadBackup()
        for (svc, cur) in current() where cur.contains(RB.tunDNS) {
            var orig = backup[svc] ?? "Empty"
            if orig.contains("198.18.") || orig.contains("rror") || orig.contains("aren't") || orig.isEmpty { orig = "Empty" }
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
