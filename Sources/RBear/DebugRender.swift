#if DEBUG
import SwiftUI
import AppKit
import RBearCore

/// Offscreen window that reports itself key and main, so controls (switches)
/// draw in their active tint instead of the inactive gray.
private final class RenderWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override var canBecomeKey: Bool { true }
}

/// `RBear --render-ui <dir>`: renders key views with mock data to PNGs (for design review).
@MainActor
enum DebugRender {
    static func run(to dir: String) {
        let url = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let model = AppModel.shared
        model.debugFrozen = true
        model.debugHistory = mockHistory()
        ExposureStore.shared.debugInject(calmExposure())

        // Mascot sheet
        snap(mascotSheet(), model, CGSize(width: 760, height: 300), url, "mascot")

        // Popover in every state (natural height).
        func popover(_ name: String, _ status: DaemonStatus?, _ helper: HelperState, dns: Bool = false, error: String? = nil) {
            model.debugInject(status: status, helper: helper, dnsStuck: dns)
            model.errorMessage = error
            snap(MenuContent(), model, nil, url, "popover-\(name)")
        }
        var off = mock(); off.phase = .off; off.desiredOn = false; off.connectedSince = nil
        off.tunnelLatencyMs = nil; off.downloadBytesPerSec = 0; off.uploadBytesPerSec = 0; off.publicIP = "198.51.100.7"
        off.proxies = []; off.callsVia = nil; off.openConnections = 0
        var connecting = mock(); connecting.phase = .connecting; connecting.message = "Opening SSH connections (3 of 6)…"
        connecting.connectedSince = nil
        var degraded = mock(); degraded.phase = .degraded; degraded.message = "1 of 6 SSH connections isn't responding"
        var err = mock(); err.phase = .error; err.message = "No reply from server for 40 s"; err.tunnelLatencyMs = nil
        err.downloadBytesPerSec = 0; err.uploadBytesPerSec = 0
        var notSetUp = mock(servers: 0); notSetUp.phase = .notSetUp; notSetUp.setupDone = false; notSetUp.desiredOn = false
        notSetUp.connectedSince = nil; notSetUp.publicIP = "198.51.100.7"

        popover("off", off, .ok)
        popover("connecting", connecting, .ok)
        popover("connected", mock(), .ok)
        var locked = mock(); locked.locked = true
        var lockedOffline = err; lockedOffline.locked = true; lockedOffline.message = "No network (Wi-Fi or cable is off)"
        popover("locked", locked, .ok)
        popover("locked-offline", lockedOffline, .ok)
        popover("degraded", degraded, .ok)
        popover("error", err, .ok)
        popover("notsetup", notSetUp, .ok)
        popover("nohelper", nil, .notInstalled)
        popover("emergency", nil, .notRunning, dns: true)
        popover("nopermission", nil, .noPermission)
        popover("outdated", nil, .outdated("0.9"))
        popover("outdated-on", mock(), .outdated("2.0.1"))
        popover("newer-on", mock(), .newer("2.3.0"))
        popover("newer-off", off, .newer("2.3.0"))
        popover("notrunning", nil, .notRunning)
        popover("unknown", nil, .unknown)
        popover("errmsg", mock(), .ok, error: "The VPN service didn't respond in time.")
        model.errorMessage = nil

        // Dashboard, every tab.
        model.debugInject(status: mock(), helper: .ok)
        for tab in DashTab.allCases {
            model.selectedTab = tab
            ExposureStore.shared.debugInject(tab == .exposure ? mockExposure() : calmExposure())
            let h: CGFloat = switch tab {
            case .stability: 1480
            case .exposure: 2900
            case .speed, .settings, .protection: 1000
            case .servers: 640
            case .overview: 980
            default: 760
            }
            snap(DashboardView(), model, CGSize(width: 1040, height: h), url, "dash-\(tab.rawValue)")
        }
        // Locked, but macOS did not turn Location Services off.
        var hidden = mock(); hidden.locked = true
        var place = PlaceStatus(); place.working = false; place.country = "GB"; place.wifiOff = true; place.locationOff = true
        place.autoZoneOff = true; place.timeZone = "Europe/London"; place.timeZoneFits = true; place.fileClean = true
        hidden.place = place
        model.debugInject(status: hidden, helper: .ok)
        model.selectedTab = .exposure
        snap(DashboardView(), model, CGSize(width: 1040, height: 1900), url, "dash-exposure-calm")
        snap(MenuContent(), model, nil, url, "popover-exposure-calm")
        hidden.place?.locationOff = false
        model.debugInject(status: hidden, helper: .ok)
        snap(DashboardView(), model, CGSize(width: 1040, height: 700), url, "dash-exposure-refused")
        snap(MenuContent(), model, nil, url, "popover-exposure-refused")
        model.debugInject(status: mock(), helper: .ok)
        ExposureStore.shared.debugInject(mockExposure())
        snap(MenuContent(), model, nil, url, "popover-exposure-mismatch")
        ExposureStore.shared.debugInject(calmExposure())
        model.selectedTab = .overview
        for (name, st) in [("off", off), ("locked", locked), ("error", err), ("degraded", degraded)] {
            model.debugInject(status: st, helper: .ok)
            snap(DashboardView(), model, CGSize(width: 1040, height: 760), url, "dash-overview-\(name)")
        }
        model.debugInject(status: notSetUp, helper: .ok)
        snap(DashboardView(), model, CGSize(width: 1040, height: 720), url, "dash-overview-notsetup")
        model.selectedTab = .settings
        snap(DashboardView(), model, CGSize(width: 1040, height: 1000), url, "dash-settings-notsetup")
        model.selectedTab = .overview
        model.debugInject(status: nil, helper: .notInstalled)
        snap(DashboardView(), model, CGSize(width: 1040, height: 720), url, "dash-nohelper")
        model.debugInject(status: nil, helper: .notRunning, dnsStuck: true)
        snap(DashboardView(), model, CGSize(width: 1040, height: 720), url, "dash-emergency")
        model.debugInject(status: nil, helper: .notRunning)
        snap(DashboardView(), model, CGSize(width: 1040, height: 720), url, "dash-notrunning")
        model.debugInject(status: mock(), helper: .newer("2.3.0"))
        snap(DashboardView(), model, CGSize(width: 1040, height: 760), url, "dash-newer")
        model.debugInject(status: off, helper: .ok)
        model.selectedTab = .connections
        snap(DashboardView(), model, CGSize(width: 1040, height: 760), url, "dash-connections-off")
        model.selectedTab = .overview
        snap(ServerSheet(request: SetupRequest(mode: .resetup, server: mockServers[0]), autoStart: false), model, nil, url, "setup")

        renderServers(model, url.appendingPathComponent("servers"))
    }

    /// `RBear --render-servers <dir>`: only the multi-server previews.
    static func runServers(to dir: String) {
        let model = AppModel.shared
        model.debugFrozen = true
        model.debugHistory = mockHistory()
        renderServers(model, URL(fileURLWithPath: dir))
    }

    /// Multi-server previews (written to <dir>/servers).
    static func renderServers(_ model: AppModel, _ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var zero = mock(servers: 0); zero.phase = .notSetUp; zero.setupDone = false; zero.desiredOn = false
        zero.connectedSince = nil; zero.publicIP = "198.51.100.7"
        var oneOff = mock(servers: 1); oneOff.phase = .off; oneOff.desiredOn = false; oneOff.connectedSince = nil
        oneOff.publicIP = "198.51.100.7"; oneOff.downloadBytesPerSec = 0; oneOff.uploadBytesPerSec = 0
        let one = mock(servers: 1)
        let three = mock(servers: 3)
        var threeOff = mock(servers: 3); threeOff.phase = .off; threeOff.desiredOn = false; threeOff.connectedSince = nil
        threeOff.activeServerID = threeOff.settings.defaultServerID; threeOff.publicIP = "198.51.100.7"
        threeOff.downloadBytesPerSec = 0; threeOff.uploadBytesPerSec = 0
        var defNotSetUp = mock(servers: 3); defNotSetUp.settings.defaultServerID = mockServers[2].id
        defNotSetUp.phase = .notSetUp; defNotSetUp.setupDone = false; defNotSetUp.desiredOn = false
        defNotSetUp.activeServerID = mockServers[2].id; defNotSetUp.connectedSince = nil

        func popover(_ name: String, _ st: DaemonStatus) {
            model.debugInject(status: st, helper: .ok)
            snap(MenuContent(), model, nil, url, "popover-\(name)")
        }
        popover("0-servers", zero)
        popover("1-server-off", oneOff)
        popover("1-server-on", one)
        popover("3-servers-on", three)
        popover("3-servers-off", threeOff)
        popover("default-not-setup", defNotSetUp)

        func dash(_ name: String, _ st: DaemonStatus, _ tab: DashTab, _ h: CGFloat) {
            model.debugInject(status: st, helper: .ok)
            model.selectedTab = tab
            snap(DashboardView(), model, CGSize(width: 1040, height: h), url, "dash-\(name)")
        }
        dash("servers-0", zero, .servers, 640)
        dash("servers-1", one, .servers, 520)
        dash("servers-3", three, .servers, 700)
        dash("servers-3-off", threeOff, .servers, 700)
        dash("overview-3", three, .overview, 980)
        dash("overview-0", zero, .overview, 600)
        dash("settings-3", three, .settings, 900)
        dash("stability-1h", three, .stability, 1480)
        dash("speed", three, .speed, 1000)
        model.selectedTab = .overview

        model.debugInject(status: three, helper: .ok)
        snap(ServerSheet(request: .add(), autoStart: false), model, nil, url, "sheet-add")
        snap(ServerSheet(request: SetupRequest(mode: .edit, server: mockServers[1]), autoStart: false), model, nil, url, "sheet-edit-inuse")
        snap(ServerSheet(request: SetupRequest(mode: .edit, server: mockServers[0]), autoStart: false), model, nil, url, "sheet-edit")
        snap(ServerSheet(request: SetupRequest(mode: .resetup, server: mockServers[2]), autoStart: false), model, nil, url, "sheet-setup")
    }

    /// Example servers (documentation address ranges only).
    static let mockServers: [ServerProfile] = [
        ServerProfile(id: "srv-london", name: "London", ip: "203.0.113.10", port: 22, user: "root"),
        ServerProfile(id: "srv-frankfurt", name: "Frankfurt", ip: "198.51.100.24", port: 2222, user: "bear"),
        ServerProfile(id: "srv-cabin", name: "", ip: "192.0.2.55", port: 22, user: "admin"),
    ]

    static func mascotSheet() -> some View {
        VStack(spacing: 18) {
            HStack(spacing: 18) {
                ForEach([BearState.off, .connecting, .connected, .degraded, .error, .attention], id: \.self) { s in
                    VStack(spacing: 6) {
                        MascotBadge(state: s, size: 104)
                        Text(String(describing: s)).font(.r(12)).foregroundStyle(BP.ink2)
                    }
                }
            }
            HStack(spacing: 18) {
                ForEach(MascotMood.allCases, id: \.self) { m in
                    BearMascot(mood: m, size: 72)
                }
                ForEach(BearState.allCases, id: \.self) { s in
                    Image(nsImage: BearIcon.image(s, height: 18)).renderingMode(s.isTemplate ? .template : .original)
                        .foregroundStyle(BP.ink)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(BP.paper)
    }

    /// Connected status. With 3 servers: the default is London, the VPN runs
    /// through Frankfurt, and the third server isn't set up yet.
    static func mock(servers n: Int = 1) -> DaemonStatus {
        var s = DaemonStatus()
        s.settings.servers = Array(mockServers.prefix(n))
        s.settings.defaultServerID = s.settings.servers.first?.id
        s.setUpServerIDs = Array(mockServers.prefix(min(n, 2)).map(\.id))
        s.activeServerID = n >= 3 ? mockServers[1].id : s.settings.servers.first?.id
        s.desiredOn = true
        s.phase = .connected
        s.message = "Tunnel is up"
        s.phaseSince = Date().addingTimeInterval(-8040)
        s.connectedSince = Date().addingTimeInterval(-8040)
        s.setupDone = n > 0
        s.killSwitch = true
        s.pfEnabled = true
        s.dnsServices = [DNSServiceInfo(name: "Wi-Fi", servers: RB.tunDNS), DNSServiceInfo(name: "Thunderbolt Bridge", servers: "")]
        s.publicIP = s.settings.server(s.activeServerID)?.ip ?? "198.51.100.7"
        s.tunnelLatencyMs = 84
        s.serverPingMs = 41.3
        let bulk: [ProxyInfo] = (1...6).map { i in
            ProxyInfo(name: "bulk-\(i)", group: .bulk, state: i == 4 ? .down : .up, delayMs: 70 + i * 3)
        }
        let calls: [ProxyInfo] = (1...2).map { i in
            ProxyInfo(name: "rt-\(i)", group: .realtime, state: .up, delayMs: 60 + i)
        }
        s.proxies = bulk + calls
        s.callsVia = "rt-1"
        s.openConnections = 37
        s.downloadBytesPerSec = 2_450_000
        s.uploadBytesPerSec = 120_000
        s.sessionDownload = 1_850_000_000
        s.sessionUpload = 96_000_000
        s.lastSpeedTest = SpeedTestResult(date: Date().addingTimeInterval(-600), downloadMbps: 87.4, uploadMbps: 41.2, latencyMs: 83, error: nil)
        let ip = s.publicIP ?? "203.0.113.10"
        s.lastLeakCheck = LeakCheckResult(date: Date().addingTimeInterval(-300), expectedIP: ip, probes: [
            .init(service: "ipify", ip: ip, ok: true, error: nil),
            .init(service: "icanhazip", ip: ip, ok: true, error: nil),
            .init(service: "ident.me", ip: ip, ok: true, error: nil),
            .init(service: "Amazon", ip: ip, ok: true, error: nil),
            .init(service: "ipecho", ip: nil, ok: false, error: "timeout"),
            .init(service: "Cloudflare", ip: ip, ok: true, error: nil),
            .init(service: "Direct connection IPv4 (kill switch)", ip: "blocked", ok: true, error: nil),
            .init(service: "Direct connection IPv6 (kill switch)", ip: "blocked", ok: true, error: nil),
        ])
        return s
    }

    /// Everything agrees with the VPN, and macOS hides the neighbours.
    static func calmExposure() -> ExposureReport {
        var r = mockExposure()
        r.neighbours = []; r.system = .init(); r.wifi = .init()
        return r
    }

    /// VPN in the UK, routers around the Mac in Germany.
    static func mockExposure() -> ExposureReport {
        var r = ExposureReport()
        r.complete = true
        r.system.wifi = .init(country: "DE", date: Date().addingTimeInterval(-240))
        r.system.combined = r.system.wifi
        r.system.geoIP = .init(country: "GB", date: Date().addingTimeInterval(-7200))
        r.system.location = .init(country: "FR", date: Date().addingTimeInterval(-90_000))
        r.system.previous = .init(country: "FR", date: Date().addingTimeInterval(-90_000))
        r.timeZone = "Europe/London"; r.timeZoneCountry = "GB"; r.timeZoneAuto = true
        r.region = "GB"; r.languages = ["en-GB", "de-DE"]; r.keyboards = ["British", "German"]
        r.ip = "203.0.113.10"; r.ipCountry = "GB"
        r.wifi.interface = "en0"; r.wifi.country = "DE"
        r.wifi.current = .init(channel: "56 (5GHz, 80MHz)", security: "WPA2 personal", signal: -52)
        r.wifi.nearby = [-61, -71, -74, -88].map { .init(channel: "11 (2GHz, 20MHz)", security: "WPA2 personal", signal: $0) }
        r.savedNetworks = ["Bear Cave", "Hotel Paris Guest", "Cafe Berlin", "Airport Free Wi-Fi"]
        r.routerIP = "192.168.1.1"
        r.neighbours = [.init(ip: "192.168.1.1", mac: "00:00:5e:00:53:01"), .init(ip: "192.168.1.20", mac: "00:00:5e:00:53:14")]
        r.computerName = "Bear's MacBook"; r.userName = "Honey Bear"; r.serial = "EXAMPLE123"
        r.bluetooth = ["Bear Buds"]; r.apps = ["RBear", "Safari", "Slack", "Telegram"]; r.vpnVisible = true
        r.connections = ["Wi-Fi", "Thunderbolt Bridge", "work-vpn"]
        r.raw = [.init(title: "Country file", origin: RB.countryFile, output: r.system.text(Fmt.dateTime)),
                 .init(title: "Wi-Fi", origin: "system_profiler SPAirPortDataType -json", output: "{ }"),
                 .init(title: "Time zone", origin: "/etc/localtime", output: "/var/db/timezone/zoneinfo/Europe/London")]
        return r
    }

    static func mockConnections() -> [ConnectionInfo] {
        let hosts = ["www.youtube.com", "api.github.com", "zoom.us", "mail.google.com", "telegram.org",
                     "cdn.jsdelivr.net", "very-long-subdomain.eu-west-1.compute.amazonaws.com", "news.ycombinator.com",
                     "open.spotify.com", "slack.com", "icloud.com", "web.whatsapp.com"]
        let procs: [String?] = ["Safari", "git", "zoom.us", "Mail", "Telegram", nil, "curl", "Safari", "Spotify", "Slack", nil, "Arc"]
        return hosts.enumerated().map { i, h in
            ConnectionInfo(id: "\(i)", host: h, process: procs[i], via: i % 3 == 0 ? "rt-1" : "bulk-\(i % 6 + 1)",
                           upload: Int64(1_200 * (i + 1) * (i + 3)), download: Int64(48_000 * (i + 2) * (12 - i)),
                           start: Date().addingTimeInterval(-Double(30 + i * 97)))
        }
    }

    static func mockLog() -> [String] {
        [
            "2026-12-02 09:14:02 rbeard 1.4 started",
            "2026-12-02 09:14:03 connect: kill switch up (anchor com.rbear)",
            "2026-12-02 09:14:04 ssh pool: 6/6 up, realtime 2/2 up",
            "2026-12-02 09:14:05 DNS → 198.18.0.2 on Wi-Fi",
            "2026-12-02 10:41:17 bulk-4: no reply for 30 s, restarting",
            "2026-12-02 10:41:19 phase connected → degraded",
        ]
    }

    /// A day of 2-minute samples: VPN off overnight, a short outage, some degradation.
    static func mockHistory() -> HistoryReply {
        let now = Date()
        var samples: [Sample] = []
        for i in stride(from: 720, through: 0, by: -1) {
            let t = now.addingTimeInterval(-Double(i) * 120)
            let phase: Phase
            switch i {
            case 560...720: phase = .off
            case 300...310: phase = .error
            case 200...230: phase = .degraded
            case 100...140: continue   // helper not running: no data
            default: phase = .connected
            }
            let on = phase != .off
            let tunnelMs: Int? = on ? 80 + (i * 7) % 40 : nil
            let pingMs: Double? = on ? 40 + Double((i * 3) % 15) : nil
            let up: Double = on ? Double(20_000 + (i * 997) % 90_000) : 0
            let down: Double = on ? Double(200_000 + (i * 7919) % 2_000_000) : 0
            samples.append(Sample(t: t, phase: phase, tunnelMs: tunnelMs, pingMs: pingMs, up: up, down: down))
        }
        let outages = [Outage(start: now.addingTimeInterval(-310 * 120), end: now.addingTimeInterval(-300 * 120),
                              reason: "Server not responding")]
        return HistoryReply(samples: samples, outages: outages, uptimeFraction: 0.987)
    }

    /// `size == nil`: the view's natural (fitting) size.
    private static func snap<V: View>(_ view0: V, _ model: AppModel, _ size0: CGSize?, _ dir: URL, _ name: String) {
        let view = view0
            .environment(\.locale, Fmt.locale)
            .environment(\.mascotActive, false)
            .environmentObject(model)
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let host: NSHostingView<AnyView>
            if let s = size0 {
                host = NSHostingView(rootView: AnyView(view.frame(width: s.width, height: s.height)))
            } else {
                host = NSHostingView(rootView: AnyView(view.fixedSize()))
            }
            host.appearance = NSAppearance(named: appearance)
            let size = size0 ?? host.fittingSize
            host.frame = CGRect(origin: .zero, size: size)
            let win = RenderWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            win.appearance = NSAppearance(named: appearance)
            win.contentView = host
            win.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
            win.orderFrontRegardless()
            host.wantsLayer = true
            // A few short passes: enough for .task loads (mock data) and charts to settle.
            for _ in 0..<4 { RunLoop.main.run(until: Date().addingTimeInterval(0.03)); host.layoutSubtreeIfNeeded(); host.displayIfNeeded() }
            let scale: CGFloat = 2
            if let layer = win.contentView?.superview?.layer ?? host.layer,
               let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
               let g = NSGraphicsContext(bitmapImageRep: rep) {
                let ctx = g.cgContext
                var bg = CGColor(gray: 1, alpha: 1)
                win.effectiveAppearance.performAsCurrentDrawingAppearance {
                    bg = BP.paperNS.usingColorSpace(.sRGB)?.cgColor ?? bg
                }
                ctx.setFillColor(bg)
                ctx.fill(CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale))
                ctx.scaleBy(x: scale, y: scale)
                layer.render(in: ctx)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name)-\(suffix).png"))
            }
            // Tear the view down: a hosting view left alive keeps observing the model
            // and re-renders on every later injection, making each snapshot slower.
            host.rootView = AnyView(EmptyView())
            win.contentView = nil
            win.close()
        }
    }
}
#endif
