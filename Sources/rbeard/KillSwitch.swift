import Foundation
import RBearCore

/// macOS pf kill switch in the "com.apple/rbear" anchor (evaluated by the
/// stock 'anchor "com.apple/*"' in /etc/pf.conf; the main ruleset is never
/// replaced). While the VPN is on, only these may leave the Mac:
///   • the tunnel interface (states bound to it, so they can't migrate to Wi-Fi
///     when the tunnel restarts);
///   • SSH to the user's set-up servers (all of them, so switching needs no gap);
///   • DHCP to the local network only;
///   • optionally the subnets the Mac is actually attached to (not all private
///     ranges), plus link-local multicast for AirDrop/Bonjour.
/// DNS (53) and DNS-over-TLS (853) are refused everywhere except the tunnel.
/// UDP into the tunnel other than DNS is refused with ICMP so QUIC/WebRTC fall
/// back to TCP instantly.
enum KillSwitch {
    static let pfctl = "/sbin/pfctl"
    private static var lastPfConfReload = Date.distantPast
    private static var loadedRules = ""
    static let legacyTokenFile = RB.stateDir + "/pf-token"      // bash-era location

    /// IPv4 subnets (CIDR) of the Mac's own non-tunnel interfaces.
    static func attachedSubnets() -> [String] {
        var out = Set<String>()
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return [] }
        defer { freeifaddrs(ifap) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let name = String(cString: p.pointee.ifa_name)
            guard let sa = p.pointee.ifa_addr, let nm = p.pointee.ifa_netmask,
                  sa.pointee.sa_family == UInt8(AF_INET),
                  !name.hasPrefix("utun"), !name.hasPrefix("lo") else { continue }
            let addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let mask = nm.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let bits = mask.nonzeroBitCount
            guard bits >= 8, bits < 32 else { continue }
            let net = addr & mask
            // Only private / link-local ranges count as "local network".
            let a = net >> 24, b = (net >> 16) & 0xFF
            let isPrivate = a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) || (a == 169 && b == 254)
            guard isPrivate else { continue }
            out.insert("\(net >> 24).\((net >> 16) & 0xFF).\((net >> 8) & 0xFF).\(net & 0xFF)/\(bits)")
        }
        return out.sorted()
    }

    /// `servers`: the servers SSH may reach directly (default: the set-up ones).
    static func rules(_ s: Settings, servers allowed: [ServerProfile]? = nil, subnets: [String]? = nil) -> String {
        let tun = RB.tunDevice
        let servers = (allowed ?? s.servers.filter { Store.setupDone($0) }).filter { $0.validationError() == nil }
        let local = subnets ?? attachedSubnets()
        let dhcpTo = (["255.255.255.255"] + local).joined(separator: ", ")
        var r = """
        pass quick on lo0 all
        block return out quick on \(tun) proto udp from any to any port != 53
        pass quick on \(tun) all flags any keep state (if-bound)

        """
        for sv in servers {
            r += "pass out quick on ! \(tun) proto tcp from any to \(sv.ip) port \(sv.port) flags any keep state (if-bound)\n"
            r += "pass out quick on ! \(tun) proto icmp from any to \(sv.ip) keep state (if-bound)\n"
        }
        r += """
        pass out quick on ! \(tun) proto udp from any port 68 to { \(dhcpTo) } port 67 keep state
        pass in  quick on ! \(tun) proto udp from any port 67 to any port 68
        block return out quick proto { tcp, udp } from any to any port { 53, 853 }

        """
        if s.allowLAN {
            let lan = (local + ["224.0.0.0/24", "239.255.255.250", "255.255.255.255"]).joined(separator: ", ")
            r += """
            pass out quick on ! \(tun) inet  from any to { \(lan) } keep state
            pass in  quick on ! \(tun) inet  from { \(local.isEmpty ? "169.254.0.0/16" : local.joined(separator: ", ")) } to any keep state
            pass out quick on ! \(tun) inet6 from any to { fe80::/10, ff02::/16 } keep state
            pass in  quick on ! \(tun) inet6 from fe80::/10 to any keep state

            """
        }
        r += "block return out quick all\nblock drop in quick all\n"
        return r
    }

    struct State { var pfEnabled = false; var anchorReferenced = false; var anchorLoaded = false
        var active: Bool { pfEnabled && anchorReferenced && anchorLoaded } }

    /// One pass over pf (3 pfctl calls).
    static func state() -> State {
        State(pfEnabled: sh(pfctl, ["-s", "info"]).out.contains("Status: Enabled"),
              anchorReferenced: sh(pfctl, ["-s", "rules"]).out.contains("anchor \"com.apple/*\""),
              anchorLoaded: !sh(pfctl, ["-a", RB.anchor, "-s", "rules"]).out.trimmed.isEmpty)
    }

    static func pfEnabled() -> Bool { sh(pfctl, ["-s", "info"]).out.contains("Status: Enabled") }
    static func anchorLoaded() -> Bool { !sh(pfctl, ["-a", RB.anchor, "-s", "rules"]).out.trimmed.isEmpty }
    static func active() -> Bool { state().active }

    /// Makes sure the kill switch is enforced with the current rules (reloads
    /// only when the rules changed — e.g. new subnet after a Wi-Fi switch — or
    /// pf lost them). Returns nil on success, otherwise why it is not enforced.
    @discardableResult
    static func ensure(_ s: Settings, force: Bool = false) -> String? {
        let wanted = rules(s)
        var st = state()
        if !force, st.active, wanted == loadedRules { return nil }

        if !st.anchorReferenced {
            // Rate-limited: restore the stock ruleset, but don't fight another pf user every tick.
            if Date().timeIntervalSince(lastPfConfReload) > 60 {
                lastPfConfReload = Date()
                Log.info("pf: main ruleset lacks com.apple anchor — reloading /etc/pf.conf")
                sh(pfctl, ["-f", "/etc/pf.conf"])
            }
        }
        let load = sh(pfctl, ["-a", RB.anchor, "-f", "-"], input: wanted)
        if !load.ok { loadedRules = ""; return "pf rules did not load: \(load.err.trimmed)" }
        loadedRules = wanted

        // Hold our own pf reference unless a live one exists (tokens die at
        // reboot and someone may have run `pfctl -d`).
        if (readFile(RB.pfTokenFile) ?? "").trimmed.isEmpty || !st.pfEnabled {
            let r = sh(pfctl, ["-E"])
            if let line = (r.out + r.err).lines.first(where: { $0.contains("Token") }),
               let token = line.split(separator: " ").last {
                _ = writeFile(RB.pfTokenFile, String(token) + "\n")
            }
        }
        st = state()
        if !st.anchorReferenced { return "/etc/pf.conf has no 'anchor \"com.apple/*\"' — the kill switch cannot work" }
        return st.active ? nil : "the kill switch did not turn on"
    }

    static func disable() {
        loadedRules = ""
        sh(pfctl, ["-a", RB.anchor, "-F", "all"])
        for f in [RB.pfTokenFile, legacyTokenFile] {
            let t = (readFile(f) ?? "").trimmed
            if !t.isEmpty { sh(pfctl, ["-X", t]) }
            try? FileManager.default.removeItem(atPath: f)
        }
    }

    /// Real test, not a rule-text check: a TCP connection bound to the physical
    /// interface must be refused at once. Returns true if traffic could escape.
    static func directEgressPossible() -> Bool {
        guard let iface = Probes.defaultInterface(), !iface.hasPrefix("utun") else { return false }
        let idx = if_nametoindex(iface)
        guard idx != 0 else { return false }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var i = idx
        setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &i, socklen_t(MemoryLayout<UInt32>.size))
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(443).bigEndian
        inet_pton(AF_INET, "1.1.1.1", &addr.sin_addr)
        let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        if rc == 0 { return true }
        guard errno == EINPROGRESS else { return false }      // refused / unreachable at once = blocked
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&pfd, 1, 2000) > 0 else { return false }   // no answer = blocked (or no network)
        var err: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
        return err == 0
    }
}
