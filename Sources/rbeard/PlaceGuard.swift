import Foundation
import CoreLocation
import CoreWLAN
import RBearCore

/// Everything PlaceGuard reads and changes on the Mac (replaced by a fake in tests).
struct PlaceSystem {
    var wifiOn: () -> [String]                    // Wi-Fi interfaces with the power on
    var setWiFi: (String, Bool) -> Void
    var locationOn: () -> Bool
    var setLocation: (Bool) -> Void
    var autoZoneOn: () -> Bool
    var setAutoZone: (Bool) -> Void
    var zone: () -> String
    var setZone: (String) -> Void
    var zoneTab: () -> (tab: String, links: String)
    var savedCountries: () -> [String]            // every country in the file macOS keeps
    var deleteCountryFile: () -> Void
}

/// While the VPN is locked on: makes what apps can read about the place agree
/// with the country of the server. Wi-Fi off, Location Services off, the time
/// zone of the server's country, and no saved country. The user's own settings
/// are written to a file before the first change and put back on unlock
/// (rbear-off reads the same file). Not thread-safe: use one serial queue.
final class PlaceGuard {
    private let sys: PlaceSystem
    private let backup: String
    private let clock: () -> Double
    private var triedAt: [String: Double] = [:]
    /// The last `apply` cut Wi-Fi: connections that ran over it are dead.
    private(set) var cutWiFi = false

    init(system: PlaceSystem = .live, backup: String = RB.placeBackupFile, clock: @escaping () -> Double = Clock.awake) {
        sys = system; self.backup = backup; self.clock = clock
    }

    var hasBackup: Bool { fileExists(backup) }

    /// Remembers the user's settings. What an existing backup holds (settings that didn't
    /// come back after the last unlock) is older and therefore the right one.
    func capture() -> Bool {
        let old = readFile(backup)?.lines ?? []
        if hasBackup, old.isEmpty { return false }          // unreadable: don't overwrite it
        func key(_ line: String) -> Substring { line.prefix { $0 != "\t" } }
        var lines = sys.wifiOn().map { "wifi\t\($0)" }
        lines.append("timezone\t\(sys.zone())")
        if sys.autoZoneOn() { lines.append("autozone\t1") }
        if sys.locationOn() { lines.append("location\t1") }
        triedAt = [:]
        lines = old + lines.filter { l in !old.contains { key($0) == key(l) } }
        return writeFile(backup, lines.joined(separator: "\n") + "\n")
    }

    /// Makes a change unless it is already done. If macOS doesn't accept it, tries again
    /// at most once a minute (each try may restart a system service). Returns the result.
    private func fix(_ what: String, _ done: () -> Bool, _ change: () -> Void) -> Bool {
        if done() { triedAt[what] = nil; return true }
        if let t = triedAt[what], clock() - t < 60 { return false }
        triedAt[what] = clock()
        Log.info("Lock: \(what)")
        change()
        let ok = done()
        if ok { triedAt[what] = nil } else { Log.info("Lock: macOS did not accept it: \(what)") }
        return ok
    }

    /// Fixes whatever doesn't fit and reports the result. `country`: of the VPN's IP address, if known.
    func apply(country: String?) -> PlaceStatus {
        var s = PlaceStatus()
        cutWiFi = false
        guard hasBackup else {
            s.working = false
            s.problem = "Your settings from before the lock are not saved, so rbear changes nothing"
            return s
        }
        s.country = country
        s.wifiOff = fix("Wi-Fi off", { sys.wifiOn().isEmpty }) { for i in sys.wifiOn() { sys.setWiFi(i, false) }; cutWiFi = true }
        s.locationOff = fix("Location Services off", { !sys.locationOn() }) { sys.setLocation(false) }
        s.autoZoneOff = fix("automatic time zone off", { !sys.autoZoneOn() }) { sys.setAutoZone(false) }
        if let c = country {
            let (tab, links) = sys.zoneTab()
            s.timeZoneFits = fix("time zone of \(c)", { ExposureParse.country(ofTimeZone: sys.zone(), zoneTab: tab, links: links) == c }) {
                if let z = ExposureParse.timeZone(ofCountry: c, zoneTab: tab) { sys.setZone(z) }
            }
            if !s.timeZoneFits, ExposureParse.timeZone(ofCountry: c, zoneTab: tab) == nil {
                s.problem = "macOS has no time zone for \(ExposureReport.countryName(c)), so your time zone stays as it is"
            }
        }
        s.timeZone = sys.zone()
        // Only once the routers can't be heard: macOS would write the file again at once.
        let clean = { !self.sys.savedCountries().contains { $0 != country } }
        s.fileClean = s.wifiOff ? fix("delete the country saved by macOS", clean) { sys.deleteCountryFile() } : clean()
        s.working = country == nil
        return s
    }

    /// Puts the user's settings back. Whatever macOS didn't accept stays in the
    /// backup for another try and is returned in words.
    func restore() -> [String] {
        guard let text = readFile(backup) else { return [] }
        Log.info("Unlock: restoring your settings")
        triedAt = [:]
        var left: [String] = [], names: [String] = []
        for line in text.lines {
            let p = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard p.count == 2 else { continue }
            let (ok, name): (Bool, String)
            switch p[0] {
            case "wifi":
                if !sys.wifiOn().contains(p[1]) { sys.setWiFi(p[1], true) }
                (ok, name) = (sys.wifiOn().contains(p[1]), "Wi-Fi")
            case "timezone":
                if sys.zone() != p[1] { sys.setZone(p[1]) }
                (ok, name) = (sys.zone() == p[1], "the time zone \(p[1])")
            case "autozone":
                if !sys.autoZoneOn() { sys.setAutoZone(true) }
                (ok, name) = (sys.autoZoneOn(), "the automatic time zone")
            case "location":
                if !sys.locationOn() { sys.setLocation(true) }
                (ok, name) = (sys.locationOn(), "Location Services")
            default: continue
            }
            if !ok { left.append(line); names.append(name) }
        }
        // If this can't be written (disk full), the complete backup stays: better to repeat than to lose.
        if left.isEmpty { forget() } else { writeFile(backup, left.joined(separator: "\n") + "\n") }
        if !names.isEmpty { Log.info("Unlock: not restored yet: \(names.joined(separator: ", "))") }
        return names
    }

    /// Stops trying: a late retry must not undo what the user has set since.
    func forget() { try? FileManager.default.removeItem(atPath: backup) }
}

extension PlaceSystem {
    /// Read once: they change only with a macOS update.
    private static let zoneFiles = (tab: readFile(RB.zoneTabFile) ?? "", links: readFile(RB.zoneLinksFile) ?? "")
    private static let zones = "/var/db/timezone/zoneinfo/"
    private static let autoZone = "/Library/Preferences/com.apple.timezone.auto"
    private static let locationd = "/var/db/locationd/Library/Preferences/ByHost/com.apple.locationd"

    static let live = PlaceSystem(
        wifiOn: {
            Links.wifiInterfaces().filter { i in
                if let c = CWWiFiClient.shared().interface(withName: i) { return c.powerOn() }
                return sh("/usr/sbin/networksetup", ["-getairportpower", i]).out.trimmed.hasSuffix("On")
            }
        },
        setWiFi: { i, on in
            let r = sh("/usr/sbin/networksetup", ["-setairportpower", i, on ? "on" : "off"])
            if !r.ok { Log.info("Wi-Fi power: \((r.err + r.out).trimmed)") }
        },
        locationOn: { CLLocationManager.locationServicesEnabled() },
        setLocation: { on in
            // The way Apple's own security baseline for administrators does it.
            let r = sh("/usr/bin/defaults", ["write", locationd, "LocationServicesEnabled", "-bool", on ? "true" : "false"])
            if !r.ok { Log.info("Location Services: \(r.err.trimmed)") }
            // Written by root, but locationd reads it as its own user.
            sh("/usr/sbin/chown", ["_locationd:_locationd", locationd + ".plist"])
            if !sh("/bin/launchctl", ["kickstart", "-k", "system/com.apple.locationd"]).ok { sh("/usr/bin/killall", ["locationd"]) }
            usleep(1_000_000)
        },
        autoZoneOn: { (NSDictionary(contentsOfFile: autoZone + ".plist")?["Active"] as? NSNumber)?.boolValue ?? false },
        setAutoZone: { on in
            sh("/usr/bin/defaults", ["write", autoZone, "Active", "-bool", on ? "true" : "false"])
            chmod(autoZone + ".plist", 0o644)          // read by timed and by apps, which aren't root
        },
        zone: {
            let link = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/etc/localtime")) ?? ""
            return link.range(of: "zoneinfo/").map { String(link[$0.upperBound...]) } ?? ""
        },
        setZone: { z in
            guard !z.isEmpty, !z.contains(".."), fileExists(zones + z) else { return Log.info("Time zone \(z) is unknown to macOS") }
            sh("/usr/sbin/systemsetup", ["-settimezone", z])
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: "/etc/localtime"))?.hasSuffix("zoneinfo/" + z) != true {
                sh("/bin/ln", ["-sfh", zones + z, "/etc/localtime"])
                // The daemon's umask (077) applies to links too, and then only root could read the time zone.
                sh("/bin/chmod", ["-h", "755", "/etc/localtime"])
                sh("/usr/bin/notifyutil", ["-p", "com.apple.system.timezone"])
            }
        },
        zoneTab: { zoneFiles },
        savedCountries: {
            guard fileExists(RB.countryFile) else { return [] }
            // A file that can't be read isn't a clean one.
            guard let d = FileManager.default.contents(atPath: RB.countryFile), let s = ExposureParse.countryCache(d) else { return ["?"] }
            return s.countries.sorted()
        },
        deleteCountryFile: {
            let r = sh("/bin/rm", ["-f", RB.countryFile])
            if !r.ok { Log.info("Country file: \(r.err.trimmed)") }
            sh("/usr/bin/killall", ["countryd"])
            usleep(500_000)
        })
}
