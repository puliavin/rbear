import Foundation
import SystemConfiguration

/// Which network interfaces are Wi-Fi, and whether there is a wired one that leads out.
public enum Links {
    public static func wifiInterfaces() -> [String] {
        (SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? [])
            .filter { SCNetworkInterfaceGetInterfaceType($0) == kSCNetworkInterfaceTypeIEEE80211 }
            .compactMap { SCNetworkInterfaceGetBSDName($0) as String? }
    }

    /// A cable (or a phone over USB) that has an address and a router.
    public static func wiredInterface() -> String? {
        let wifi = Set(wifiInterfaces())
        guard let store = SCDynamicStoreCreate(nil, "rbear" as CFString, nil, nil),
              let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/[^/]+/IPv4" as CFString) as? [String] else { return nil }
        return keys.compactMap { key -> String? in
            guard let d = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                  let i = d["InterfaceName"] as? String, i.hasPrefix("en"), !wifi.contains(i), d["Router"] is String else { return nil }
            return i
        }.min()
    }
}
