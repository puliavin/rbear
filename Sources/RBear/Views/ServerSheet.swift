import SwiftUI
import AppKit
import RBearCore

/// Add / edit a server, then (if needed) set it up — one sheet, two stages.
struct ServerSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let request: SetupRequest
    /// False in previews: never touch ssh or the helper.
    let autoStart: Bool

    @State private var name: String
    @State private var ip: String
    @State private var port: String
    @State private var user: String
    @State private var keyPath: String
    @State private var runner: SetupRunner?
    @State private var saving = false
    @State private var saveError: String?

    init(request: SetupRequest, autoStart: Bool = true) {
        self.request = request
        self.autoStart = autoStart
        let sv = request.server
        _name = State(initialValue: sv.name)
        _ip = State(initialValue: sv.ip)
        _port = State(initialValue: String(sv.port))
        _user = State(initialValue: sv.user)
        _keyPath = State(initialValue: SSHKeyPaths.get(sv.id))
        if request.mode == .resetup {
            _runner = State(initialValue: SetupRunner(server: sv, keyPath: SSHKeyPaths.get(sv.id), autoStart: autoStart))
        }
    }

    var body: some View {
        ZStack {
            if let runner {
                SetupProgress(runner: runner, canGoBack: request.mode != .resetup) {
                    runner.stop()
                    withAnimation(Motion.spring) { self.runner = nil }
                } close: {
                    dismiss()
                }
                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 24)), removal: .opacity))
            } else {
                form
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: -24)), removal: .opacity))
            }
        }
        .padding(26)
        .frame(width: 540)
        .background(BP.paper)
        .fontDesign(.rounded)
        .foregroundStyle(BP.ink)
        .animation(Motion.spring, value: saveError)
    }

    // MARK: Form

    private var isNew: Bool { request.mode == .add }
    private var original: ServerProfile? { model.status?.settings.server(request.server.id) }
    private var locked: Bool { !isNew && model.isInUse(request.server.id) }

    private var draft: ServerProfile {
        ServerProfile(id: request.server.id,
                      name: name.trimmingCharacters(in: .whitespaces),
                      ip: ip.trimmingCharacters(in: .whitespaces),
                      port: Int(port.trimmingCharacters(in: .whitespaces)) ?? -1,
                      user: user.trimmingCharacters(in: .whitespaces))
    }

    private var problem: String? {
        let d = draft
        if d.ip.isEmpty { return nil }   // nothing typed yet: no nagging
        if let e = d.validationError() { return e }
        if model.servers.contains(where: { $0.id != d.id && $0.endpoint == d.endpoint }) {
            return "This server is already in the list"
        }
        if locked, let o = original, o.endpoint != d.endpoint {
            return "You can only change the address of the server the VPN is using while the VPN is off"
        }
        return nil
    }

    /// Setup must run: a new server or a changed endpoint.
    private var needsSetup: Bool {
        guard let o = original, !isNew else { return true }
        return o.endpoint != draft.endpoint
    }

    /// An existing server that isn't set up yet, with the same endpoint: it can be
    /// renamed without setup, or saved and set up.
    private var offerSetup: Bool {
        guard let o = original, !isNew, !needsSetup else { return false }
        return !model.isSetUp(o.id)
    }

    private var canSubmit: Bool {
        !draft.ip.isEmpty && problem == nil && !saving && model.helper == .ok
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(BP.lavender.opacity(0.16))
                    BearMascot(mood: .curious, size: 50)
                }
                .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isNew ? "New server" : "Server “\(request.server.displayName)”").font(.r(22, .semibold))
                        .lineLimit(1)
                    Text(isNew ? "Any Linux server you can reach over SSH"
                               : "Name, address and SSH login")
                        .font(.r(13)).foregroundStyle(BP.ink2)
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                field("Name") {
                    SoftField { TextField("Name", text: $name, prompt: Text("e.g. London")) }
                }
                HStack(alignment: .top, spacing: 10) {
                    field("IP address") {
                        SoftField { TextField("IP address", text: $ip, prompt: Text("203.0.113.10")) }
                            .disabled(locked)
                    }
                    field("Port") {
                        SoftField { TextField("Port", text: $port, prompt: Text("22")) }
                            .disabled(locked)
                    }
                    .frame(width: 96)
                }
                field("User") {
                    SoftField { TextField("User", text: $user, prompt: Text("root")) }
                        .disabled(locked)
                }
                field("SSH login key (optional)") {
                    HStack(spacing: 8) {
                        SoftField { TextField("SSH key", text: $keyPath, prompt: Text("from ssh-agent / keychain")) }
                        Button("Choose…") { pickKey() }.buttonStyle(SoftButtonStyle())
                    }
                }
            }
            .padding(18)
            .bearCard(radius: 20)

            Group {
                if let p = problem {
                    Label(p, systemImage: "exclamationmark.triangle.fill").foregroundStyle(BP.honeyInk)
                } else if let e = saveError {
                    Label(e, systemImage: "exclamationmark.circle.fill").foregroundStyle(BP.berryInk)
                } else if locked {
                    Label("The VPN is using this server right now — you can only change its name.",
                          systemImage: "lock.fill").foregroundStyle(BP.ink2)
                } else if needsSetup || offerSetup {
                    Label(offerSetup ? "This server isn't set up yet. rbear logs in with your ssh and installs its own tunnel key — it can only forward ports."
                                     : "rbear logs in with your ssh and installs its own tunnel key — it can only forward ports.",
                          systemImage: "key.fill").foregroundStyle(BP.ink2)
                } else {
                    Label("The address stays the same — no need to set it up again.", systemImage: "checkmark.circle")
                        .foregroundStyle(BP.ink2)
                }
            }
            .font(.r(12))
            .lineSpacing(1.5)
            .fixedSize(horizontal: false, vertical: true)
            .transition(.opacity)

            HStack(spacing: 10) {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(PillButtonStyle(kind: .calm, height: 36))
                if offerSetup {
                    Button {
                        submit(setUp: false)
                    } label: {
                        HStack(spacing: 8) {
                            if saving { Spinner(tint: BP.ink2) }
                            Text("Save")
                        }
                    }
                    .buttonStyle(PillButtonStyle(kind: .calm, height: 36))
                    .disabled(!canSubmit)
                }
                Button {
                    submit(setUp: needsSetup || offerSetup)
                } label: {
                    HStack(spacing: 8) {
                        if saving && !offerSetup { Spinner(tint: BP.onHoney) }
                        Text(isNew ? "Add server" : (needsSetup || offerSetup ? "Save and set up" : "Save"))
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(PillButtonStyle(kind: .honey, height: 36))
                .disabled(!canSubmit)
            }
        }
    }

    private func field<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.r(12, .medium)).foregroundStyle(BP.ink2).padding(.leading, 4)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func submit(setUp: Bool) {
        guard canSubmit else { return }
        let sv = draft
        SSHKeyPaths.set(keyPath, for: sv.id)
        saveError = nil
        if setUp {
            withAnimation(Motion.spring) {
                runner = SetupRunner(server: sv, keyPath: keyPath, autoStart: autoStart)
            }
            return
        }
        guard var s = model.status?.settings, let i = s.servers.firstIndex(where: { $0.id == sv.id }) else { return }
        if s.servers[i] == sv { dismiss(); return }
        s.servers[i] = sv
        saving = true
        Task {
            defer { saving = false }
            // Errors show here in the sheet only, not again in the dashboard banner.
            if let e = await model.trySave(settings: s) { saveError = e } else { dismiss() }
        }
    }

    private func pickKey() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        panel.message = "Choose the private SSH key you use to log in to the server"
        if panel.runModal() == .OK, let url = panel.url {
            keyPath = (url.path as NSString).abbreviatingWithTildeInPath
        }
    }
}

/// The setup run: steps, errors, and what to do next.
struct SetupProgress: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var runner: SetupRunner
    var canGoBack: Bool
    var back: () -> Void
    var close: () -> Void
    private let hint = "ssh-add --apple-use-keychain ~/.ssh/id_ed25519"

    private var server: ServerProfile { runner.server }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                MascotBadge(state: runner.finished ? .connected : (runner.errorTitle != nil ? .error : .connecting), size: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text(runner.finished ? "Server is ready" : "Setting up server").font(.r(22, .semibold))
                        .contentTransition(.opacity)
                    HStack(spacing: 6) {
                        if !server.name.isEmpty {
                            Text(server.name).font(.r(13, .medium)).foregroundStyle(BP.ink)
                            Text("·").foregroundStyle(BP.ink3)
                        }
                        Text(server.endpoint).font(.system(size: 12, design: .monospaced)).foregroundStyle(BP.ink2)
                    }
                    .lineLimit(1)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                ForEach(runner.steps) { step in
                    HStack(spacing: 10) {
                        stepIcon(step.state).frame(width: 20)
                        Text(step.title)
                            .font(.r(14))
                            .foregroundStyle(step.state == .pending ? BP.ink3 : BP.ink)
                        Spacer()
                        if let n = step.note { Text(n).font(.r(12)).foregroundStyle(BP.ink2) }
                    }
                }
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(BP.well.opacity(0.7)))

            if !runner.fingerprints.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Server key fingerprint\(runner.fingerprints.count == 1 ? "" : "s")", systemImage: "key.viewfinder")
                        .font(.r(13, .medium)).foregroundStyle(BP.ink)
                    ForEach(runner.fingerprints, id: \.self) { fp in
                        Text(fp).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(BP.ink)
                            .textSelection(.enabled)
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    Text("Check it matches what your hosting provider shows.")
                        .font(.r(12)).foregroundStyle(BP.ink2)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(BP.lavender.opacity(0.10)))
                .transition(.opacity)
            }

            if let title = runner.errorTitle {
                VStack(alignment: .leading, spacing: 8) {
                    Label(title, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(BP.berryInk).font(.r(15, .medium))
                    if let d = runner.errorDetail {
                        ScrollView {
                            Text(d).font(.caption.monospaced()).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 110)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(BP.berry.opacity(0.10)))
                    }
                    if runner.showSSHHint {
                        Text("rbear uses your own ssh key. If the key has a passphrase, add it to the keychain — run this in Terminal:")
                            .font(.r(13)).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Text(hint).font(.callout.monospaced()).textSelection(.enabled)
                            Spacer()
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(hint, forType: .string)
                            } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.borderless).help("Copy")
                            .accessibilityLabel("Copy command")
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(BP.well))
                        Text(canGoBack ? "If you log in to the server with a different key, go back and choose it."
                                       : "If you log in to the server with a different key, choose it under “Edit” for this server.")
                            .font(.r(12)).foregroundStyle(BP.ink2)
                    }
                }
                .transition(.opacity)
            }

            if runner.finished {
                Label("Server added. The tunnel key can only forward ports — it can't open a shell.",
                      systemImage: "checkmark.seal.fill")
                    .font(.r(14))
                    .foregroundStyle(BP.forestInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }

            HStack(spacing: 10) {
                if runner.running { Spinner(tint: BP.honeyInk) }
                if runner.finishing {
                    Text("Finishing…").font(.r(13)).foregroundStyle(BP.ink2)
                }
                Spacer()
                if runner.finished {
                    Button("Done") { close() }
                        .buttonStyle(PillButtonStyle(kind: .calm, height: 36))
                    if !model.isInUse(server.id) {
                        Button(model.isOn ? "Switch to it" : "Turn on VPN") {
                            model.connect(to: server.id)
                            close()
                        }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(PillButtonStyle(kind: .honey, height: 36))
                        .disabled(model.vpnActionInFlight)
                    }
                } else {
                    if canGoBack && runner.errorTitle != nil && !runner.running {
                        Button("Back") { back() }
                            .buttonStyle(PillButtonStyle(kind: .ghost, height: 36))
                    }
                    // The last step runs in the VPN service and can't be cancelled.
                    Button(runner.running ? "Stop" : "Close") {
                        runner.stop()
                        close()
                    }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(PillButtonStyle(kind: .calm, height: 36))
                    .disabled(runner.finishing)
                    .help(runner.finishing ? "The VPN service is testing the tunnel and saving — this can't be stopped" : "")
                    if runner.errorTitle != nil && !runner.running {
                        Button("Try again") { runner.start() }
                            .keyboardShortcut(.defaultAction)
                            .buttonStyle(PillButtonStyle(kind: .honey, height: 36))
                    }
                }
            }
        }
        .animation(Motion.spring, value: runner.finished)
        .animation(Motion.spring, value: runner.errorTitle)
        .animation(Motion.spring, value: runner.fingerprints)
        .onAppear { if runner.autoStart { runner.start() } }
        .onDisappear { runner.stop() }
    }

    @ViewBuilder private func stepIcon(_ s: SetupRunner.StepState) -> some View {
        switch s {
        case .pending: Image(systemName: "circle").foregroundStyle(BP.ink3)
        case .running: Spinner(tint: BP.honeyInk)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(BP.forest)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(BP.berry)
        }
    }
}
