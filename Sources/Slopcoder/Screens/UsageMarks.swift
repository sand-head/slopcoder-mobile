#if canImport(UIKit)
import Accessibility
import Charts
import SlopcoderCore
import SwiftUI

// The Usage page's marks: a plan window's pace-aware meter, the daily stacked
// columns, the hour-of-week grid and the thin bars of a ranked list. What each
// draws is worked out in the core (`UsageWords.swift`); these only draw it.

// MARK: - limit meter

extension MeterTone {
    var color: Color {
        switch self {
        case .comfortable: return LimitTone.comfortable
        case .tight: return LimitTone.tight
        case .willRunOut: return LimitTone.serious
        case .exhausted: return LimitTone.exhausted
        case .unknown, .reset: return LimitTone.unknown
        }
    }

    /// Led by an icon, so state is never colour alone.
    var symbol: String {
        switch self {
        case .comfortable: return "checkmark.circle.fill"
        case .tight: return "exclamationmark.circle.fill"
        case .willRunOut: return "exclamationmark.triangle.fill"
        case .exhausted: return "xmark.octagon.fill"
        case .reset: return "arrow.counterclockwise.circle"
        case .unknown: return "questionmark.circle"
        }
    }
}

/// One window of a plan: label and use, the reset on the right; the bar, with
/// the pace mark where an even pace would be; and the forecast beneath.
struct LimitMeterView: View {
    let meter: PlanLimitMeter
    let forecasts: Bool
    let context: TimeContext

    var body: some View {
        // A reset the clock has passed since the fetch reads as a reset.
        let tone = PlanLimitWords.tone(meter, in: context)
        let shape = PlanLimitWords.shape(meter, in: context)
        VStack(alignment: .leading, spacing: 7) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    heading
                    Spacer(minLength: 8)
                    Mono(PlanLimitWords.reset(meter, in: context), size: 11.5).lineLimit(1)
                }
                VStack(alignment: .leading, spacing: 2) {
                    heading
                    Mono(PlanLimitWords.reset(meter, in: context), size: 11.5)
                }
            }
            MeterBar(shape: shape, color: tone.color)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: tone.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tone.color)
                Text(PlanLimitWords.forecast(meter, forecasts: forecasts, in: context))
                    .font(AppFont.sans(12.5, relativeTo: .footnote))
                    .foregroundStyle(Palette.mutedForeground)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PlanLimitWords.spoken(meter, forecasts: forecasts, in: context))
    }

    private var heading: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            // As the server words it: "5-hour", "Weekly · Fable".
            Text(meter.label).font(AppFont.sansMedium(14)).foregroundStyle(Palette.foreground).lineLimit(2)
            Mono(
                PlanLimitWords.used(meter, in: context), size: 12,
                color: meter.usedPercent == nil || PlanLimitWords.overtaken(meter, in: context) ? Palette.mutedForeground : Palette.foreground
            )
        }
    }
}

/// The bar: a faint track of the status colour, the fill, the pace mark, and —
/// with three readings or more — a small line of how the window was spent.
struct MeterBar: View {
    let shape: MeterShape
    let color: Color

    private let height: CGFloat = 8

    var body: some View {
        VStack(spacing: 3) {
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(color.opacity(0.16))
                    if let fill = shape.fill, fill > 0 {
                        Capsule().fill(color).frame(width: max(height, width * fill))
                    }
                    if let pace = shape.pace {
                        // Fill past this mark is ahead of an even pace.
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Palette.foreground)
                            .frame(width: 2, height: height + 6)
                            .overlay(RoundedRectangle(cornerRadius: 1).stroke(Palette.card, lineWidth: 1))
                            .offset(x: min(max(0, width * pace - 1), width - 2))
                    }
                }
                .frame(height: height + 6)
            }
            .frame(height: height + 6)

            if !shape.history.isEmpty {
                HistoryLine(points: shape.history, color: color)
                    .frame(height: 16)
            }
        }
    }
}

/// Use over the window so far, on the same x as the bar above it.
private struct HistoryLine: View {
    let points: [MeterPoint]
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let line = Path { path in
                for (index, point) in points.enumerated() {
                    let at = CGPoint(x: size.width * point.x, y: size.height * (1 - point.y))
                    if index == 0 { path.move(to: at) } else { path.addLine(to: at) }
                }
            }
            let area = Path { path in
                guard let first = points.first, let last = points.last else { return }
                path.move(to: CGPoint(x: size.width * first.x, y: size.height))
                for point in points { path.addLine(to: CGPoint(x: size.width * point.x, y: size.height * (1 - point.y))) }
                path.addLine(to: CGPoint(x: size.width * last.x, y: size.height))
                path.closeSubpath()
            }
            ZStack {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: size.height))
                    path.addLine(to: CGPoint(x: size.width, y: size.height))
                }
                .stroke(SeriesPalette.grid, lineWidth: 1)
                area.fill(color.opacity(0.1))
                line.stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - daily chart

/// Stacked columns, one per day, on one y axis. Columns thin, and the gaps
/// between them go, as the count grows; a 2pt gap in the card's colour
/// separates the segments of a stack.
struct DailyChartView: View {
    let chart: UsageChart
    @Binding var selected: Int?
    let context: TimeContext

    @State private var touching: Double?

    static let plotHeight: CGFloat = 168

    private struct Segment: Identifiable {
        var id: Int
        var column: Int
        var slot: Int?
        var start: Double
        var end: Double
        var top: Bool
    }

    var body: some View {
        GeometryReader { proxy in
            chartBody(plotWidth: max(1, proxy.size.width - 44))
        }
        .frame(height: DailyChartView.plotHeight + 28)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(UsageCharts.summary(chart, context: context))
        .accessibilityChartDescriptor(DailyChartDescriptor(chart: chart, context: context))
    }

    private func chartBody(plotWidth: CGFloat) -> some View {
        let count = max(1, chart.columns.count)
        let slotWidth = plotWidth / CGFloat(count)
        // Gaps between columns while there is room for them; none when dense.
        let gap: CGFloat = slotWidth >= 6 ? max(2, slotWidth * 0.35) : 0
        let barWidth = min(24, max(0.6, slotWidth - gap))
        let gapValue = 2 * chart.top / Double(DailyChartView.plotHeight)
        let segments = segments(gapValue: gapValue)
        let labels = Dictionary(uniqueKeysWithValues: chart.xLabels.map { ($0.index, $0.label) })
        let last = chart.columns.count - 1

        return Chart {
            ForEach(segments) { segment in
                BarMark(
                    x: .value("Day", Double(segment.column)),
                    yStart: .value("From", segment.start),
                    yEnd: .value("To", segment.end),
                    width: .fixed(barWidth)
                )
                .foregroundStyle(SeriesPalette.color(segment.slot))
                .clipShape(segment.top && barWidth >= 6
                    ? AnyShape(UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 4))
                    : AnyShape(Rectangle()))
                .opacity(selected == nil || selected == segment.column ? 1 : 0.4)
            }
            RuleMark(y: .value("Zero", 0.0))
                .foregroundStyle(SeriesPalette.baseline)
                .lineStyle(StrokeStyle(lineWidth: 1))
        }
        .chartXScale(domain: -0.5...(Double(count) - 0.5))
        .chartYScale(domain: 0...chart.top)
        .chartXAxis {
            AxisMarks(values: chart.xLabels.map { Double($0.index) }) { value in
                if let index = value.as(Double.self).map({ Int($0.rounded()) }) {
                    AxisValueLabel(anchor: index == 0 && last > 0 ? .topLeading : index == last && last > 0 ? .topTrailing : .top) {
                        Text(labels[index] ?? "").font(AppFont.mono(10, relativeTo: .caption2)).foregroundStyle(Palette.mutedForeground)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: chart.ticks) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(SeriesPalette.grid)
                AxisValueLabel {
                    Text(value.as(Double.self).map(chart.tick) ?? "")
                        .font(AppFont.mono(10, relativeTo: .caption2))
                        .foregroundStyle(Palette.mutedForeground)
                }
            }
        }
        .chartPlotStyle { plot in plot.frame(height: DailyChartView.plotHeight) }
        .chartLegend(.hidden)
        .chartXSelection(value: $touching)
        .onChange(of: touching) { _, value in
            // Keep the day once the finger lifts; the readout above has the way out.
            guard let value, value.isFinite else { return }
            let index = Int(value.rounded())
            guard chart.columns.indices.contains(index) else { return }
            if selected != index { Haptics.select() }
            selected = index
        }
    }

    /// Each column's stack from the baseline up, in series order; every
    /// segment but the top one gives up 2pt to the gap above it.
    private func segments(gapValue: Double) -> [Segment] {
        var out: [Segment] = []
        for column in chart.columns {
            let drawn = column.values.enumerated().filter { $0.element > 0 }
            var base = 0.0
            for (offset, (seriesIndex, value)) in drawn.enumerated() {
                let top = offset == drawn.count - 1
                let end = base + value
                let shownEnd = top ? end : max(base, end - gapValue)
                if shownEnd > base {
                    out.append(Segment(
                        id: column.index * 16 + seriesIndex, column: column.index, slot: chart.series[seriesIndex].slot,
                        start: base, end: shownEnd, top: top
                    ))
                }
                base = end
            }
        }
        return out
    }
}

/// The chart for VoiceOver's audio graph and data table: one series per stack layer.
private struct DailyChartDescriptor: AXChartDescriptorRepresentable {
    let chart: UsageChart
    let context: TimeContext

    func makeChartDescriptor() -> AXChartDescriptor {
        let days = chart.columns.map { UsageTimes.day($0.day, in: context) }
        let metric = chart.metric
        let xAxis = AXCategoricalDataAxisDescriptor(title: "Day", categoryOrder: days)
        let yAxis = AXNumericDataAxisDescriptor(
            title: metric == .cost ? "Dollars" : "New tokens",
            range: 0...chart.top,
            gridlinePositions: chart.ticks
        ) { value in
            metric == .cost ? UsageNumbers.money(value) : UsageNumbers.tokens(Int(value.rounded()))
        }
        let series = chart.series.enumerated().map { offset, series in
            AXDataSeriesDescriptor(
                name: series.label,
                isContinuous: false,
                dataPoints: chart.columns.enumerated().map { index, column in AXDataPoint(x: days[index], y: column.values[offset]) }
            )
        }
        return AXChartDescriptor(
            title: metric == .cost ? "Daily cost" : "Daily tokens",
            summary: UsageCharts.summary(chart, context: context),
            xAxis: xAxis,
            yAxis: yAxis,
            additionalAxes: [],
            series: series
        )
    }
}

/// A key for two or more series: a swatch the shape of the mark, and the name
/// in text ink — never in the series colour.
struct SeriesLegend: View {
    let series: [UsageChartSeries]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), spacing: 10, alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(series) { item in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(SeriesPalette.color(item.slot)).frame(width: 9, height: 9)
                    Text(item.label).font(AppFont.sans(12, relativeTo: .caption)).foregroundStyle(Palette.mutedForeground).lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - hour of week

/// Seven rows of 24 hours, one hue from faint to full.
struct HourGridView: View {
    let grid: UsageHourGrid

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                ForEach(grid.rows, id: \.dayOfWeek) { row in
                    GridRow {
                        Text(row.label)
                            .font(AppFont.mono(10, relativeTo: .caption2))
                            .foregroundStyle(Palette.mutedForeground)
                            .frame(width: 30, alignment: .leading)
                        ForEach(0..<24, id: \.self) { hour in
                            RoundedRectangle(cornerRadius: 2)
                                .fill(SeriesPalette.ramp[min(row.levels[hour], SeriesPalette.ramp.count - 1)])
                                .aspectRatio(1, contentMode: .fit)
                        }
                    }
                }
                GridRow {
                    Color.clear.frame(width: 30, height: 1)
                    ForEach(0..<24, id: \.self) { hour in
                        Text(hour % 6 == 0 ? String(format: "%02d", hour) : "")
                            .font(AppFont.mono(9, relativeTo: .caption2))
                            .foregroundStyle(Palette.mutedForeground)
                            .fixedSize()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            HStack(spacing: 4) {
                Mono("less", size: 10)
                ForEach(1..<SeriesPalette.ramp.count, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2).fill(SeriesPalette.ramp[level]).frame(width: 10, height: 10)
                }
                Mono("more", size: 10)
            }
            .accessibilityHidden(true)
        }
    }
}

// MARK: - ranked bar

/// A breakdown row's thin bar: one series, so slot one's colour.
struct ShareBar: View {
    let share: Double
    var muted = false

    var body: some View {
        GeometryReader { proxy in
            Capsule()
                .fill(muted ? SeriesPalette.other : SeriesPalette.slots[0])
                .frame(width: share > 0 ? max(3, proxy.size.width * min(1, share)) : 0)
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}
#endif
