import SwiftUI
import RBearCore

struct ConnectionsTab: View {
    @EnvironmentObject var model: AppModel
    @State private var connections: [ConnectionInfo] = []
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 16) {
            if let s = model.status {
                HStack(alignment: .top, spacing: 16) {
                    pool("Основной пул", symbol: "square.stack.3d.up.fill", tint: BP.forest, group: .bulk, s: s)
                    pool("Звонки (Zoom, Meet)", symbol: "video.fill", tint: BP.lavender, group: .realtime, s: s)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            Card("Активные соединения", symbol: "arrow.left.arrow.right", tint: BP.sky,
                 trailing: AnyView(Text("открыто: \(model.status?.openConnections ?? 0)")
                    .font(.r(13)).monospacedDigit().foregroundStyle(BP.ink2)),
                 stretch: true) {
                if connections.isEmpty {
                    EmptyHint(symbol: "network", text: loaded ? "Нет активных соединений" : "Загрузка…")
                } else {
                    connectionTable.frame(minHeight: 220)
                }
            }
        }
        .padding(20)
        .task {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    // MARK: Table

    private enum Col {
        static let process: CGFloat = 130
        static let via: CGFloat = 90
        static let bytes: CGFloat = 78
        static let age: CGFloat = 78
    }

    private var connectionTable: some View {
        VStack(spacing: 4) {
            HStack(spacing: 10) {
                Text("Хост").frame(maxWidth: .infinity, alignment: .leading)
                Text("Процесс").frame(width: Col.process, alignment: .leading)
                Text("Через").frame(width: Col.via, alignment: .leading)
                Label("отдача", systemImage: "arrow.up").labelStyle(.iconOnly).foregroundStyle(BP.peachInk)
                    .frame(width: Col.bytes, alignment: .trailing)
                Label("загрузка", systemImage: "arrow.down").labelStyle(.iconOnly).foregroundStyle(BP.skyInk)
                    .frame(width: Col.bytes, alignment: .trailing)
                Text("Возраст").frame(width: Col.age, alignment: .trailing)
            }
            .font(.r(12, .medium))
            .foregroundStyle(BP.ink3)
            .padding(.horizontal, 12)
            .padding(.bottom, 2)

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(connections.enumerated()), id: \.element.id) { i, c in
                        SoftRow(index: i) {
                            Text(c.host).font(.r(13)).lineLimit(1).truncationMode(.middle).help(c.host)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(c.process ?? "—").font(.r(13)).lineLimit(1)
                                .foregroundStyle(c.process == nil ? BP.ink3 : BP.ink2)
                                .frame(width: Col.process, alignment: .leading)
                            Text(c.via).font(.system(size: 12, design: .monospaced)).lineLimit(1)
                                .foregroundStyle(BP.ink2)
                                .frame(width: Col.via, alignment: .leading)
                            Text(Fmt.bytes(c.upload)).font(.system(size: 12, design: .monospaced))
                                .frame(width: Col.bytes, alignment: .trailing)
                            Text(Fmt.bytes(c.download)).font(.system(size: 12, design: .monospaced))
                                .frame(width: Col.bytes, alignment: .trailing)
                            Text(c.start.map { Fmt.duration(Date().timeIntervalSince($0)) } ?? "—")
                                .font(.r(12)).monospacedDigit().foregroundStyle(BP.ink2)
                                .frame(width: Col.age, alignment: .trailing)
                        }
                    }
                }
            }
            .scrollIndicators(.automatic)
        }
    }

    private func load() async {
#if DEBUG
        if model.debugFrozen { connections = DebugRender.mockConnections(); loaded = true; return }
#endif
        guard model.helper == .ok else { connections = []; loaded = true; return }
        // Already sorted and capped (300) by the daemon.
        if let r = try? await Daemon.send(Request(.connections), timeout: 8) {
            connections = r.connections ?? []
        }
        loaded = true
    }

    // MARK: Pools

    private func pool(_ title: String, symbol: String, tint: Color, group: ProxyGroup, s: DaemonStatus) -> some View {
        let items = s.proxies.filter { $0.group == group }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let up = items.filter { $0.state == .up }.count
        let down = items.filter { $0.state == .down }.count
        let pending = items.count - up - down
        return Card(title, symbol: symbol, tint: tint, trailing: AnyView(
            HStack(spacing: 6) {
                counter(up, BP.forest, "работают")
                if down > 0 { counter(down, BP.berry, "не работают") }
                if pending > 0 { counter(pending, BP.honey, "ожидают") }
            }), stretch: true) {
            if items.isEmpty {
                Text(group == .realtime ? "Отдельный пул для звонков отключён" : "Нет данных")
                    .foregroundStyle(BP.ink2).font(.r(13))
            } else {
                VStack(spacing: 2) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, p in
                        SoftRow(index: i) {
                            Circle().fill(color(p.state)).frame(width: 8, height: 8)
                            Text(p.name).font(.system(size: 13, design: .monospaced)).foregroundStyle(BP.ink)
                            if s.callsVia == p.name {
                                Label("звонки", systemImage: "phone.fill")
                                    .font(.r(11, .medium)).foregroundStyle(BP.forestInk)
                                    .padding(.horizontal, 8).padding(.vertical, 2)
                                    .background(Capsule().fill(BP.forest.opacity(0.15)))
                                    .help("Через это соединение сейчас идут звонки")
                            }
                            Spacer()
                            Text(p.state == .up ? Fmt.ms(p.delayMs) : stateText(p.state))
                                .font(.r(13)).monospacedDigit()
                                .foregroundStyle(p.state == .up ? BP.ink : (p.state == .down ? BP.berryInk : BP.ink2))
                        }
                    }
                }
            }
        }
    }

    private func counter(_ n: Int, _ c: Color, _ help: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(c).frame(width: 7, height: 7)
            Text("\(n)").font(.r(12, .medium)).monospacedDigit().foregroundStyle(BP.ink)
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Capsule().fill(c.opacity(0.14)))
        .help(help)
    }

    private func color(_ state: ProxyState) -> Color {
        switch state { case .up: return BP.forest; case .down: return BP.berry; case .pending: return BP.honey }
    }
    private func stateText(_ state: ProxyState) -> String {
        switch state { case .up: return "работает"; case .down: return "нет связи"; case .pending: return "проверка…" }
    }
}
