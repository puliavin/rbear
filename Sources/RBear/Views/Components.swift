import SwiftUI
import Charts
import RBearCore

/// Rounded cream container used across the dashboard.
struct Card<Content: View>: View {
    var title: String?
    var symbol: String?
    var tint: Color
    var trailing: AnyView?
    var stretch: Bool
    @ViewBuilder var content: Content

    init(_ title: String? = nil, symbol: String? = nil, tint: Color = BP.honey, trailing: AnyView? = nil,
         stretch: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title; self.symbol = symbol; self.tint = tint; self.trailing = trailing
        self.stretch = stretch; self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if title != nil || trailing != nil {
                HStack(spacing: 10) {
                    if let symbol { IconBadge(symbol: symbol, tint: tint, size: 28) }
                    if let title { Text(title).font(.r(15, .medium)).foregroundStyle(BP.ink) }
                    Spacer(minLength: 8)
                    if let trailing { trailing }
                }
            }
            content
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: stretch ? .infinity : nil, alignment: .topLeading)
        .bearCard()
    }
}

/// Small metric tile.
struct StatTile: View {
    var title: String
    var value: String
    var symbol: String
    var tint: Color = BP.honey
    var footnote: String? = nil
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                IconBadge(symbol: symbol, tint: tint, size: 26)
                Text(title).font(.r(13)).foregroundStyle(BP.ink2).lineLimit(1)
            }
            Text(value)
                .font(.r(22, .semibold))
                .foregroundStyle(BP.ink)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .textSelection(.enabled)
            Text(footnote ?? " ").font(.r(12, .light)).foregroundStyle(BP.ink2).lineLimit(1)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .bearCard(radius: 18)
        .offset(y: hover ? -2 : 0)
        .animation(Motion.spring, value: hover)
        .onHover { hover = $0 }
    }
}

/// Shared layout of a tinted banner: icon, title, text, action.
struct BannerCard<Action: View>: View {
    var tint: Color
    var ink: Color
    var symbol: String
    var title: String
    var text: String
    var compact: Bool
    @ViewBuilder var action: Action

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                IconBadge(symbol: symbol, tint: tint, size: compact ? 30 : 36, solid: true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.r(compact ? 14 : 16, .semibold)).foregroundStyle(ink)
                    Text(text)
                        .font(.r(compact ? 12 : 13))
                        .foregroundStyle(BP.ink2)
                        .lineSpacing(1.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !compact { Spacer(minLength: 12); action }
            }
            if compact { action }
        }
        .padding(compact ? 14 : 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tintedCard(tint, radius: compact ? 18 : 20)
    }
}

/// Prominent call to install / repair the helper. While the helper can't be
/// reached, it also offers the emergency off (unless the big emergency banner does).
struct HelperBanner: View {
    @EnvironmentObject var model: AppModel
    var compact = false

    private var showEmergencyButton: Bool { model.helperUnreachable && !model.showEmergency }

    var body: some View {
        BannerCard(tint: BP.honey, ink: BP.honeyInk, symbol: symbol,
                   title: model.helper.title, text: model.helper.detail, compact: compact) {
            if model.helper.needsInstall || showEmergencyButton {
                let layout = compact ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    if model.helper.needsInstall {
                        Button {
                            model.installHelper()
                        } label: {
                            HStack(spacing: 8) {
                                if model.installingHelper { Spinner(tint: BP.onHoney) }
                                Text(model.installingHelper ? "Installing…" : model.helper.buttonTitle)
                            }
                        }
                        .buttonStyle(PillButtonStyle(kind: .honey, height: compact ? 36 : 40, fullWidth: compact))
                        .disabled(model.installingHelper)
                    }
                    if showEmergencyButton {
                        Button {
                            model.emergencyOff()
                        } label: {
                            HStack(spacing: 8) {
                                if model.emergencyRunning { Spinner(tint: BP.ink2) }
                                Text(model.emergencyRunning ? "Turning off…" : "Emergency VPN off")
                            }
                        }
                        .buttonStyle(PillButtonStyle(kind: .calm, height: compact ? 32 : 40, fullWidth: compact))
                        .disabled(model.emergencyRunning)
                        .help("Removes the kill switch and restores DNS without the VPN service (asks for your Mac password)")
                    }
                }
            }
        }
    }

    private var symbol: String {
        switch model.helper {
        case .noPermission: return "lock.fill"
        case .newer: return "arrow.down.circle.fill"
        default: return "wrench.and.screwdriver.fill"
        }
    }
}

/// Escape hatch when the helper is gone but DNS still points into the tunnel
/// (no internet): runs rbear-off through the administrator prompt.
struct EmergencyBanner: View {
    @EnvironmentObject var model: AppModel
    var compact = false

    var body: some View {
        BannerCard(tint: BP.berry, ink: BP.berryInk, symbol: "exclamationmark.octagon.fill",
                   title: "Your internet may be down",
                   text: "The VPN service isn't responding, but the kill switch is still blocking the internet. Emergency VPN off brings your normal internet back (macOS will ask for your Mac password). You can reinstall the VPN service afterwards.",
                   compact: compact) {
            Button {
                model.emergencyOff()
            } label: {
                HStack(spacing: 8) {
                    if model.emergencyRunning { Spinner(tint: .white) }
                    Text(model.emergencyRunning ? "Turning off…" : "Emergency VPN off")
                }
            }
            .buttonStyle(PillButtonStyle(kind: .berry, height: compact ? 36 : 40, fullWidth: compact))
            .disabled(model.emergencyRunning)
        }
    }
}

struct ErrorBanner: View {
    var text: String
    /// nil hides the close button.
    var onClose: (() -> Void)? = nil
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(BP.berry)
            Text(text)
                .font(.r(13))
                .foregroundStyle(BP.ink)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(BP.berryInk)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(BP.berry.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .help("Hide")
                .accessibilityLabel("Hide message")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tintedCard(BP.berry, radius: 16)
    }
}

/// Live "since" duration that ticks every second while its window / popover is visible.
struct LiveDuration: View {
    var since: Date?
    var placeholder = "—"
    @Environment(\.uiVisible) private var visible
    var body: some View {
        if visible {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in text(ctx.date) }
        } else {
            text(Date())
        }
    }
    private func text(_ now: Date) -> some View {
        Text(since.map { Fmt.duration(now.timeIntervalSince($0)) } ?? placeholder)
            .monospacedDigit()
    }
}

private struct UIVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// Whether the hosting popover / window is on screen. Timers and polling
    /// loops pause while it isn't.
    var uiVisible: Bool {
        get { self[UIVisibleKey.self] }
        set { self[UIVisibleKey.self] = newValue }
    }
}

struct EmptyHint: View {
    var symbol: String
    var text: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(BP.ink3)
                .frame(width: 56, height: 56)
                .background(Circle().fill(BP.well))
            Text(text).font(.r(13)).foregroundStyle(BP.ink2).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 120)
    }
}

/// Little colored dot + label for chart legends.
struct LegendDot: View {
    var color: Color
    var title: String
    var body: some View {
        HStack(spacing: 6) {
            Capsule().fill(color).frame(width: 14, height: 6)
            Text(title).font(.r(12)).foregroundStyle(BP.ink2)
        }
    }
}

/// Soft list row with optional zebra stripe.
struct SoftRow<Content: View>: View {
    var index: Int
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 10) { content }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(index % 2 == 1 ? BP.zebra : Color.clear))
    }
}

/// Capsule segmented control.
struct SoftSegmented<T: Hashable>: View {
    var options: [T]
    @Binding var selection: T
    var title: (T) -> String
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.self) { o in
                Button {
                    withAnimation(Motion.spring) { selection = o }
                } label: {
                    Text(title(o))
                        .font(.r(13, selection == o ? .medium : .regular))
                        .foregroundStyle(selection == o ? BP.ink : BP.ink2)
                        .padding(.horizontal, 16).padding(.vertical, 7)
                        .background {
                            if selection == o {
                                Capsule(style: .continuous).fill(BP.card)
                                    .shadow(color: BP.shadow, radius: 4, y: 1)
                                    .matchedGeometryEffect(id: "seg", in: ns)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Capsule(style: .continuous).fill(BP.well))
    }
}

// MARK: - Chart data

struct ChartPoint: Identifiable, Sendable {
    var id: Date { t }
    var t: Date
    var tunnelMs: Double?
    var pingMs: Double?
    var upBps: Double
    var downBps: Double
}

enum ChartData {
    /// The daemon already downsamples history to ≤ 720 points.
    static func points(_ samples: [Sample]) -> [ChartPoint] {
        samples.map { ChartPoint(t: $0.t, tunnelMs: $0.tunnelMs.map(Double.init), pingMs: $0.pingMs,
                                 upBps: $0.up, downBps: $0.down) }
    }
}

/// Clock-time labels for chart x-axes.
enum ChartTime {
    /// "14:30" for spans up to a day and a half, "Dec 2" beyond that.
    static func label(_ d: Date, span: TimeInterval) -> String {
        span <= 36 * 3600 ? Fmt.date(d, "HH:mm") : Fmt.date(d, "MMM d")
    }

    static func span(_ dates: [Date]) -> TimeInterval {
        guard let a = dates.min(), let b = dates.max() else { return 0 }
        return b.timeIntervalSince(a)
    }

    /// Round clock ticks (…, 12:00, 15:00, …) inside the range, away from the edges
    /// so the first and last labels are never clipped.
    static func ticks(from start: Date, to end: Date, maxCount: Int = 7) -> [Date] {
        let span = end.timeIntervalSince(start)
        guard span > 0 else { return [start] }
        let steps: [TimeInterval] = [60, 300, 600, 900, 1800, 3600, 7200, 10800, 21600, 43200, 86400, 172800, 604800]
        let step = steps.first { span / $0 <= Double(maxCount) } ?? steps.last!
        let cal = Calendar.current
        // Align to local midnight so ticks land on round local times.
        let day = cal.startOfDay(for: start)
        let k = (start.timeIntervalSince(day) / step).rounded(.up)
        var t = day.addingTimeInterval(k * step)
        let margin = span * 0.04
        var out: [Date] = []
        while t <= end {
            if t.timeIntervalSince(start) >= margin && end.timeIntervalSince(t) >= margin { out.append(t) }
            t = t.addingTimeInterval(step)
        }
        return out
    }
}

/// Time x-axis in the palette with clock labels at round times.
func bearTimeAxis(from start: Date, to end: Date, grid: Bool = true) -> some AxisContent {
    let span = end.timeIntervalSince(start)
    return AxisMarks(values: ChartTime.ticks(from: start, to: end)) { value in
        AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(grid ? BP.line : Color.clear)
        AxisTick(length: 3, stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(BP.line)
        AxisValueLabel {
            if let d = value.as(Date.self) {
                Text(ChartTime.label(d, span: span)).font(.r(11)).foregroundStyle(BP.ink3).monospacedDigit()
            }
        }
    }
}

extension View {
    /// Soft axes in the palette; the x axis is time with clock labels.
    func bearChartAxes(unit: String, times: [Date]) -> some View {
        let start = times.min() ?? Date(), end = times.max() ?? Date()
        return self
            .chartXScale(domain: start...max(end, start.addingTimeInterval(60)))
            .chartXAxis { bearTimeAxis(from: start, to: end) }
            .chartYAxis {
                AxisMarks(position: .leading) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [3, 4])).foregroundStyle(BP.line)
                    AxisValueLabel().font(.r(11)).foregroundStyle(BP.ink3)
                }
            }
            .chartYAxisLabel(position: .topLeading) { Text(unit).font(.r(11)).foregroundStyle(BP.ink3) }
            .chartLegend(.hidden)
    }
}

private let roundLine = StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round)

struct LatencyChart: View {
    var points: [ChartPoint]
    var body: some View {
        if points.isEmpty {
            EmptyHint(symbol: "chart.xyaxis.line", text: "No data yet")
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 16) {
                    LegendDot(color: BP.honey, title: "Through tunnel")
                    LegendDot(color: BP.forest, title: "Server ping")
                }
                Chart {
                    ForEach(points) { p in
                        if let v = p.tunnelMs {
                            LineMark(x: .value("Time", p.t), y: .value("ms", v), series: .value("Series", "Through tunnel"))
                                .foregroundStyle(BP.honey)
                                .lineStyle(roundLine)
                                .interpolationMethod(.monotone)
                        }
                        if let v = p.pingMs {
                            LineMark(x: .value("Time", p.t), y: .value("ms", v), series: .value("Series", "Server ping"))
                                .foregroundStyle(BP.forest)
                                .lineStyle(roundLine)
                                .interpolationMethod(.monotone)
                        }
                    }
                }
                .bearChartAxes(unit: "ms", times: points.map(\.t))
            }
        }
    }
}

struct ThroughputChart: View {
    var points: [ChartPoint]
    var body: some View {
        if points.isEmpty {
            EmptyHint(symbol: "chart.xyaxis.line", text: "No data yet")
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 16) {
                    LegendDot(color: BP.sky, title: "Download")
                    LegendDot(color: BP.peach, title: "Upload")
                }
                Chart {
                    ForEach(points) { p in
                        AreaMark(x: .value("Time", p.t), y: .value("Mbit/s", p.downBps * 8 / 1e6), series: .value("Series", "Download"))
                            .foregroundStyle(LinearGradient(colors: [BP.sky.opacity(0.35), BP.sky.opacity(0.02)],
                                                            startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Time", p.t), y: .value("Mbit/s", p.downBps * 8 / 1e6), series: .value("Series", "Download"))
                            .foregroundStyle(BP.sky)
                            .lineStyle(roundLine)
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Time", p.t), y: .value("Mbit/s", p.upBps * 8 / 1e6), series: .value("Series", "Upload"))
                            .foregroundStyle(BP.peach)
                            .lineStyle(roundLine)
                            .interpolationMethod(.monotone)
                    }
                }
                .bearChartAxes(unit: "Mbit/s", times: points.map(\.t))
            }
        }
    }
}
