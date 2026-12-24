import SwiftUI
import AppKit
import RBearCore

/// Whether the root helper (rbeard) is reachable and current.
enum HelperState: Equatable {
    case unknown
    case ok
    case notInstalled
    case notRunning
    /// The VPN service is older than the app (its version, "?" if unknown).
    case outdated(String)
    /// The VPN service is newer than the app.
    case newer(String)
    case noPermission

    /// Status from a service of this version: matching, older or newer than the app.
    init(serviceVersion v: String) {
        switch RB.compareVersions(v, RB.version) {
        case .orderedSame: self = .ok
        case .orderedAscending: self = .outdated(v)
        case .orderedDescending: self = .newer(v)
        }
    }

    /// The fix is (re)installing the helper.
    var needsInstall: Bool {
        switch self {
        case .notInstalled, .notRunning, .outdated: return true
        default: return false
        }
    }

    /// App and service versions differ (the service may still be reachable).
    var isVersionMismatch: Bool {
        switch self {
        case .outdated, .newer: return true
        default: return false
        }
    }

    /// Something is wrong with the helper and the user should be told.
    var needsAttention: Bool {
        switch self {
        case .unknown, .ok: return false
        default: return true
        }
    }

    var title: String {
        switch self {
        case .unknown: return "Checking the VPN service…"
        case .ok: return "VPN service is running"
        case .notInstalled: return "Install the VPN service"
        case .notRunning: return "VPN service isn't responding"
        case .outdated: return "RBear was updated"
        case .newer: return "The VPN service is newer than this app"
        case .noPermission: return "No permission to control the VPN"
        }
    }

    var detail: String {
        switch self {
        case .unknown, .ok: return ""
        case .notInstalled:
            return "The VPN service is the part of RBear that runs in the background: it turns on the tunnel and leak protection. You only need to install it once — macOS will ask for your Mac password."
        case .notRunning:
            return "The background part of RBear stopped responding. Reinstalling usually helps — macOS will ask for your Mac password."
        case .outdated:
            return "Update the VPN service to version \(RB.version) to finish — macOS will ask for your Mac password. The VPN stays on."
        case .newer(let v):
            return "The VPN service (version \(v)) is newer than this app (\(RB.version)) — update RBear (git pull && make install). You can still turn the VPN off."
        case .noPermission:
            return "Only administrators of this Mac can control the VPN. Log in with an administrator account."
        }
    }

    var buttonTitle: String {
        switch self {
        case .outdated: return "Update VPN service"
        case .notRunning: return "Reinstall VPN service"
        default: return "Install VPN service"
        }
    }
}

enum DashTab: String, CaseIterable, Identifiable, Hashable {
    case overview, servers, connections, speed, stability, protection, exposure, settings, log
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: return "Overview"
        case .servers: return "Servers"
        case .connections: return "Connections"
        case .speed: return "Speed"
        case .stability: return "Stability"
        case .protection: return "Protection"
        case .exposure: return "Exposure"
        case .settings: return "Settings"
        case .log: return "Log"
        }
    }
    var symbol: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.67percent"
        case .servers: return "server.rack"
        case .connections: return "point.3.connected.trianglepath.dotted"
        case .speed: return "speedometer"
        case .stability: return "waveform.path.ecg"
        case .protection: return "lock.shield"
        case .exposure: return "eye"
        case .settings: return "gearshape"
        case .log: return "doc.plaintext"
        }
    }
}

/// The server sheet in the dashboard: add / edit a server (form first), or re-run setup.
struct SetupRequest: Identifiable {
    enum Mode { case add, edit, resetup }
    let id = UUID()
    var mode: Mode
    var server: ServerProfile

    static func add() -> SetupRequest { SetupRequest(mode: .add, server: ServerProfile()) }
}

/// The optional private key the user's own ssh uses during setup. Stays app-side, per server.
enum SSHKeyPaths {
    private static let key = "sshKeyPaths"
    private static let legacyKey = "sshKeyPath"   // ≤ 2.0: one global key path

    static func get(_ id: String) -> String {
        let d = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        return d[id] ?? ""
    }

    static func set(_ path: String, for id: String) {
        var d = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        let p = path.trimmingCharacters(in: .whitespaces)
        d[id] = p
        UserDefaults.standard.set(d, forKey: key)
    }

    static func prune(keeping ids: [String]) {
        guard var d = UserDefaults.standard.dictionary(forKey: key) as? [String: String] else { return }
        d = d.filter { ids.contains($0.key) }
        UserDefaults.standard.set(d, forKey: key)
    }

    /// Moves the legacy global key path to every known server (once), then deletes it.
    static func migrateLegacy(serverIDs: [String]) {
        let ud = UserDefaults.standard
        guard let legacy = ud.string(forKey: legacyKey) else { return }
        var d = ud.dictionary(forKey: key) as? [String: String] ?? [:]
        if !legacy.isEmpty { for id in serverIDs where d[id] == nil { d[id] = legacy } }
        ud.set(d, forKey: key)
        ud.removeObject(forKey: legacyKey)
    }
}

extension Phase {
    var title: String {
        switch self {
        case .off: return "Off"
        case .connecting: return "Connecting…"
        case .connected: return "Connected"
        case .degraded: return "Connected, with hiccups"
        case .error: return "Offline — traffic blocked"
        case .notSetUp: return "Not set up"
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published private(set) var status: DaemonStatus?
    @Published private(set) var helper: HelperState = .unknown
    @Published var errorMessage: String?
    @Published private(set) var vpnActionInFlight = false
    @Published private(set) var lockActionInFlight = false
    @Published private(set) var installingHelper = false
    @Published var selectedTab: DashTab = .overview
    /// Starting setup or adding a server cancels the launch auto-connect.
    @Published var setupRequest: SetupRequest? { didSet { if setupRequest != nil { pendingLaunchConnect = false } } }
    @Published private(set) var speedHistory: [SpeedTestResult] = []
    @Published private(set) var quitting = false
    /// Some network service still uses the tunnel's DNS while the helper is unreachable.
    @Published private(set) var tunnelDNSStuck = false
    @Published private(set) var emergencyRunning = false

    var menuVisible = false { didSet { if menuVisible != oldValue { visibilityChanged() } } }
    var windowVisible = false { didSet { if windowVisible != oldValue { visibilityChanged() } } }

    /// Launching the app means "VPN on" — once, as soon as that is possible, and only
    /// shortly after launch. Cleared by any manual on/off and by starting setup, so a
    /// later helper reinstall or a finished setup never overrides the user.
    private var pendingLaunchConnect = false
    private static let launchConnectWindow: TimeInterval = 60
    private var launchedAt = Date()
    private var pollTask: Task<Void, Never>?
    private var installTask: Task<Void, Never>?
    private var refreshing = false
    private var errorClearTask: Task<Void, Never>?
    private var readyToTerminate = false
    /// Bumped whenever an action reply (with fresh status) arrives; status polls
    /// that started before it are dropped as stale.
    private var actionGeneration = 0
    private var dnsCheckAt: Date?
    private var dnsCheckRunning = false
    /// Undecodable replies in a row (a single one is treated as a hiccup).
    private var badReplies = 0
    private var legacyKeyMigrated = false
#if DEBUG
    var debugFrozen = false
    var debugHistory: HistoryReply?
#endif

    private static let speedHistoryKey = "speedHistory"
    private static let speedClearedKey = "speedHistoryClearedBefore"
    /// Cached from UserDefaults (read once, written on clear).
    private var speedClearedBefore: Date
    /// The last daemon result looked at, so polls don't re-scan the history.
    private var lastSeenSpeedTest: Date?

    init() {
        let ud = UserDefaults.standard
        speedClearedBefore = Date(timeIntervalSince1970: ud.double(forKey: Self.speedClearedKey))
        if let data = ud.data(forKey: Self.speedHistoryKey),
           let list = try? JSON.decoder.decode([SpeedTestResult].self, from: data) {
            speedHistory = list
        }
    }

    // MARK: - Derived state

    var phase: Phase? { status?.phase }
    var isOn: Bool { status?.desiredOn ?? false }
    var isConnected: Bool { phase == .connected || phase == .degraded }

    /// The service answers with a status this app can act on (same version, or a
    /// different version whose status still decoded).
    var hasLiveStatus: Bool { status != nil && (helper == .ok || helper.isVersionMismatch) }

    /// Locked on: the VPN can't be turned off until the lock is opened.
    var isLocked: Bool { isOn && (status?.locked ?? false) }

    /// Tooltip of the power controls.
    var powerHint: String {
        if isLocked { return "Open the lock to turn the VPN off" }
        return isOn ? "Turn off VPN" : "Turn on VPN"
    }

    /// Closing the lock needs a working tunnel; opening it is always possible.
    var canToggleLock: Bool {
        guard !vpnActionInFlight, !lockActionInFlight, !quitting, hasLiveStatus else { return false }
        return isLocked || (helper == .ok && isOn && isConnected)
    }

    /// Turning on needs a matching service and at least one set-up server;
    /// turning off works with any service that still answers, unless locked.
    var canToggleVPN: Bool {
        guard !vpnActionInFlight, !lockActionInFlight, !quitting, !isLocked, status != nil else { return false }
        if helper == .ok { return isOn || !needsSetup }
        return helper.isVersionMismatch && isOn
    }

    /// Nothing usable yet: no server is set up.
    var needsSetup: Bool { helper == .ok && (status?.setUpServerIDs.isEmpty ?? false) }

    /// Some server is set up, but not the default one ("Turn on" would fail).
    var defaultNeedsSetup: Bool {
        guard helper == .ok, !needsSetup, let d = status?.settings.defaultServer else { return false }
        return !isSetUp(d.id)
    }

    // MARK: - Servers

    var servers: [ServerProfile] { status?.settings.servers ?? [] }
    var hasServers: Bool { !servers.isEmpty }

    /// Servers with the default first (the order of the popover picker).
    var serversDefaultFirst: [ServerProfile] {
        let d = status?.settings.defaultServer?.id
        return servers.filter { $0.id == d } + servers.filter { $0.id != d }
    }

    /// The server in use while on, otherwise the default one.
    var activeServer: ServerProfile? {
        guard let s = status else { return nil }
        return s.settings.server(s.activeServerID) ?? s.settings.defaultServer
    }

    func isDefault(_ id: String) -> Bool { status?.settings.defaultServer?.id == id }
    func isSetUp(_ id: String) -> Bool { status?.setUpServerIDs.contains(id) ?? false }
    /// The VPN is on (or turning on) through this server. While it is, the server's
    /// endpoint can't change and it can't be deleted.
    func isInUse(_ id: String) -> Bool { isOn && status?.activeServerID == id }

    /// Connects (or switches live) to a particular server.
    func connect(to id: String) {
        guard !quitting, !vpnActionInFlight, helper == .ok else { return }
        pendingLaunchConnect = false
        vpnActionInFlight = true
        Task {
            defer { vpnActionInFlight = false }
            await perform(Request(.connect, serverID: id), timeout: 40)
            await refresh()
        }
    }

    /// Saves the whole settings object (server list, default, pools, LAN). True on success.
    @discardableResult
    func save(settings: RBSettings) async -> Bool {
        await trySave(settings: settings, reportErrors: true) == nil
    }

    /// Saves settings; returns the error text on failure (shown in the banner only if `reportErrors`).
    func trySave(settings: RBSettings, reportErrors: Bool = false) async -> String? {
        switch await send(Request(.saveSettings, settings: settings), timeout: 60, reportErrors: reportErrors) {
        case .success:
            SSHKeyPaths.prune(keeping: settings.servers.map(\.id))
            return nil
        case .failure(let e):
            return e.localizedDescription
        }
    }

    @discardableResult
    func makeDefault(_ id: String) async -> Bool {
        guard var s = status?.settings, s.server(id) != nil, !isDefault(id) else { return false }
        s.defaultServerID = id
        return await save(settings: s)
    }

    @discardableResult
    func delete(_ id: String) async -> Bool {
        guard var s = status?.settings, !isInUse(id) else { return false }
        s.servers.removeAll { $0.id == id }
        if s.defaultServerID == id { s.defaultServerID = s.servers.first?.id }
        return await save(settings: s)
    }

    /// Opens the dashboard on the servers tab and starts what's missing:
    /// "add server" when there are none, setup of the default one when it isn't set up.
    func beginSetup() {
        pendingLaunchConnect = false
        Dashboard.open(tab: .servers)
        guard helper == .ok else { return }
        if let d = status?.settings.defaultServer {
            if !isSetUp(d.id) { setupRequest = SetupRequest(mode: .resetup, server: d) }
        } else {
            setupRequest = .add()
        }
    }

    /// Show the "turn it off without the helper" escape hatch as its own big banner.
    var showEmergency: Bool { tunnelDNSStuck && helper != .ok && helper != .unknown }

    /// The helper can't be reached at all (so only rbear-off can turn the VPN off).
    var helperUnreachable: Bool {
        switch helper {
        case .notRunning: return true
        case .outdated: return status == nil
        default: return false
        }
    }

    var bearState: BearState {
        switch helper {
        case .unknown: return .off
        case .ok: break
        case .outdated, .newer: if status == nil { return .attention }
        default: return .attention
        }
        guard let s = status else { return .attention }
        switch s.phase {
        case .off: return .off
        case .notSetUp: return s.setUpServerIDs.isEmpty ? .attention : .off
        case .connecting: return .connecting
        case .connected: return .connected
        case .degraded: return .degraded
        case .error: return .error
        }
    }

    var stateTitle: String {
        if hasLiveStatus, let s = status {
            // "Not set up" only while nothing is: otherwise the VPN is simply off.
            if s.phase == .notSetUp && !s.setUpServerIDs.isEmpty { return Phase.off.title }
            return s.phase.title
        }
        switch helper {
        case .unknown, .ok: return "Starting…"
        default: return helper.title
        }
    }

    // MARK: - Lifecycle

    func start() {
        launchedAt = Date()
        pendingLaunchConnect = true
        startPolling()
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                let secs: Double = self.wantsFastPolling ? 2 : 5
                try? await Task.sleep(nanoseconds: UInt64(secs * 1_000_000_000))
            }
        }
    }

    private var wantsFastPolling: Bool {
        if menuVisible || windowVisible || helper == .unknown { return true }
        guard let s = status else { return false }
        return s.phase == .connecting || s.speedTestRunning || s.leakCheckRunning
    }

    private func visibilityChanged() {
        if menuVisible || windowVisible { Task { await refresh() } }
    }

    // MARK: - Status

    func refresh() async {
#if DEBUG
        if debugFrozen { return }
#endif
        if refreshing || quitting { return }
        refreshing = true
        defer { refreshing = false }
        let generation = actionGeneration
        do {
            let reply = try await Daemon.send(Request(.status), timeout: 5)
            // An action finished while this poll was in flight: its status is newer.
            guard generation == actionGeneration else { return }
            if let s = reply.status { apply(s) }
        } catch {
            guard generation == actionGeneration else { return }
            handleTransport(error, fromPoll: true)
        }
    }

    /// Kept apart from `status`, which is cleared whenever the service is away for a moment.
    private var shownNotRestored: String?
    static func notRestored(_ left: String) -> String {
        "macOS didn't let rbear put back: \(left). Please set it in System Settings."
    }

    private func apply(_ s: DaemonStatus) {
        badReplies = 0
        if s.placeNotRestored != shownNotRestored {
            shownNotRestored = s.placeNotRestored
            if let left = shownNotRestored { show(error: Self.notRestored(left)) }
        }
        if status != s { status = s }
        let h = HelperState(serviceVersion: s.version)
        if helper != h { helper = h }
        if h == .ok && tunnelDNSStuck { tunnelDNSStuck = false }
        AppGuard.set(isLocked && !quitting && !readyToTerminate)
        if !s.wifiLogin { WiFiLoginWindow.shared.close() }
        if !legacyKeyMigrated {
            legacyKeyMigrated = true
            SSHKeyPaths.migrateLegacy(serverIDs: s.settings.servers.map(\.id))
        }
        if let t = s.lastSpeedTest, t.date != lastSeenSpeedTest {
            lastSeenSpeedTest = t.date
            recordSpeedTest(t)
        }
        IconPulse.shared.set(animating: bearState == .connecting)

        if pendingLaunchConnect && Date().timeIntervalSince(launchedAt) > Self.launchConnectWindow {
            pendingLaunchConnect = false
        }
        if pendingLaunchConnect, h == .ok, s.setupDone, !quitting {
            pendingLaunchConnect = false
            if !s.desiredOn { Task { await vpn(on: true) } }
        }
    }

    private func setHelper(_ h: HelperState) {
        // While (re)installing, the service is expected to vanish for a moment:
        // don't flash "not responding" / "not installed".
        if installingHelper, h == .notRunning || h == .notInstalled { return }
        if helper != h { helper = h }
    }

    private func setStatus(_ s: DaemonStatus?) {
        if installingHelper && s == nil { return }
        if status != s { status = s }
    }

    private func handleTransport(_ error: Error, fromPoll: Bool) {
        switch error {
        case IPCError.daemonUnavailable:
            badReplies = 0
            setStatus(nil)
            let installed = FileManager.default.fileExists(atPath: RB.launchdPlist)
                || FileManager.default.fileExists(atPath: RB.daemonBin)
            // Right after login launchd may still be starting the helper: don't flash an error.
            if installed, helper == .unknown, Date().timeIntervalSince(launchedAt) < 10 { break }
            setHelper(installed ? .notRunning : .notInstalled)
        case IPCError.noPermission:
            badReplies = 0
            setStatus(nil)
            setHelper(.noPermission)
        case IPCError.badReply:
            // Keep the last status: one garbled reply is a hiccup. Only a service that
            // never answers in a form we understand is treated as outdated.
            badReplies += 1
            if fromPoll && badReplies == 1 { show(error: IPCError.badReply.localizedDescription) }
            if badReplies >= 3 && status == nil { setHelper(.outdated("?")) }
        default:
            // .timeout: the helper is alive but busy — keep what we know.
            break
        }
        IconPulse.shared.set(animating: bearState == .connecting)
        checkTunnelDNSIfNeeded()
    }

    /// While the helper is unreachable, look (without root) for DNS left pointing into the tunnel.
    private func checkTunnelDNSIfNeeded() {
        guard helper != .ok, helper != .unknown, !dnsCheckRunning else { return }
        if let at = dnsCheckAt, Date().timeIntervalSince(at) < 15 { return }
        dnsCheckRunning = true
        dnsCheckAt = Date()
        Task {
            let stuck = await NetCheck.tunnelDNSInUse()
            dnsCheckRunning = false
            let v = stuck && helper != .ok
            if tunnelDNSStuck != v { tunnelDNSStuck = v }
        }
    }

    // MARK: - Actions

    /// Sends a request, applies any status it returns, reports errors.
    private func send(_ req: Request, timeout: TimeInterval, reportErrors: Bool) async -> Result<Reply, Error> {
        do {
            let r = try await Daemon.send(req, timeout: timeout)
            actionGeneration += 1
            if let s = r.status { apply(s) }
            return .success(r)
        } catch {
            actionGeneration += 1
            handleTransport(error, fromPoll: false)
            if reportErrors { show(error: error.localizedDescription) }
            return .failure(error)
        }
    }

    /// Sends a request, applies any status it returns, reports errors. Returns nil on failure.
    @discardableResult
    func perform(_ req: Request, timeout: TimeInterval = 15, reportErrors: Bool = true) async -> Reply? {
        try? await send(req, timeout: timeout, reportErrors: reportErrors).get()
    }

    func show(error: String) {
        errorMessage = error
        errorClearTask?.cancel()
        errorClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            if !Task.isCancelled { self?.errorMessage = nil }
        }
    }

    func vpn(on: Bool) async {
        guard !quitting, !vpnActionInFlight else { return }
        vpnActionInFlight = true
        defer { vpnActionInFlight = false }
        await perform(Request(on ? .connect : .disconnect), timeout: 40)
        await refresh()
    }

    /// A manual on/off by the user (overrides the launch auto-connect).
    func setVPN(_ on: Bool) {
        pendingLaunchConnect = false
        Task { await vpn(on: on) }
    }

    func toggleVPN() { setVPN(!isOn) }

    /// Locks the VPN on, or opens the lock.
    func toggleLock() {
        guard canToggleLock else { return }
        let on = !isLocked
        lockActionInFlight = true
        if on, !LockDialog.confirm(serverIP: status?.publicIP) { lockActionInFlight = false; return }
        Task {
            defer { lockActionInFlight = false }
            await perform(Request(.setLock, locked: on), timeout: 40)
            await refresh()
        }
    }

    /// Opens the login page of a hotel / airport Wi-Fi without lifting the block for anything else.
    func openWiFiLogin() {
        guard !vpnActionInFlight, !quitting else { return }
        vpnActionInFlight = true
        Task {
            defer { vpnActionInFlight = false }
            guard let info = await perform(Request(.startWiFiLogin), timeout: 30)?.wifiLogin else { return }
            StatusBarController.shared?.closePopover()
            WiFiLoginWindow.shared.show(info) { loggedIn in
                Task { await self.perform(Request(.stopWiFiLogin, loggedIn: loggedIn), timeout: 30) }
            }
        }
    }

    func installHelper() {
        guard !installingHelper, !quitting else { return }
        installingHelper = true
        installTask = Task {
            defer { installingHelper = false }
            do {
                try await Helper.install()
                for _ in 0..<15 {
                    if Task.isCancelled { return }
                    await refresh()
                    if helper == .ok { break }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
                // No auto-connect here: a pending launch connect (if any) fires from apply().
                if helper != .ok && !Task.isCancelled {
                    show(error: "The VPN service is installed but isn't responding. Try again or check the log at \(RB.logFile).")
                }
            } catch Helper.Failure.cancelled {
                // user dismissed the password prompt
            } catch {
                show(error: "Couldn't install the VPN service: \(error.localizedDescription)")
            }
        }
    }

    /// Runs rbear-off through the admin prompt: removes the kill switch, restores DNS, stops the helper.
    func emergencyOff() {
        guard !emergencyRunning else { return }
        emergencyRunning = true
        pendingLaunchConnect = false
        Task {
            defer { emergencyRunning = false }
            do {
                try await Helper.emergencyOff()
                AppGuard.stop()                    // no longer locked
                WiFiLoginWindow.shared.close()
                dnsCheckAt = nil
                tunnelDNSStuck = await NetCheck.tunnelDNSInUse()
                await refresh()
                if tunnelDNSStuck {
                    show(error: "rbear-off finished, but DNS still points to the tunnel. Check DNS in System Settings → Network.")
                }
            } catch Helper.Failure.cancelled {
            } catch {
                show(error: "Couldn't turn off the VPN: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Speed test history (kept locally)

    private func recordSpeedTest(_ t: SpeedTestResult) {
        guard t.date > speedClearedBefore,
              !speedHistory.contains(where: { abs($0.date.timeIntervalSince(t.date)) < 0.5 }) else { return }
        speedHistory.append(t)
        speedHistory.sort { $0.date < $1.date }
        if speedHistory.count > 200 { speedHistory.removeFirst(speedHistory.count - 200) }
        saveSpeedHistory()
    }

    /// Clears the history; the daemon's last result stays hidden until a newer test runs.
    func clearSpeedHistory() {
        speedClearedBefore = Date()
        UserDefaults.standard.set(speedClearedBefore.timeIntervalSince1970, forKey: Self.speedClearedKey)
        speedHistory = []
        saveSpeedHistory()
    }

    private func saveSpeedHistory() {
        if let data = try? JSON.encoder.encode(speedHistory) {
            UserDefaults.standard.set(data, forKey: Self.speedHistoryKey)
        }
    }

    // MARK: - Quit

    /// Logout, restart and shutdown leave the VPN as it is (the kill switch stays
    /// fail-closed across reboots, and the service reconnects on its own). Only an
    /// explicit Quit turns the VPN off — waiting at most ~10 s. While the VPN is
    /// locked on, Quit only closes the app; the service keeps the VPN up.
    func shouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        if readyToTerminate { return .terminateNow }
        guard !quitting else { return .terminateLater }
        pendingLaunchConnect = false
        pollTask?.cancel()
        if Self.isSessionEnding() || (isLocked && !lockActionInFlight) {
            readyToTerminate = true
            return .terminateNow
        }
        quitting = true
        installTask?.cancel()
        Task {
            // Let an in-flight connect/disconnect finish first, so it can't undo the disconnect.
            let deadline = Date().addingTimeInterval(4)
            while (vpnActionInFlight || lockActionInFlight) && Date() < deadline {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            // Best effort: if the helper is missing this fails fast; while locked it
            // refuses. The service finishes turning off even if we stop waiting.
            _ = try? await Daemon.send(Request(.disconnect), timeout: 6)
            readyToTerminate = true
            app.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// True when macOS is quitting us for logout / restart / shutdown.
    private static func isSessionEnding() -> Bool {
        guard let ev = NSAppleEventManager.shared().currentAppleEvent,
              let reason = ev.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.enumCodeValue else { return false }
        let sessionEnd: [OSType] = [kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAERestart,
                                    kAEShutDown, kAEShowShutdownDialog].map { OSType($0) }
        return sessionEnd.contains(reason)
    }

#if DEBUG
    /// Debug rendering only: inject a fake state.
    func debugInject(status: DaemonStatus?, helper: HelperState, dnsStuck: Bool = false) {
        self.status = status
        self.helper = helper
        self.tunnelDNSStuck = dnsStuck
    }
#endif

    /// Terminate without touching the VPN (used after uninstall).
    func terminateImmediately() {
        readyToTerminate = true
        NSApp.terminate(nil)
    }
}

/// Menu bar icon pulse while connecting. Kept out of AppModel so the ~11 Hz
/// ticks re-render only the menu bar label, not every view observing the model.
/// With Reduce Motion on, the icon stays still.
@MainActor
final class IconPulse: ObservableObject {
    static let shared = IconPulse()
    @Published private(set) var value: CGFloat = 1
    private var timer: Timer?
    private var step = 0

    func set(animating: Bool) {
        if animating && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            guard timer == nil else { return }
            let t = Timer(timeInterval: 0.09, repeats: true) { _ in
                Task { @MainActor in IconPulse.shared.tick() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else if timer != nil {
            timer?.invalidate()
            timer = nil
            value = 1
        }
    }

    private func tick() {
        step = (step + 1) % 24
        // Quantized so the image cache stays small.
        let v = 0.5 + 0.5 * cos(Double(step) / 24 * 2 * .pi)
        value = CGFloat((v * 10).rounded() / 10)
    }
}

/// Opens (or focuses) the dashboard window and brings the app to the front.
@MainActor
enum Dashboard {
    static func open(tab: DashTab? = nil) {
        StatusBarController.shared?.closePopover()
        if let tab { AppModel.shared.selectedTab = tab }
        DashboardWindow.shared.show()
    }
}
