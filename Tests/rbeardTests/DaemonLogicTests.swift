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
