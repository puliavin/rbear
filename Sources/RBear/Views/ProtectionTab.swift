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
                    EmptyHint(symbol: "lock.shield", text: "No data from the VPN service")
                }
            }
            .padding(20)
        }
    }

    private func killSwitchCard(_ s: DaemonStatus) -> some View {
        Card("Kill switch", symbol: "shield.lefthalf.filled", tint: BP.teal) {
            HStack(spacing: 16) {
                IconBadge(symbol: s.killSwitch ? "lock.shield.fill" : "shield.slash", tint: s.killSwitch ? BP.forest : BP.bark,
                          size: 54, solid: s.killSwitch)
                VStack(alignment: .leading, spacing: 5) {
                    Text(s.killSwitch ? "On — traffic outside the tunnel is blocked" : "Off — traffic goes direct")
                        .font(.r(16, .medium))
                        .foregroundStyle(s.killSwitch ? BP.forestInk : BP.ink)
                    Text("When the VPN is on, pf rules only let through the tunnel, SSH to the server, DHCP\(s.settings.allowLAN && !s.locked ? " and your local network" : ""). If the tunnel drops, the internet is blocked instead of going around it.")
                        .font(.r(13)).foregroundStyle(BP.ink2).lineSpacing(1.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 10) {
                flag("rbear rules (anchor \(RB.anchor))", s.killSwitch)
                flag("Packet filter (pf)", s.pfEnabled)
                flag("Local network", s.settings.allowLAN && !s.locked, onText: "allowed", offText: "blocked")
            }
        }
    }

    private func flag(_ title: String, _ on: Bool, onText: String = "on", offText: String = "off") -> some View {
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
            Text("All DNS queries should go through the tunnel (\(RB.tunDNS)); port 53 outside the tunnel is blocked.")
                .font(.r(13)).foregroundStyle(BP.ink2)
            if s.dnsServices.isEmpty {
                Text("No network services").font(.r(13)).foregroundStyle(BP.ink2)
            } else {
                VStack(spacing: 2) {
                    ForEach(Array(s.dnsServices.enumerated()), id: \.element.id) { i, d in
                        let tunneled = d.servers.contains(RB.tunDNS)
                        SoftRow(index: i) {
                            Image(systemName: tunneled ? "checkmark.shield.fill" : "circle.dashed")
                                .foregroundStyle(tunneled ? BP.forest : BP.ink3)
                            Text(d.name).font(.r(13))
                            Spacer()
                            Text(d.servers.isEmpty ? "automatic (DHCP)" : d.servers)
                                .font(.system(size: 12, design: .monospaced)).foregroundStyle(BP.ink2)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }

    private func leakCard(_ s: DaemonStatus) -> some View {
        Card("Leak check", symbol: "drop.fill", tint: BP.lavender,
             trailing: AnyView(
                Button {
                    requestedAt = Date()
                    Task { await model.perform(Request(.leakCheck), timeout: 15) }
                } label: {
                    HStack(spacing: 8) {
                        if leakRunning { Spinner(tint: BP.onHoney) }
                        Text(leakRunning ? "Checking…" : "Check for leaks")
                    }
                }
                .buttonStyle(PillButtonStyle(kind: .honey, height: 34))
                .disabled(leakRunning || model.helper != .ok || !model.isConnected))) {
            Text("Several independent services report which IP they see you from. Every answer should match the server's IP.")
                .font(.r(13)).foregroundStyle(BP.ink2)
            if model.helper == .ok && !model.isConnected && !leakRunning {
                Text("The check is available when the VPN is connected.").font(.r(13)).foregroundStyle(BP.ink2)
            }
            if let r = s.lastLeakCheck {
                HStack(spacing: 14) {
                    IconBadge(symbol: r.leak ? "exclamationmark.triangle.fill" : "checkmark.seal.fill",
                              tint: r.leak ? BP.berry : BP.forest, size: 44, solid: true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(r.leak ? "Leak detected!" : "No leaks found")
                            .font(.r(16, .medium)).foregroundStyle(r.leak ? BP.berryInk : BP.forestInk)
                        Text("Expected IP: \(r.expectedIP) · \(Fmt.dateTime(r.date))")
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
                                Text(p.error ?? "no reply").font(.r(13)).foregroundStyle(BP.ink2).lineLimit(1)
                            }
                        }
                    }
                }
            } else if !leakRunning {
                Text("No check has run yet.").font(.r(13)).foregroundStyle(BP.ink2)
            }
        }
    }
}
