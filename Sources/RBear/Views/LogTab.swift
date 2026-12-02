import SwiftUI
import RBearCore

struct LogTab: View {
    @EnvironmentObject var model: AppModel
    @State private var lines: [String] = []
    @State private var autoRefresh = true
    @State private var error: String?
    @State private var copied = false
    @Environment(\.uiVisible) private var visible

    private struct LoopKey: Hashable { var auto: Bool; var visible: Bool }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Toggle(isOn: $autoRefresh) {
                    Text("Auto-refresh").font(.r(13)).foregroundStyle(BP.ink2)
                }
                .bearSwitch(showsLabel: true)
                .controlSize(.small)
                Spacer()
                if let error { Text(error).font(.r(12)).foregroundStyle(BP.berryInk).lineLimit(1) }
                Text(RB.logFile).font(.system(size: 11, design: .monospaced)).foregroundStyle(BP.ink3)
                    .lineLimit(1).truncationMode(.middle)
                Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(SoftButtonStyle(tint: BP.ink2))
                    .help("Refresh")
                    .accessibilityLabel("Refresh log")
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
                    copied = true
                    Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copied = false }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(SoftButtonStyle(tint: copied ? BP.forestInk : BP.honeyInk))
                .disabled(lines.isEmpty)
                .accessibilityLabel(copied ? "Log copied" : "Copy log")
            }
            ScrollViewReader { proxy in
                ScrollView([.vertical, .horizontal]) {
                    Text(lines.isEmpty ? "Log is empty" : lines.joined(separator: "\n"))
                        .font(.system(size: 11.5, design: .monospaced))
                        .lineSpacing(3)
                        .foregroundStyle(lines.isEmpty ? BP.ink3 : BP.ink)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                    Color.clear.frame(height: 1).id("bottom")
                }
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(BP.card))
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .shadow(color: BP.shadow, radius: 14, y: 5)
                .onChange(of: lines) { _, _ in
                    if autoRefresh { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
        }
        .padding(20)
        .task(id: LoopKey(auto: autoRefresh, visible: visible)) {
            guard visible else { return }
            await load()
            while autoRefresh && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await load()
            }
        }
    }

    private func load() async {
#if DEBUG
        if model.debugFrozen { lines = DebugRender.mockLog(); return }
#endif
        guard model.helper == .ok else { error = "VPN service is unavailable"; return }
        do {
            let r = try await Daemon.send(Request(.logs, lines: 300), timeout: 8)
            let new = r.logs ?? []
            if new != lines { lines = new }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
