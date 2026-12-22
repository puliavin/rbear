import SwiftUI
import RBearCore

struct OverviewTab: View {
    @EnvironmentObject var model: AppModel
    @State private var points: [ChartPoint] = []
    @Environment(\.uiVisible) private var visible

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                hero
                WiFiLoginHint()
                if let s = model.status, model.hasLiveStatus {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 14)], spacing: 14) {
                        StatTile(title: "Public IP", value: s.publicIP ?? "—", symbol: "globe", tint: BP.teal,
                                 footnote: "what websites see")
                        StatTile(title: "Server", value: model.activeServer?.displayName ?? "—",
                                 symbol: "server.rack", tint: BP.lavender,
                                 footnote: model.activeServer?.endpoint ?? "none selected")
                        StatTile(title: "Latency", value: Fmt.ms(s.tunnelLatencyMs), symbol: "timer", tint: BP.honey,
                                 footnote: "server ping: \(Fmt.ms(s.serverPingMs))")
                        StatTile(title: "Download", value: Fmt.rate(s.downloadBytesPerSec), symbol: "arrow.down", tint: BP.sky,
                                 footnote: "this session: \(Fmt.bytes(s.sessionDownload))")
                        StatTile(title: "Upload", value: Fmt.rate(s.uploadBytesPerSec), symbol: "arrow.up", tint: BP.peach,
                                 footnote: "this session: \(Fmt.bytes(s.sessionUpload))")
                        StatTile(title: "SSH connections", value: proxySummary(s), symbol: "point.3.connected.trianglepath.dotted",
                                 tint: BP.forest, footnote: "open connections: \(s.openConnections)")
                    }
                    Card("Latency over the last hour", symbol: "chart.xyaxis.line", tint: BP.honey) {
                        LatencyChart(points: points).frame(height: 230)
                    }
                }
            }
            .padding(20)
        }
        .task(id: visible) {
            guard visible else { return }
            while !Task.isCancelled {
                await loadHistory()
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
        }
    }

    private func proxySummary(_ s: DaemonStatus) -> String {
        let bulk = s.proxies.filter { $0.group == .bulk }
        guard !bulk.isEmpty else { return "—" }
        return "\(bulk.filter { $0.state == .up }.count) of \(bulk.count)"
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
                if model.hasLiveStatus, let s {
                    if let m = s.message, !m.isEmpty {
                        Text(m).font(.r(15)).foregroundStyle(BP.ink2).fixedSize(horizontal: false, vertical: true)
                    }
                    if let since = s.connectedSince, s.phase == .connected || s.phase == .degraded {
                        HStack(spacing: 6) {
                            Image(systemName: "clock").foregroundStyle(BP.ink3)
                            Text("Online for").foregroundStyle(BP.ink2)
                            LiveDuration(since: since).fontWeight(.medium).foregroundStyle(BP.ink)
                            Text("· since \(Fmt.time(since))").foregroundStyle(BP.ink2)
                        }
                        .font(.r(13))
                    }
                } else if model.helper.needsInstall {
                    Text("To wake the bear up, install the VPN service — it's a one-time step with your Mac password.")
                        .font(.r(15)).foregroundStyle(BP.ink2)
                }
                // A different service version still gets a working "Turn off".
                if model.helper == .ok || (model.hasLiveStatus && model.isOn) {
                    Group {
                        if model.needsSetup {
                            Button(model.hasServers ? "Set up server…" : "Add server…") { model.beginSetup() }
                            .buttonStyle(PillButtonStyle(kind: .honey, height: 44))
                        } else {
                            HStack(spacing: 10) {
                                Button {
                                    model.toggleVPN()
                                } label: {
                                    HStack(spacing: 8) {
                                        if model.vpnActionInFlight {
                                            Spinner(tint: model.isOn ? BP.ink2 : BP.onHoney)
                                        } else {
                                            Image(systemName: "power").font(.system(size: 14, weight: .semibold))
                                        }
                                        Text(model.isOn ? "Turn off VPN" : "Turn on VPN")
                                    }
                                    .frame(minWidth: 150)
                                }
                                .buttonStyle(PillButtonStyle(kind: model.isOn ? .calm : .honey, height: 44))
                                .disabled(!model.canToggleVPN)
                                .help(model.powerHint)
                                LockButton(size: 44)
                            }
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
