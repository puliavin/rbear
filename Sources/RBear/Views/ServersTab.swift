import SwiftUI
import RBearCore

/// The list of SSH servers: default, status, connect, set up, edit, delete.
struct ServersTab: View {
    @EnvironmentObject var model: AppModel
    @State private var pendingDelete: ServerProfile?
    @State private var busyID: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if model.helper != .ok {
                    EmptyHint(symbol: "server.rack", text: "Servers will show up once the VPN service is running")
                        .padding(.vertical, 40)
                        .bearCard()
                } else if !model.hasServers {
                    emptyState
                } else {
                    header
                    ForEach(model.servers) { sv in
                        ServerRow(server: sv, busy: busyID == sv.id,
                                  onDefault: { makeDefault(sv) },
                                  onDelete: { pendingDelete = sv })
                            .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.97)),
                                                    removal: .opacity))
                    }
                    footnote
                }
            }
            .padding(20)
            .animation(Motion.spring, value: model.servers)
            .animation(Motion.spring, value: model.status?.activeServerID)
        }
        .confirmationDialog(pendingDelete.map { "Remove server “\($0.displayName)”?" } ?? "",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            presenting: pendingDelete) { sv in
            Button("Remove", role: .destructive) { delete(sv) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("rbear will forget the server and its keys. The tunnel key stays on the server in ~/.ssh/authorized_keys.")
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Your servers").font(.r(17, .medium))
                (Text("The ") + Text(Image(systemName: "star.fill")).foregroundColor(BP.honey)
                 + Text(" marks the default server — the one “Turn on” uses."))
                    .font(.r(12)).foregroundStyle(BP.ink2)
            }
            Spacer()
            Button { model.setupRequest = .add() } label: {
                Label("Add server", systemImage: "plus")
            }
            .buttonStyle(PillButtonStyle(kind: .honey, height: 38))
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 2)
    }

    private var footnote: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.triangle.swap").foregroundStyle(BP.ink3)
            Text("You can switch servers on the fly — here or in the bear menu. The kill switch lets SSH through to every server in the list, so you can add a new one without turning the VPN off.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.r(12)).foregroundStyle(BP.ink2).lineSpacing(1.5)
        .padding(.horizontal, 8).padding(.top, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            MascotBadge(state: .attention, size: 132)
            Text("No servers yet").font(.r(22, .semibold))
            Text("Add a Linux server you can reach over SSH. rbear installs its own tunnel key on it — the key can only forward ports.")
                .font(.r(14)).foregroundStyle(BP.ink2).multilineTextAlignment(.center).lineSpacing(2)
                .frame(maxWidth: 420)
                .fixedSize(horizontal: false, vertical: true)
            Button { model.setupRequest = .add() } label: {
                Label("Add server", systemImage: "plus")
            }
            .buttonStyle(PillButtonStyle(kind: .honey, height: 44))
            .padding(.top, 6)
        }
        .padding(.vertical, 36).padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
        .bearCard(radius: 24)
    }

    private func makeDefault(_ sv: ServerProfile) {
        guard busyID == nil, !model.isDefault(sv.id) else { return }
        busyID = sv.id
        Task {
            defer { busyID = nil }
            await model.makeDefault(sv.id)
        }
    }

    private func delete(_ sv: ServerProfile) {
        guard busyID == nil else { return }
        busyID = sv.id
        Task {
            defer { busyID = nil }
            await model.delete(sv.id)
        }
    }
}

/// One server: star (default), name + endpoint, status badge, actions.
struct ServerRow: View {
    @EnvironmentObject var model: AppModel
    var server: ServerProfile
    var busy: Bool
    var onDefault: () -> Void
    var onDelete: () -> Void
    @State private var hover = false

    private var isDefault: Bool { model.isDefault(server.id) }
    private var setUp: Bool { model.isSetUp(server.id) }
    private var inUse: Bool { model.isInUse(server.id) }
    private var connecting: Bool { inUse && (model.phase == .connecting || model.vpnActionInFlight) }

    private var tint: Color { inUse ? BP.forest : (setUp ? BP.lavender : BP.honey) }

    var body: some View {
        HStack(spacing: 14) {
            starButton
            IconBadge(symbol: "server.rack", tint: tint, size: 40, solid: inUse)
            VStack(alignment: .leading, spacing: 4) {
                Text(server.displayName).font(.r(16, .medium)).foregroundStyle(BP.ink).lineLimit(1)
                Text(server.endpoint)
                    .font(.system(size: 12, design: .monospaced)).foregroundStyle(BP.ink2)
                    .lineLimit(1).textSelection(.enabled)
            }
            .layoutPriority(1)
            Spacer(minLength: 10)
            statusBadge
            primaryAction
            moreMenu
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(LinearGradient(colors: [tint.opacity(inUse ? 0.16 : 0), tint.opacity(inUse ? 0.03 : 0)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(BP.card))
                .shadow(color: BP.shadow, radius: hover ? 16 : 12, y: hover ? 6 : 4)
        )
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
            .strokeBorder(BP.forest.opacity(inUse ? 0.35 : 0), lineWidth: 1))
        .offset(y: hover ? -1 : 0)
        .animation(Motion.spring, value: hover)
        .animation(Motion.spring, value: inUse)
        .onHover { hover = $0 }
    }

    private var starButton: some View {
        Button(action: onDefault) {
            Image(systemName: isDefault ? "star.fill" : "star")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isDefault ? BP.honey : BP.ink3)
                .frame(width: 30, height: 30)
                .background(Circle().fill(isDefault ? BP.honey.opacity(0.16) : Color.clear))
                .contentShape(Circle())
                .scaleEffect(isDefault ? 1 : 0.92)
        }
        .buttonStyle(.plain)
        .disabled(isDefault || busy)
        .help(isDefault ? "Default server" : "Make default")
        .animation(Motion.spring, value: isDefault)
    }

    @ViewBuilder private var statusBadge: some View {
        if busy {
            Spinner(tint: BP.ink2)
        } else if inUse {
            badge(connecting ? "connecting" : "in use", fg: BP.forestInk, bg: BP.forest, dot: true)
        } else if setUp {
            badge("set up", fg: BP.ink2, bg: BP.ink3, dot: false)
        } else {
            badge("needs setup", fg: BP.honeyInk, bg: BP.honey, dot: false)
        }
    }

    private func badge(_ text: String, fg: Color, bg: Color, dot: Bool) -> some View {
        HStack(spacing: 5) {
            if dot { Circle().fill(BP.forest).frame(width: 6, height: 6) }
            Text(text)
        }
        .font(.r(12, .medium))
        .foregroundStyle(fg)
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(Capsule(style: .continuous).fill(bg.opacity(0.15)))
        .fixedSize()
    }

    @ViewBuilder private var primaryAction: some View {
        if !setUp {
            Button("Set up") { model.setupRequest = SetupRequest(mode: .resetup, server: server) }
                .buttonStyle(SoftButtonStyle(tint: BP.honeyInk))
        } else if !inUse {
            Button("Connect") { model.connect(to: server.id) }
                .buttonStyle(SoftButtonStyle(tint: BP.forestInk))
                .disabled(model.vpnActionInFlight || model.quitting)
                .help(model.isOn ? "Switch the VPN to this server" : "Turn on VPN via this server")
        }
    }

    private var moreMenu: some View {
        Menu {
            if setUp && !inUse {
                Button("Connect", systemImage: "power") { model.connect(to: server.id) }
                    .disabled(model.vpnActionInFlight)
            }
            if !isDefault {
                Button("Make default", systemImage: "star") { onDefault() }
            }
            Button("Edit…", systemImage: "pencil") { model.setupRequest = SetupRequest(mode: .edit, server: server) }
            Button("Set up again", systemImage: "key") { model.setupRequest = SetupRequest(mode: .resetup, server: server) }
            Divider()
            Button("Remove…", systemImage: "trash", role: .destructive) { onDelete() }
                .disabled(model.endpointLocked(server.id))
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(BP.ink2)
                .frame(width: 30, height: 30)
                .background(Circle().fill(BP.well))
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(model.endpointLocked(server.id) ? "More… (can't remove the server in use while the VPN is on)" : "More…")
    }
}
