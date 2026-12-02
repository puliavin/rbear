import SwiftUI
import RBearCore

/// Content of the menu bar popover.
struct MenuContent: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            hero

            if model.showEmergency {
                EmergencyBanner(compact: true).transition(.blurReplace)
            }
            if model.helper.needsAttention {
                HelperBanner(compact: true).transition(.blurReplace)
            } else if model.needsSetup {
                setupCard.transition(.blurReplace)
            }

            if let e = model.errorMessage {
                ErrorBanner(text: e) { withAnimation(Motion.spring) { model.errorMessage = nil } }
                    .transition(.blurReplace)
            }

            if model.helper == .ok && !model.needsSetup {
                toggleButton
                if let s = model.status {
                    if s.desiredOn || model.isConnected { statChips(s).transition(.blurReplace) }
                    serverInfo(s)
                }
            }

            footer
        }
        .padding(14)
        .frame(width: 340)
        .background(BP.paper)
        .fontDesign(.rounded)
        .foregroundStyle(BP.ink)
        .animation(Motion.spring, value: model.bearState)
        .animation(Motion.spring, value: model.helper)
        .animation(Motion.spring, value: model.errorMessage)
        .animation(Motion.spring, value: model.showEmergency)
    }

    // MARK: Hero

    private var hero: some View {
        let state = model.bearState
        return HStack(spacing: 14) {
            MascotBadge(state: state, size: 76)
            VStack(alignment: .leading, spacing: 3) {
                Text("rbear")
                    .font(.r(12, .medium))
                    .foregroundStyle(BP.ink3)
                    .tracking(0.6)
                Text(model.stateTitle)
                    .font(.r(18, .semibold))
                    .foregroundStyle(state.ink)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                subtitle
                    .font(.r(13))
                    .foregroundStyle(BP.ink2)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if model.vpnActionInFlight || model.status?.phase == .connecting {
                Spinner(tint: BP.honeyInk)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(LinearGradient(colors: [state.tint.opacity(0.20), state.tint.opacity(0.05)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(BP.card))
                .shadow(color: BP.shadow, radius: 12, y: 4)
        )
    }

    @ViewBuilder private var subtitle: some View {
        if model.quitting {
            Text("Выключаю VPN и выхожу…")
        } else {
            switch model.helper {
            case .unknown: Text("Ищу помощника…")
            case .ok:
                if model.needsSetup {
                    Text("Укажите сервер — и в путь")
                } else if let s = model.status {
                    switch s.phase {
                    case .connected:
                        HStack(spacing: 0) {
                            Text("Защищён · ")
                            LiveDuration(since: s.connectedSince)
                        }
                    case .degraded: Text(nonEmpty(s.message) ?? "Часть соединений барахлит")
                    case .connecting: Text(nonEmpty(s.message) ?? "Ищу дорогу к серверу…")
                    case .error: Text(nonEmpty(s.message) ?? "Интернет заблокирован, утечек нет")
                    case .off: Text("Медведь спит · интернет напрямую")
                    case .notSetUp: Text("Укажите сервер — и в путь")
                    }
                }
            case .noPermission: Text("Нужна учётная запись администратора")
            default: Text("Без помощника медведь не может работать")
            }
        }
    }

    private func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.isEmpty else { return nil }
        return s
    }

    // MARK: Toggle

    private var toggleButton: some View {
        Button {
            model.toggleVPN()
        } label: {
            HStack(spacing: 8) {
                if model.vpnActionInFlight {
                    Spinner(tint: model.isOn ? BP.ink2 : BP.onHoney)
                } else {
                    Image(systemName: "power").font(.system(size: 14, weight: .semibold))
                }
                Text(model.isOn ? "Выключить" : "Включить")
            }
        }
        .buttonStyle(PillButtonStyle(kind: model.isOn ? .calm : .honey, height: 46, fullWidth: true))
        .disabled(!model.canToggleVPN)
        .help(model.isOn ? "Выключить VPN" : "Включить VPN")
    }

    // MARK: Stats

    private func statChips(_ s: DaemonStatus) -> some View {
        HStack(spacing: 8) {
            chip("пинг", symbol: "timer", tint: BP.honey, Fmt.ms(s.tunnelLatencyMs))
            chip("загрузка", symbol: "arrow.down", tint: BP.sky, Fmt.rate(s.downloadBytesPerSec))
            chip("отдача", symbol: "arrow.up", tint: BP.peach, Fmt.rate(s.uploadBytesPerSec))
        }
    }

    private func chip(_ title: String, symbol: String, tint: Color, _ value: String) -> some View {
        let parts = value.components(separatedBy: Fmt.nbsp)
        let number = parts.first ?? value
        let unit = parts.count > 1 ? parts.dropFirst().joined(separator: " ") : ""
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(tint)
                Text(title).font(.r(11)).foregroundStyle(BP.ink2)
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(number).font(.r(18, .semibold)).monospacedDigit().foregroundStyle(BP.ink)
                    .contentTransition(.numericText())
                Text(unit).font(.r(11)).foregroundStyle(BP.ink2)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(tint.opacity(0.12)))
        .accessibilityElement(children: .combine)
    }

    private func serverInfo(_ s: DaemonStatus) -> some View {
        let sv = model.activeServer
        let on = s.desiredOn
        return VStack(spacing: 10) {
            HStack(spacing: 10) {
                IconBadge(symbol: "server.rack", tint: on ? BP.forest : BP.lavender, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(on ? "через" : "сервер").foregroundStyle(BP.ink2)
                        Text(sv?.displayName ?? "—").fontWeight(.semibold).foregroundStyle(BP.ink)
                    }
                    .font(.r(14))
                    .lineLimit(1)
                    Text(sv.map { "\($0.user)@\($0.ip)" } ?? "")
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(BP.ink2)
                        .lineLimit(1)
                        .textSelection(.enabled)
                }
                .contentTransition(.opacity)
                Spacer(minLength: 6)
                if model.servers.count > 1 { ServerPicker() }
            }
            Rectangle().fill(BP.line).frame(height: 1)
            infoRow("globe", "Публичный IP", s.publicIP ?? "—")
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(BP.well.opacity(0.7)))
        .animation(Motion.spring, value: s.activeServerID)
    }

    private func infoRow(_ symbol: String, _ title: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(BP.ink3).frame(width: 16)
            Text(title).font(.r(13)).foregroundStyle(BP.ink2)
            Spacer(minLength: 8)
            Text(value).font(.r(13, .medium)).monospacedDigit().foregroundStyle(BP.ink).textSelection(.enabled)
        }
    }

    // MARK: Setup

    private var setupCard: some View {
        let def = model.status?.settings.defaultServer
        return BannerCard(tint: BP.honey, ink: BP.honeyInk, symbol: def == nil ? "plus" : "server.rack",
                          title: def.map { "Сервер «\($0.displayName)» не настроен" } ?? "Добавим первый сервер",
                          text: def == nil ? "Нужен Linux-сервер с доступом по SSH — rbear сам установит на него ключ туннеля."
                                           : "Ключ туннеля ещё не установлен на сервер. Настройка займёт полминуты.",
                          compact: true) {
            Button(def == nil ? "Добавить сервер…" : "Настроить сервер…") { model.beginSetup() }
                .buttonStyle(PillButtonStyle(kind: .honey, height: 36, fullWidth: true))
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            FooterButton(title: "Панель", symbol: "square.grid.2x2", subtitle: "статистика") {
                Dashboard.open()
            }
            FooterButton(title: model.quitting ? "Выключаю VPN…" : "Выйти", symbol: "power",
                         subtitle: model.isOn ? "выключит VPN" : "до встречи") {
                NSApp.terminate(nil)
            }
            .disabled(model.quitting)
        }
    }
}

/// Soft footer button with icon, title and a short hint.
struct FooterButton: View {
    var title: String
    var symbol: String
    var subtitle: String?
    var action: () -> Void
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(BP.ink2)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(BP.card))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.r(13, .medium)).foregroundStyle(BP.ink).lineLimit(1)
                    if let subtitle {
                        Text(subtitle).font(.r(11)).foregroundStyle(BP.ink2).lineLimit(1).minimumScaleFactor(0.85)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(hover && enabled ? BP.well : BP.well.opacity(0.55)))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(enabled ? 1 : 0.55)
            .animation(Motion.soft, value: hover)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// Compact server switcher for the popover: default first, checkmark on the active one.
/// While on, choosing a server switches live; while off, it connects through it.
struct ServerPicker: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Menu {
            Picker("Сервер", selection: Binding(
                get: { model.isOn ? model.status?.activeServerID ?? "" : "" },
                set: { id in if !model.isInUse(id) { model.connect(to: id) } })) {
                ForEach(model.serversDefaultFirst) { sv in
                    Text(title(sv)).tag(sv.id)
                        .selectionDisabled(!model.isSetUp(sv.id))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Управлять серверами…") { Dashboard.open(tab: .servers) }
        } label: {
            HStack(spacing: 4) {
                Text("Сменить")
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold))
            }
            .font(.r(12, .medium))
            .foregroundStyle(BP.ink)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Capsule(style: .continuous).fill(BP.card))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(model.vpnActionInFlight || model.quitting)
        .help(model.isOn ? "Переключить сервер на ходу" : "Включить VPN через другой сервер")
    }

    private func title(_ sv: ServerProfile) -> String {
        var t = sv.displayName
        if model.isDefault(sv.id) { t += " · по умолчанию" }
        if !model.isSetUp(sv.id) { t += " · нужна настройка" }
        return t
    }
}
