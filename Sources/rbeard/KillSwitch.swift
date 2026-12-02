import Foundation
import RBearCore

/// macOS pf kill switch in the "com.apple/rbear" anchor (evaluated by the
/// stock 'anchor "com.apple/*"' in /etc/pf.conf; the main ruleset is never
/// replaced). Only the tunnel interface, SSH to the user's servers (all of
/// them, so switching servers needs no gap), DHCP
/// and optionally the LAN may leave the Mac. UDP into the tunnel other than
/// DNS is refused with ICMP so QUIC/WebRTC fall back to TCP instantly.
enum KillSwitch {
    static let pfctl = "/sbin/pfctl"
    private static var lastPfConfReload = Date.distantPast
    static let legacyTokenFile = RB.stateDir + "/pf-token"      // bash-era location

    static func rules(_ s: Settings) -> String {
        let servers = s.servers.filter { $0.validationError() == nil }
        let lan4 = "{ 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 224.0.0.0/4, 255.255.255.255 }"
        let lan6 = "{ fe80::/10, ff00::/8 }"
        var r = """
        pass quick on lo0 all
        block return out quick on \(RB.tunDevice) proto udp from any to any port != 53
        pass quick on \(RB.tunDevice) all
        \(servers.map { "pass out quick proto tcp from any to \($0.ip) port \($0.port) flags any keep state\npass out quick proto icmp from any to \($0.ip) keep state" }.joined(separator: "\n"))
        pass out quick proto udp from any port 68 to any port 67 keep state
        pass in  quick proto udp from any port 67 to any port 68
        block return out quick proto { tcp, udp } from any to any port 53

        """
        if s.allowLAN {
            r += """
            pass out quick inet  from any to \(lan4) keep state
            pass in  quick inet  from \(lan4) to any keep state
            pass out quick inet6 from any to \(lan6) keep state
            pass in  quick inet6 from \(lan6) to any keep state

            """
        }
        r += "block return out quick all\nblock drop in quick all\n"
        return r
    }

    static func pfEnabled() -> Bool { sh(pfctl, ["-s", "info"]).out.contains("Status: Enabled") }

    static func anchorReferenced() -> Bool { sh(pfctl, ["-s", "rules"]).out.contains("anchor \"com.apple/*\"") }

    static func anchorLoaded() -> Bool { !sh(pfctl, ["-a", RB.anchor, "-s", "rules"]).out.trimmed.isEmpty }

    static func active() -> Bool { pfEnabled() && anchorReferenced() && anchorLoaded() }

    /// Returns nil on success, otherwise the reason the kill switch is not enforced.
    static func enable(_ s: Settings) -> String? {
        if !anchorReferenced() {
            // Rate-limited: restore the stock ruleset, but don't fight another pf user every tick.
            if Date().timeIntervalSince(lastPfConfReload) > 60 {
                lastPfConfReload = Date()
                Log.info("pf: main ruleset lacks com.apple anchor — reloading /etc/pf.conf")
                sh(pfctl, ["-f", "/etc/pf.conf"])
            }
            if !anchorReferenced() { return "/etc/pf.conf has no 'anchor \"com.apple/*\"' — the kill switch cannot work" }
        }
        let load = sh(pfctl, ["-a", RB.anchor, "-f", "-"], input: rules(s))
        if !load.ok { return "pf rules did not load: \(load.err.trimmed)" }

        // Hold our own pf reference unless a live one exists (tokens die at
        // reboot and someone may have run `pfctl -d`).
        if (readFile(RB.pfTokenFile) ?? "").trimmed.isEmpty || !pfEnabled() {
            let r = sh(pfctl, ["-E"])
            let text = r.out + r.err
            if let line = text.lines.first(where: { $0.contains("Token") }),
               let token = line.split(separator: " ").last {
                _ = writeFile(RB.pfTokenFile, String(token) + "\n")
            }
        }
        return active() ? nil : "the kill switch did not turn on"
    }

    static func disable() {
        sh(pfctl, ["-a", RB.anchor, "-F", "all"])
        for f in [RB.pfTokenFile, legacyTokenFile] {
            let t = (readFile(f) ?? "").trimmed
            if !t.isEmpty { sh(pfctl, ["-X", t]) }
            try? FileManager.default.removeItem(atPath: f)
        }
    }
}
