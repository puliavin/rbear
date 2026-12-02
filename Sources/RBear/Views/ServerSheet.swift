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
    private var locked: Bool { !isNew && model.endpointLocked(request.server.id) }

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
            return "Такой сервер уже есть в списке"
        }
        if locked, let o = original, o.endpoint != d.endpoint {
            return "Адрес сервера, через который работает VPN, можно менять только при выключенном VPN"
        }
        return nil
    }

    /// Setup must run: a new server, a changed endpoint, or one that isn't set up yet.
    private var needsSetup: Bool {
        guard let o = original, !isNew else { return true }
        return o.endpoint != draft.endpoint || !model.isSetUp(o.id)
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
                    Text(isNew ? "Новый сервер" : "Сервер «\(request.server.displayName)»").font(.r(22, .semibold))
                        .lineLimit(1)
                    Text(isNew ? "Любой Linux-сервер, куда вы ходите по SSH"
                               : "Название, адрес и вход по SSH")
                        .font(.r(13)).foregroundStyle(BP.ink2)
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                field("Название") {
                    SoftField { TextField("Название", text: $name, prompt: Text("например, Лондон")) }
                }
                HStack(alignment: .top, spacing: 10) {
                    field("IP-адрес") {
                        SoftField { TextField("IP-адрес", text: $ip, prompt: Text("203.0.113.10")) }
                            .disabled(locked)
                    }
                    field("Порт") {
                        SoftField { TextField("Порт", text: $port, prompt: Text("22")) }
                            .disabled(locked)
                    }
                    .frame(width: 96)
                }
                field("Пользователь") {
                    SoftField { TextField("Пользователь", text: $user, prompt: Text("root")) }
                        .disabled(locked)
                }
                field("SSH-ключ для входа (необязательно)") {
                    HStack(spacing: 8) {
                        SoftField { TextField("SSH-ключ", text: $keyPath, prompt: Text("из ssh-agent / связки ключей")) }
                        Button("Выбрать…") { pickKey() }.buttonStyle(SoftButtonStyle())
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
                    Label("VPN сейчас работает через этот сервер — можно поменять только название.",
                          systemImage: "lock.fill").foregroundStyle(BP.ink2)
                } else if needsSetup {
                    Label("rbear зайдёт на сервер вашим ssh и установит свой ключ туннеля — ему разрешён только проброс портов.",
                          systemImage: "key.fill").foregroundStyle(BP.ink2)
                } else {
                    Label("Адрес не меняется — повторная настройка не нужна.", systemImage: "checkmark.circle")
                        .foregroundStyle(BP.ink2)
                }
            }
            .font(.r(12))
            .lineSpacing(1.5)
            .fixedSize(horizontal: false, vertical: true)
            .transition(.opacity)

            HStack(spacing: 10) {
                Spacer()
                Button("Отмена") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(PillButtonStyle(kind: .calm, height: 36))
                Button {
                    submit()
                } label: {
                    HStack(spacing: 8) {
                        if saving { Spinner(tint: BP.onHoney) }
                        Text(isNew ? "Подключить сервер" : (needsSetup ? "Сохранить и настроить" : "Сохранить"))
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

    private func submit() {
        guard canSubmit else { return }
        let sv = draft
        SSHKeyPaths.set(keyPath, for: sv.id)
        saveError = nil
        if needsSetup {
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
            if await model.save(settings: s) { dismiss() } else { saveError = model.errorMessage }
        }
    }

    private func pickKey() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        panel.message = "Выберите приватный SSH-ключ для входа на сервер"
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
                    Text(runner.finished ? "Сервер готов" : "Подключение сервера").font(.r(22, .semibold))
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
                        Text("rbear использует ваш собственный ssh-ключ. Если ключ защищён паролем, добавьте его в связку ключей — выполните в Терминале:")
                            .font(.r(13)).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Text(hint).font(.callout.monospaced()).textSelection(.enabled)
                            Spacer()
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(hint, forType: .string)
                            } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.borderless).help("Скопировать")
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(BP.well))
                        Text(canGoBack ? "Если вы входите на сервер другим ключом, вернитесь назад и укажите путь к нему."
                                       : "Если вы входите на сервер другим ключом, укажите его в «Изменить» у этого сервера.")
                            .font(.r(12)).foregroundStyle(BP.ink2)
                    }
                }
                .transition(.opacity)
            }

            if runner.finished {
                Label("Сервер подключён. Ключ туннеля может только пробрасывать порты — shell через него не открыть.",
                      systemImage: "checkmark.seal.fill")
                    .font(.r(14))
                    .foregroundStyle(BP.forestInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }

            HStack(spacing: 10) {
                if runner.running { Spinner(tint: BP.honeyInk) }
                Spacer()
                if runner.finished {
                    Button("Готово") { close() }
                        .buttonStyle(PillButtonStyle(kind: .calm, height: 36))
                    if !model.isInUse(server.id) {
                        Button(model.isOn ? "Переключиться на него" : "Включить VPN") {
                            model.connect(to: server.id)
                            close()
                        }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(PillButtonStyle(kind: .honey, height: 36))
                        .disabled(model.vpnActionInFlight)
                    }
                } else {
                    if canGoBack && runner.errorTitle != nil && !runner.running {
                        Button("Назад") { back() }
                            .buttonStyle(PillButtonStyle(kind: .ghost, height: 36))
                    }
                    Button(runner.running ? "Остановить" : "Закрыть") {
                        runner.stop()
                        close()
                    }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(PillButtonStyle(kind: .calm, height: 36))
                    if runner.errorTitle != nil && !runner.running {
                        Button("Повторить") { runner.start() }
                            .keyboardShortcut(.defaultAction)
                            .buttonStyle(PillButtonStyle(kind: .honey, height: 36))
                    }
                }
            }
        }
        .animation(Motion.spring, value: runner.finished)
        .animation(Motion.spring, value: runner.errorTitle)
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
