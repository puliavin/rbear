import SwiftUI
import Charts
import RBearCore

struct SpeedTab: View {
    @EnvironmentObject var model: AppModel
    @State private var requestedAt: Date?
    @State private var starting = false

    private var running: Bool {
        if model.status?.speedTestRunning == true { return true }
        if let r = requestedAt, Date().timeIntervalSince(r) < 6,
           (model.status?.lastSpeedTest?.date ?? .distantPast) < r { return true }
        return starting
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Card {
                    HStack(spacing: 18) {
                        IconBadge(symbol: "hare.fill", tint: BP.sky, size: 52)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Скорость через туннель").font(.r(18, .semibold))
                            Text("Замер загрузки и отдачи через VPN. Занимает около 20–30 секунд.")
                                .foregroundStyle(BP.ink2).font(.r(13))
                        }
                        Spacer()
                        Button {
                            start()
                        } label: {
                            HStack(spacing: 8) {
                                if running { Spinner(tint: BP.onHoney) }
                                Text(running ? "Идёт замер…" : "Замерить скорость")
                            }
                            .frame(minWidth: 160)
                        }
                        .buttonStyle(PillButtonStyle(kind: .honey, height: 42))
                        .disabled(running || model.helper != .ok || !model.isConnected)
                    }
                    if running {
                        ProgressView().progressViewStyle(.linear).tint(BP.honey)
                    } else if model.helper == .ok, !model.isConnected {
                        Text("Включите VPN, чтобы замерить скорость.").font(.r(13)).foregroundStyle(BP.ink2)
                    }
                }

                // Every daemon result is recorded into speedHistory (unless cleared).
                if let r = model.speedHistory.last {
                    if let e = r.error {
                        ErrorBanner(text: "Замер не удался: \(e)")
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 14)], spacing: 14) {
                        StatTile(title: "Загрузка", value: Fmt.mbps(r.downloadMbps), symbol: "arrow.down", tint: BP.sky,
                                 footnote: Fmt.dateTime(r.date))
                        StatTile(title: "Отдача", value: Fmt.mbps(r.uploadMbps), symbol: "arrow.up", tint: BP.peach,
                                 footnote: Fmt.dateTime(r.date))
                        StatTile(title: "Задержка", value: Fmt.ms(r.latencyMs), symbol: "timer", tint: BP.honey,
                                 footnote: Fmt.dateTime(r.date))
                    }
                }

                Card("История замеров", symbol: "clock.arrow.circlepath", tint: BP.lavender,
                     trailing: model.speedHistory.isEmpty ? nil : AnyView(
                        Button("Очистить") { model.clearSpeedHistory() }.buttonStyle(SoftButtonStyle(tint: BP.berryInk)))) {
                    let ok = model.speedHistory.filter { $0.error == nil }
                    if ok.isEmpty {
                        EmptyHint(symbol: "chart.bar.xaxis", text: "Замеров пока не было")
                    } else {
                        HStack(spacing: 16) {
                            LegendDot(color: BP.sky, title: "Загрузка")
                            LegendDot(color: BP.peach, title: "Отдача")
                        }
                        Chart {
                            ForEach(ok, id: \.date) { r in
                                if let d = r.downloadMbps {
                                    LineMark(x: .value("Дата", r.date), y: .value("Мбит/с", d), series: .value("Серия", "Загрузка"))
                                        .foregroundStyle(BP.sky)
                                        .lineStyle(StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                                        .interpolationMethod(.monotone)
                                    PointMark(x: .value("Дата", r.date), y: .value("Мбит/с", d))
                                        .foregroundStyle(BP.sky)
                                        .symbolSize(40)
                                }
                                if let u = r.uploadMbps {
                                    LineMark(x: .value("Дата", r.date), y: .value("Мбит/с", u), series: .value("Серия", "Отдача"))
                                        .foregroundStyle(BP.peach)
                                        .lineStyle(StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                                        .interpolationMethod(.monotone)
                                    PointMark(x: .value("Дата", r.date), y: .value("Мбит/с", u))
                                        .foregroundStyle(BP.peach)
                                        .symbolSize(40)
                                }
                            }
                        }
                        .bearChartAxes(unit: "Мбит/с", times: ok.map(\.date))
                        .frame(height: 200)

                        VStack(spacing: 2) {
                            ForEach(Array(model.speedHistory.reversed().prefix(15).enumerated()), id: \.element.date) { i, r in
                                SoftRow(index: i) {
                                    Text(Fmt.dateTime(r.date)).foregroundStyle(BP.ink2)
                                    Spacer()
                                    if let e = r.error {
                                        Text(e).foregroundStyle(BP.berryInk).lineLimit(1)
                                    } else {
                                        speedCell("arrow.down", BP.skyInk, Fmt.mbps(r.downloadMbps))
                                        speedCell("arrow.up", BP.peachInk, Fmt.mbps(r.uploadMbps))
                                        Text(Fmt.ms(r.latencyMs)).frame(width: 70, alignment: .trailing)
                                    }
                                }
                                .font(.r(13)).monospacedDigit()
                            }
                        }
                        .padding(.top, 4)
                    }
                }
            }
            .padding(20)
        }
    }

    private func speedCell(_ symbol: String, _ tint: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            Spacer(minLength: 0)
            Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(tint)
            Text(text)
        }
        .frame(width: 130, alignment: .trailing)
    }

    private func start() {
        starting = true
        requestedAt = Date()
        Task {
            await model.perform(Request(.speedTest), timeout: 15)
            starting = false
        }
    }
}
