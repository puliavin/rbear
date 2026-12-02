import SwiftUI
import ServiceManagement
import RBearCore

struct SettingsTab: View {
    @EnvironmentObject var model: AppModel
    @State private var draft = RBSettings()
    @State private var loadedFrom: RBSettings?
    @State private var saving = false
    @State private var savedNote = false
    @State private var launchAtLogin = false
    @State private var loginNeedsApproval = false
    @State private var loginError: String?
    @State private var confirmUninstall = false
    @State private var uninstalling = false

    private var current: RBSettings? { model.status?.settings }
    /// Only the fields this tab edits; servers are managed on the "Servers" tab.
    private static func same(_ a: RBSettings, _ b: RBSettings) -> Bool {
        a.poolSize == b.poolSize && a.realtimePoolSize == b.realtimePoolSize && a.allowLAN == b.allowLAN
    }
    private var dirty: Bool { current.map { !Self.same($0, draft) } ?? false }
    /// The current settings (with the latest server list) plus this tab's edits.
    private var merged: RBSettings? {
        guard var c = current else { return nil }
        c.poolSize = draft.poolSize
        c.realtimePoolSize = draft.realtimePoolSize
        c.allowLAN = draft.allowLAN
        return c
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                serversLink
                connectionsCard
                saveBar
                systemCard
                dangerCard
            }
            .padding(20)
        }
        .onAppear {
            syncDraft()
            readLaunchAtLogin()
        }
        .onChange(of: current) { _, _ in syncDraft() }
        .confirmationDialog("Uninstall rbear?", isPresented: $confirmUninstall) {
            Button("Uninstall", role: .destructive) { uninstall() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The VPN will be turned off and the VPN service and settings removed. The tunnel key stays on the server in ~/.ssh/authorized_keys. The app will quit.")
        }
    }

    private var serversLink: some View {
        let n = model.servers.count
        return Button {
            withAnimation(Motion.spring) { model.selectedTab = .servers }
        } label: {
            HStack(spacing: 14) {
                IconBadge(symbol: "server.rack", tint: BP.lavender, size: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Servers").font(.r(15, .medium)).foregroundStyle(BP.ink)
                    Text(n == 0 ? "None yet — add your first one"
                                : (n == 1 ? "\(model.activeServer?.displayName ?? "—") · add, edit"
                                          : "\(model.activeServer?.displayName ?? "—") and \(n - 1) more · switch, set default"))
                        .font(.r(12)).foregroundStyle(BP.ink2).lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(BP.ink3)
            }
            .padding(18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .bearCard(radius: 20)
    }

    private var connectionsCard: some View {
        Card("Connections", symbol: "point.3.connected.trianglepath.dotted", tint: BP.forest) {
            VStack(spacing: 12) {
                SettingRow("Main pool") {
                    Spacer(minLength: 0)
                    SoftStepper(value: $draft.poolSize, range: 1...10) { "\($0)" }
                }
                SettingRow("Pool for calls (Zoom, Meet)") {
                    Spacer(minLength: 0)
                    SoftStepper(value: $draft.realtimePoolSize, range: 0...9) { $0 == 0 ? "off" : "\($0)" }
                }
                SettingRow("Allow local network access") {
                    Spacer(minLength: 0)
                    Toggle("Allow local network access", isOn: $draft.allowLAN).bearSwitch().labelsHidden()
                }
            }
        }
    }

    private var saveBar: some View {
        HStack(spacing: 12) {
            Group {
                if let e = merged?.validationError() {
                    Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(BP.honeyInk)
                } else if savedNote {
                    Label("Saved", systemImage: "checkmark.circle.fill").foregroundStyle(BP.forestInk)
                } else if !dirty {
                    Label("No changes", systemImage: "checkmark").foregroundStyle(BP.ink3)
                } else {
                    Label("Unsaved changes", systemImage: "pencil").foregroundStyle(BP.honeyInk)
                }
            }
            .font(.r(13))
            Spacer()
            if dirty && current != nil {
                Button("Revert") { if let c = current { withAnimation(Motion.spring) { draft = c } } }
                    .buttonStyle(PillButtonStyle(kind: .ghost, height: 36))
            }
            Button {
                save()
            } label: {
                HStack(spacing: 8) {
                    if saving { Spinner(tint: BP.onHoney) }
                    Text("Save")
                }
            }
            .buttonStyle(PillButtonStyle(kind: .honey, height: 38))
            .keyboardShortcut("s", modifiers: .command)
            .disabled(saving || merged?.validationError() != nil || model.helper != .ok || !dirty)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .bearCard(radius: 20)
    }

    private var systemCard: some View {
        Card("System", symbol: "gearshape.fill", tint: BP.bark) {
            VStack(spacing: 12) {
                SettingRow("Open at login") {
                    Spacer(minLength: 0)
                    Toggle("Open at login",
                           isOn: Binding(get: { launchAtLogin }, set: { setLaunchAtLogin($0) }))
                        .bearSwitch().labelsHidden()
                }
                if loginNeedsApproval {
                    Text("Allow it in System Settings → General → Login Items.")
                        .font(.r(12)).foregroundStyle(BP.honeyInk).frame(maxWidth: .infinity, alignment: .leading)
                }
                if let e = loginError {
                    Text(e).font(.r(12)).foregroundStyle(BP.berryInk).frame(maxWidth: .infinity, alignment: .leading)
                }
                SettingRow("VPN service") {
                    Spacer(minLength: 0)
                    Text(model.helper == .ok ? "running, version \(model.status?.version ?? "?")" : model.helper.title)
                        .font(.r(13))
                        .foregroundStyle(model.helper == .ok ? BP.forestInk : BP.honeyInk)
                    if model.helper != .noPermission {
                        Button(model.helper.needsInstall ? model.helper.buttonTitle : "Reinstall") { model.installHelper() }
                            .buttonStyle(SoftButtonStyle())
                            .disabled(model.installingHelper)
                    }
                }
                SettingRow("App version") {
                    Spacer(minLength: 0)
                    Text(RB.version).font(.r(13)).monospacedDigit().foregroundStyle(BP.ink2)
                }
            }
        }
    }

    private var dangerCard: some View {
        HStack(spacing: 14) {
            IconBadge(symbol: "trash.fill", tint: BP.berry, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text("Uninstall rbear").font(.r(15, .medium)).foregroundStyle(BP.berryInk)
                Text("Turns off the VPN, removes the kill switch, restores DNS and removes the VPN service.")
                    .font(.r(12)).foregroundStyle(BP.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(role: .destructive) { confirmUninstall = true } label: {
                HStack(spacing: 8) {
                    if uninstalling { Spinner(tint: BP.berryInk) }
                    Text("Uninstall rbear…")
                }
            }
            .buttonStyle(SoftButtonStyle(tint: BP.berryInk))
            .disabled(uninstalling)
        }
        .padding(18)
        .tintedCard(BP.berry, radius: 20)
    }

    /// Adopt the daemon's settings unless the user has unsaved edits.
    private func syncDraft() {
        guard let c = current else { return }
        if loadedFrom.map({ Self.same(draft, $0) }) ?? true { draft = c }
        loadedFrom = c
    }

    private func save() {
        guard let s = merged, s.validationError() == nil else { return }
        saving = true
        Task {
            defer { saving = false }
            if await model.save(settings: s) {
                await model.refresh()
                savedNote = true
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                savedNote = false
            }
        }
    }

    private func readLaunchAtLogin() {
#if DEBUG
        if model.debugFrozen { return }
#endif
        let st = SMAppService.mainApp.status
        // "Requires approval" is registered, just waiting for the user in System Settings.
        launchAtLogin = st == .enabled || st == .requiresApproval
        loginNeedsApproval = st == .requiresApproval
    }

    private func setLaunchAtLogin(_ on: Bool) {
        let svc = SMAppService.mainApp
        do {
            if on {
                if svc.status != .enabled && svc.status != .requiresApproval { try svc.register() }
            } else {
                if svc.status != .notRegistered { try svc.unregister() }
            }
            loginError = nil
        } catch {
            loginError = "Couldn't change Open at login: \(error.localizedDescription)"
        }
        readLaunchAtLogin()
    }

    private func uninstall() {
        uninstalling = true
        Task {
            defer { uninstalling = false }
            do {
                try await Helper.uninstall()
                try? await SMAppService.mainApp.unregister()
                model.terminateImmediately()
            } catch Helper.Failure.cancelled {
            } catch {
                model.show(error: "Couldn't uninstall rbear: \(error.localizedDescription)")
            }
        }
    }
}

/// Label on the left, control(s) on the right.
struct SettingRow<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title; self.content = content()
    }
    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.r(14)).foregroundStyle(BP.ink)
                .lineLimit(1).fixedSize()
                .frame(minWidth: 230, alignment: .leading)
            content
        }
    }
}

/// Plain text field on a soft rounded well.
struct SoftField<Content: View>: View {
    @ViewBuilder var content: Content
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        content
            .textFieldStyle(.plain)
            .labelsHidden()
            .font(.r(14))
            .foregroundStyle(BP.ink)
            .focused($focused)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(BP.well))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(BP.honey.opacity(focused ? 0.8 : 0), lineWidth: 1.5))
            .opacity(enabled ? 1 : 0.55)
            .animation(Motion.soft, value: focused)
    }
}

/// − value + in a soft capsule.
struct SoftStepper: View {
    @Binding var value: Int
    var range: ClosedRange<Int>
    var label: (Int) -> String

    var body: some View {
        HStack(spacing: 4) {
            step("minus", enabled: value > range.lowerBound) { value -= 1 }
            Text(label(value))
                .font(.r(14, .medium)).monospacedDigit()
                .frame(minWidth: 44)
                .contentTransition(.numericText())
            step("plus", enabled: value < range.upperBound) { value += 1 }
        }
        .padding(3)
        .background(Capsule(style: .continuous).fill(BP.well))
        .animation(Motion.spring, value: value)
    }

    private func step(_ symbol: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(BP.ink)
                .frame(width: 28, height: 28)
                .background(Circle().fill(BP.card))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }
}
