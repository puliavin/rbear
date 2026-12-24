import Foundation

/// What any ordinary app on this Mac can read about where you are, without
/// asking for a permission. Only parsing and the country verdict live here;
/// the app collects the raw data (see ExposureScan).
public struct ExposureReport: Sendable, Equatable {
    public var date = Date()
    /// False while the slow Wi-Fi and Bluetooth part is still being read.
    public var complete = false

    // Country
    public var system = SystemCountry()
    public var timeZone = ""
    public var timeZoneCountry: String?
    public var timeZoneAuto = false
    public var region: String?
    public var languages: [String] = []
    public var keyboards: [String] = []
    public var ip: String?
    public var ipCountry: String?
    public var locationServicesOn = false

    // Networks
    public var wifi = WiFi()
    public var savedNetworks: [String] = []
    public var routerIP: String?
    public var neighbours: [Neighbour] = []

    // This Mac
    public var computerName: String?
    public var userName = ""
    public var serial: String?
    public var bluetooth: [String] = []
    public var apps: [String] = []
    public var vpnVisible = false
    /// Names of network connections, VPN profiles included.
    public var connections: [String] = []

    /// What each source answered, word for word.
    public var raw: [RawSource] = []

    public init() {}

    public var routerMAC: String? { neighbours.first { $0.ip == routerIP }?.mac }
    public var otherDevices: [Neighbour] { neighbours.filter { $0.ip != routerIP } }

    public struct RawSource: Sendable, Equatable {
        public var title: String
        /// A command or a file path.
        public var origin: String
        public var output: String
        public init(title: String, origin: String, output: String) {
            self.title = title; self.origin = origin; self.output = output
        }
    }

    /// The country estimate that macOS keeps in a world-readable file.
    public struct SystemCountry: Sendable, Equatable {
        public struct Estimate: Sendable, Equatable {
            public var country: String
            public var date: Date?
            public init(country: String, date: Date? = nil) { self.country = country; self.date = date }
        }
        public var location: Estimate?
        public var cell: Estimate?
        public var wifi: Estimate?
        public var combined: Estimate?
        /// By the IP address macOS had at that time, maybe before the VPN was on.
        public var geoIP: Estimate?
        /// The country before the current one.
        public var previous: Estimate?
        /// What Apple devices nearby answered.
        public var peers: Estimate?
        /// Every country in the file, also the ones that no line above shows.
        public var countries: Set<String> = []
        public init() {}

        /// The content of the file in plain words.
        public func text(_ date: (Date) -> String) -> String {
            let all: [(String, Estimate?)] = [("Wi-Fi routers", wifi), ("Location Services", location), ("Mobile network", cell),
                                              ("Apple devices nearby", peers),
                                              ("IP address", geoIP), ("Final answer", combined), ("Answer before that", previous)]
            return all.map { title, e in
                "\(title): " + (e.map { $0.country + ($0.date.map { " · \(date($0))" } ?? "") } ?? "empty")
            }.joined(separator: "\n")
        }
    }

    public struct WiFi: Sendable, Equatable {
        public struct Network: Sendable, Equatable {
            /// nil: macOS hides the name.
            public var name: String?
            public var channel: String
            public var security: String
            public var signal: Int?
            public init(name: String? = nil, channel: String = "", security: String = "", signal: Int? = nil) {
                self.name = name; self.channel = channel; self.security = security; self.signal = signal
            }
        }
        public var interface: String?
        public var country: String?
        public var current: Network?
        public var nearby: [Network] = []
        public init() {}
    }

    public struct Neighbour: Sendable, Equatable, Hashable {
        public var ip: String
        public var mac: String
        public init(ip: String, mac: String) { self.ip = ip; self.mac = mac }
        /// A made-up address (second bit of the first byte): not in Wi-Fi location databases.
        public var isRandomMAC: Bool { (UInt8(mac.prefix(2), radix: 16) ?? 0) & 2 != 0 }
    }
}

// MARK: - Verdict

extension ExposureReport {
    /// Strongest evidence first: things around the Mac say more than a setting,
    /// and the IP address is what a VPN changes.
    public enum Source: Sendable {
        case location, cell, wifi, system, timeZone, ip
    }

    public struct Vote: Sendable, Equatable {
        public var source: Source
        public var country: String
        public var date: Date?
        public init(source: Source, country: String, date: Date? = nil) {
            self.source = source; self.country = country; self.date = date
        }
    }

    /// How much older than the Wi-Fi answer a saved place may be and still beat it.
    static let staleAfter: TimeInterval = 3600

    /// Every source that names a country, strongest first.
    public var votes: [Vote] {
        var v: [Vote] = []
        func add(_ s: Source, _ c: String?, _ d: Date? = nil) {
            if let c = Self.countryCode(c) { v.append(Vote(source: s, country: c, date: d)) }
        }
        add(.location, system.location?.country, system.location?.date)
        add(.cell, system.cell?.country, system.cell?.date)
        // The live radio value wins over the saved one.
        if Self.countryCode(wifi.country) != nil { add(.wifi, wifi.country, date) }
        else { add(.wifi, system.wifi?.country, system.wifi?.date) }
        // A place saved long before these routers were heard may be one the user has
        // left. Apps can still read it, so it stays in the list, below Wi-Fi.
        if let heard = v.first(where: { $0.source == .wifi })?.date {
            let old = v.filter { $0.source != .wifi && ($0.date.map { heard.timeIntervalSince($0) > Self.staleAfter } ?? false) }
            v = v.filter { !old.contains($0) } + old
        }
        // Only worth a line of its own when it isn't explained by the ones above
        // (macOS also asks nearby Apple devices and looks at the IP address).
        if let c = system.combined, !v.contains(where: { $0.country == Self.countryCode(c.country) }) {
            add(.system, c.country, c.date)
        }
        add(.timeZone, timeZoneCountry)
        add(.ip, ipCountry)
        return v
    }

    /// The country an app would most likely conclude.
    public var verdict: Vote? { votes.first }

    /// Something on the Mac contradicts the country of the IP address.
    public var contradictsIP: Bool {
        guard let ip = Self.countryCode(ipCountry) else { return false }
        return votes.contains { $0.country != ip }
    }

    /// "ru" -> "RU"; nil for anything that isn't a country (X1, XX, T1, 001…).
    public static func countryCode(_ s: String?) -> String? {
        guard let c = s?.uppercased(), c.count == 2, c != "XX", c != "ZZ",
              c.unicodeScalars.allSatisfy({ (65...90).contains($0.value) }) else { return nil }
        return c
    }

    public static func flag(_ code: String) -> String {
        guard let c = countryCode(code) else { return "🏳️" }
        return String(String.UnicodeScalarView(c.unicodeScalars.compactMap { Unicode.Scalar(0x1F1E6 + $0.value - 65) }))
    }

    public static func countryName(_ code: String) -> String {
        Locale(identifier: "en_US").localizedString(forRegionCode: code) ?? code
    }
}

// MARK: - Parsing

/// Stand-ins for the private classes in countryd's archive.
@objc(RBExposureEstimate) private final class ArchivedEstimate: NSObject, NSCoding {
    let country: String?, date: Date?
    init?(coder c: NSCoder) {
        country = c.decodeObject(forKey: "CountryCode") as? String
        date = c.decodeObject(forKey: "Timestamp") as? Date
    }
    func encode(with coder: NSCoder) {}
}

@objc(RBExposureCache) private final class ArchivedCache: NSObject, NSCoding {
    var value = ExposureReport.SystemCountry()
    init?(coder c: NSCoder) {
        var countries: Set<String> = []
        func first(_ key: String) -> ExposureReport.SystemCountry.Estimate? {
            guard c.containsValue(forKey: key) else { return nil }
            let list = c.decodeObject(forKey: key) as? [Any] ?? []
            let all: [ExposureReport.SystemCountry.Estimate] = list.compactMap { $0 as? ArchivedEstimate }
                .compactMap { e in ExposureReport.countryCode(e.country).map { .init(country: $0, date: e.date) } }
            countries.formUnion(all.map(\.country))
            return all.first
        }
        value.location = first("LocalCountryEstimatesLocation")
        let nearbyCells = first("LocalCountryEstimatesNearbyCells")
        value.cell = first("LocalCountryEstimatesServingCell") ?? nearbyCells
        value.wifi = first("LocalCountryEstimatesWiFiAPs")
        value.geoIP = first("LocalCountryEstimatesGeoIP")
        value.combined = first("CombinedEstimate")
        value.previous = first("LastKnownCombinedEstimate")
        value.peers = first("PeerEstimates")
        _ = first("LocalEstimates")                         // only for `countries`
        value.countries = countries
    }
    func encode(with coder: NSCoder) {}
}

public enum ExposureParse {
    /// /private/var/db/com.apple.countryd/countryCodeCache.plist
    public static func countryCache(_ data: Data) -> ExposureReport.SystemCountry? {
        guard let u = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        defer { u.finishDecoding() }
        u.requiresSecureCoding = false
        u.decodingFailurePolicy = .setErrorAndReturn
        u.setClass(ArchivedCache.self, forClassName: "RDCachedData")
        u.setClass(ArchivedEstimate.self, forClassName: "RDEstimate")
        return (u.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? ArchivedCache)?.value
    }

    /// `system_profiler SPAirPortDataType -json`
    public static func airPort(_ data: Data) -> ExposureReport.WiFi {
        var w = ExposureReport.WiFi()
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cards = root["SPAirPortDataType"] as? [[String: Any]] else { return w }
        let all = cards.flatMap { $0["spairport_airport_interfaces"] as? [[String: Any]] ?? [] }
        guard let i = all.first(where: { ($0["_name"] as? String)?.hasPrefix("en") == true }) else { return w }
        w.interface = i["_name"] as? String
        if let c = i["spairport_current_network_information"] as? [String: Any], !c.isEmpty { w.current = network(c) }
        let others = i["spairport_airport_other_local_wireless_networks"] as? [[String: Any]] ?? []
        w.nearby = others.map(network).sorted { ($0.signal ?? -999) > ($1.signal ?? -999) }
        let current = i["spairport_current_network_information"] as? [String: Any]
        w.country = ExposureReport.countryCode(current?["spairport_network_country_code"] as? String)
            ?? ExposureReport.countryCode(i["spairport_wireless_country_code"] as? String)
        return w
    }

    private static func network(_ d: [String: Any]) -> ExposureReport.WiFi.Network {
        let name = d["_name"] as? String
        // Some values come from macOS as "pairport_security_mode_…", without the "s".
        var security = d["spairport_security_mode"] as? String ?? ""
        if let prefix = security.range(of: "security_mode_") { security = String(security[prefix.upperBound...]) }
        security = security == "none" ? "open" : security.replacingOccurrences(of: "_", with: " ")
        let signal = (d["spairport_signal_noise"] as? String)?.split(separator: " ").first.flatMap { Int($0) }
        return .init(name: name == "<redacted>" || name?.isEmpty == true ? nil : name,
                     channel: (d["spairport_network_channel"] as? String) ?? "",
                     security: security.replacingOccurrences(of: "wpa", with: "WPA"), signal: signal)
    }

    /// `networksetup -listallnetworkservices`: a header, then names ("*" marks a disabled one).
    public static func connections(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).dropFirst().map { $0.hasPrefix("*") ? String($0.dropFirst()) : String($0) }
    }

    /// The Wi-Fi answer without the long list of supported channels.
    public static func readableAirPort(_ json: Data) -> String {
        guard var root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              var cards = root["SPAirPortDataType"] as? [[String: Any]] else { return "" }
        for i in cards.indices {
            cards[i]["spairport_airport_interfaces"] = (cards[i]["spairport_airport_interfaces"] as? [[String: Any]])?.map {
                $0.filter { $0.key != "spairport_supported_channels" }
            }
        }
        root["SPAirPortDataType"] = cards
        let d = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return d.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// `system_profiler SPBluetoothDataType -json`: names of the paired devices.
    public static func bluetooth(_ data: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["SPBluetoothDataType"] as? [[String: Any]] else { return [] }
        return items.flatMap { item in
            ["device_connected", "device_not_connected"].flatMap { key in
                (item[key] as? [[String: Any]] ?? []).flatMap { $0.keys }
            }
        }.sorted()
    }

    /// `arp -an`: devices of the local network, without this Mac and multicast.
    public static func arp(_ text: String) -> [ExposureReport.Neighbour] {
        var out: [ExposureReport.Neighbour] = []
        for line in text.split(whereSeparator: \.isNewline) where !line.contains(" permanent") {
            let f = line.split(separator: " ")
            guard f.count >= 4, f[2] == "at", f[1].hasPrefix("("), f[1].hasSuffix(")") else { continue }
            let ip = String(f[1].dropFirst().dropLast())
            let bytes = f[3].split(separator: ":")
            guard bytes.count == 6, bytes.allSatisfy({ UInt8($0, radix: 16) != nil }),
                  let first = Int(ip.prefix { $0 != "." }), first < 224 else { continue }
            let mac = bytes.map { $0.count == 1 ? "0\($0)" : String($0) }.joined(separator: ":").lowercased()
            guard mac != "ff:ff:ff:ff:ff:ff" else { continue }
            let n = ExposureReport.Neighbour(ip: ip, mac: mac)
            if !out.contains(n) { out.append(n) }
        }
        return out
    }

    /// `networksetup -listpreferredwirelessnetworks en0`: a header, then one name per line after a tab.
    public static func savedNetworks(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("\t") }
            .map { String($0.dropFirst()) }.filter { !$0.isEmpty }
    }

    /// The country of a time zone, from /usr/share/zoneinfo/zone.tab. macOS still uses old
    /// names that aren't in it (Asia/Calcutta, Europe/Kiev); `links` is tzdata.zi, where
    /// "L Asia/Kolkata Asia/Calcutta" gives the new name.
    public static func country(ofTimeZone id: String, zoneTab: String, links: String = "") -> String? {
        func find(_ id: Substring) -> String? {
            for line in zoneTab.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
                let f = line.split(separator: "\t")
                if f.count >= 3, f[2] == id { return String(f[0]) }
            }
            return nil
        }
        if let c = find(id[...]) { return c }
        // Names without a slash (EST, CET) aren't places, though some link to one.
        guard id.contains("/") else { return nil }
        for line in links.split(whereSeparator: \.isNewline) where line.hasPrefix("L ") {
            let f = line.split(separator: " ")
            if f.count == 3, f[2] == id { return find(f[1]) }
        }
        return nil
    }

    /// A time zone of the country. zone.tab lists the most populated one first,
    /// except for a few countries that it goes through from one end to the other
    /// (and Ukraine, where it starts with Crimea, which has Moscow time).
    public static func timeZone(ofCountry code: String, zoneTab: String) -> String? {
        let main = ["RU": "Europe/Moscow", "AU": "Australia/Sydney", "BR": "America/Sao_Paulo", "CA": "America/Toronto",
                    "UA": "Europe/Kyiv", "UZ": "Asia/Tashkent"]
        var all: [String] = []
        for line in zoneTab.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let f = line.split(separator: "\t")
            if f.count >= 3, f[0] == code { all.append(String(f[2])) }
        }
        if let m = main[code], all.contains(m) { return m }
        return all.first
    }

    /// AppleEnabledInputSources of com.apple.HIToolbox: layouts, and input methods
    /// (Chinese, Japanese, Korean…), which have a mode instead of a layout name.
    public static func keyboards(_ sources: [[String: Any]]) -> [String] {
        sources.compactMap { s in
            if let name = s["KeyboardLayout Name"] as? String { return name }
            return (s["Input Mode"] as? String)?.replacingOccurrences(of: "com.apple.inputmethod.", with: "")
        }
    }

    /// Cloudflare's /cdn-cgi/trace: the address and country websites see.
    public static func trace(_ text: String) -> (ip: String?, country: String?) {
        var d: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let p = line.split(separator: "=", maxSplits: 1)
            if p.count == 2 { d[String(p[0])] = String(p[1]) }
        }
        return (d["ip"], ExposureReport.countryCode(d["loc"]))
    }
}
