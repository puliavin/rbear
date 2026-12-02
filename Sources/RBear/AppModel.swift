import SwiftUI
import AppKit
import RBearCore

/// Whether the root helper (rbeard) is reachable and current.
enum HelperState: Equatable {
    case unknown
    case ok
    case notInstalled
    case notRunning
    case outdated(String)
    case noPermission

    /// The fix is (re)installing the helper.
    var needsInstall: Bool {
        switch self {
        case .notInstalled, .notRunning, .outdated: return true
        default: return false
        }
    }

    /// Something is wrong with the helper and the user should be told.
    var needsAttention: Bool { needsInstall || self == .noPermission }

    var title: String {
        switch self {
        case .unknown: return "Проверяю службу VPN…"
        case .ok: return "Служба VPN работает"
        case .notInstalled: return "Установите службу VPN"
        case .notRunning: return "Служба VPN не отвечает"
        case .outdated: return "RBear обновился"
        case .noPermission: return "Нет прав на управление VPN"
        }
    }

    var detail: String {
        switch self {
        case .unknown, .ok: return ""
        case .notInstalled:
            return "Служба VPN — фоновая часть RBear: она включает туннель и защиту от утечек. Её нужно установить один раз — macOS попросит пароль от Mac."
        case .notRunning:
            return "Фоновая часть RBear перестала отвечать. Переустановка обычно помогает — macOS попросит пароль от Mac."
        case .outdated:
            return "Осталось обновить службу VPN до новой версии (\(RB.version)). Это займёт пару секунд — macOS попросит пароль от Mac. VPN при этом не выключится."
        case .noPermission:
            return "Управлять VPN могут только администраторы этого Mac. Войдите под учётной записью администратора."
        }
    }

    var buttonTitle: String {
        switch self {
        case .outdated: return "Обновить службу VPN"
        case .notRunning: return "Переустановить службу VPN"
        default: return "Установить службу VPN"
        }
    }
}

enum DashTab: String, CaseIterable, Identifiable, Hashable {
    case overview, servers, connections, speed, stability, protection, settings, log
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: return "Обзор"
        case .servers: return "Серверы"
        case .connections: return "Соединения"
        case .speed: return "Скорость"
        case .stability: return "Стабильность"
        case .protection: return "Защита"
        case .settings: return "Настройки"
        case .log: return "Лог"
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
    private static let legacyKey = "sshKeyPath"

    static func get(_ id: String) -> String {
        let d = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        return d[id] ?? UserDefaults.standard.string(forKey: legacyKey) ?? ""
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
}

extension Phase {
    var title: String {
        switch self {
        case .off: return "Выключен"
        case .connecting: return "Подключение…"
        case .connected: return "Подключён"
        case .degraded: return "Подключён, есть сбои"
        case .error: return "Нет связи — трафик заблокирован"
        case .notSetUp: return "Не настроен"
        }
    }
    var shortTitle: String {
        switch self {
        case .off: return "Выкл."
        case .connecting: return "Подключение"
        case .connected: return "Вкл."
        case .degraded: return "Сбои"
        case .error: return "Ошибка"
        case .notSetUp: return "Не настроен"
        }
    }
    var color: Color {
        switch self {
        case .connected: return BP.forestInk
        case .degraded, .connecting: return BP.honeyInk
        case .error: return BP.berryInk
        case .off, .notSetUp: return BP.ink2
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
    @Published private(set) var installingHelper = false
    @Published var selectedTab: DashTab = .overview
    @Published var setupRequest: SetupRequest?
    @Published private(set) var speedHistory: [SpeedTestResult] = []
    @Published private(set) var quitting = false
    /// Some network service still uses the tunnel's DNS while the helper is unreachable.
    @Published private(set) var tunnelDNSStuck = false
    @Published private(set) var emergencyRunning = false

    var menuVisible = false { didSet { if menuVisible != oldValue { visibilityChanged() } } }
    var windowVisible = false { didSet { if windowVisible != oldValue { visibilityChanged() } } }

    /// Launching the app means "VPN on" — once, as soon as that is possible.
    /// Cleared by any manual on/off, so a later helper reinstall never overrides the user.
    private var pendingLaunchConnect = false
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
#if DEBUG
    var debugFrozen = false
    var debugHistory: HistoryReply?
#endif

    private static let speedHistoryKey = "speedHistory"
    private static let speedClearedKey = "speedHistoryClearedBefore"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.speedHistoryKey),
           let list = try? JSON.decoder.decode([SpeedTestResult].self, from: data) {
            speedHistory = list
        }
    }

    // MARK: - Derived state

    var phase: Phase? { status?.phase }
    var isOn: Bool { status?.desiredOn ?? false }
    var isConnected: Bool { phase == .connected || phase == .degraded }
    var canToggleVPN: Bool {
        helper == .ok && status?.setupDone == true && !vpnActionInFlight && !quitting
    }
    var needsSetup: Bool { helper == .ok && (status?.setupDone == false || status?.phase == .notSetUp) }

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
    /// The VPN is on (or turning on) through this server.
    func isInUse(_ id: String) -> Bool { isOn && status?.activeServerID == id }

    /// While the VPN runs through a server, its endpoint can't change and it can't be deleted.
    func endpointLocked(_ id: String) -> Bool { isInUse(id) }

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
        let ok = await perform(Request(.saveSettings, settings: settings), timeout: 60) != nil
        if ok { SSHKeyPaths.prune(keeping: settings.servers.map(\.id)) }
        return ok
    }

    @discardableResult
    func makeDefault(_ id: String) async -> Bool {
        guard var s = status?.settings, s.server(id) != nil, !isDefault(id) else { return false }
        s.defaultServerID = id
        return await save(settings: s)
    }

    @discardableResult
    func delete(_ id: String) async -> Bool {
        guard var s = status?.settings, !endpointLocked(id) else { return false }
        s.servers.removeAll { $0.id == id }
        if s.defaultServerID == id { s.defaultServerID = s.servers.first?.id }
        return await save(settings: s)
    }

    /// Opens the dashboard on the servers tab and starts what's missing:
    /// "add server" when there are none, setup of the default one when it isn't set up.
    func beginSetup() {
        Dashboard.open(tab: .servers)
        guard helper == .ok else { return }
        if let d = status?.settings.defaultServer {
            if !isSetUp(d.id) { setupRequest = SetupRequest(mode: .resetup, server: d) }
        } else {
            setupRequest = .add()
        }
    }

    /// Show the "turn it off without the helper" escape hatch.
    var showEmergency: Bool { tunnelDNSStuck && helper != .ok && helper != .unknown }

    var bearState: BearState {
        switch helper {
        case .unknown: return .off
        case .ok: break
        default: return .attention
        }
        guard let s = status else { return .attention }
        switch s.phase {
        case .off: return .off
        case .notSetUp: return .attention
        case .connecting: return .connecting
        case .connected: return .connected
        case .degraded: return .degraded
        case .error: return .error
        }
    }

    var stateTitle: String {
        switch helper {
        case .ok: return status?.phase.title ?? "—"
        case .unknown: return "Запускаюсь…"
        default: return helper.title
        }
    }

    var stateColor: Color {
        if helper.needsAttention { return BP.honeyInk }
        return status?.phase.color ?? BP.ink2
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
            handleTransport(error)
        }
    }

    private func apply(_ s: DaemonStatus) {
        status = s
        helper = s.version == RB.version ? .ok : .outdated(s.version)
        if helper == .ok { tunnelDNSStuck = false }
        if let t = s.lastSpeedTest { recordSpeedTest(t) }
        IconPulse.shared.set(animating: bearState == .connecting)

        if pendingLaunchConnect, helper == .ok, s.setupDone, !quitting {
            pendingLaunchConnect = false
            if !s.desiredOn { Task { await vpn(on: true) } }
        }
    }

    private func handleTransport(_ error: Error) {
        switch error {
        case IPCError.daemonUnavailable:
            status = nil
            let installed = FileManager.default.fileExists(atPath: RB.launchdPlist)
                || FileManager.default.fileExists(atPath: RB.daemonBin)
            // Right after login launchd may still be starting the helper: don't flash an error.
            if installed, helper == .unknown, Date().timeIntervalSince(launchedAt) < 10 { break }
            helper = installed ? .notRunning : .notInstalled
        case IPCError.noPermission:
            status = nil
            helper = .noPermission
        case IPCError.badReply:
            // Most likely an incompatible (older) daemon speaking another protocol.
            status = nil
            helper = .outdated("?")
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
            tunnelDNSStuck = stuck && helper != .ok
        }
    }

    // MARK: - Actions

    /// Sends a request, applies any status it returns, reports errors. Returns nil on failure.
    @discardableResult
    func perform(_ req: Request, timeout: TimeInterval = 15, reportErrors: Bool = true) async -> Reply? {
        do {
            let r = try await Daemon.send(req, timeout: timeout)
            actionGeneration += 1
            if let s = r.status { apply(s) }
            return r
        } catch {
            actionGeneration += 1
            handleTransport(error)
            if reportErrors { show(error: error.localizedDescription) }
            return nil
        }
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
                    show(error: "Служба VPN установлена, но не отвечает. Попробуйте ещё раз или посмотрите журнал \(RB.logFile).")
                }
            } catch Helper.Failure.cancelled {
                // user dismissed the password prompt
            } catch {
                show(error: "Не удалось установить службу VPN: \(error.localizedDescription)")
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
                dnsCheckAt = nil
                tunnelDNSStuck = await NetCheck.tunnelDNSInUse()
                await refresh()
                if tunnelDNSStuck {
                    show(error: "rbear-off выполнен, но DNS всё ещё указывает на туннель. Проверьте DNS в Системных настройках → Сеть.")
                }
            } catch Helper.Failure.cancelled {
            } catch {
                show(error: "Не удалось выключить VPN: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Speed test history (kept locally)

    private var speedClearedBefore: Date {
        Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: Self.speedClearedKey))
    }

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
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.speedClearedKey)
        speedHistory = []
        saveSpeedHistory()
    }

    private func saveSpeedHistory() {
        if let data = try? JSON.encoder.encode(speedHistory) {
            UserDefaults.standard.set(data, forKey: Self.speedHistoryKey)
        }
    }

    // MARK: - Quit (turns the VPN off)

    func shouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        if readyToTerminate { return .terminateNow }
        guard !quitting else { return .terminateLater }
        quitting = true
        pendingLaunchConnect = false
        pollTask?.cancel()
        installTask?.cancel()
        Task {
            // Let an in-flight connect/disconnect finish first, so it can't undo the disconnect.
            let deadline = Date().addingTimeInterval(45)
            while vpnActionInFlight && Date() < deadline {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            // Best effort: if the helper is missing this fails fast.
            _ = try? await Daemon.send(Request(.disconnect), timeout: 25)
            readyToTerminate = true
            app.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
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
@MainActor
final class IconPulse: ObservableObject {
    static let shared = IconPulse()
    @Published private(set) var value: CGFloat = 1
    private var timer: Timer?
    private var step = 0

    func set(animating: Bool) {
        if animating {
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
