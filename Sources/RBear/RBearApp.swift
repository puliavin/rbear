import SwiftUI
import AppKit
import Combine
import RBearCore

@main
struct RBearApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
#if DEBUG
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render-icons") {
            let dir = i + 1 < args.count ? args[i + 1] : FileManager.default.currentDirectoryPath
            BearIcon.renderDebug(to: dir)
            exit(0)
        }
#endif
    }

    // The menu bar item and the dashboard window are plain AppKit (see StatusBarController
    // and DashboardWindow): an NSPopover follows its content size, MenuBarExtra doesn't.
    var body: some Scene {
        Settings { EmptyView() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusBar: StatusBarController?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // The app manages the VPN through the root helper; it must never run as root itself.
        if geteuid() == 0 {
            FileHandle.standardError.write(Data("RBear не должен запускаться от root.\n".utf8))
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
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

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
            .environment(\.locale, Fmt.ru)
    }
}

struct DashboardRoot: View {
    @ObservedObject var model: AppModel
    @ObservedObject var visibility: UIVisibility
    var body: some View {
        DashboardView()
            .environmentObject(model)
            .environment(\.mascotActive, visibility.window)
            .environment(\.locale, Fmt.ru)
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

    func windowWillClose(_ notification: Notification) {
        AppModel.shared.windowVisible = false
        UIVisibility.shared.window = false
    }
    func windowDidChangeOcclusionState(_ notification: Notification) { updateVisibility() }
    func windowDidMiniaturize(_ notification: Notification) { updateVisibility() }
    func windowDidDeminiaturize(_ notification: Notification) { updateVisibility() }
}
