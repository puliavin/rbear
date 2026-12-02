import XCTest
@testable import RBearCore

final class SettingsTests: XCTestCase {
    func testValidation() {
        var s = Settings()
        XCTAssertNil(s.validationError(), "no servers yet is valid")
        s.servers = [ServerProfile(ip: "203.0.113.10")]
        XCTAssertNil(s.validationError())
        for bad in ["192.0.2", "192.0.2.256", "0192.0.2.4", "host.com", "192.0.2.4 ", ""] {
            s.servers[0].ip = bad; XCTAssertNotNil(s.validationError(), bad)
        }
        s.servers[0].ip = "192.0.2.4"; s.poolSize = 9; s.realtimePoolSize = 2
        XCTAssertNotNil(s.validationError())
        s.poolSize = 0; s.realtimePoolSize = 0
        XCTAssertNotNil(s.validationError())
        s.poolSize = 1; s.servers[0].port = 0
        XCTAssertNotNil(s.validationError())
    }

    func testDecodingToleratesMissingKeys() throws {
        let s = try JSON.decoder.decode(Settings.self, from: Data(#"{"serverIP":"203.0.113.10"}"#.utf8))
        XCTAssertEqual(s.defaultServer?.ip, "203.0.113.10")
        XCTAssertEqual(s.defaultServer?.port, 22)
        XCTAssertEqual(s.poolSize, 6)
        XCTAssertTrue(s.allowLAN)
    }

    func testHostKeyNormalisation() {
        let k = "AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"
        let out = Settings.normalizeHostKeys([
            "ssh-ed25519 \(k) root@host",          // .pub line
            "203.0.113.10 ssh-ed25519 \(k)",        // known_hosts line (duplicate)
            "sk-ssh-ed25519@openssh.com \(k)",      // unsupported type
            "ssh-rsa not*base64",                   // garbage
            "",
        ])
        XCTAssertEqual(out, ["ssh-ed25519 \(k)"])
    }

    func testProtocolRoundTrip() throws {
        var r = Reply(); r.status = DaemonStatus(); r.status?.phase = .connected
        r.status?.proxies = [ProxyInfo(name: "bulk-1", group: .bulk, state: .up, delayMs: 42)]
        let back = try JSON.decoder.decode(Reply.self, from: JSON.encoder.encode(r))
        XCTAssertEqual(back.status?.phase, .connected)
        XCTAssertEqual(back.status?.proxies.first?.state, .up)

        let req = Request(.completeSetup, settings: Settings(), hostKeys: ["ssh-ed25519 AAAA"])
        let rb = try JSON.decoder.decode(Request.self, from: JSON.encoder.encode(req))
        XCTAssertEqual(rb.cmd, .completeSetup)
        XCTAssertEqual(rb.hostKeys?.count, 1)
    }
}

final class ServerProfileTests: XCTestCase {
    func testLegacySingleServerFormatMigrates() throws {
        let json = #"{"serverIP":"203.0.113.10","sshPort":2222,"sshUser":"ops","poolSize":4,"realtimePoolSize":1,"allowLAN":false}"#
        let s = try JSON.decoder.decode(Settings.self, from: Data(json.utf8))
        XCTAssertEqual(s.servers.count, 1)
        XCTAssertEqual(s.defaultServer?.endpoint, "ops@203.0.113.10:2222")
        XCTAssertEqual(s.defaultServer?.hostSpec, "[203.0.113.10]:2222")
        XCTAssertEqual(s.poolSize, 4)
        XCTAssertFalse(s.allowLAN)
        // Re-encoding uses the new format only.
        let out = String(decoding: try JSON.encoder.encode(s), as: UTF8.self)
        XCTAssertFalse(out.contains("serverIP"))
        XCTAssertEqual(try JSON.decoder.decode(Settings.self, from: Data(out.utf8)), s)
    }

    func testDefaultServerAndValidation() {
        var s = Settings()
        XCTAssertNil(s.validationError(), "empty list is valid")
        XCTAssertNil(s.defaultServer)
        let a = ServerProfile(name: "London", ip: "203.0.113.10")
        let b = ServerProfile(name: "", ip: "198.51.100.7", port: 2200, user: "u")
        s.servers = [a, b]
        XCTAssertEqual(s.defaultServer?.id, a.id, "falls back to the first server")
        s.defaultServerID = b.id
        XCTAssertEqual(s.defaultServer?.id, b.id)
        XCTAssertEqual(b.displayName, "198.51.100.7")
        XCTAssertNil(s.validationError())
        s.defaultServerID = "missing"
        XCTAssertNotNil(s.validationError())
        s.defaultServerID = nil
        s.servers.append(a)
        XCTAssertNotNil(s.validationError(), "duplicate ids")
        var bad = ServerProfile(ip: "192.0.2.4"); bad.id = "../etc"
        XCTAssertNotNil(bad.validationError(), "id is used as a directory name")
    }
}
