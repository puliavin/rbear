import AppKit
import RBearCore

/// Asks before locking: the lock changes system settings, so the user sees all of them first.
@MainActor
enum LockDialog {
    static func text(country: String?, zone: String?, cable: Bool) -> String {
        let place = country.map { "your server (\(ExposureReport.countryName($0)))" } ?? "your server"
        var t = """
        While the lock is closed:

        ✓  Wi-Fi is off
        ✓  Location Services are off (Find My can't find this Mac)
        ✓  The time zone matches \(place)\(zone.map { ": \($0)" } ?? "")
        ✓  The country saved by macOS is deleted
        ✓  The local network is blocked (printers, AirDrop)

        rbear saves your current settings first and puts them back when you open the lock.
        """
        if !cable { t += "\n\n⚠️ No cable is connected. You will have no internet until you plug one in." }
        return t
    }

    static func confirm(serverIP: String?) -> Bool {
        // The last scan may be from before the VPN was on, or from another server.
        let r = ExposureStore.shared.report.flatMap { $0.ip != nil && $0.ip == serverIP ? $0 : nil }
        var zone: String?
        if let c = r?.ipCountry, let tab = try? String(contentsOfFile: RB.zoneTabFile, encoding: .utf8) {
            zone = r?.timeZoneCountry == c ? r?.timeZone : ExposureParse.timeZone(ofCountry: c, zoneTab: tab)
        }
        let a = NSAlert()
        a.messageText = "Lock the VPN on?"
        a.informativeText = text(country: r?.ipCountry, zone: zone, cable: Links.wiredInterface() != nil)
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Cancel")
        StatusBarController.shared?.closePopover()
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal() == .alertFirstButtonReturn
    }
}
