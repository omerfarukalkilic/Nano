import Charts
import SwiftUI

/// The Statistics window: where the tokens went over days to a year, by
/// model and by agent. Reads the same ledger as the island's usage page.
struct StatisticsView: View {
    @ObservedObject var ledger: TokenLedger
    @AppStorage("statistics.range") private var rangeDays = NanoStatisticsRange.month.rawValue

    private var range: NanoStatisticsRange {
        NanoStatisticsRange(rawValue: rangeDays) ?? .month
    }

    var body: some View {
        let stats = NanoTokenStatistics.make(rows: ledger.rows.values, days: range.days, name: AgentModuleView.modelName)
        // The heatmap always shows the year, whatever the range.
        let year = range == .year ? stats : NanoTokenStatistics.make(
            rows: ledger.rows.values, days: NanoStatisticsRange.year.days, name: AgentModuleView.modelName
        )

        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                if let catchUp = ledger.catchUp {
                    ProgressView(value: catchUp.fraction) {
                        Text("Reading past sessions. Totals are still climbing.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                tiles(stats)
                section("Tokens by day") { dailyChart(stats) }
                section("Last year") { StatisticsHeatmap(days: year.days) }
                HStack(alignment: .top, spacing: 22) {
                    section("Agents") { agents(stats) }
                    section("Models") { models(stats) }
                }
                Text("Cost is an API-equivalent estimate, not your subscription bill.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 760, minHeight: 600)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Statistics")
                .font(.system(size: 22, weight: .semibold))
            Spacer()
            Picker("Range", selection: $rangeDays) {
                ForEach(NanoStatisticsRange.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
    }

    private func tiles(_ stats: NanoTokenStatistics) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
            tile("Tokens", AgentModuleView.compact(stats.counts.total))
            tile(
                "API value",
                AgentModuleView.money(stats.costNanos) + (stats.unpricedModels.isEmpty ? "" : "+"),
                help: stats.unpricedModels.isEmpty ? nil : String(localized: "Some models have no published rate; their tokens are counted, their cost is not.")
            )
            tile("Active days", "\(stats.activeDays) / \(range.days)")
            tile(
                "Busiest day",
                stats.busiestDay.map { AgentModuleView.compact($0.counts.total) } ?? "—",
                footnote: stats.busiestDay.map { $0.date.formatted(.dateTime.day().month(.abbreviated)) }
            )
            tile(
                "Cache hits",
                stats.cacheHitRate.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "—",
                help: String(localized: "Share of input read from cache, which costs a fraction of fresh input.")
            )
            tile("Streak", String(localized: "\(stats.streak) days"))
        }
    }

    private func tile(_ title: LocalizedStringKey, _ value: String, footnote: String? = nil, help: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value)
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                if let footnote {
                    Text(footnote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .help(help ?? "")
    }

    private func section<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Chart

    private struct Bar: Identifiable {
        let date: Date
        let model: String
        let tokens: Int
        var id: String { "\(date.timeIntervalSince1970)|\(model)" }
    }

    @ViewBuilder
    private func dailyChart(_ stats: NanoTokenStatistics) -> some View {
        let bars = stats.days.flatMap { day in
            stats.chartModels.compactMap { model in
                day.models[model].flatMap { $0 > 0 ? Bar(date: day.date, model: model, tokens: $0) : nil }
            }
        }
        if bars.isEmpty {
            Text("No token history for this range")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 180)
        } else {
            Chart(bars) { bar in
                BarMark(
                    x: .value("Day", bar.date, unit: .day),
                    y: .value("Tokens", bar.tokens)
                )
                .foregroundStyle(by: .value("Model", bar.model))
            }
            .chartForegroundStyleScale(domain: stats.chartModels, range: Self.palette(stats.chartModels.count))
            .chartYAxis {
                AxisMarks { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let tokens = value.as(Int.self) { Text(AgentModuleView.compact(tokens)) }
                    }
                }
            }
            .chartLegend(position: .bottom, alignment: .leading)
            .frame(height: 220)
        }
    }

    /// Distinct hues for the chart's models, the last one ("Other") grey.
    static func palette(_ count: Int) -> [Color] {
        let hues: [Color] = [
            Color(red: 0.36, green: 0.55, blue: 0.98), Color(red: 0.95, green: 0.55, blue: 0.25),
            Color(red: 0.30, green: 0.75, blue: 0.55), Color(red: 0.75, green: 0.45, blue: 0.90),
            Color(red: 0.95, green: 0.75, blue: 0.25), Color(red: 0.90, green: 0.40, blue: 0.50),
        ]
        guard count > 0 else { return [] }
        var colors = (0..<count).map { hues[$0 % hues.count] }
        if count > 5 { colors[count - 1] = .gray }
        return colors
    }

    // MARK: Breakdowns

    /// What is known of the cost, with a "+" when part of it has no rate;
    /// "Unpriced" only when none of it does.
    static func cost(_ share: NanoTokenStatistics.Share) -> String {
        if share.priced { return AgentModuleView.money(share.costNanos) }
        return share.costNanos > 0 ? AgentModuleView.money(share.costNanos) + "+" : String(localized: "Unpriced")
    }

    @ViewBuilder
    private func agents(_ stats: NanoTokenStatistics) -> some View {
        let total = max(stats.counts.total, 1)
        if stats.providers.isEmpty {
            Text("—").foregroundStyle(.secondary)
        }
        VStack(alignment: .leading, spacing: 10) {
            ForEach(stats.providers) { share in
                let provider = AgentProviderID(rawValue: share.name)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(provider?.title ?? share.name)
                        Spacer()
                        Text(AgentModuleView.compact(share.counts.total))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text(Self.cost(share))
                            .monospacedDigit()
                            .frame(minWidth: 64, alignment: .trailing)
                    }
                    GeometryReader { proxy in
                        Capsule()
                            .fill(provider?.accentColor ?? .gray)
                            .frame(width: max(3, proxy.size.width * Double(share.counts.total) / Double(total)))
                    }
                    .frame(height: 5)
                }
            }
        }
    }

    @ViewBuilder
    private func models(_ stats: NanoTokenStatistics) -> some View {
        if stats.models.isEmpty {
            Text("—").foregroundStyle(.secondary)
        }
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
            ForEach(stats.models.prefix(10)) { share in
                GridRow {
                    Text(share.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(AgentModuleView.compact(share.counts.total))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .gridColumnAlignment(.trailing)
                    Text(Self.cost(share))
                        .monospacedDigit()
                        .gridColumnAlignment(.trailing)
                }
            }
        }
    }
}

/// A year of days as week columns, darker for heavier days.
struct StatisticsHeatmap: View {
    let days: [NanoTokenStatistics.Day]

    var body: some View {
        let calendar = Calendar.current
        let peak = Double(days.map(\.counts.total).max() ?? 0)
        // Pad the first column so each row is one weekday.
        let lead = days.first.map { (calendar.component(.weekday, from: $0.date) - calendar.firstWeekday + 7) % 7 } ?? 0
        let cells: [NanoTokenStatistics.Day?] = Array(repeating: nil, count: lead) + days.map { $0 }
        let weeks = stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<min($0 + 7, cells.count)]) }

        HStack(alignment: .top, spacing: 3) {
            ForEach(weeks.indices, id: \.self) { column in
                VStack(spacing: 3) {
                    ForEach(weeks[column].indices, id: \.self) { row in
                        cell(weeks[column][row], peak: peak)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func cell(_ day: NanoTokenStatistics.Day?, peak: Double) -> some View {
        let shape = RoundedRectangle(cornerRadius: 2, style: .continuous)
        if let day {
            let tokens = day.counts.total
            shape
                .fill(tokens == 0 || peak == 0
                      ? AnyShapeStyle(.quaternary)
                      : AnyShapeStyle(Color.accentColor.opacity(0.25 + 0.75 * sqrt(Double(tokens) / peak))))
                .frame(width: 11, height: 11)
                .help("\(day.date.formatted(date: .abbreviated, time: .omitted)) · \(AgentModuleView.compact(tokens)) tokens")
        } else {
            Color.clear.frame(width: 11, height: 11)
        }
    }
}
