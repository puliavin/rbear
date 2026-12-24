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
            r.connections = old.connections; r.raw = old.raw
            r.neighbours = old.neighbours; r.date = old.date; r.complete = old.complete
        }
        report = r

        let profiler = "/usr/sbin/system_profiler"
        async let air = Proc.run(profiler, ["SPAirPortDataType", "-json"], timeout: 30)
        async let blue = Proc.run(profiler, ["SPBluetoothDataType", "-json"], timeout: 30)
        async let arp = Proc.run("/usr/sbin/arp", ["-an"], timeout: 10)
        async let services = Proc.run("/usr/sbin/networksetup", ["-listallnetworkservices"], timeout: 10)
        // A command that failed or timed out says nothing: keep what was known.
        let (airOut, blueOut, arpOut, servicesOut) = await (air, blue, arp, services)
        if servicesOut.ok { r.connections = ExposureParse.connections(servicesOut.stdout) }
        func answer(_ p: Proc.Result, _ text: String? = nil) -> String {
            guard p.ok else { return "The command failed. The tab shows the last known data." }
            let t = (text ?? p.stdout).trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? "(empty answer)" : t
        }
        r.raw = [
            .init(title: "Country file", origin: RB.countryFile,
                  output: FileManager.default.isReadableFile(atPath: RB.countryFile) ? r.system.text(Fmt.dateTime) : "(no file)"),
            .init(title: "Wi-Fi", origin: "system_profiler SPAirPortDataType -json",
                  output: answer(airOut, ExposureParse.readableAirPort(Data(airOut.stdout.utf8)))),
        ]
        if airOut.ok { r.wifi = ExposureParse.airPort(Data(airOut.stdout.utf8)) }
        if blueOut.ok { r.bluetooth = ExposureParse.bluetooth(Data(blueOut.stdout.utf8)) }
        if arpOut.ok { r.neighbours = ExposureParse.arp(arpOut.stdout) }
        if let i = r.wifi.interface {
            let saved = await Proc.run("/usr/sbin/networksetup", ["-listpreferredwirelessnetworks", i], timeout: 10)
            if saved.ok { r.savedNetworks = ExposureParse.savedNetworks(saved.stdout) }
            r.raw.append(.init(title: "Saved Wi-Fi networks", origin: "networksetup -listpreferredwirelessnetworks \(i)", output: answer(saved)))
        }
        r.raw += [
            .init(title: "Network connections", origin: "networksetup -listallnetworkservices", output: answer(servicesOut)),
            .init(title: "Local network", origin: "arp -an", output: answer(arpOut)),
            .init(title: "Time zone", origin: "/etc/localtime",
                  output: (try? FileManager.default.destinationOfSymbolicLink(atPath: "/etc/localtime")) ?? r.timeZone),
            .init(title: "Bluetooth", origin: "system_profiler SPBluetoothDataType -json", output: answer(blueOut)),
        ]
        if airOut.ok { r.date = Date() }
        r.complete = true
        report = r
        scannedKey = key
    }

    // MARK: Cleaning

    /// Waits for a running scan, which may have read the old data, then reads again.
    private func rescan(_ model: AppModel) async {
        while scanning { try? await Task.sleep(nanoseconds: 100_000_000) }
        await scan(model)
    }

    /// Removes networks from the saved list. Returns the ones that are still there.
    func forget(_ names: Set<String>, _ model: AppModel) async throws -> [String] {
        guard let i = report?.wifi.interface, !names.isEmpty else { return [] }
        let commands = names.sorted().map {
            "/usr/sbin/networksetup -removepreferredwirelessnetwork \(Helper.shellQuote(i)) \(Helper.shellQuote($0))"
        }
        // One refusal must not hide the others: the list read afterwards shows what is left.
        try await Helper.runAsAdmin(commands.joined(separator: "; ") + "; true")
        await rescan(model)
        return (report?.savedNetworks ?? []).filter(names.contains)
    }

    /// Deletes the country file. Returns the country macOS has already written again, if any.
    func clearCountryFile(_ model: AppModel) async throws -> String? {
        try await Helper.runAsAdmin("/bin/rm -f \(Helper.shellQuote(RB.countryFile)) && { /usr/bin/killall countryd >/dev/null 2>&1 || true; }")
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        await rescan(model)
        let s = report?.system
        return (s?.combined ?? s?.wifi)?.country
    }

#if DEBUG
    func debugInject(_ r: ExposureReport?) { report = r }
#endif

    /// Changes when a new scan may give another answer.
    static func key(_ m: AppModel) -> String {
        let p = m.status?.place
        return "\(m.isConnected) \(m.status?.publicIP ?? "") \(p?.wifiOff ?? false) \(p?.fileClean ?? false) \(p?.timeZone ?? "") \(p?.locationOff ?? false) \(m.status?.placeRestoring ?? false)"
    }

    // MARK: Sources

    private nonisolated static func quick() -> ExposureReport {
        var r = ExposureReport()
        if let d = FileManager.default.contents(atPath: RB.countryFile) {
            r.system = ExposureParse.countryCache(d) ?? .init()
        }
        NSTimeZone.resetSystemTimeZone()
        r.timeZone = TimeZone.current.identifier
        if let tab = try? String(contentsOfFile: RB.zoneTabFile, encoding: .utf8) {
            let links = (try? String(contentsOfFile: RB.zoneLinksFile, encoding: .utf8)) ?? ""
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
