import SwiftUI
import AppKit
import Combine
import RBearCore

/// Pure AppKit entry point. (A SwiftUI `App` needs at least one scene, and its
/// placeholder Settings scene pops up as an empty window when the app is re-opened.)
/// The menu bar item and the dashboard are AppKit too (see StatusBarController
/// and DashboardWindow): an NSPopover follows its content size, MenuBarExtra doesn't.
@main
enum RBearMain {
    static func main() {
#if DEBUG
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render-icons") {
            let dir = i + 1 < args.count ? args[i + 1] : FileManager.default.currentDirectoryPath
            MainActor.assumeIsolated { BearIcon.renderDebug(to: dir) }
            exit(0)
        }
#endif
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.mainMenu = MainMenu.make(appMenuDelegate: delegate)
        withExtendedLifetime(delegate) { app.run() }
    }
}

/// Minimal main menu so ⌘Q, ⌘W and copy/paste in text fields work.
enum MainMenu {
    static func make(appMenuDelegate: NSMenuDelegate) -> NSMenu {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.delegate = appMenuDelegate      // keeps the Quit title truthful
        appMenu.addItem(withTitle: "Open Dashboard", action: #selector(AppDelegate.openDashboard(_:)), keyEquivalent: "0")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide RBear", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit (turns VPN off)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let winItem = NSMenuItem()
        let win = NSMenu(title: "Window")
        win.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        win.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winItem.submenu = win
        main.addItem(winItem)
        return main
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusBar: StatusBarController?
    private var sigterm: DispatchSourceSignal?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // The app manages the VPN through the root helper; it must never run as root itself.
        if geteuid() == 0 {
            FileHandle.standardError.write(Data("RBear must not run as root.\n".utf8))
            exit(1)
        }
        NSApp.setActivationPolicy(.accessory)
        // Don't bring the dashboard back through window restoration.
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": false])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
#if DEBUG
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render-servers") {
            let dir = i + 1 < args.count ? args[i + 1] : FileManager.default.currentDirectoryPath
            MainActor.assumeIsolated { DebugRender.runServers(to: dir) }
            exit(0)
        }
        if args.contains("--scan-exposure") {
            // A real scan of this Mac; prints countries and counts only, nothing personal.
            Task { @MainActor in
                let started = Date()
                await ExposureStore.shared.scan(AppModel.shared)
                if let r = ExposureStore.shared.report {
                    for v in r.votes { print("vote", v.source, v.country, v.date.map(Fmt.dateTime) ?? "-") }
                    print("previous", r.system.previous?.country ?? "-", "contradictsIP", r.contradictsIP)
                    print("routers", r.wifi.nearby.count, "current", r.wifi.current != nil, "saved", r.savedNetworks.count,
                          "router MAC", r.routerMAC != nil, "devices", r.otherDevices.count, "bluetooth", r.bluetooth.count,
                          "apps", r.apps.count, "serial", r.serial != nil, "keyboards", r.keyboards.count,
                          "raw", r.raw.map { "\($0.title):\($0.output.count)" }, "connections", r.connections.count,
                          "auto time zone", r.timeZoneAuto, "location", r.locationServicesOn, "vpn", r.vpnVisible)
                }
                print("seconds", Int(Date().timeIntervalSince(started)))
                exit(0)
            }
            return
        }
        if let i = args.firstIndex(of: "--render-ui") {
            let dir = i + 1 < args.count ? args[i + 1] : FileManager.default.currentDirectoryPath
            MainActor.assumeIsolated { DebugRender.run(to: dir) }
            exit(0)
        }
#endif
        MainActor.assumeIsolated {
            statusBar = StatusBarController(model: AppModel.shared)
            AppModel.shared.start()
        }
        // SIGTERM (logout, `make install`) is a deliberate stop, not a crash: don't re-open.
        signal(SIGTERM, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        src.setEventHandler { MainActor.assumeIsolated { AppGuard.stop() }; exit(0) }
        src.resume()
        sigterm = src
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppGuard.stop() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening the app again (Finder, Spotlight, `open`) pops up the bear menu.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { StatusBarController.shared?.showPopover() }
        return false
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let locked = MainActor.assumeIsolated { AppModel.shared.isLocked }
        menu.items.first { $0.action == #selector(NSApplication.terminate(_:)) }?.title =
            locked ? "Quit (VPN stays on)" : "Quit (turns VPN off)"
    }

    @objc func openDashboard(_ sender: Any?) {
        MainActor.assumeIsolated { Dashboard.open() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { AppModel.shared.shouldTerminate(sender) }
    }
}

/// Whether the popover / dashboard are on screen (drives the mascot animation).
@MainActor
final class UIVisibility: ObservableObject {
    static let shared = UIVisibility()
    @Published var popover = false
    @Published var window = false
}

/// Root of the popover: wires the environment and pauses animations while hidden.
struct PopoverRoot: View {
    @ObservedObject var model: AppModel
    @ObservedObject var visibility: UIVisibility
    var body: some View {
        MenuContent()
            .environmentObject(model)
            .environment(\.mascotActive, visibility.popover)
            .environment(\.uiVisible, visibility.popover)
            .environment(\.locale, Fmt.locale)
    }
}

struct DashboardRoot: View {
    @ObservedObject var model: AppModel
    @ObservedObject var visibility: UIVisibility
    var body: some View {
        DashboardView()
            .environmentObject(model)
            .environment(\.mascotActive, visibility.window)
            .environment(\.uiVisible, visibility.window)
            .environment(\.locale, Fmt.locale)
    }
}

/// Menu bar item + popover.
@MainActor
final class StatusBarController: NSObject, NSPopoverDelegate {
    static private(set) weak var shared: StatusBarController?

    private let model: AppModel
    private let item: NSStatusItem
    private let popover = NSPopover()
    private var cancellables: Set<AnyCancellable> = []
    private var lastKey = ""

    init(model: AppModel) {
        self.model = model
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        Self.shared = self

        let host = NSHostingController(rootView: PopoverRoot(model: model, visibility: .shared))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        if let button = item.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        // Only the icon observes the ~11 Hz connecting pulse.
        Publishers.CombineLatest3(model.$status, model.$helper, IconPulse.shared.$value)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.updateIcon() } }
            .store(in: &cancellables)
        updateIcon()
    }

    private func updateIcon() {
        let state = model.bearState
        let pulse = state == .connecting ? IconPulse.shared.value : 1
        let key = "\(state)-\(pulse)-\(model.stateTitle)"
        guard key != lastKey, let button = item.button else { return }
        lastKey = key
        button.image = BearIcon.menuBar(state, pulse: pulse)
        button.setAccessibilityLabel("rbear: \(model.stateTitle)")
        button.toolTip = "rbear — \(model.stateTitle)"
    }

    @objc private func togglePopover(_ sender: Any?) {
        if popover.isShown {
            popover.performClose(sender)
        } else if let button = item.button {
            NSApp.activate()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func showPopover() {
        guard !popover.isShown, let button = item.button else { return }
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func closePopover() {
        if popover.isShown { popover.performClose(nil) }
    }

    // MARK: NSPopoverDelegate

    func popoverWillShow(_ notification: Notification) {
        model.menuVisible = true
        UIVisibility.shared.popover = true
    }

    func popoverDidShow(_ notification: Notification) {
        paintPopoverBackground()
    }

    func popoverDidClose(_ notification: Notification) {
        model.menuVisible = false
        UIVisibility.shared.popover = false
    }

    /// Paints the popover frame (arrow included) in the paper color instead of the system material.
    private func paintPopoverBackground() {
        guard let frame = popover.contentViewController?.view.window?.contentView?.superview,
              !frame.subviews.contains(where: { $0 is PaperView }) else { return }
        let paper = PaperView(frame: frame.bounds)
        paper.autoresizingMask = [.width, .height]
        frame.addSubview(paper, positioned: .below, relativeTo: frame.subviews.first)
    }
}

/// Fills itself with the (dynamic) paper color.
final class PaperView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        BP.paperNS.setFill()
        dirtyRect.fill()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// The dashboard: an AppKit window hosting SwiftUI. Opened only on request.
@MainActor
final class DashboardWindow: NSObject, NSWindowDelegate {
    static let shared = DashboardWindow()
    private var window: NSWindow?

    func show() {
        let w = window ?? makeWindow()
        window = w
        NSApp.activate()
        if w.isMiniaturized { w.deminiaturize(nil) }
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
        AppModel.shared.windowVisible = true
        UIVisibility.shared.window = true
    }

    private func makeWindow() -> NSWindow {
        let host = NSHostingController(rootView: DashboardRoot(model: .shared, visibility: .shared))
        host.sizingOptions = [.minSize]
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 720),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.contentViewController = host
        w.title = "rbear"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        w.tabbingMode = .disallowed
        w.backgroundColor = BP.paperNS
        w.setContentSize(NSSize(width: 1040, height: 720))
        w.contentMinSize = NSSize(width: 880, height: 600)
        w.center()
        w.setFrameAutosaveName("rbear.dashboard")
        w.delegate = self
        return w
    }

    private func updateVisibility() {
        let visible = (window?.isVisible ?? false) && (window?.occlusionState.contains(.visible) ?? false)
            && !(window?.isMiniaturized ?? true)
        AppModel.shared.windowVisible = visible
        UIVisibility.shared.window = visible
    }

    /// Stops saving the window frame (after uninstall, so nothing is written back).
    func forgetFrame() {
        window?.setFrameAutosaveName("")
    }

    func windowWillClose(_ notification: Notification) {
        AppModel.shared.windowVisible = false
        UIVisibility.shared.window = false
    }
    func windowDidChangeOcclusionState(_ notification: Notification) { updateVisibility() }
    func windowDidMiniaturize(_ notification: Notification) { updateVisibility() }
    func windowDidDeminiaturize(_ notification: Notification) { updateVisibility() }
}
