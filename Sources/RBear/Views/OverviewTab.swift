import SwiftUI
import RBearCore

struct OverviewTab: View {
    @EnvironmentObject var model: AppModel
    @State private var points: [ChartPoint] = []

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                hero
                if let s = model.status, model.helper == .ok {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 14)], spacing: 14) {
                        StatTile(title: "Публичный IP", value: s.publicIP ?? "—", symbol: "globe", tint: BP.teal,
                                 footnote: "так вас видят сайты")
                        StatTile(title: "Сервер", value: model.activeServer?.displayName ?? "—",
                                 symbol: "server.rack", tint: BP.lavender,
                                 footnote: model.activeServer?.endpoint ?? "не выбран")
                        StatTile(title: "Задержка", value: Fmt.ms(s.tunnelLatencyMs), symbol: "timer", tint: BP.honey,
                                 footnote: "пинг сервера: \(Fmt.ms(s.serverPingMs))")
                        StatTile(title: "Загрузка", value: Fmt.rate(s.downloadBytesPerSec), symbol: "arrow.down", tint: BP.sky,
                                 footnote: "с момента включения: \(Fmt.bytes(s.sessionDownload))")
                        StatTile(title: "Отдача", value: Fmt.rate(s.uploadBytesPerSec), symbol: "arrow.up", tint: BP.peach,
                                 footnote: "с момента включения: \(Fmt.bytes(s.sessionUpload))")
                        StatTile(title: "SSH-соединения", value: proxySummary(s), symbol: "point.3.connected.trianglepath.dotted",
                                 tint: BP.forest, footnote: "открытых соединений: \(s.openConnections)")
                    }
                    Card("Задержка за последний час", symbol: "chart.xyaxis.line", tint: BP.honey) {
                        LatencyChart(points: points).frame(height: 230)
                    }
                }
            }
            .padding(20)
        }
        .task {
            while !Task.isCancelled {
                await loadHistory()
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
        }
    }

    private func proxySummary(_ s: DaemonStatus) -> String {
        let bulk = s.proxies.filter { $0.group == .bulk }
        guard !bulk.isEmpty else { return "—" }
        return "\(bulk.filter { $0.state == .up }.count) из \(bulk.count)"
    }

    private func loadHistory() async {
#if DEBUG
        if model.debugFrozen { points = model.debugHistory.map { ChartData.points($0.samples) } ?? []; return }
#endif
        guard model.helper == .ok,
              let r = try? await Daemon.send(Request(.history, rangeSeconds: 3600), timeout: 10),
              let h = r.history else { return }
        points = ChartData.points(h.samples)
    }

    private var hero: some View {
        let s = model.status
        let state = model.bearState
        return HStack(spacing: 26) {
            MascotBadge(state: state, size: 150)
            VStack(alignment: .leading, spacing: 8) {
                Text(model.stateTitle)
                    .font(.r(28, .semibold))
                    .foregroundStyle(state.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                if model.helper == .ok, let s {
                    if let m = s.message, !m.isEmpty {
                        Text(m).font(.r(15)).foregroundStyle(BP.ink2).fixedSize(horizontal: false, vertical: true)
                    }
                    if let since = s.connectedSince, s.phase == .connected || s.phase == .degraded {
                        HStack(spacing: 6) {
                            Image(systemName: "clock").foregroundStyle(BP.ink3)
                            Text("В сети").foregroundStyle(BP.ink2)
                            LiveDuration(since: since).fontWeight(.medium).foregroundStyle(BP.ink)
                            Text("· с \(Fmt.time(since))").foregroundStyle(BP.ink2)
                        }
                        .font(.r(13))
                    } else {
                        HStack(spacing: 6) {
                            Image(systemName: "clock").foregroundStyle(BP.ink3)
                            Text("Состояние держится").foregroundStyle(BP.ink2)
                            LiveDuration(since: s.phaseSince).foregroundStyle(BP.ink)
                        }
                        .font(.r(13))
                    }
                } else if model.helper.needsAttention {
                    Text("Чтобы медведь заработал, установите службу VPN — это один раз и с паролем от Mac.")
                        .font(.r(15)).foregroundStyle(BP.ink2)
                }
                if model.helper == .ok {
                    Group {
                        if model.needsSetup {
                            Button(model.hasServers ? "Настроить сервер…" : "Добавить сервер…") { model.beginSetup() }
                            .buttonStyle(PillButtonStyle(kind: .honey, height: 44))
                        } else {
                            Button {
                                model.toggleVPN()
                            } label: {
                                HStack(spacing: 8) {
                                    if model.vpnActionInFlight {
                                        Spinner(tint: model.isOn ? BP.ink2 : BP.onHoney)
                                    } else {
                                        Image(systemName: "power").font(.system(size: 14, weight: .semibold))
                                    }
                                    Text(model.isOn ? "Выключить VPN" : "Включить VPN")
                                }
                                .frame(minWidth: 150)
                            }
                            .buttonStyle(PillButtonStyle(kind: model.isOn ? .calm : .honey, height: 44))
                            .disabled(!model.canToggleVPN)
                        }
                    }
                    .padding(.top, 8)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(26)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(LinearGradient(colors: [state.tint.opacity(0.20), state.tint.opacity(0.03)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(BP.card))
                .shadow(color: BP.shadow, radius: 16, y: 6)
        )
        .animation(Motion.spring, value: state)
    }
}
