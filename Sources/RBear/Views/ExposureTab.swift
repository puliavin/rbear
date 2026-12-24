import SwiftUI
import RBearCore

extension ExposureReport.Source {
    var title: String {
        switch self {
        case .location: return "Location Services"
        case .cell: return "Mobile network"
        case .wifi: return "Wi-Fi routers around you"
        case .system: return "macOS country estimate"
        case .timeZone: return "Time zone"
        case .ip: return "IP address"
        }
    }
    var symbol: String {
        switch self {
        case .location: return "location.fill"
        case .cell: return "antenna.radiowaves.left.and.right"
        case .wifi: return "wifi"
        case .system: return "apple.logo"
        case .timeZone: return "clock.fill"
        case .ip: return "globe"
        }
    }
    /// Why this source names a country.
    var why: String {
        switch self {
        case .location: return "macOS worked out your position and saved the country."
        case .cell: return "The mobile network says which country it belongs to."
        case .wifi: return "Many routers broadcast their country code. Your Mac hears them, and a VPN doesn't change that. macOS gives apps one country for all routers, not one for each."
        case .system: return "macOS combined its own data: answers from Apple devices nearby, or the IP address you had earlier."
        case .timeZone: return "Taken from the clock settings of your Mac."
        case .ip: return "This is what a VPN changes. Without a VPN it shows your real country."
        }
    }
    /// Websites can read these too; the rest needs an app on the Mac.
    var openToWebsites: Bool { self == .timeZone || self == .ip }
}

/// What other apps on this Mac can learn about the user, and which country it adds up to.
struct ExposureTab: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var store = ExposureStore.shared
    @Environment(\.uiVisible) private var visible
    @State private var selected: Set<String> = []
    @State private var opened: Set<String> = ["Country file"]
    @State private var confirmForget = false
    @State private var cleaning = false
    @State private var forgetNote: String?
    @State private var countryNote: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let r = store.report {
                    lockCard
                    verdictCard(r)
                    rawCard(r)
                    tipsCard(r)
                    routersCard(r)
                    localNetworkCard(r)
                    savedCard(r)
                    macCard(r)
                    Text("rbear reads all this the way any normal app can: without your password and without asking for permission. App Store apps are more limited. The list stays on your Mac; to learn the country of your IP address, rbear asks Cloudflare.")
                        .font(.r(12)).foregroundStyle(BP.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 6)
                } else {
                    EmptyHint(symbol: "eye", text: "Looking at what other apps can see…")
                }
            }
            .padding(20)
        }
        .task(id: "\(visible) \(ExposureStore.key(model))") {
            if visible { await store.scanIfNeeded(model) }
        }
    }

    private func name(_ c: String) -> String { ExposureReport.countryName(c) }

    // MARK: Lock

    /// What the lock takes care of, and whether macOS went along.
    @ViewBuilder private var lockCard: some View {
        if model.isLocked, let p = model.status?.place {
            let ip = p.country.map(name) ?? "your server"
            Card("The lock hides your place", symbol: "lock.fill", tint: p.allGood ? BP.forest : BP.honey) {
                Text(p.problem ?? (p.allGood ? "Everything the lock looks after matches \(ip)."
                                   : p.working ? "Checking the country of your server…"
                                   : "Something doesn't match \(ip) yet. rbear tries again every minute."))
                    .font(.r(13)).foregroundStyle(BP.ink2).fixedSize(horizontal: false, vertical: true)
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 8) {
                    check("Wi-Fi is off", p.wifiOff)
                    check("Location Services are off", p.locationOff)
                    check("Time zone: \(p.timeZone)", p.timeZoneFits)
                    check("Automatic time zone is off", p.autoZoneOff)
                    check("No other country saved by macOS", p.fileClean)
                }
                if !p.locationOff, !p.working {
                    Button("Open Location Services settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!)
                    }
                    .buttonStyle(SoftButtonStyle(tint: BP.ink))
                }
                Text("Your own settings are saved. They come back when you open the lock.").font(.r(12)).foregroundStyle(BP.ink2)
            }
        } else {
            Card("Hide your place with the lock", symbol: "lock.open.fill", tint: BP.bark) {
                Text((model.isLocked ? "This lock was closed by an older version of rbear. Open it and close it again. " : "")
                     + "Connect the VPN and close the lock. rbear then turns off Wi-Fi and Location Services, sets the time zone of your server and deletes the country saved by macOS. You need a cable for the internet.")
                    .font(.r(13)).foregroundStyle(BP.ink2).fixedSize(horizontal: false, vertical: true)
                if let left = model.status?.placeNotRestored {
                    Text(AppModel.notRestored(left)).font(.r(13, .medium)).foregroundStyle(BP.honeyInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func check(_ title: String, _ ok: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill").foregroundStyle(ok ? BP.forest : BP.honey)
            Text(title).font(.r(13))
        }
    }

    // MARK: Verdict

    private func verdictCard(_ r: ExposureReport) -> some View {
        Card("Your country, as apps see it", symbol: "eye.fill", tint: BP.peach,
             trailing: AnyView(
                Button { Task { await store.scan(model) } } label: {
                    HStack(spacing: 8) {
                        if store.scanning { Spinner(tint: BP.onHoney) }
                        Text(store.scanning ? "Checking…" : "Check again")
                    }
                }
                .buttonStyle(PillButtonStyle(kind: .honey, height: 34))
                .disabled(store.scanning))) {
            if let v = r.verdict {
                HStack(spacing: 16) {
                    Text(ExposureReport.flag(v.country)).font(.system(size: 52))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name(v.country)).font(.r(22, .semibold))
                            .foregroundStyle(r.contradictsIP ? BP.berryInk : BP.ink)
                        Text(summary(r, v)).font(.r(13)).foregroundStyle(BP.ink2).lineSpacing(1.5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text("Where this comes from").font(.r(13, .medium)).foregroundStyle(BP.ink2).padding(.top, 2)
                VStack(spacing: 2) {
                    ForEach(Array(r.votes.enumerated()), id: \.offset) { i, vote in
                        voteRow(i, vote, r, decides: i == 0)
                    }
                }
                Text("The strongest source is at the top, and rbear takes its answer. Signals from around your Mac count more than settings, and settings count more than the IP address. A saved place more than an hour older than the Wi-Fi answer counts less than Wi-Fi. Every app decides in its own way, so this is an estimate. One wrong router nearby can also give a wrong country.")
                    .font(.r(12)).foregroundStyle(BP.ink2).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("No source names a country right now.").font(.r(13)).foregroundStyle(BP.ink2)
            }
            hints(r)
        }
    }

    private func summary(_ r: ExposureReport, _ v: ExposureReport.Vote) -> String {
        let from = "The strongest source is: \(v.source.title)."
        guard let ip = r.ipCountry else { return from + " The country of your IP address is unknown right now." }
        if v.country != ip {
            return from + " Your IP address says \(name(ip)), so an app can notice the difference."
        }
        if r.contradictsIP { return from + " But the sources below don't agree with each other." }
        return from + (r.votes.count > 1 ? " It matches your IP address." : "")
    }

    private func voteRow(_ i: Int, _ v: ExposureReport.Vote, _ r: ExposureReport, decides: Bool) -> some View {
        SoftRow(index: i) {
            Image(systemName: v.source.symbol).font(.system(size: 13)).foregroundStyle(BP.ink3).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(v.source.title).font(.r(13, .medium))
                    if decides { tag("decides", BP.honey, BP.honeyInk) }
                    tag(v.source.openToWebsites ? "apps and websites" : "apps", BP.sky, BP.skyInk)
                }
                Text(v.source.why).font(.r(12)).foregroundStyle(BP.ink2).fixedSize(horizontal: false, vertical: true)
                sourceText(origin(v, r))
            }
            Spacer(minLength: 8)
            Text("\(ExposureReport.flag(v.country)) \(name(v.country))").font(.r(13, .medium))
                .foregroundStyle(r.ipCountry != nil && v.country != r.ipCountry ? BP.berryInk : BP.ink)
        }
    }

    private func origin(_ v: ExposureReport.Vote, _ r: ExposureReport) -> String {
        let when = v.date.map { " · \(Fmt.dateTime($0))" } ?? ""
        switch v.source {
        case .wifi where r.wifi.country != nil: return "command: system_profiler SPAirPortDataType" + when
        case .location, .cell, .wifi, .system: return "file: " + RB.countryFile + when
        case .timeZone: return r.timeZone
        case .ip: return r.ip ?? ""
        }
    }

    /// Weak signs: they say something about the person, not where the Mac is now.
    @ViewBuilder private func hints(_ r: ExposureReport) -> some View {
        let en = Locale(identifier: "en_US")
        let langs = r.languages.map { en.localizedString(forIdentifier: $0) ?? $0 }
        Text("Small hints (they don't decide)").font(.r(13, .medium)).foregroundStyle(BP.ink2).padding(.top, 2)
        VStack(spacing: 2) {
            if let p = r.system.previous {
                row(0, "Country before this one", "\(ExposureReport.flag(p.country)) \(name(p.country))",
                    "macOS keeps it in the same country file" + (p.date.map { " · \(Fmt.dateTime($0))" } ?? ""))
            }
            if let g = r.system.geoIP {
                row(1, "Country of an earlier IP address", "\(ExposureReport.flag(g.country)) \(name(g.country))",
                    "macOS keeps it in the same country file" + (g.date.map { " · \(Fmt.dateTime($0))" } ?? ""))
            }
            row(2, "Languages", langs.joined(separator: ", "), "Apps and websites can read this")
            row(3, "Region setting", r.region.map(name) ?? "—", "System Settings → General → Language & Region")
            row(4, "Keyboards", r.keyboards.isEmpty ? "—" : r.keyboards.joined(separator: ", "), "Settings of com.apple.HIToolbox")
        }
    }

    // MARK: Advice

    private func tipsCard(_ r: ExposureReport) -> some View {
        Card("What you can do", symbol: "lightbulb.fill", tint: BP.honey) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(tips(r), id: \.self) { t in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: "pawprint.fill").font(.system(size: 10)).foregroundStyle(BP.honey)
                        Text(t).font(.r(13)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func tips(_ r: ExposureReport) -> [String] {
        var t: [String] = []
        let ip = r.ipCountry
        if let w = r.votes.first(where: { $0.source == .wifi }), let ip, w.country != ip {
            t.append("Turn Wi-Fi off and use a cable to your own travel router. Then your Mac doesn't hear the routers around you. macOS may remember the old country for a while, so check again here.")
        }
        if let z = r.timeZoneCountry, let ip, z != ip {
            t.append("Set the time zone to match your VPN server (\(name(ip))): System Settings → General → Date & Time.")
        }
        if r.timeZoneAuto {
            t.append("Turn off the automatic time zone, so macOS can't change it to your real one.")
        }
        if r.locationServicesOn {
            t.append("Turn off Location Services, or check which apps may use them: System Settings → Privacy & Security.")
        }
        if !r.savedNetworks.isEmpty {
            t.append("Delete old Wi-Fi networks you don't need: tick them in the list below. Names of hotels and cafés show where you have been.")
        }
        t.append("Use apps you don't trust in the browser, or in a virtual machine. A website can't read routers, files or serial numbers.")
        return t
    }

    // MARK: Networks

    private func routersCard(_ r: ExposureReport) -> some View {
        let list = (r.wifi.current.map { [($0, true)] } ?? []) + r.wifi.nearby.map { ($0, false) }
        let hidden = !list.contains { $0.0.name != nil }
        return Card("Routers around you", symbol: "wifi", tint: BP.sky,
                    trailing: AnyView(Text(r.complete ? "found: \(list.count)" : "").font(.r(13)).foregroundStyle(BP.ink2))) {
            Text(r.locationServicesOn
                 ? "Location Services are on. An app you allow to use them also gets router names and addresses, and can find you to within tens of metres."
                 : "macOS hides router names and addresses from every app without Location Services, and that includes rbear. This is good: without them an app can't look up your exact place. It still gets the country code and this list:")
                .font(.r(13)).foregroundStyle(BP.ink2).fixedSize(horizontal: false, vertical: true)
            if list.isEmpty {
                Text(r.complete ? "No routers found, or Wi-Fi is off." : "Looking for routers…").font(.r(13)).foregroundStyle(BP.ink2)
            } else {
                VStack(spacing: 2) {
                    ForEach(Array(list.enumerated()), id: \.offset) { i, item in
                        let (n, mine) = item
                        SoftRow(index: i) {
                            Image(systemName: n.name == nil ? "eye.slash" : "eye.fill").font(.system(size: 12))
                                .foregroundStyle(n.name == nil ? BP.forest : BP.berry).frame(width: 20)
                            Text(n.name ?? "hidden by macOS").font(.r(13)).foregroundStyle(n.name == nil ? BP.ink2 : BP.ink)
                            if mine { tag("yours", BP.forest, BP.forestInk) }
                            Spacer(minLength: 8)
                            Text(n.security).font(.r(12)).foregroundStyle(BP.ink2).lineLimit(1)
                                .frame(width: 140, alignment: .leading)
                            Text("ch. \(n.channel)").font(.r(12)).foregroundStyle(BP.ink2).lineLimit(1)
                                .frame(width: 150, alignment: .leading)
                            Text(n.signal.map { "\($0) dBm" } ?? "—").font(.r(12)).monospacedDigit().foregroundStyle(BP.ink2)
                                .frame(width: 64, alignment: .trailing)
                        }
                    }
                }
            }
            sourceText("command: system_profiler SPAirPortDataType" + (hidden ? "" : " · names are visible"))
        }
    }

    private func localNetworkCard(_ r: ExposureReport) -> some View {
        Card("Local network", symbol: "point.3.connected.trianglepath.dotted", tint: BP.teal) {
            Text(r.neighbours.isEmpty
                 ? "macOS didn't show rbear the hardware addresses of your router and other devices. Apps you allow to use the local network, and tools you run in Terminal, may still see them: System Settings → Privacy & Security → Local Network."
                 : "The hardware address of your router can sometimes be matched with public Wi-Fi maps, and that gives your address. The kill switch can't hide it, because macOS already knows it.")
                .font(.r(13)).foregroundStyle(BP.ink2).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 2) {
                row(0, "Your router", "\(r.routerIP ?? "—")  ·  \(r.routerMAC ?? (r.complete ? "address hidden" : "…"))",
                    r.neighbours.first { $0.ip == r.routerIP }?.isRandomMAC == true
                        ? "This address is made up by the router, so it is hard to find on a map" : "arp -an")
                ForEach(Array(r.otherDevices.enumerated()), id: \.element) { i, d in
                    row(i + 1, "Another device", "\(d.ip)  ·  \(d.mac)", nil)
                }
            }
        }
    }

    private func savedCard(_ r: ExposureReport) -> some View {
        let names = r.savedNetworks
        return Card("Wi-Fi networks you used before", symbol: "clock.arrow.circlepath", tint: BP.lavender,
             trailing: AnyView(Text(r.complete ? "saved: \(names.count)" : "").font(.r(13)).foregroundStyle(BP.ink2))) {
            Text("Any app can read these names. They can show where you live, work and travel. Tick the ones you don't need and delete them here.")
                .font(.r(13)).foregroundStyle(BP.ink2).fixedSize(horizontal: false, vertical: true)
            if names.isEmpty {
                Text(r.complete ? "No saved networks." : "Reading…").font(.r(13)).foregroundStyle(BP.ink2)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 6) {
                    ForEach(Array(names.enumerated()), id: \.offset) { _, n in
                        Toggle(isOn: Binding(get: { selected.contains(n) },
                                             set: { if $0 { selected.insert(n) } else { selected.remove(n) } })) {
                            Text(n).font(.r(13)).lineLimit(1)
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                HStack(spacing: 10) {
                    Button(cleaning ? "Working…" : "Delete selected (\(picked(r).count))") { confirmForget = true }
                        .buttonStyle(PillButtonStyle(kind: .berry, height: 34))
                        .disabled(picked(r).isEmpty || cleaning)
                    Button(picked(r).count == Set(names).count ? "Select none" : "Select all") {
                        selected = picked(r).count == Set(names).count ? [] : Set(names)
                    }
                    .buttonStyle(SoftButtonStyle(tint: BP.ink)).disabled(cleaning)
                }
                Text("Keep the network you use now: macOS hides its name from apps, so rbear can't mark it for you.")
                    .font(.r(12)).foregroundStyle(BP.ink2)
            }
            if let n = forgetNote { Text(n).font(.r(13, .medium)).foregroundStyle(BP.honeyInk) }
            sourceText("command: networksetup -listpreferredwirelessnetworks \(r.wifi.interface ?? "en0")")
        }
        .confirmationDialog("Delete \(picked(r).count) saved Wi-Fi networks?", isPresented: $confirmForget) {
            Button("Delete", role: .destructive) { forget(picked(r)) }
        } message: {
            Text("Your Mac won't join them by itself any more, and you will need their passwords to connect again. With iCloud Keychain on, they may disappear from your other devices too.")
        }
    }

    /// Ticked networks that are still in the list.
    private func picked(_ r: ExposureReport) -> Set<String> { selected.intersection(r.savedNetworks) }

    private func forget(_ names: Set<String>) {
        cleaning = true; forgetNote = nil
        Task {
            defer { cleaning = false }
            do {
                let left = try await store.forget(names, model)
                selected = []
                forgetNote = left.isEmpty ? "Deleted." : "macOS kept: \(left.joined(separator: ", "))"
            } catch Helper.Failure.cancelled {
            } catch { forgetNote = "Couldn't delete: \(error.localizedDescription)" }
        }
    }

    private func clearCountry() {
        cleaning = true; countryNote = nil
        Task {
            defer { cleaning = false }
            do {
                if let c = try await store.clearCountryFile(model) {
                    let wifi = store.report?.wifi
                    let hears = wifi?.current != nil || wifi?.nearby.isEmpty == false
                    countryNote = "Deleted, but macOS wrote \(name(c)) again."
                        + (hears ? " To stop that, turn Wi-Fi off first." : " Wi-Fi is off, so it comes from another source, such as your IP address.")
                } else {
                    countryNote = "Deleted. macOS will write it again when it hears routers with a country code."
                }
            } catch Helper.Failure.cancelled {
            } catch { countryNote = "Couldn't delete: \(error.localizedDescription)" }
        }
    }

    // MARK: Sources, word for word

    private func rawCard(_ r: ExposureReport) -> some View {
        Card("Files and commands", symbol: "doc.text.magnifyingglass", tint: BP.sky) {
            Text("This is where the data comes from. Click a line to see what it tells any app.")
                .font(.r(13)).foregroundStyle(BP.ink2)
            VStack(spacing: 2) {
                ForEach(Array(r.raw.enumerated()), id: \.element.title) { i, s in rawRow(i, s) }
            }
            HStack(spacing: 12) {
                Button(cleaning ? "Working…" : "Delete the country file") { clearCountry() }
                    .buttonStyle(PillButtonStyle(kind: .calm, height: 34)).disabled(cleaning)
                Text("Also removes the country before this one. macOS makes a new file when it hears routers. Asks for your Mac password.")
                    .font(.r(12)).foregroundStyle(BP.ink2).fixedSize(horizontal: false, vertical: true)
            }
            if let n = countryNote { Text(n).font(.r(13, .medium)).foregroundStyle(BP.honeyInk) }
        }
    }

    private func rawRow(_ i: Int, _ s: ExposureReport.RawSource) -> some View {
        let open = opened.contains(s.title)
        return VStack(alignment: .leading, spacing: 0) {
            Button { if open { opened.remove(s.title) } else { opened.insert(s.title) } } label: {
                SoftRow(index: i) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(BP.ink3).frame(width: 14)
                    Text(s.title).font(.r(13, .medium))
                    Spacer(minLength: 8)
                    Text(s.origin).font(.system(size: 11, design: .monospaced)).foregroundStyle(BP.ink2)
                        .lineLimit(1).truncationMode(.middle)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                ScrollView {
                    Text(s.output).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
                .frame(maxHeight: 260).fixedSize(horizontal: false, vertical: s.output.count < 600)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(BP.well.opacity(0.6)))
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: This Mac

    private func macCard(_ r: ExposureReport) -> some View {
        Card("This Mac", symbol: "laptopcomputer", tint: BP.bark) {
            Text("These don't show a place, but they tell apps that it is you, whatever country your IP address shows.")
                .font(.r(13)).foregroundStyle(BP.ink2).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 2) {
                row(0, "Your name", r.userName.nonEmpty ?? "—", "The name of your macOS account")
                row(1, "Computer name", r.computerName ?? "—", "System Settings → General → Sharing")
                row(2, "Serial number", r.serial ?? "hidden", "ioreg · it never changes, even after a reinstall")
                row(3, "Bluetooth devices", r.bluetooth.isEmpty ? (r.complete ? "none" : "…") : r.bluetooth.joined(separator: ", "),
                    "system_profiler SPBluetoothDataType")
                row(4, "Installed apps", "\(r.apps.count)", r.apps.joined(separator: ", "))
                row(5, "VPN", r.vpnVisible ? "apps can see it is on" : "off", "Network interface \(RB.tunDevice)")
                row(6, "Network and VPN names", r.connections.isEmpty ? "—" : r.connections.joined(separator: ", "),
                    "A name with a country in it is a hint. Rename it in System Settings → Network or in the VPN app")
            }
        }
    }

    // MARK: Pieces

    private func row(_ i: Int, _ title: String, _ value: String, _ note: String?) -> some View {
        SoftRow(index: i) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.r(13))
                if let note { Text(note).font(.r(11)).foregroundStyle(BP.ink2).lineLimit(2) }
            }
            Spacer(minLength: 12)
            Text(value).font(.r(13, .medium)).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }

    private func tag(_ text: String, _ tint: Color, _ ink: Color) -> some View {
        Text(text).font(.r(11, .medium)).foregroundStyle(ink)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.16)))
    }

    private func sourceText(_ s: String) -> some View {
        Text(s).font(.system(size: 11, design: .monospaced)).foregroundStyle(BP.ink3)
            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
    }
}

/// Popover row: the country of the IP address next to the one apps can work out. Opens the Exposure tab.
struct ExposureRow: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var store = ExposureStore.shared
    @Environment(\.uiVisible) private var visible
    @State private var hover = false

    var body: some View {
        let r = store.report
        let bad = r?.contradictsIP ?? false
        Button { Dashboard.open(tab: .exposure) } label: {
            HStack(spacing: 8) {
                side(model.isConnected ? "VPN" : "Your IP", r?.ipCountry, loading: r == nil, ink: BP.ink)
                Image(systemName: bad ? "exclamationmark.triangle.fill" : "equal")
                    .font(.system(size: 12, weight: .bold)).foregroundStyle(bad ? BP.berry : BP.forest)
                    .opacity(r?.ipCountry == nil ? 0 : 1)
                side("Apps see", r?.verdict?.country, loading: r == nil, ink: bad ? BP.berryInk : BP.ink)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(BP.ink3)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(bad ? BP.berry.opacity(hover ? 0.18 : 0.11) : BP.well.opacity(hover ? 1 : 0.7)))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .animation(Motion.soft, value: hover)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(hint(r))
        .task(id: "\(visible) \(ExposureStore.key(model))") {
            if visible { await store.scanIfNeeded(model) }
        }
    }

    private func side(_ label: String, _ country: String?, loading: Bool, ink: Color) -> some View {
        HStack(spacing: 8) {
            Text(country.map(ExposureReport.flag) ?? "🏳️").font(.system(size: 28)).opacity(country == nil ? 0.4 : 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.r(11)).foregroundStyle(BP.ink2)
                Text(country.map(ExposureReport.countryName) ?? (loading ? "Checking…" : "Unknown"))
                    .font(.r(13, .medium)).foregroundStyle(ink)
                    .lineLimit(2).minimumScaleFactor(0.8).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func hint(_ r: ExposureReport?) -> String {
        guard let r, let v = r.verdict else { return "See what other apps can learn about you" }
        let from = "Apps can see \(ExposureReport.countryName(v.country)) (from: \(v.source.title))."
        return from + (r.contradictsIP ? " The sources don't agree. Click to see why." : " Click for details.")
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
