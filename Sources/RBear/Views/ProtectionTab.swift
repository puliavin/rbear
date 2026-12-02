import SwiftUI
import RBearCore

struct ProtectionTab: View {
    @EnvironmentObject var model: AppModel
    @State private var requestedAt: Date?

    private var leakRunning: Bool {
        if model.status?.leakCheckRunning == true { return true }
        if let r = requestedAt, Date().timeIntervalSince(r) < 5,
           (model.status?.lastLeakCheck?.date ?? .distantPast) < r { return true }
        return false
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let s = model.status {
                    killSwitchCard(s)
                    dnsCard(s)
                    leakCard(s)
                } else {
                    EmptyHint(symbol: "lock.shield", text: "Нет данных от службы VPN")
                }
            }
            .padding(20)
        }
    }

    private func killSwitchCard(_ s: DaemonStatus) -> some View {
        Card("Блокировка трафика (kill switch)", symbol: "shield.lefthalf.filled", tint: BP.teal) {
            HStack(spacing: 16) {
                IconBadge(symbol: s.killSwitch ? "lock.shield.fill" : "shield.slash", tint: s.killSwitch ? BP.forest : BP.bark,
                          size: 54, solid: s.killSwitch)
                VStack(alignment: .leading, spacing: 5) {
                    Text(s.killSwitch ? "Включён — трафик мимо туннеля заблокирован" : "Выключен — трафик идёт напрямую")
                        .font(.r(16, .medium))
                        .foregroundStyle(s.killSwitch ? BP.forestInk : BP.ink)
                    Text("Когда VPN включён, правила pf пропускают только туннель, SSH до сервера, DHCP\(s.settings.allowLAN ? " и локальную сеть" : ""). Если туннель падает, интернет блокируется, а не уходит в обход.")
                        .font(.r(13)).foregroundStyle(BP.ink2).lineSpacing(1.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 10) {
                flag("Правила rbear (якорь \(RB.anchor))", s.killSwitch)
                flag("Пакетный фильтр (pf)", s.pfEnabled)
                flag("Локальная сеть", s.settings.allowLAN, onText: "разрешена", offText: "запрещена")
            }
        }
    }

    private func flag(_ title: String, _ on: Bool, onText: String = "включено", offText: String = "выключено") -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.r(12)).foregroundStyle(BP.ink2).lineLimit(1).minimumScaleFactor(0.8)
            HStack(spacing: 6) {
                Image(systemName: on ? "checkmark.circle.fill" : "minus.circle.fill")
                    .foregroundStyle(on ? BP.forest : BP.ink3)
                Text(on ? onText : offText).font(.r(14, .medium)).foregroundStyle(on ? BP.forestInk : BP.ink2)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(BP.well.opacity(0.7)))
    }

    private func dnsCard(_ s: DaemonStatus) -> some View {
        Card("DNS", symbol: "network", tint: BP.sky) {
            Text("Все DNS-запросы должны идти через туннель (\(RB.tunDNS)); порт 53 мимо туннеля заблокирован.")
                .font(.r(13)).foregroundStyle(BP.ink2)
            if s.dnsServices.isEmpty {
                Text("Нет сетевых служб").font(.r(13)).foregroundStyle(BP.ink2)
            } else {
                VStack(spacing: 2) {
                    ForEach(Array(s.dnsServices.enumerated()), id: \.element.id) { i, d in
                        let tunneled = d.servers.contains(RB.tunDNS)
                        SoftRow(index: i) {
                            Image(systemName: tunneled ? "checkmark.shield.fill" : "circle.dashed")
                                .foregroundStyle(tunneled ? BP.forest : BP.ink3)
                            Text(d.name).font(.r(13))
                            Spacer()
                            Text(d.servers.isEmpty ? "автоматически (DHCP)" : d.servers)
                                .font(.system(size: 12, design: .monospaced)).foregroundStyle(BP.ink2)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }

    private func leakCard(_ s: DaemonStatus) -> some View {
        Card("Проверка утечек", symbol: "drop.fill", tint: BP.lavender,
             trailing: AnyView(
                Button {
                    requestedAt = Date()
                    Task { await model.perform(Request(.leakCheck), timeout: 15) }
                } label: {
                    HStack(spacing: 8) {
                        if leakRunning { Spinner(tint: BP.onHoney) }
                        Text(leakRunning ? "Проверяю…" : "Проверить утечки")
                    }
                }
                .buttonStyle(PillButtonStyle(kind: .honey, height: 34))
                .disabled(leakRunning || model.helper != .ok || !model.isConnected))) {
            Text("Несколько независимых сервисов сообщают, с какого IP они вас видят. Все ответы должны совпасть с IP сервера.")
                .font(.r(13)).foregroundStyle(BP.ink2)
            if model.helper == .ok && !model.isConnected && !leakRunning {
                Text("Проверка доступна, когда VPN подключён.").font(.r(13)).foregroundStyle(BP.ink2)
            }
            if let r = s.lastLeakCheck {
                HStack(spacing: 14) {
                    IconBadge(symbol: r.leak ? "exclamationmark.triangle.fill" : "checkmark.seal.fill",
                              tint: r.leak ? BP.berry : BP.forest, size: 44, solid: true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(r.leak ? "Обнаружена утечка!" : "Утечек не обнаружено")
                            .font(.r(16, .medium)).foregroundStyle(r.leak ? BP.berryInk : BP.forestInk)
                        Text("Ожидаемый IP: \(r.expectedIP) · \(Fmt.dateTime(r.date))")
                            .font(.r(13)).foregroundStyle(BP.ink2)
                    }
                }
                .padding(.vertical, 2)
                VStack(spacing: 2) {
                    ForEach(Array(r.probes.enumerated()), id: \.element.service) { i, p in
                        SoftRow(index: i) {
                            Image(systemName: p.ok ? "checkmark.circle.fill" : (p.ip == nil ? "questionmark.circle" : "xmark.octagon.fill"))
                                .foregroundStyle(p.ok ? BP.forest : (p.ip == nil ? BP.ink3 : BP.berry))
                            Text(p.service).font(.r(13))
                            Spacer()
                            if let ip = p.ip {
                                Text(ip).font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(p.ok ? BP.ink2 : BP.berryInk)
                                    .textSelection(.enabled)
                            } else {
                                Text(p.error ?? "нет ответа").font(.r(13)).foregroundStyle(BP.ink2).lineLimit(1)
                            }
                        }
                    }
                }
            } else if !leakRunning {
                Text("Проверка ещё не запускалась.").font(.r(13)).foregroundStyle(BP.ink2)
            }
        }
    }
}
