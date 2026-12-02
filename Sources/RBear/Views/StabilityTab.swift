import SwiftUI
import Charts
import RBearCore

enum HistoryRange: Double, CaseIterable, Identifiable {
    case hour = 3600, day = 86_400, week = 604_800
    var id: Double { rawValue }
    var title: String {
        switch self { case .hour: return "1 hour"; case .day: return "24 hours"; case .week: return "7 days" }
    }
    /// "Last hour", "Last 24 hours", "Last 7 days".
    var lastTitle: String { self == .hour ? "Last hour" : "Last \(title)" }
    var refreshSeconds: UInt64 {
        switch self { case .hour: return 15; case .day: return 30; case .week: return 60 }
    }
}

struct RangeSummary: Sendable {
    var uptime: Double?
    var outages: Int
    var downtime: TimeInterval
}

struct StabilityTab: View {
    @EnvironmentObject var model: AppModel
    @State private var range: HistoryRange = .day
    @State private var summaries: [HistoryRange: RangeSummary] = [:]
    @State private var summaryFetchedAt: [HistoryRange: Date] = [:]
    @State private var samples: [Sample] = []
    @State private var points: [ChartPoint] = []
    @State private var outages: [Outage] = []
    @State private var loading = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack(spacing: 14) {
                    ForEach(HistoryRange.allCases) { r in summaryTile(r) }
                }

                HStack(spacing: 12) {
                    SoftSegmented(options: HistoryRange.allCases, selection: $range) { $0.title }
                    if loading { Spinner() }
                    Spacer()
                }

                Card("Uptime", symbol: "checkmark.circle.fill", tint: BP.forest) {
                    availabilityStrip.frame(height: 40)
                    availabilityLegend
                }
                Card("Latency", symbol: "timer", tint: BP.honey) {
                    LatencyChart(points: points).frame(height: 220)
                }
                Card("Throughput", symbol: "arrow.up.arrow.down", tint: BP.sky) {
                    ThroughputChart(points: points).frame(height: 220)
                }
                Card("Outages", symbol: "exclamationmark.triangle.fill", tint: BP.berry,
                     trailing: AnyView(Text("\(outages.count)").font(.r(13, .medium)).monospacedDigit().foregroundStyle(BP.ink2)
                        .padding(.horizontal, 10).padding(.vertical, 3).background(Capsule().fill(BP.well)))) {
                    if outages.isEmpty {
                        EmptyHint(symbol: "checkmark.seal", text: "No outages in the \(range.lastTitle.lowercased())")
                    } else {
                        outageList
                    }
                }
            }
            .padding(20)
        }
        .task(id: range) {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(nanoseconds: range.refreshSeconds * 1_000_000_000)
            }
        }
    }

    private func summaryTile(_ r: HistoryRange) -> some View {
        let s = summaries[r]
        let tint: Color = {
            guard let u = s?.uptime else { return BP.ink3 }
            return u >= 0.999 ? BP.forest : (u >= 0.98 ? BP.honey : BP.berry)
        }()
        let ink: Color = {
            guard let u = s?.uptime else { return BP.ink2 }
            return u >= 0.999 ? BP.forestInk : (u >= 0.98 ? BP.honeyInk : BP.berryInk)
        }()
        let selected = range == r
        return Button { withAnimation(Motion.spring) { range = r } } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Circle().fill(tint).frame(width: 8, height: 8)
                    Text(r.lastTitle).font(.r(13)).foregroundStyle(BP.ink2)
                }
                Text(Fmt.percent(s?.uptime))
                    .font(.r(30, .semibold))
                    .foregroundStyle(ink)
                    .monospacedDigit()
                Text(s.map { $0.outages == 0 ? "no outages" : "outages: \($0.outages), \(Fmt.duration($0.downtime)) total" } ?? " ")
                    .font(.r(12)).foregroundStyle(BP.ink2).lineLimit(1)
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(selected ? tint.opacity(0.14) : Color.clear)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(BP.card))
                    .shadow(color: BP.shadow, radius: selected ? 16 : 10, y: selected ? 6 : 3)
            )
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(selected ? tint.opacity(0.55) : Color.clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// One coloured stretch of the availability strip.
    struct Segment: Identifiable {
        var id: Date { start }
        var start: Date
        var end: Date
        var kind: Kind
    }

    enum Kind: CaseIterable {
        case good, degraded, down, off
        init(_ p: Phase) {
            switch p {
            case .connected: self = .good
            case .degraded: self = .degraded
            case .connecting, .error: self = .down
            case .off, .notSetUp: self = .off
            }
        }
        var color: Color {
            switch self {
            case .good: return BP.forest.opacity(0.75)
            case .degraded: return BP.honey.opacity(0.85)
            case .down: return BP.berry.opacity(0.85)
            case .off: return BP.bark.opacity(0.30)
            }
        }
        var title: String {
            switch self {
            case .good: return "connected"
            case .degraded: return "hiccups"
            case .down: return "no connection"
            case .off: return "VPN off"
            }
        }
    }

    /// Each sample covers the time since the previous one (the daemon stamps a
    /// downsampled bucket with its last sample's time); gaps mean "no data".
    static func segments(_ samples: [Sample], range: TimeInterval) -> [Segment] {
        let spacing = max(10, range / 720)
        let maxGap = spacing * 3
        var out: [Segment] = []
        var prev: Date?
        for s in samples {
            var start = s.t.addingTimeInterval(-spacing)
            if let p = prev, s.t.timeIntervalSince(p) <= maxGap { start = p }
            let kind = Kind(s.phase)
            if let last = out.last, last.kind == kind, abs(last.end.timeIntervalSince(start)) < 0.001 {
                out[out.count - 1].end = s.t
            } else {
                out.append(Segment(start: start, end: s.t, kind: kind))
            }
            prev = s.t
        }
        return out
    }

    private var availabilityStrip: some View {
        let end = Date()
        let start = end.addingTimeInterval(-range.rawValue)
        let segs = Self.segments(samples, range: range.rawValue).filter { $0.end > start }
        return Chart {
            // Background = no data (helper not running).
            RectangleMark(xStart: .value("Start", start), xEnd: .value("End", end),
                          yStart: .value("y", 0), yEnd: .value("y", 1))
                .foregroundStyle(BP.well)
            ForEach(segs) { seg in
                RectangleMark(xStart: .value("Start", max(seg.start, start)), xEnd: .value("End", seg.end),
                              yStart: .value("y", 0), yEnd: .value("y", 1))
                    .foregroundStyle(seg.kind.color)
            }
            ForEach(outages) { o in
                RectangleMark(xStart: .value("Start", max(o.start, start)), xEnd: .value("End", o.end ?? end),
                              yStart: .value("y", 0), yEnd: .value("y", 1))
                    .foregroundStyle(BP.berry)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .chartXScale(domain: start...end)
        .chartXAxis { bearTimeAxis(from: start, to: end, grid: false) }
        .chartYAxis(.hidden)
        .chartYScale(domain: 0...1)
    }

    private var availabilityLegend: some View {
        HStack(spacing: 14) {
            ForEach(Kind.allCases, id: \.self) { k in legendItem(k.color, k.title) }
            legendItem(BP.well, "no data")
            Spacer()
        }
        .font(.r(12)).foregroundStyle(BP.ink2)
    }

    private func legendItem(_ c: Color, _ title: String) -> some View {
        HStack(spacing: 5) {
            Capsule().fill(c).frame(width: 14, height: 8)
            Text(title)
        }
    }

    private var outageList: some View {
        VStack(spacing: 2) {
            HStack {
                Text("Start").frame(width: 170, alignment: .leading)
                Text("Duration").frame(width: 120, alignment: .leading)
                Text("Reason")
                Spacer()
            }
            .font(.r(12, .medium)).foregroundStyle(BP.ink3)
            .padding(.horizontal, 12)
            .padding(.bottom, 4)
            ForEach(Array(outages.sorted { $0.start > $1.start }.enumerated()), id: \.element.id) { i, o in
                SoftRow(index: i) {
                    Text(Fmt.dateTime(o.start)).frame(width: 170, alignment: .leading)
                    HStack(spacing: 6) {
                        Text(Fmt.duration(o.duration)).monospacedDigit()
                        if o.end == nil {
                            Text("ongoing").font(.r(11, .medium)).foregroundStyle(.white)
                                .padding(.horizontal, 7).padding(.vertical, 1).background(Capsule().fill(BP.berry))
                        }
                    }
                    .frame(width: 120, alignment: .leading)
                    Text(o.reason).foregroundStyle(BP.ink2).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
                .font(.r(13))
            }
        }
    }

    private static func summarize(_ h: HistoryReply, range: Double) -> RangeSummary {
        let from = Date().addingTimeInterval(-range)
        let down = h.outages.reduce(0.0) { acc, o in
            acc + max(0, (o.end ?? Date()).timeIntervalSince(max(o.start, from)))
        }
        return RangeSummary(uptime: h.uptimeFraction, outages: h.outages.count, downtime: down)
    }

    private func load() async {
#if DEBUG
        if model.debugFrozen {
            if let h = model.debugHistory {
                samples = h.samples; points = ChartData.points(h.samples); outages = h.outages
                for r in HistoryRange.allCases { summaries[r] = Self.summarize(h, range: r.rawValue) }
            }
            return
        }
#endif
        guard model.helper == .ok else { return }
        loading = true
        defer { loading = false }
        let selected = range
        // Selected range: charts + outages (the daemon returns ≤ 720 points).
        if let r = try? await Daemon.send(Request(.history, rangeSeconds: selected.rawValue), timeout: 20), let h = r.history {
            guard selected == range, !Task.isCancelled else { return }
            samples = h.samples
            points = ChartData.points(h.samples)
            outages = h.outages
            summaries[selected] = Self.summarize(h, range: selected.rawValue)
            summaryFetchedAt[selected] = Date()
        }
        // The other ranges: summary tiles only, refreshed at most every 5 minutes.
        for other in HistoryRange.allCases where other != selected {
            if Task.isCancelled { return }
            if let at = summaryFetchedAt[other], Date().timeIntervalSince(at) < 300 { continue }
            if let r = try? await Daemon.send(Request(.history, rangeSeconds: other.rawValue), timeout: 20), let h = r.history {
                summaries[other] = Self.summarize(h, range: other.rawValue)
                summaryFetchedAt[other] = Date()
            }
        }
    }
}
