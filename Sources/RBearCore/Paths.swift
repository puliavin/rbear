import Foundation

/// Every filesystem location and constant shared by the app and the daemon.
public enum RB {
    public static let version = "2.3.0"

    /// Compares dotted versions ("2.0.10" > "2.0.9"); unknown parts count as 0.
    public static func compareVersions(_ a: String, _ b: String) -> ComparisonResult {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    // Installed layout (root-owned)
    public static let installDir = "/usr/local/libexec/rbear"
    public static let daemonBin = "\(installDir)/rbeard"
    public static let offScript = "\(installDir)/rbear-off"
    public static let offBin = "/usr/local/bin/rbear-off"
    public static let launchdLabel = "com.rbear.daemon"
    public static let launchdPlist = "/Library/LaunchDaemons/\(launchdLabel).plist"

    // State (root-only directory)
    public static let stateDir = "/var/db/rbear"
    public static let settingsFile = "\(stateDir)/settings.json"
    public static let desiredFile = "\(stateDir)/desired"        // "on" / "off"
    public static let lockedFile = "\(stateDir)/locked"          // exists = the VPN is locked on
    public static let tunnelKey = "\(stateDir)/id_ed25519"       // one key, installed on every server
    public static let serversDir = "\(stateDir)/servers"         // per server: host_keys, known_hosts, setup
    public static func serverDir(_ id: String) -> String { "\(serversDir)/\(id)" }
    public static let activeServerFile = "\(stateDir)/active-server"
    public static let legacyHostKeysFile = "\(stateDir)/host_keys"   // ≤ 2.0.1 single-server layout
    public static let legacyKnownHostsFile = "\(stateDir)/known_hosts"
    public static let mihomoConf = "\(stateDir)/config.yaml"
    public static let dnsBackupFile = "\(stateDir)/dns-backup"
    public static let placeBackupFile = "\(stateDir)/place-backup"   // the user's settings, changed while locked
    public static let historyDir = "\(stateDir)/history"
    public static let legacyConf = "\(stateDir)/rbear.conf"
    public static let pfTokenFile = "/var/run/rbear-pf-token"   // wiped at boot, like pf tokens

    public static let socketPath = "/var/run/rbear.sock"         // root:admin 0660
    public static let mihomoSocket = "\(stateDir)/mihomo.sock"   // controller API, root-only
    public static let pidFile = "/var/run/rbeard.pid"
    public static let logFile = "/var/log/rbear.log"
    public static let logMaxBytes = 2 * 1024 * 1024

    /// Where macOS keeps the country it worked out; readable by every app.
    public static let countryFile = "/private/var/db/com.apple.countryd/countryCodeCache.plist"

    // Time zones and their countries; old zone names
    public static let zoneTabFile = "/usr/share/zoneinfo/zone.tab"
    public static let zoneLinksFile = "/usr/share/zoneinfo/tzdata.zi"

    // Network constants (must stay consistent with each other)
    public static let anchor = "com.apple/rbear"
    public static let tunDevice = "utun225"
    public static let fakeIPRange = "198.18.0.1/16"
    public static let tunDNS = "198.18.0.2"
    public static let hostKeyTypes: Set<String> = ["ssh-ed25519", "ssh-rsa", "ecdsa-sha2-nistp256",
                                                   "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521"]
    public static let healthURL = "https://www.gstatic.com/generate_204"
}
