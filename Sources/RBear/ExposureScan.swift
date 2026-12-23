import Foundation
import CoreLocation
import IOKit
import SystemConfiguration
import RBearCore

/// Reads what any other app could read. Uses no root and no special permission
/// on purpose: whatever shows up here is open to every app that isn't sandboxed.
/// Nothing is stored or sent; the only request asks Cloudflare which country it sees.
@MainActor
final class ExposureStore: ObservableObject {
    static let shared = ExposureStore()

    @Published private(set) var report: ExposureReport?
    @Published private(set) var scanning = false
    private var scannedKey = ""

    /// Scans again when the last result is older than a minute or the VPN state changed.
    func scanIfNeeded(_ model: AppModel) async {
        if let r = report, r.complete, scannedKey == Self.key(model), Date().timeIntervalSince(r.date) < 60 { return }
        await scan(model)
    }

    func scan(_ model: AppModel) async {
#if DEBUG
        if model.debugFrozen { return }
#endif
        if scanning { return }
        scanning = true
        // Its own task: closing the menu or a VPN change cancels the caller, and a
        // cancelled scan would be saved with empty lists and no IP address.
        await Task {
            defer { scanning = false }
            // The VPN state changed during the scan: the result is old already, read again.
            for _ in 0..<3 {
                await scanOnce(model)
                if scannedKey == Self.key(model) { break }
            }
        }.value
    }

    private func scanOnce(_ model: AppModel) async {
        let key = Self.key(model)

        async let ipInfo = Self.askIPCountry()
        var r = await Task.detached(priority: .userInitiated) { Self.quick() }.value
        let seen = await ipInfo
        r.ip = seen.ip; r.ipCountry = seen.country
        // The slow part keeps its previous values until it is read again.
        if let old = report {
            r.wifi = old.wifi; r.bluetooth = old.bluetooth; r.savedNetworks = old.savedNetworks
            r.neighbours = old.neighbours; r.date = old.date; r.complete = old.complete
        }
        report = r

        let profiler = "/usr/sbin/system_profiler"
        async let air = Proc.run(profiler, ["SPAirPortDataType", "-json"], timeout: 30)
        async let blue = Proc.run(profiler, ["SPBluetoothDataType", "-json"], timeout: 30)
        async let arp = Proc.run("/usr/sbin/arp", ["-an"], timeout: 10)
        // A command that failed or timed out says nothing: keep what was known.
        let (airOut, blueOut, arpOut) = await (air, blue, arp)
        if airOut.ok { r.wifi = ExposureParse.airPort(Data(airOut.stdout.utf8)) }
        if blueOut.ok { r.bluetooth = ExposureParse.bluetooth(Data(blueOut.stdout.utf8)) }
        if arpOut.ok { r.neighbours = ExposureParse.arp(arpOut.stdout) }
        if let i = r.wifi.interface {
            let saved = await Proc.run("/usr/sbin/networksetup", ["-listpreferredwirelessnetworks", i], timeout: 10)
            if saved.ok { r.savedNetworks = ExposureParse.savedNetworks(saved.stdout) }
        }
        if airOut.ok { r.date = Date() }
        r.complete = true
        report = r
        scannedKey = key
    }

#if DEBUG
    func debugInject(_ r: ExposureReport?) { report = r }
#endif

    private static func key(_ m: AppModel) -> String { "\(m.isConnected) \(m.status?.publicIP ?? "")" }

    // MARK: Sources

    nonisolated static let countryFile = "/private/var/db/com.apple.countryd/countryCodeCache.plist"

    private nonisolated static func quick() -> ExposureReport {
        var r = ExposureReport()
        if let d = FileManager.default.contents(atPath: countryFile) {
            r.system = ExposureParse.countryCache(d) ?? .init()
        }
        NSTimeZone.resetSystemTimeZone()
        r.timeZone = TimeZone.current.identifier
        if let tab = try? String(contentsOfFile: "/usr/share/zoneinfo/zone.tab", encoding: .utf8) {
            let links = (try? String(contentsOfFile: "/usr/share/zoneinfo/tzdata.zi", encoding: .utf8)) ?? ""
            r.timeZoneCountry = ExposureParse.country(ofTimeZone: r.timeZone, zoneTab: tab, links: links)
        }
        let auto = NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.timezone.auto.plist")
        r.timeZoneAuto = (auto?["Active"] as? NSNumber)?.boolValue ?? false
        r.region = Locale.current.region?.identifier
        r.languages = Locale.preferredLanguages
        let sources = UserDefaults(suiteName: "com.apple.HIToolbox")?.array(forKey: "AppleEnabledInputSources") as? [[String: Any]]
        r.keyboards = ExposureParse.keyboards(sources ?? [])
        r.locationServicesOn = CLLocationManager.locationServicesEnabled()

        if let store = SCDynamicStoreCreate(nil, "rbear" as CFString, nil, nil),
           let v4 = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any] {
            r.routerIP = v4["Router"] as? String
        }
        r.computerName = SCDynamicStoreCopyComputerName(nil, nil) as String?
        r.userName = NSFullUserName()
        let mac = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        if mac != 0 {
            r.serial = IORegistryEntryCreateCFProperty(mac, "IOPlatformSerialNumber" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
            IOObjectRelease(mac)
        }
        r.apps = ((try? FileManager.default.contentsOfDirectory(atPath: "/Applications")) ?? [])
            .filter { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }.sorted()
        r.vpnVisible = if_nametoindex(RB.tunDevice) != 0
        return r
    }

    /// Goes the same way as any other app: through the tunnel while the VPN is on.
    private nonisolated static func askIPCountry() async -> (ip: String?, country: String?) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 6
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, _) = try? await session.data(from: URL(string: "https://1.1.1.1/cdn-cgi/trace")!) else { return (nil, nil) }
        return ExposureParse.trace(String(decoding: data, as: UTF8.self))
    }
}
