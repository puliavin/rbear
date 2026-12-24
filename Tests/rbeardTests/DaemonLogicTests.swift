import XCTest
@testable import rbeard
import RBearCore

final class KillSwitchRulesTests: XCTestCase {
    private func settings(lan: Bool) -> (Settings, [ServerProfile]) {
        var s = Settings()
        let a = ServerProfile(name: "A", ip: "203.0.113.10")
        let b = ServerProfile(name: "B", ip: "198.51.100.7", port: 2222, user: "bear")
        s.servers = [a, b]
        s.allowLAN = lan
        return (s, [a, b])
    }

    func testRulesParseWithPfctl() throws {
        for (lan, login) in [(true, false), (false, false), (false, true)] {
            let (s, servers) = settings(lan: lan)
            let text = KillSwitch.rules(s, servers: servers, wifiLogin: login, subnets: ["192.168.1.0/24"])
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/sbin/pfctl")
            p.arguments = ["-n", "-f", "-"]
            let inPipe = Pipe(), errPipe = Pipe()
            p.standardInput = inPipe; p.standardError = errPipe; p.standardOutput = Pipe()
            try p.run()
            inPipe.fileHandleForWriting.write(Data(text.utf8)); try inPipe.fileHandleForWriting.close()
            p.waitUntilExit()
            let err = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            XCTAssertFalse(err.contains("syntax error"), "pf rejected the rules (lan=\(lan)):\n\(err)\n\(text)")
        }
    }

    func testNoUnrestrictedEscapes() {
        let (s, servers) = settings(lan: true)
        let text = KillSwitch.rules(s, servers: servers, subnets: ["192.168.1.0/24"])
        // DHCP must not be an open UDP channel to the internet.
        XCTAssertFalse(text.contains("port 68 to any port 67"))
        XCTAssertTrue(text.contains("port 68 to { 255.255.255.255, 192.168.1.0/24 } port 67"))
        // Tunnel states are bound to the tunnel interface.
        XCTAssertTrue(text.contains("pass quick on utun225 all flags any keep state (if-bound)"))
        // Each server: SSH only, on its own port.
        XCTAssertTrue(text.contains("to 203.0.113.10 port 22 flags any"))
        XCTAssertTrue(text.contains("to 198.51.100.7 port 2222 flags any"))
        // DNS and DoT blocked outside the tunnel, before any LAN rule.
        let dns = text.range(of: "port { 53, 853 }")!.lowerBound
        let lanRule = text.range(of: "inet  from any to {")!.lowerBound
        XCTAssertLessThan(dns, lanRule)
        // LAN: only attached subnets, not every private range; no global IPv6.
        XCTAssertFalse(text.contains("10.0.0.0/8"))
        XCTAssertFalse(text.contains("ff00::/8"))
        XCTAssertTrue(text.hasSuffix("block return out quick all\nblock drop in quick all\n"))
    }

    func testLanOffHasNoLanPass() {
        let (s, servers) = settings(lan: false)
        let text = KillSwitch.rules(s, servers: servers, subnets: ["192.168.1.0/24"])
        XCTAssertFalse(text.contains("inet6 from any to"))
        XCTAssertFalse(text.contains("inet  from any to"))
    }
}

final class MihomoConfigTests: XCTestCase {
    func testConfigIsAcceptedByMihomo() throws {
        guard let bin = ["/opt/homebrew/bin/mihomo", "/usr/local/bin/mihomo"].first(where: { FileManager.default.isExecutableFile(atPath: $0) })
        else { throw XCTSkip("mihomo not installed") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rbear-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let key = dir.appendingPathComponent("k").path
        let kg = Process(); kg.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        kg.arguments = ["-q", "-t", "ed25519", "-N", "", "-f", key]; try kg.run(); kg.waitUntilExit()
        let hostKey = try String(contentsOfFile: key + ".pub", encoding: .utf8).split(separator: " ").prefix(2).joined(separator: " ")

        func check(_ yaml: String, _ what: String) throws {
            let cfg = dir.appendingPathComponent("c.yaml").path
            try yaml.write(toFile: cfg, atomically: true, encoding: .utf8)
            let t = Process(); t.executableURL = URL(fileURLWithPath: bin)
            t.arguments = ["-t", "-d", dir.path, "-f", cfg]
            let out = Pipe(); t.standardOutput = out; t.standardError = out
            try t.run(); t.waitUntilExit()
            XCTAssertEqual(t.terminationStatus, 0, what + ": " + String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        }
        let login = WiFiLoginInfo(url: WiFiLogin.checkURL, port: 18080, user: "rbear", password: "secret")
        try check(WiFiLogin.configYAML(login, interface: "en0", dns: "192.168.1.1"), "Wi-Fi login")

        for (pool, rt) in [(6, 2), (1, 0), (8, 2)] {
            var s = Settings(); s.poolSize = pool; s.realtimePoolSize = rt
            let sv = ServerProfile(ip: "203.0.113.10")
            let yaml = Mihomo.configYAML(s, server: sv, hostKeys: [hostKey])
                .replacingOccurrences(of: RB.tunnelKey, with: key)
                .replacingOccurrences(of: RB.mihomoSocket, with: dir.appendingPathComponent("m.sock").path)
            XCTAssertTrue(yaml.contains("log-level: error"))
            XCTAssertTrue(yaml.contains("store-fake-ip: false"))
            try check(yaml, "pool \(pool)+\(rt)")
            XCTAssertFalse(yaml.contains("interface-name"))
            let pinned = Mihomo.configYAML(s, server: sv, hostKeys: [hostKey], interface: "en0")
            XCTAssertEqual(pinned.components(separatedBy: "    interface-name: en0\n").count - 1, pool + rt, "every SSH connection")
            try check(pinned.replacingOccurrences(of: RB.tunnelKey, with: key)
                .replacingOccurrences(of: RB.mihomoSocket, with: dir.appendingPathComponent("m.sock").path), "pinned")
        }
    }
}

final class HistoryMathTests: XCTestCase {
    func testVersionCompare() {
        XCTAssertEqual(RB.compareVersions("2.0.10", "2.0.9"), .orderedDescending)
        XCTAssertEqual(RB.compareVersions("2.1", "2.1.0"), .orderedSame)
        XCTAssertEqual(RB.compareVersions("2.0.3", "2.1.0"), .orderedAscending)
    }
}

final class LockTests: XCTestCase {
    func testOnlyAWorkingTunnelCanBeLocked() {
        XCTAssertNil(Controller.lockProblem(desiredOn: true, phase: .connected))
        XCTAssertNil(Controller.lockProblem(desiredOn: true, phase: .degraded))
        for p in [Phase.off, .connecting, .error, .notSetUp] {
            XCTAssertNotNil(Controller.lockProblem(desiredOn: true, phase: p))
        }
        XCTAssertNotNil(Controller.lockProblem(desiredOn: false, phase: .connected))
    }

    func testLockBlocksLocalNetwork() {
        var s = Settings(); s.allowLAN = true
        XCTAssertTrue(Controller.enforced(s, locked: false).allowLAN)
        let text = KillSwitch.rules(Controller.enforced(s, locked: true), servers: [], subnets: ["192.168.1.0/24"])
        XCTAssertFalse(text.contains("inet  from any to"))
        XCTAssertFalse(text.contains("inet6 from any to"))
    }

    func testWiFiLoginOpensOnlyItsOwnUser() throws {
        var s = Settings(); s.allowLAN = false
        let closed = KillSwitch.rules(s, servers: [], subnets: [])
        XCTAssertFalse(closed.contains(" user "))
        let open = KillSwitch.rules(s, servers: [], wifiLogin: true, subnets: [])
        // Every added rule is limited to the login proxy's uid.
        let added = Set(open.split(separator: "\n")).subtracting(closed.split(separator: "\n"))
        XCTAssertEqual(added.count, 2)
        XCTAssertTrue(added.allSatisfy { $0.contains("user \(WiFiLogin.uid) ") })
        // Before the DNS block, or the login page's name couldn't be looked up.
        XCTAssertLessThan(open.range(of: " user ")!.lowerBound, open.range(of: "port { 53, 853 }")!.lowerBound)
        XCTAssertTrue(open.hasSuffix("block return out quick all\nblock drop in quick all\n"))
    }

    func testLockTravelsOverIPC() throws {
        let r = try JSON.decoder.decode(Request.self, from: JSON.encoder.encode(Request(.setLock, locked: true)))
        XCTAssertEqual(r.cmd, .setLock)
        XCTAssertEqual(r.locked, true)
        var s = DaemonStatus(); s.locked = true
        XCTAssertTrue(try JSON.decoder.decode(DaemonStatus.self, from: JSON.encoder.encode(s)).locked)
        // An older service doesn't know the lock: unlocked.
        XCTAssertFalse(try JSON.decoder.decode(DaemonStatus.self, from: Data(#"{"desiredOn":true}"#.utf8)).locked)
    }
}

final class PlaceGuardTests: XCTestCase {
    /// A pretend Mac.
    private final class Mac {
        var wifi = ["en0": true], location = true, auto = true, zone = "Europe/Moscow"
        var saved = ["RU", "TR"], deletions = 0, rewrites = false, stubbornLocation = false, locationTries = 0
        let tab = "GB\t+51\tEurope/London\nRU\t+54\tEurope/Kaliningrad\nRU\t+55\tEurope/Moscow\nUS\t+40\tAmerica/New_York\nUS\t+34\tAmerica/Los_Angeles\n"
        var system: PlaceSystem {
            PlaceSystem(wifiOn: { self.wifi.filter(\.value).map(\.key).sorted() }, setWiFi: { self.wifi[$0] = $1 },
                        locationOn: { self.location }, setLocation: { self.locationTries += 1; if !self.stubbornLocation { self.location = $0 } },
                        autoZoneOn: { self.auto }, setAutoZone: { self.auto = $0 },
                        zone: { self.zone }, setZone: { self.zone = $0 }, zoneTab: { (self.tab, "") },
                        savedCountries: { self.saved },
                        deleteCountryFile: { self.deletions += 1; if !self.rewrites { self.saved = [] } })
        }
    }
    private var file = ""
    private var now = 1000.0
    override func setUp() { file = NSTemporaryDirectory() + "place-\(UUID().uuidString)" }
    override func tearDown() { try? FileManager.default.removeItem(atPath: file) }
    private func guardFor(_ m: Mac) -> PlaceGuard { PlaceGuard(system: m.system, backup: file, clock: { self.now }) }

    func testLockMakesEverythingFitAndUnlockPutsItBack() {
        let m = Mac(), g = guardFor(m)
        XCTAssertTrue(g.capture())
        let s = g.apply(country: "GB")
        XCTAssertTrue(s.allGood, "\(s)")
        XCTAssertTrue(g.cutWiFi)
        _ = g.apply(country: "GB")
        XCTAssertFalse(g.cutWiFi, "reconnect only once")
        XCTAssertEqual(m.wifi, ["en0": false]); XCTAssertFalse(m.location); XCTAssertFalse(m.auto)
        XCTAssertEqual(m.zone, "Europe/London"); XCTAssertEqual(m.saved, [])
        // Restarted while locked: the first backup still counts.
        let again = guardFor(m)
        XCTAssertTrue(again.capture())
        XCTAssertEqual(again.restore(), [])
        XCTAssertEqual(m.wifi, ["en0": true]); XCTAssertTrue(m.location); XCTAssertTrue(m.auto)
        XCTAssertEqual(m.zone, "Europe/Moscow")
        XCTAssertFalse(again.hasBackup)
    }

    func testUnlockDoesNotTurnOnWhatWasOff() {
        let m = Mac(), g = guardFor(m)
        m.wifi = ["en0": false]; m.location = false; m.auto = false
        XCTAssertTrue(g.capture()); _ = g.apply(country: "GB"); _ = g.restore()
        XCTAssertEqual(m.wifi, ["en0": false]); XCTAssertFalse(m.location); XCTAssertFalse(m.auto)
    }

    func testNothingChangesWithoutABackup() {
        let m = Mac(), s = guardFor(m).apply(country: "GB")
        XCTAssertNotNil(s.problem); XCTAssertFalse(s.allGood)
        XCTAssertEqual(m.wifi, ["en0": true]); XCTAssertEqual(m.zone, "Europe/Moscow"); XCTAssertEqual(m.deletions, 0)
    }

    func testUnknownCountryStillCutsWiFiButIsNotGood() {
        let m = Mac(), g = guardFor(m)
        _ = g.capture()
        let s = g.apply(country: nil)
        XCTAssertTrue(s.wifiOff); XCTAssertFalse(s.allGood); XCTAssertEqual(m.zone, "Europe/Moscow")
    }

    func testKeepsAZoneThatFitsAndUndoesLaterChanges() {
        let m = Mac(), g = guardFor(m)
        m.zone = "America/Los_Angeles"
        _ = g.capture(); _ = g.apply(country: "US")
        XCTAssertEqual(m.zone, "America/Los_Angeles", "the user's choice within the country")
        m.wifi["en0"] = true
        XCTAssertTrue(g.apply(country: "US").wifiOff)
        XCTAssertTrue(g.apply(country: "GB").timeZoneFits)
        XCTAssertEqual(m.zone, "Europe/London", "another server country")
    }

    func testReportsWhatMacOSRefuses() {
        let m = Mac(), g = guardFor(m)
        m.rewrites = true; m.stubbornLocation = true
        _ = g.capture()
        let s = g.apply(country: "GB")
        XCTAssertFalse(s.fileClean); XCTAssertFalse(s.locationOff); XCTAssertFalse(s.allGood)
        _ = g.apply(country: "GB")
        XCTAssertEqual(m.deletions, 1, "at most once a minute")
        XCTAssertEqual(m.locationTries, 1)
        now += 61; _ = g.apply(country: "GB")
        XCTAssertEqual(m.deletions, 2)
    }

    func testUnlockKeepsWhatDidNotComeBackForAnotherTry() {
        let m = Mac(), g = guardFor(m)
        _ = g.capture(); _ = g.apply(country: "GB")
        m.stubbornLocation = true
        XCTAssertEqual(g.restore(), ["Location Services"])
        XCTAssertTrue(g.hasBackup)
        XCTAssertEqual(m.zone, "Europe/Moscow")
        m.zone = "Europe/London"                    // changed by the user since: not touched again
        m.stubbornLocation = false
        XCTAssertEqual(g.restore(), [])
        XCTAssertTrue(m.location); XCTAssertEqual(m.zone, "Europe/London")
        XCTAssertFalse(g.hasBackup)
    }

    func testLockingAgainBeforeEverythingCameBackLosesNothing() {
        let m = Mac(), g = guardFor(m)
        _ = g.capture(); _ = g.apply(country: "GB")
        m.stubbornLocation = true
        _ = g.restore()
        XCTAssertTrue(g.capture()); _ = g.apply(country: "GB")
        m.stubbornLocation = false
        XCTAssertEqual(g.restore(), [])
        XCTAssertTrue(m.location); XCTAssertTrue(m.auto)
        XCTAssertEqual(m.wifi, ["en0": true]); XCTAssertEqual(m.zone, "Europe/Moscow")
    }

    func testACountryWithoutATimeZoneIsExplained() {
        let m = Mac(), g = guardFor(m)
        _ = g.capture()
        let s = g.apply(country: "XK")
        XCTAssertNotNil(s.problem); XCTAssertFalse(s.allGood); XCTAssertEqual(m.zone, "Europe/Moscow")
    }

    func testAFullDiskDoesNotLoseWhatIsLeftToRestore() throws {
        let m = Mac(), g = guardFor(m)
        _ = g.capture(); _ = g.apply(country: "GB")
        m.stubbornLocation = true
        // The temporary file of the write is a folder, so the write fails.
        try FileManager.default.createDirectory(atPath: file + ".tmp", withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(atPath: file + ".tmp") }
        XCTAssertEqual(g.restore(), ["Location Services"])
        XCTAssertTrue(g.hasBackup)
        m.stubbornLocation = false
        XCTAssertEqual(g.restore(), [])
        XCTAssertTrue(m.location); XCTAssertFalse(g.hasBackup)
    }

    func testAFailedBackupIsReported() {
        file = "/nonexistent/place"
        XCTAssertFalse(guardFor(Mac()).capture())
    }

    func testEveryCountryGetsAZoneOfItsOwn() throws {
        let tab = try String(contentsOfFile: "/usr/share/zoneinfo/zone.tab", encoding: .utf8)
        for c in Set(tab.split(separator: "\n").filter { !$0.hasPrefix("#") }.map { String($0.prefix(2)) }) {
            let z = try XCTUnwrap(ExposureParse.timeZone(ofCountry: c, zoneTab: tab), c)
            XCTAssertEqual(ExposureParse.country(ofTimeZone: z, zoneTab: tab), c)
        }
        XCTAssertEqual(ExposureParse.timeZone(ofCountry: "RU", zoneTab: tab), "Europe/Moscow")
        XCTAssertEqual(ExposureParse.timeZone(ofCountry: "US", zoneTab: tab), "America/New_York")
        XCTAssertEqual(ExposureParse.timeZone(ofCountry: "UA", zoneTab: tab), "Europe/Kyiv")
    }

    func testPlaceTravelsOverIPC() throws {
        var s = DaemonStatus(); s.place = PlaceStatus(); s.place?.country = "GB"
        XCTAssertEqual(try JSON.decoder.decode(DaemonStatus.self, from: JSON.encoder.encode(s)).place?.country, "GB")
        XCTAssertNil(try JSON.decoder.decode(DaemonStatus.self, from: Data("{}".utf8)).place)
    }
}
