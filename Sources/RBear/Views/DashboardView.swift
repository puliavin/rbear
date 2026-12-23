import SwiftUI
import RBearCore

extension DashTab {
    var tint: Color {
        switch self {
        case .overview: return BP.honey
        case .servers: return BP.lavender
        case .connections: return BP.forest
        case .speed: return BP.sky
        case .stability: return BP.lavender
        case .protection: return BP.teal
        case .exposure: return BP.peach
        case .settings: return BP.bark
        case .log: return BP.peach
        }
    }
    var badgeSymbol: String {
        switch self {
        case .overview: return "pawprint.fill"
        case .servers: return "server.rack"
        case .connections: return "point.3.connected.trianglepath.dotted"
        case .speed: return "hare.fill"
        case .stability: return "waveform.path.ecg"
        case .protection: return "lock.shield.fill"
        case .exposure: return "eye.fill"
        case .settings: return "gearshape.fill"
        case .log: return "text.alignleft"
        }
    }
    var subtitle: String {
        switch self {
        case .overview: return "How the bear is doing"
        case .servers: return "Where the bear digs its tunnel"
        case .connections: return "SSH pool and active connections"
        case .speed: return "Speed tests through the tunnel"
        case .stability: return "Uptime, latency and outages"
        case .protection: return "Kill switch, DNS and leak check"
        case .exposure: return "What other apps can learn about you"
        case .settings: return "Connections and system"
        case .log: return "VPN service log"
        }
    }
}

struct DashboardView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            detailColumn
        }
        .frame(minWidth: 880, minHeight: 600)
        .background(BP.paper)
        .ignoresSafeArea(.container, edges: .top)
        .fontDesign(.rounded)
        .foregroundStyle(BP.ink)
        .environment(\.locale, Fmt.locale)
        .sheet(item: $model.setupRequest) { req in
            ServerSheet(request: req).environmentObject(model)
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                BearMascot(mood: MascotMood(model.bearState), size: 40)
                VStack(alignment: .leading, spacing: 0) {
                    Text("rbear").font(.r(19, .semibold)).foregroundStyle(BP.ink)
                    Text("version \(RB.version)").font(.r(11)).foregroundStyle(BP.ink3)
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 18)

            ForEach(DashTab.allCases) { tab in
                SidebarItem(tab: tab, selected: model.selectedTab == tab) {
                    withAnimation(Motion.spring) { model.selectedTab = tab }
                }
            }
            Spacer(minLength: 16)
            sidebarStatus
        }
        .padding(.horizontal, 14)
        .padding(.top, 50)
        .padding(.bottom, 16)
        .frame(width: 226)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(BP.sidebar)
    }

    private var sidebarStatus: some View {
        let state = model.bearState
        return HStack(spacing: 10) {
            Circle().fill(state.tint).frame(width: 9, height: 9)
                .shadow(color: state.tint.opacity(0.6), radius: 4)
            Text(model.stateTitle)
                .font(.r(12, .medium))
                .foregroundStyle(state.ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .bearCard(radius: 16, shadow: false)
    }

    // MARK: Detail

    private var detailColumn: some View {
        VStack(spacing: 0) {
            header
            VStack(spacing: 12) {
                if model.showEmergency { EmergencyBanner() }
                if model.helper.needsAttention { HelperBanner() }
                if let e = model.errorMessage {
                    ErrorBanner(text: e) { withAnimation(Motion.spring) { model.errorMessage = nil } }
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, model.showEmergency || model.helper.needsAttention || model.errorMessage != nil ? 4 : 0)

            ZStack {
                detail
                    .id(model.selectedTab)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 12)),
                                            removal: .opacity))
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .animation(Motion.spring, value: model.errorMessage)
        .animation(Motion.spring, value: model.helper)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.selectedTab.title).font(.r(26, .semibold)).foregroundStyle(BP.ink)
                Text(model.selectedTab.subtitle).font(.r(13)).foregroundStyle(BP.ink2)
            }
            Spacer()
            vpnToggle
        }
        .padding(.horizontal, 28)
        .padding(.top, 26)
        .padding(.bottom, 14)
    }

    @ViewBuilder private var detail: some View {
        switch model.selectedTab {
        case .overview: OverviewTab()
        case .servers: ServersTab()
        case .connections: ConnectionsTab()
        case .speed: SpeedTab()
        case .stability: StabilityTab()
        case .protection: ProtectionTab()
        case .exposure: ExposureTab()
        case .settings: SettingsTab()
        case .log: LogTab()
        }
    }

    private var vpnToggle: some View {
        HStack(spacing: 10) {
            if model.vpnActionInFlight { Spinner() }
            Text("VPN").font(.r(13, .medium)).foregroundStyle(BP.ink2)
            Toggle("VPN", isOn: Binding(get: { model.isOn }, set: { model.setVPN($0) }))
                .bearSwitch()
                .labelsHidden()
                .disabled(!model.canToggleVPN)
        }
        .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 8)
        .bearCard(radius: 18)
        .help(model.powerHint)
    }
}

/// One tab in the sidebar: a colorful badge and a title; soft hover and selection.
struct SidebarItem: View {
    var tab: DashTab
    var selected: Bool
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                IconBadge(symbol: tab.badgeSymbol, tint: tab.tint, size: 28, solid: selected)
                Text(tab.title)
                    .font(.r(14, selected ? .medium : .regular))
                    .foregroundStyle(selected ? BP.ink : BP.ink2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(selected ? BP.card : (hover ? BP.card.opacity(0.55) : .clear))
                    .shadow(color: selected ? BP.shadow : .clear, radius: 8, y: 3)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .animation(Motion.soft, value: hover)
            .animation(Motion.spring, value: selected)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
