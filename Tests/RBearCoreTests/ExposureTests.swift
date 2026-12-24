import XCTest
@testable import RBearCore

final class ExposureTests: XCTestCase {
    func testStrongestSourceDecides() {
        var r = ExposureReport()
        XCTAssertNil(r.verdict)
        XCTAssertFalse(r.contradictsIP)
        r.ipCountry = "GB"; r.timeZoneCountry = "GB"
        XCTAssertEqual(r.verdict?.source, .timeZone)
        XCTAssertFalse(r.contradictsIP)
        r.system.wifi = .init(country: "DE")
        XCTAssertEqual(r.verdict, .init(source: .wifi, country: "DE"))
        XCTAssertTrue(r.contradictsIP)
        r.system.location = .init(country: "FR")
        XCTAssertEqual(r.verdict?.country, "FR")
    }

    func testLiveWiFiWinsOverSavedAndCombinedIsNotRepeated() {
        var r = ExposureReport()
        r.system.wifi = .init(country: "FR"); r.system.combined = .init(country: "DE"); r.wifi.country = "DE"
        XCTAssertEqual(r.votes.map(\.source), [.wifi])
        XCTAssertEqual(r.verdict?.country, "DE")
        r.system.combined = .init(country: "TR")
        XCTAssertEqual(r.votes.map(\.source), [.wifi, .system])
    }

    func testOldSavedPlaceLosesToRoutersHeardNow() {
        var r = ExposureReport()
        r.wifi.country = "DE"
        r.system.location = .init(country: "FR", date: r.date.addingTimeInterval(-600))
        XCTAssertEqual(r.verdict?.source, .location, "a recent position still decides")
        r.system.location?.date = r.date.addingTimeInterval(-86_400)
        r.system.cell = .init(country: "IT", date: r.date)
        XCTAssertEqual(r.votes.map(\.source), [.cell, .wifi, .location], "old ones stay in the list")
        r.wifi.country = nil; r.system.cell = nil
        XCTAssertEqual(r.verdict?.source, .location, "nothing newer to replace it")
    }

    func testCountryCodes() {
        XCTAssertEqual(ExposureReport.countryCode("de"), "DE")
        for bad in ["X1", "XX", "T1", "", "001", "DEU"] { XCTAssertNil(ExposureReport.countryCode(bad), bad) }
        XCTAssertEqual(ExposureReport.flag("GB"), "🇬🇧")
        XCTAssertEqual(ExposureReport.countryName("DE"), "Germany")
    }

    func testCountryCache() throws {
        // Same shape as countryd's archive.
        func uid(_ n: Int) -> String { "<dict><key>CF$UID</key><integer>\(n)</integer></dict>" }
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
        <key>$archiver</key><string>NSKeyedArchiver</string><key>$version</key><integer>100000</integer>
        <key>$top</key><dict><key>root</key>\(uid(1))</dict>
        <key>$objects</key><array><string>$null</string>
        <dict><key>$class</key>\(uid(5))<key>LocalCountryEstimatesWiFiAPs</key>\(uid(2))<key>CombinedEstimate</key>\(uid(2))<key>LocalCountryEstimatesGeoIP</key>\(uid(2))<key>LocalCountryEstimatesLocation</key>\(uid(0))<key>PeerEstimates</key>\(uid(10))</dict>
        <dict><key>$class</key>\(uid(6))<key>NS.objects</key><array>\(uid(3))</array></dict>
        <dict><key>$class</key>\(uid(7))<key>CountryCode</key>\(uid(4))<key>Timestamp</key>\(uid(8))<key>Priority</key><integer>1</integer></dict>
        <string>DE</string>
        <dict><key>$classname</key><string>RDCachedData</string><key>$classes</key><array><string>RDCachedData</string><string>NSObject</string></array></dict>
        <dict><key>$classname</key><string>NSMutableArray</string><key>$classes</key><array><string>NSMutableArray</string><string>NSArray</string><string>NSObject</string></array></dict>
        <dict><key>$classname</key><string>RDEstimate</string><key>$classes</key><array><string>RDEstimate</string><string>NSObject</string></array></dict>
        <dict><key>$class</key>\(uid(9))<key>NS.time</key><real>1000</real></dict>
        <dict><key>$classname</key><string>NSDate</string><key>$classes</key><array><string>NSDate</string><string>NSObject</string></array></dict>
        <dict><key>$class</key>\(uid(6))<key>NS.objects</key><array>\(uid(3))\(uid(11))</array></dict>
        <dict><key>$class</key>\(uid(7))<key>CountryCode</key>\(uid(12))<key>Timestamp</key>\(uid(8))<key>Priority</key><integer>1</integer></dict>
        <string>FR</string>
        </array></dict></plist>
        """
        let c = try XCTUnwrap(ExposureParse.countryCache(Data(xml.utf8)))
        XCTAssertEqual(c.wifi, .init(country: "DE", date: Date(timeIntervalSinceReferenceDate: 1000)))
        XCTAssertEqual(c.combined?.country, "DE")
        XCTAssertEqual(c.geoIP?.country, "DE")
        XCTAssertNil(c.location)
        XCTAssertEqual(c.countries, ["DE", "FR"], "also the second answer of nearby devices")
        XCTAssertNil(ExposureParse.countryCache(Data("junk".utf8)))
    }

    func testAirPort() {
        let json = """
        {"SPAirPortDataType":[{"spairport_airport_interfaces":[{"_name":"awdl0"},{"_name":"en0",
        "spairport_current_network_information":{"_name":"<redacted>","spairport_network_country_code":"DE","spairport_network_channel":"56 (5GHz, 80MHz)","spairport_security_mode":"spairport_security_mode_wpa2_personal","spairport_signal_noise":"-52 dBm / -91 dBm"},
        "spairport_airport_other_local_wireless_networks":[{"_name":"<redacted>","spairport_signal_noise":"-90 dBm / -91 dBm"},{"_name":"Cafe","spairport_signal_noise":"-60 dBm / -91 dBm"}]}]}]}
        """
        let w = ExposureParse.airPort(Data(json.utf8))
        XCTAssertEqual(w.interface, "en0")
        XCTAssertEqual(w.country, "DE")
        XCTAssertEqual(w.current, .init(channel: "56 (5GHz, 80MHz)", security: "WPA2 personal", signal: -52))
        XCTAssertEqual(w.nearby.map(\.name), ["Cafe", nil])
        XCTAssertEqual(ExposureParse.airPort(Data()), .init())
    }

    func testSecurityNames() {
        func security(_ s: String) -> String? {
            let j = #"{"SPAirPortDataType":[{"spairport_airport_interfaces":[{"_name":"en0","spairport_supported_channels":[1],"spairport_airport_other_local_wireless_networks":[{"spairport_security_mode":"\#(s)"}]}]}]}"#
            XCTAssertFalse(ExposureParse.readableAirPort(Data(j.utf8)).contains("supported_channels"))
            return ExposureParse.airPort(Data(j.utf8)).nearby.first?.security
        }
        XCTAssertEqual(security("pairport_security_mode_wpa3_transition"), "WPA3 transition")
        XCTAssertEqual(security("spairport_security_mode_none"), "open")
    }

    func testCountryFileText() {
        var s = ExposureReport.SystemCountry()
        s.wifi = .init(country: "DE", date: Date())
        let t = s.text { _ in "today" }
        XCTAssertTrue(t.contains("Wi-Fi routers: DE · today"))
        XCTAssertTrue(t.contains("Location Services: empty"))
        XCTAssertEqual(ExposureParse.connections("An asterisk (*) denotes…\nWi-Fi\n*old-vpn\n"), ["Wi-Fi", "old-vpn"])
    }

    func testTextParsers() {
        let arp = """
        ? (192.168.1.1) at 0:0:5e:0:53:1 on en0 ifscope [ethernet]
        ? (192.168.1.5) at 02:00:5e:00:53:05 on en0 ifscope [ethernet]
        ? (192.168.1.7) at (incomplete) on en0 ifscope [ethernet]
        ? (192.168.1.9) at 0:0:5e:0:53:9 on en0 ifscope permanent [ethernet]
        ? (224.0.0.251) at 1:0:5e:0:0:fb on en0 ifscope [ethernet]
        """
        let n = ExposureParse.arp(arp)
        XCTAssertEqual(n.map(\.mac), ["00:00:5e:00:53:01", "02:00:5e:00:53:05"])
        XCTAssertEqual(n.map(\.isRandomMAC), [false, true])
        XCTAssertEqual(ExposureParse.savedNetworks("Preferred networks on en0:\n\tHome\n\tCafe 1\n"), ["Home", "Cafe 1"])
        XCTAssertEqual(ExposureParse.savedNetworks("en7 is not a Wi-Fi interface.\n"), [])
        let tab = "# comment\nGB\t+513030-0000731\tEurope/London\nDE\t+5230+01322\tEurope/Berlin\tmost\n"
        XCTAssertEqual(ExposureParse.country(ofTimeZone: "Europe/Berlin", zoneTab: tab), "DE")
        XCTAssertNil(ExposureParse.country(ofTimeZone: "UTC", zoneTab: tab))
        let links = "L Europe/Berlin Europe/Old\nL Europe/Berlin CET\n"
        XCTAssertEqual(ExposureParse.country(ofTimeZone: "Europe/Old", zoneTab: tab, links: links), "DE")
        XCTAssertNil(ExposureParse.country(ofTimeZone: "CET", zoneTab: tab, links: links))
        XCTAssertEqual(ExposureParse.keyboards([["KeyboardLayout Name": "ABC"], ["Input Mode": "com.apple.inputmethod.Japanese"],
                                                ["Bundle ID": "com.apple.PressAndHold"]]), ["ABC", "Japanese"])
        let t = ExposureParse.trace("ip=203.0.113.10\nloc=GB\n")
        XCTAssertEqual(t.ip, "203.0.113.10"); XCTAssertEqual(t.country, "GB")
    }
}
