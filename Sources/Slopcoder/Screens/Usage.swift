#if canImport(UIKit)
import SlopcoderCore
import SwiftUI

/// What has been spent, and what is left.
///
/// Plan limits first, because "am I about to run out" is what people open this
/// for. Then one range picker scoping everything under it: four figures, the
/// daily chart, a breakdown, and the hour-of-week grid.
///
/// Two dollar figures, never added together: API spend is owed; plan usage is
/// what a subscription absorbed, priced at API rates. Every sentence and number
/// comes from the core (`UsageWords.swift`), where it is tested.
struct UsageScreen: View {
    @Environment(AppModel.self) private var app
    @State private var kept = Kept<UsageModel>()

    var body: some View {
        let app = self.app
        UsageView(screen: kept.model { UsageModel(seam: { app.seam }) })
    }
}

private struct UsageView: View {
    let screen: UsageModel

    @State private var alertsOpen = false
    @Environment(\.scenePhase) private var scenePhase

    private static let ranges: [(label: String, value: UsageRange)] = [
        ("7d", .days7), ("30d", .days30), ("90d", .days90), ("All", .all),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ConnectionBanner(onRetry: { Task { await screen.load() } })

                // Re-worded each minute, so "resets in 2h 10m" keeps time.
                TimelineView(.periodic(from: .now, by: 60)) { timeline in
                    LimitsSection(screen: screen, context: TimeContext(now: timeline.date)) { alertsOpen = true }
                }

                VStack(alignment: .leading, spacing: 18) {
                    // Bound to the chosen range itself, which `choose` sets at once;
                    // the load follows from it.
                    Picker("Range", selection: Binding(
                        get: { screen.range },
                        set: { range in
                            Haptics.select()
                            screen.choose(range)
                        }
                    )) {
                        ForEach(UsageView.ranges, id: \.label) { item in Text(item.label).tag(item.value) }
                    }
                    .pickerStyle(.segmented)

                    AnalyticsSections(screen: screen)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 28)
            .readingWidth()
        }
        .pageBackground()
        // A page of Settings, pushed or beside the hub: a title in the bar, as
        // the other settings pages have.
        .navigationTitle("Usage")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await screen.load() }
        .task { await screen.load() }
        // Back from the background, readings may be hours old: fetch again,
        // quietly behind what is on screen.
        .onChange(of: scenePhase) { old, phase in
            if phase == .active, old != .active { Task { await screen.load() } }
        }
        .sheet(isPresented: $alertsOpen) { LimitAlertsSheet(screen: screen) }
    }
}

// MARK: - plan limits

private struct LimitsSection: View {
    let screen: UsageModel
    let context: TimeContext
    let onAlerts: () -> Void

    var body: some View {
        let limits = screen.limits
        // Nobody with no subscription needs the section at all.
        if limits?.isEmpty != true || screen.limitsTrouble != nil {
            VStack(alignment: .leading, spacing: 10) {
                SectionLabel("plan limits")
                if limits == nil {
                    if let trouble = screen.limitsTrouble {
                        Retry(text: trouble.text) { Task { await screen.loadLimits() } }
                    } else {
                        Skeleton(rows: 2, height: 64)
                    }
                } else {
                    if let trouble = screen.limitsTrouble {
                        Hint("Could not check again: \(trouble.text)")
                    }
                    ForEach(limits ?? [], id: \.connectionId) { plan in
                        PlanCard(plan: plan, context: context, refreshing: screen.limitsRefreshing) {
                            Task { await screen.refreshLimits() }
                        }
                    }
                    // Shown while the settings could not be read, too, so the
                    // sheet can say so rather than the row quietly vanishing.
                    if screen.alertsSupported, screen.alerts != nil || screen.alertsTrouble != nil, limits?.isEmpty == false {
                        Button(action: onAlerts) {
                            PanelRow(
                                icon: "bell", title: "Limit alerts",
                                value: screen.alerts.map(PlanLimitWords.alertSummary) ?? "Could not read"
                            )
                        }
                        .buttonStyle(.plain)
                        .background(Palette.card, in: RoundedRectangle(cornerRadius: Radius.lg))
                        .overlay(RoundedRectangle(cornerRadius: Radius.lg).strokeBorder(Palette.border, lineWidth: 1))
                        // A save that failed after the sheet went is still said.
                        if let failed = screen.alertsSaveError { ErrorText(failed) }
                    }
                }
            }
        }
    }
}

/// One subscription connection: its name and plan, a meter per window, what
/// the provider said besides, and when it was read.
private struct PlanCard: View {
    let plan: PlanLimits
    let context: TimeContext
    let refreshing: Bool
    let onRefresh: () -> Void

    var body: some View {
        Card(padding: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                BodyText(plan.connectionName.isEmpty ? PlanLimitWords.plan(plan) : plan.connectionName, size: 15, medium: true)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Meta(PlanLimitWords.plan(plan))
            }
            .accessibilityElement(children: .combine)

            VStack(alignment: .leading, spacing: 16) {
                if let error = plan.error, !error.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(Palette.warning)
                        Hint(error)
                    }
                } else if plan.meters.isEmpty {
                    Hint(PlanLimitWords.empty(plan))
                }
                ForEach(Array(plan.meters.enumerated()), id: \.offset) { _, meter in
                    LimitMeterView(meter: meter, forecasts: plan.forecasts, context: context)
                }
            }
            .padding(.top, 6)

            if !plan.notes.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(plan.notes.enumerated()), id: \.offset) { _, note in Hint(note) }
                }
                .padding(.top, 4)
            }

            HStack(spacing: 12) {
                // A Claude plan is observed only while Claude Code runs a turn, so
                // hours old is normal there; it is not called stale.
                Mono(UsageTimes.asOf(plan.observedAt, stale: plan.isStale && plan.canRefresh, in: context), size: 11.5)
                Spacer(minLength: 0)
                if plan.canRefresh {
                    Button(action: onRefresh) {
                        Text(refreshing ? "refreshing…" : "refresh").font(AppFont.mono(12)).underline()
                            .foregroundStyle(refreshing ? Palette.mutedForeground : Palette.primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(refreshing)
                    .frame(minHeight: 32)
                }
                if let manage = plan.manageUrl.flatMap(URL.init(string:)) {
                    Link(destination: manage) {
                        Text("manage").font(AppFont.mono(12)).underline().foregroundStyle(Palette.primary)
                    }
                    .frame(minHeight: 32)
                    .accessibilityLabel("Open the provider's usage page")
                }
            }
            .padding(.top, 4)
        }
    }
}

private struct LimitAlertsSheet: View {
    let screen: UsageModel

    var body: some View {
        AppSheet(title: "Limit alerts", detents: [.medium]) {
            if let stored = screen.alerts {
                controls(screen.alertsDraft ?? stored)
            } else {
                // Nothing is shown as stored that the server did not say: no
                // defaults standing in for settings that could not be read.
                ErrorText(screen.alertsTrouble.map { "Could not read the alert settings. \($0.text)" } ?? "Reading the alert settings…")
                Button { Task { await screen.loadAlerts() } } label: {
                    Text("Try again").font(AppFont.mono(12)).underline().foregroundStyle(Palette.primary)
                }
                .buttonStyle(.plain)
                .frame(minHeight: 32)
            }
        }
        // Whatever has not settled yet is saved as the sheet goes. The save runs
        // in a task of the model's own, which the sheet going does not cancel.
        .onDisappear { Task { await screen.flushAlerts() } }
    }

    @ViewBuilder
    private func controls(_ settings: PlanLimitAlertSettings) -> some View {
            Toggle(isOn: binding(\.enabled)) {
                BodyText("Alert me about plan limits", size: 15)
            }
            .tint(Palette.primary)
            Hint("A notification on this phone, once per window each time it resets.")

            VStack(alignment: .leading, spacing: 14) {
                Stepper(value: binding(\.thresholdPercent, settles: true), in: 50...95, step: 5) {
                    VStack(alignment: .leading, spacing: 2) {
                        BodyText("When a window reaches \(settings.thresholdPercent)%", size: 15)
                        Hint("From 50% to 95%.")
                    }
                }
                Toggle(isOn: binding(\.onForecast)) {
                    VStack(alignment: .leading, spacing: 2) {
                        BodyText("When it is on pace to run out", size: 15)
                        Hint("Forecast at the recent rate, before the window resets.")
                    }
                }
                .tint(Palette.primary)
            }
            .disabled(!settings.enabled)
            .opacity(settings.enabled ? 1 : 0.5)

            Hint("A window that is used up always alerts while alerts are on.")

            if screen.alertsSaving { Mono("saving…") }
            if let failed = screen.alertsSaveError { ErrorText(failed) }
    }

    /// Edits go to the model's draft; a switch saves at once, the threshold
    /// once it has stopped moving.
    private func binding<Value>(_ path: WritableKeyPath<PlanLimitAlertSettings, Value>, settles: Bool = false) -> Binding<Value> {
        Binding(
            get: { (screen.alertsDraft ?? screen.alerts ?? .default)[keyPath: path] },
            set: { value in
                // Only ever reached with stored settings on screen.
                guard var next = screen.alertsDraft ?? screen.alerts else { return }
                next[keyPath: path] = value
                Haptics.select()
                screen.editAlerts(next, settles: settles)
            }
        )
    }
}

// MARK: - analytics

private struct AnalyticsSections: View {
    let screen: UsageModel

    var body: some View {
        let context = TimeContext.current
        if let analytics = screen.analytics {
            VStack(alignment: .leading, spacing: 26) {
                if let trouble = screen.analyticsTrouble {
                    Retry(text: "\(trouble.text) Showing \(UsageView.label(analytics.range)) instead.") {
                        Task { await screen.loadAnalytics() }
                    }
                }
                TilesSection(analytics: analytics)
                DailySection(analytics: analytics, context: context)
                BreakdownSection(analytics: analytics, context: context)
                HoursSection(analytics: analytics, askedZone: screen.askedZone, context: context)
            }
            // A new range keeps the last one on screen, dimmed, until it lands.
            .opacity(screen.dimmed ? 0.45 : 1)
            .animation(.easeInOut(duration: 0.2), value: screen.dimmed)
            .accessibilityHint(screen.dimmed ? "Loading the new range" : "")
        } else if let trouble = screen.analyticsTrouble {
            Retry(text: trouble.text) { Task { await screen.loadAnalytics() } }
        } else if screen.analyticsUnsupported {
            EmptyState("No usage to show", detail: "This server does not report usage.")
        } else {
            Skeleton(rows: 4)
        }
    }
}

extension UsageView {
    static func label(_ range: UsageRange) -> String {
        switch range {
        case .days7: return "the last 7 days"
        case .days30: return "the last 30 days"
        case .days90: return "the last 90 days"
        default: return "all time"
        }
    }
}

/// A sentence about what went wrong, and a way to try again.
private struct Retry: View {
    let text: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ErrorText(text)
            Button(action: action) {
                Text("Try again").font(AppFont.mono(12)).underline().foregroundStyle(Palette.primary)
            }
            .buttonStyle(.plain)
            .frame(minHeight: 32)
        }
    }
}

// MARK: tiles

private struct TilesSection: View {
    let analytics: UsageAnalytics
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let tiles = UsageTiles.all(analytics)
        VStack(alignment: .leading, spacing: 10) {
            let columns = typeSize.isAccessibilitySize
                ? [GridItem(.flexible())]
                : [GridItem(.flexible(), spacing: 10), GridItem(.flexible())]
            LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                ForEach(Array(tiles.enumerated()), id: \.offset) { _, tile in TileView(tile: tile) }
            }
            if let note = UsageTiles.coverageNote(analytics) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "info.circle").font(.system(size: 11)).foregroundStyle(Palette.mutedForeground)
                    Hint(note)
                }
            }
        }
    }
}

private struct TileView: View {
    let tile: UsageTile

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Meta(tile.label)
            if let sublabel = tile.sublabel {
                Text(sublabel).font(AppFont.sans(11.5, relativeTo: .caption)).foregroundStyle(Palette.mutedForeground)
            }
            if let value = tile.value {
                Text(value)
                    .font(AppFont.sansMedium(24, relativeTo: .title2))
                    .foregroundStyle(Palette.foreground)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.top, 2)
            } else {
                // A figure that is zero because there is nothing of the sort is a
                // quiet dash, not "$0.00".
                Text("—").font(AppFont.sansMedium(24, relativeTo: .title2)).foregroundStyle(Palette.mutedForeground.opacity(0.6))
                    .padding(.top, 2)
                if let reason = tile.reason { Hint(reason) }
            }
            if let note = tile.note { Mono(note, size: 11.5) }
            // Neutral: spending more is not good or bad.
            if let delta = tile.delta { Mono(delta.text, size: 11) }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: Radius.lg))
        .overlay(RoundedRectangle(cornerRadius: Radius.lg).strokeBorder(Palette.border, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tile.spoken)
    }
}

// MARK: daily

private struct DailySection: View {
    let analytics: UsageAnalytics
    let context: TimeContext

    @State private var metric = UsageChartMetric.cost
    @State private var split = UsageChartSplit.billing
    @State private var selected: Int?

    var body: some View {
        let costs = analytics.known.contains(.dailyCost)
        let shownMetric = costs ? metric : .tokens
        let chart = UsageCharts.chart(analytics, metric: shownMetric, split: split, context: context)
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel("per day")
            // Side by side where they fit, one over the other where they do
            // not, and each a menu when even alone it would truncate.
            let measure = FittingPicker(title: "Measure", selection: $metric, options: UsageChartMetric.allCases.map { (label: $0.title, value: $0) })
            let splits = FittingPicker(title: "Split", selection: $split, options: UsageChartSplit.allCases.map { (label: $0.title, value: $0) })
            let splitShown = shownMetric == .cost && !analytics.series.isEmpty
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    if costs { measure }
                    if splitShown { splits }
                }
                VStack(alignment: .leading, spacing: 8) {
                    if costs { measure }
                    if splitShown { splits }
                }
            }
            .onChange(of: metric) { _, _ in Haptics.select() }
            .onChange(of: split) { _, _ in Haptics.select() }
            if !costs { Hint("This server reports daily tokens only.") }

            if let chart {
                // Named for what the columns are: "API value by model", never "cost".
                Text(UsageCharts.title(chart))
                    .font(AppFont.sansMedium(13, relativeTo: .subheadline))
                    .foregroundStyle(Palette.foreground)
                    .accessibilityAddTraits(.isHeader)
                if chart.series.count >= 2 { SeriesLegend(series: chart.series) }
                Readout(chart: chart, selected: $selected, context: context)
                DailyChartView(chart: chart, selected: $selected, context: context)
            } else {
                Hint("Nothing to chart in this range.")
            }
        }
        .onChange(of: analytics.range) { _, _ in selected = nil }
    }
}

/// The figures for the day under the finger, every series at once, with the
/// value leading; a fixed height, so choosing a day moves nothing.
private struct Readout: View {
    let chart: UsageChart
    @Binding var selected: Int?
    let context: TimeContext

    var body: some View {
        Group {
            if let index = selected, let callout = UsageCharts.callout(chart, index: index, context: context) {
                HStack(alignment: .top, spacing: 12) {
                    // The figures are one element; the clear button stays its own,
                    // so VoiceOver can reach it.
                    VStack(alignment: .leading, spacing: 3) {
                        Meta(callout.title)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 14) { rows(callout) }
                            VStack(alignment: .leading, spacing: 2) { rows(callout) }
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(callout.spoken)
                    Spacer(minLength: 0)
                    Button {
                        selected = nil
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.mutedForeground)
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear the day")
                }
            } else {
                Hint("Tap a day to read it; hold, then drag, to move along.")
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 44, alignment: .topLeading)
    }

    @ViewBuilder
    private func rows(_ callout: UsageChartCallout) -> some View {
        ForEach(Array(callout.rows.enumerated()), id: \.offset) { _, row in
            HStack(spacing: 5) {
                // A short key of the series colour; the words stay in text ink.
                Capsule().fill(SeriesPalette.color(row.slot)).frame(width: 10, height: 3)
                Text(row.value).font(AppFont.monoSemiBold(12.5)).foregroundStyle(Palette.foreground)
                Text(row.label).font(AppFont.sans(12)).foregroundStyle(Palette.mutedForeground).lineLimit(1)
            }
        }
        // "API value $6.75" in dollars by model; none by billing, where the
        // two are owed and not owed.
        if let total = callout.total {
            Text(total).font(AppFont.mono(12)).foregroundStyle(Palette.mutedForeground)
        }
    }
}

// MARK: breakdown

private struct BreakdownSection: View {
    let analytics: UsageAnalytics
    let context: TimeContext

    @Environment(Router.self) private var router
    @State private var kind = UsageBreakdownKind.models
    @State private var showAll = false

    var body: some View {
        let kinds = UsageBreakdownKind.allCases.filter { UsageRows.available($0, in: analytics) }
        let shownKind = kinds.contains(kind) ? kind : .models
        let rows = UsageRows.rows(shownKind, in: analytics, context: context)
        let visible = showAll ? rows : Array(rows.prefix(UsageRows.shownByDefault))
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("breakdown", trailing: rows.isEmpty ? nil : String(rows.count))
            FittingPicker(title: "Breakdown", selection: $kind, options: kinds.map { (label: $0.title, value: $0) })
            .onChange(of: kind) { _, _ in
                Haptics.select()
                showAll = false
            }
            if kinds.count < UsageBreakdownKind.allCases.count {
                Hint("Sources and sessions need a newer server.")
            }

            if rows.isEmpty {
                Hint(shownKind == .sessions ? "No sessions in this range." : "Nothing in this range.").padding(.top, 6)
            } else {
                VStack(spacing: 0) {
                    ForEach(visible) { row in
                        if let id = row.opens {
                            Button { router.push(.session(id: id)) } label: { BreakdownRow(row: row, opens: true) }
                                .buttonStyle(.plain)
                                .accessibilityHint("Opens the session")
                        } else {
                            BreakdownRow(row: row, opens: false)
                        }
                    }
                }
                if rows.count > UsageRows.shownByDefault {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { showAll.toggle() }
                    } label: {
                        Text(showAll ? "Show top \(UsageRows.shownByDefault)" : "Show all \(rows.count)")
                            .font(AppFont.mono(12)).underline().foregroundStyle(Palette.primary)
                    }
                    .buttonStyle(.plain)
                    .frame(minHeight: 36)
                }
            }
        }
    }
}

private struct BreakdownRow: View {
    let row: UsageRow
    let opens: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                BodyText(row.title, color: row.gone ? Palette.mutedForeground : Palette.foreground).lineLimit(1)
                if let detail = row.detail, !detail.isEmpty { Mono(detail, size: 11.5).lineLimit(1) }
                ShareBar(share: row.share, muted: row.gone).padding(.top, 2)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                ForEach(row.amounts, id: \.self) { amount in Mono(amount, size: 12.5, color: Palette.foreground) }
                Mono(row.tokens, size: 11.5)
            }
            if opens {
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.mutedForeground.opacity(0.7))
                    .padding(.top, 3)
            }
        }
        .padding(.vertical, 10)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        .topBorder()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.spoken)
    }
}

// MARK: hours

private struct HoursSection: View {
    let analytics: UsageAnalytics
    let askedZone: String?
    let context: TimeContext

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel("when you use it")
            if analytics.known.contains(.hours) {
                let grid = UsageHours.grid(analytics, context: context)
                HourGridView(grid: grid)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Use by hour of the week. \(grid.sentence)")
                Hint(grid.sentence)
                    .accessibilityHidden(true)
                // The server bucketed in another zone than the one asked for.
                if let note = UsageHours.zoneNote(analytics, asked: askedZone) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "globe").font(.system(size: 11)).foregroundStyle(Palette.mutedForeground)
                        Hint(note)
                    }
                }
            } else {
                Hint("This server does not report use by hour.")
            }
        }
    }
}
#endif

#if canImport(UIKit)
/// Segments where they fit, a menu where they would truncate: on a narrow
/// phone, or at an accessibility text size.
private struct FittingPicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(label: String, value: Value)]

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            picker.pickerStyle(.menu)
        } else {
            ViewThatFits(in: .horizontal) {
                picker.pickerStyle(.segmented)
                picker.pickerStyle(.menu)
            }
        }
    }

    private var picker: some View {
        Picker(title, selection: $selection) {
            ForEach(options.indices, id: \.self) { index in Text(options[index].label).tag(options[index].value) }
        }
    }
}
#endif
