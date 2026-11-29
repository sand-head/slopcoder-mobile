// What the Usage page says, and the arithmetic behind what it draws.
//
// Everything a person reads on that page is worded here, so it can be tested on
// Linux with a pinned clock and zone: money, token counts, deltas, the reset and
// forecast sentences under each limit meter, the stat tiles, the breakdown rows,
// the daily chart's series and ticks, and the hour-of-week grid. The view only
// lays these out.
//
// One rule runs through all of it. There are two dollar figures and they mean
// different things: API spend (`meteredCost`) is owed; plan usage
// (`planEquivalentCost`) is what a subscription absorbed, priced at API rates.
// Nothing here adds them into something called "cost"; their sum is "API value".

import Foundation

// MARK: - numbers

public enum UsageNumbers {
    /// "$0.004", "$0.40", "$12.40", "$1,840", "$12.4K", "$1.2M"; "−$1.20" below zero.
    public static func money(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        if value < 0 { return "−\(money(-value))" }
        if value == 0 { return "$0.00" }
        if value < 0.001 { return "<$0.001" }
        if value < 0.01 { return "$\(jsToFixed(value, 3))" }
        if value < 999.995 { return "$\(jsToFixed(value, 2))" }
        if value < 9_999.5 { return "$\(grouped(Int(value.rounded())))" }
        return "$\(compact(value, decimalsBelow: 99.95))"
    }

    /// Axis ticks, with as many decimals as the step between them needs, so
    /// ticks a fifth of a cent apart read "$0.002", "$0.004", not "$0" each;
    /// compact past a thousand.
    public static func moneyTick(_ value: Double, step: Double? = nil) -> String {
        if value == 0 { return "$0" }
        if value >= 1_000 { return "$\(compact(value))" }
        let digits = decimals(for: step ?? value)
        return "$\(trimmed(jsToFixed(value, digits)))"
    }

    /// The fewest decimals that write `step` exactly (to a part in a million).
    static func decimals(for step: Double) -> Int {
        guard step.isFinite, step > 0 else { return 2 }
        for digits in 0...8 {
            let scaled = step * pow(10, Double(digits))
            if abs(scaled - scaled.rounded()) < 1e-6 * max(1, scaled) { return digits }
        }
        return 8
    }

    /// "812", "8.3K", "38K", "2.4M", "672M", "1.2B".
    public static func tokens(_ count: Int) -> String {
        count < 1_000 ? String(max(0, count)) : compact(Double(count))
    }

    public static func tokenTick(_ value: Double) -> String {
        value < 1_000 ? String(Int(value.rounded())) : compact(value)
    }

    /// "62%": rounded, and never past the ends.
    public static func percent(_ value: Double) -> String {
        "\(Int(min(100, max(0, value)).rounded(.toNearestOrAwayFromZero)))%"
    }

    /// "1,840".
    public static func grouped(_ value: Int) -> String {
        let digits = String(abs(value))
        var out = ""
        for (index, character) in digits.enumerated() {
            if index > 0, (digits.count - index) % 3 == 0 { out.append(",") }
            out.append(character)
        }
        return value < 0 ? "-\(out)" : out
    }

    /// 1.2K / 38K / 2.4M / 672M / 1.2B — one decimal below ten of a unit (or
    /// `decimalsBelow`), none above.
    static func compact(_ value: Double, decimalsBelow: Double = 9.95) -> String {
        let units: [(Double, String)] = [(1e9, "B"), (1e6, "M"), (1e3, "K")]
        for (index, (scale, suffix)) in units.enumerated() {
            guard value >= scale * 0.9995 else { continue }
            let scaled = value / scale
            let text = scaled < decimalsBelow ? trimmed(jsToFixed(scaled, 1)) : String(Int(scaled.rounded()))
            // 999.6K would round to "1000K"; say 1.0M instead.
            if text == "1000", index > 0 { return "1\(units[index - 1].1)" }
            return "\(text)\(suffix)"
        }
        return trimmed(jsToFixed(value, 0))
    }

    static func trimmed(_ text: String) -> String {
        guard text.contains(".") else { return text }
        var out = text
        while out.hasSuffix("0") { out.removeLast() }
        if out.hasSuffix(".") { out.removeLast() }
        return out
    }

    /// "2d 4h", "2h 10m", "45m", "<1m".
    public static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds) / 60)
        if minutes < 1 { return "<1m" }
        let days = minutes / 1_440, hours = (minutes % 1_440) / 60, mins = minutes % 60
        if days > 0 { return hours > 0 ? "\(days)d \(hours)h" : "\(days)d" }
        if hours > 0 { return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h" }
        return "\(mins)m"
    }

    /// Round ticks from zero that cover `maximum`, about `count` steps of 1, 2 or 5 × 10ⁿ.
    public static func ticks(covering maximum: Double, count: Int = 3) -> [Double] {
        guard maximum > 0, maximum.isFinite else { return [0, 1] }
        let rough = maximum / Double(max(1, count))
        let magnitude = pow(10, floor(log10(rough)))
        let step = [1.0, 2, 2.5, 5, 10].map { $0 * magnitude }.first { $0 >= rough } ?? rough
        var ticks: [Double] = [0]
        while (ticks.last ?? 0) < maximum * 0.999_999 { ticks.append(Double(ticks.count) * step) }
        return ticks
    }
}

// MARK: - deltas

/// A change against the period before, in neutral words: spending more is not
/// good or bad, so there is no colour to carry.
public struct UsageDelta: Equatable, Sendable {
    public enum Direction: Sendable { case up, down, level }
    public var direction: Direction
    /// "▲ 12% vs prior 30 days".
    public var text: String
    /// "Up 12% on the prior 30 days", for VoiceOver, which reads ▲ as a shape.
    public var spoken: String
}

public enum UsageDeltas {
    /// "30 days"; nil for All, which has no before.
    public static func period(_ range: UsageRange) -> String? {
        switch range {
        case .days7: return "7 days"
        case .days30: return "30 days"
        case .days90: return "90 days"
        default: return nil
        }
    }

    /// Nothing at all when there is no previous figure or it is zero: a change
    /// from nothing is not a percentage.
    public static func change(_ current: Double, previous: Double?, range: UsageRange) -> UsageDelta? {
        guard let previous, previous > 0, current.isFinite, let period = period(range) else { return nil }
        let percent = (current - previous) / previous * 100
        let rounded = Int(abs(percent).rounded(.toNearestOrAwayFromZero))
        if rounded == 0 {
            return UsageDelta(direction: .level, text: "Level with prior \(period)", spoken: "Level with the prior \(period)")
        }
        let up = percent > 0
        // Against a tiny previous period a ratio says nothing past "a lot":
        // "▲ over 10×", never "▲ 50000×".
        let amount = current / previous >= 10 ? "over 10×" : "\(rounded)%"
        return UsageDelta(
            direction: up ? .up : .down,
            text: "\(up ? "▲" : "▼") \(amount) vs prior \(period)",
            spoken: "\(up ? "Up" : "Down") \(amount.replacingOccurrences(of: "×", with: " times")) on the prior \(period)"
        )
    }

    /// For a rate: the difference in percentage points, "▲ 4 pts vs prior 30 days".
    public static func points(_ current: Double?, previous: Double?, range: UsageRange) -> UsageDelta? {
        guard let current, let previous, let period = period(range) else { return nil }
        let points = (current - previous) * 100
        let rounded = Int(abs(points).rounded(.toNearestOrAwayFromZero))
        if rounded == 0 {
            return UsageDelta(direction: .level, text: "Level with prior \(period)", spoken: "Level with the prior \(period)")
        }
        let up = points > 0
        let unit = rounded == 1 ? "pt" : "pts"
        return UsageDelta(
            direction: up ? .up : .down,
            text: "\(up ? "▲" : "▼") \(rounded) \(unit) vs prior \(period)",
            spoken: "\(up ? "Up" : "Down") \(rounded) \(rounded == 1 ? "point" : "points") on the prior \(period)"
        )
    }
}

// MARK: - times

public enum UsageTimes {
    /// "Thu 03:00" within six days either way, which a weekday names without
    /// doubt; "Dec 9 03:00" beyond.
    public static func dayClock(_ date: Date, in context: TimeContext) -> String {
        let clock = context.format(date, pattern: "HH:mm")
        let days = abs(date.timeIntervalSince(context.now)) / 86_400
        if days < 6.5 { return "\(context.format(date, template: "EEE")) \(clock)" }
        return "\(context.format(date, template: "MMMd")) \(clock)"
    }

    /// "resets in 2h 10m" within a day; "resets Thu 03:00 · in 2d 4h" further
    /// off, so a weekly window's bare "03:00" can never be read as tonight.
    public static func reset(_ iso: String?, in context: TimeContext) -> String {
        guard let at = WireDate.parse(iso) else { return "no reset time" }
        let left = at.timeIntervalSince(context.now)
        if left <= 0 { return "reset due" }
        if left < 86_400 { return "resets in \(UsageNumbers.duration(left))" }
        return "resets \(dayClock(at, in: context)) · in \(UsageNumbers.duration(left))"
    }

    /// "as of 14:34", "as of yesterday 14:34", "as of Mon 14:34", "as of Nov 2".
    public static func asOf(_ iso: String?, stale: Bool, in context: TimeContext) -> String {
        guard let at = WireDate.parse(iso) else { return "not read yet" }
        let clock = context.format(at, pattern: "HH:mm")
        let days = context.calendar.dateComponents([.day], from: context.startOfDay(at), to: context.startOfDay(context.now)).day ?? 0
        let when: String
        switch days {
        case ...0: when = clock
        case 1: when = "yesterday \(clock)"
        case 2...6: when = "\(context.format(at, template: "EEE")) \(clock)"
        default: when = context.format(at, template: "MMMd")
        }
        return "as of \(when)" + (stale ? " · may be out of date" : "")
    }

    /// "Nov 25", for a `DateOnly`, which names a day and not an instant.
    public static func day(_ wire: String, template: String = "MMMd", in context: TimeContext) -> String {
        guard let date = localDay(wire, in: context) else { return wire }
        return context.format(date, template: template)
    }

    /// Noon on that day in the context's zone, so formatting it in that zone
    /// can never slip to a neighbour.
    public static func localDay(_ wire: String, in context: TimeContext) -> Date? {
        let parts = wire.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var components = DateComponents()
        components.year = parts[0]
        components.month = parts[1]
        components.day = parts[2]
        components.hour = 12
        return context.calendar.date(from: components)
    }
}

// MARK: - limits

/// Where a meter stands, as the view draws it: a colour and an icon each.
public enum MeterTone: Equatable, Sendable {
    case unknown, comfortable, tight, willRunOut, exhausted
    /// Reset since last read: the old figure is not drawn as current.
    case reset
}

/// What a meter's bar draws, all as fractions of its width.
public struct MeterShape: Equatable, Sendable {
    /// Nil when there is no current figure to fill with.
    public var fill: Double?
    /// The pace mark; nil without a reset time and a window length.
    public var pace: Double?
    /// How the window was spent (x and y, 0 to 1); empty unless there are three readings.
    public var history: [MeterPoint]
}

public struct MeterPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double
}

public enum PlanLimitWords {
    /// The reading is from a window that has since started over: the server said
    /// so when it was fetched, or its reset time has passed on the phone's clock
    /// since. Either way the old figure is not drawn as current.
    public static func overtaken(_ meter: PlanLimitMeter, in context: TimeContext) -> Bool {
        if meter.hasReset { return true }
        guard let resets = WireDate.parse(meter.resetsAt) else { return false }
        return resets <= context.now
    }

    public static func tone(_ meter: PlanLimitMeter, in context: TimeContext) -> MeterTone {
        if overtaken(meter, in: context) { return .reset }
        switch meter.status {
        case .comfortable: return .comfortable
        case .tight: return .tight
        case .willRunOut: return .willRunOut
        case .exhausted: return .exhausted
        default: return .unknown
        }
    }

    /// "62% used", and "112% used" when use ran past the cap: the bar stops at
    /// full, the words say what happened. "reset" when the reading is from the
    /// window before.
    public static func used(_ meter: PlanLimitMeter, in context: TimeContext) -> String {
        if overtaken(meter, in: context) { return "reset" }
        guard let used = meter.usedPercent else { return "not reported" }
        return "\(whole(used))% used"
    }

    /// A percentage as printed, rounded and floored at zero but not capped.
    static func whole(_ value: Double) -> Int { Int(max(0, value).rounded(.toNearestOrAwayFromZero)) }

    /// The furthest a projection is worth printing: past it, "about 340%" is
    /// false precision, and "over 150%" says all that matters.
    public static let projectionCap = 150

    private static func projected(_ value: Double) -> String {
        whole(value) > projectionCap ? "over \(projectionCap)%" : "about \(whole(value))%"
    }

    /// The right-hand side of the meter's top line.
    public static func reset(_ meter: PlanLimitMeter, in context: TimeContext) -> String {
        UsageTimes.reset(meter.resetsAt, in: context)
    }

    /// The sentence under the bar. `forecasts` is false for an older server,
    /// which sends no pace or projection; it is then not "too early" to say, it
    /// is that nobody worked it out.
    public static func forecast(_ meter: PlanLimitMeter, forecasts: Bool = true, in context: TimeContext) -> String {
        if overtaken(meter, in: context) { return "Reset since last checked; no reading of the new window yet." }
        let resets = WireDate.parse(meter.resetsAt)
        switch meter.status {
        case .exhausted:
            return resets.map { "Used up. Back \(UsageTimes.dayClock($0, in: context))." } ?? "Used up."
        case .willRunOut:
            guard let out = WireDate.parse(meter.runsOutAt) else { return "At this rate it runs out before reset." }
            let when = UsageTimes.dayClock(out, in: context)
            guard let resets, resets > out else { return "At this rate it runs out \(when)." }
            return "At this rate it runs out \(when), \(UsageNumbers.duration(resets.timeIntervalSince(out))) before reset."
        case .tight:
            return meter.projectedPercent.map { "Cutting it close: on pace for \(projected($0)) by reset." }
                ?? "Cutting it close at the recent rate."
        case .comfortable:
            return meter.projectedPercent.map { "On pace to use \(projected($0)) by reset." }
                ?? "Comfortable at the recent rate."
        default:
            if meter.usedPercent == nil { return "Usage not reported." }
            if meter.usedPercent.map({ $0 >= 100 }) == true {
                return resets.map { "Used up. Back \(UsageTimes.dayClock($0, in: context))." } ?? "Used up."
            }
            if !forecasts { return "This server does not forecast." }
            if resets == nil { return "No reset time reported, so no forecast." }
            return "Too early to forecast."
        }
    }

    /// What the bar draws. A reading from before a reset fills nothing.
    public static func shape(_ meter: PlanLimitMeter, in context: TimeContext) -> MeterShape {
        let reset = overtaken(meter, in: context)
        let fill = reset ? nil : meter.usedPercent.map { min(1, max(0, $0 / 100)) }
        let pace = reset ? nil : meter.elapsedPercent.map { min(1, max(0, $0 / 100)) }
        return MeterShape(fill: fill, pace: pace, history: reset ? [] : history(meter))
    }

    /// The readings as points across the window. Fewer than three is not a line.
    static func history(_ meter: PlanLimitMeter) -> [MeterPoint] {
        let readings = meter.history.compactMap { point in WireDate.parse(point.at).map { ($0, point.usedPercent) } }
        guard readings.count >= 3 else { return [] }
        let start: Date, length: Double
        if let resets = WireDate.parse(meter.resetsAt), let window = meter.windowSeconds, window > 0 {
            length = Double(window)
            start = resets.addingTimeInterval(-length)
        } else {
            start = readings[0].0
            length = max(1, readings[readings.count - 1].0.timeIntervalSince(start))
        }
        return readings.map { at, used in
            MeterPoint(x: min(1, max(0, at.timeIntervalSince(start) / length)), y: min(1, max(0, used / 100)))
        }
    }

    /// The whole meter as one sentence, for VoiceOver.
    public static func spoken(_ meter: PlanLimitMeter, forecasts: Bool = true, in context: TimeContext) -> String {
        var parts = ["\(meter.label) window"]
        if !overtaken(meter, in: context) {
            parts.append(meter.usedPercent.map { "\(whole($0))% used" } ?? "usage not reported")
            if let elapsed = meter.elapsedPercent { parts.append("\(UsageNumbers.percent(elapsed)) of the window gone") }
        }
        parts.append(reset(meter, in: context))
        return parts.joined(separator: ", ") + ". " + forecast(meter, forecasts: forecasts, in: context)
    }

    /// "Claude Max", "ChatGPT Plus"; the provider alone when the plan is not known.
    public static func plan(_ limits: PlanLimits) -> String {
        let provider: String
        switch limits.kind {
        case .claudeCode: provider = "Claude"
        case .openAICodex: provider = "ChatGPT"
        case .kimiCode: provider = "Kimi Code"
        default: provider = "Plan"
        }
        guard let type = limits.planType?.trimmingCharacters(in: .whitespaces), !type.isEmpty else { return provider }
        let words = type.replacingOccurrences(of: "_", with: " ").split(separator: " ").map { word in
            word.prefix(1).uppercased() + word.dropFirst()
        }
        return "\(provider) \(words.joined(separator: " "))"
    }

    /// What the card says when it has no meters to draw.
    public static func empty(_ limits: PlanLimits) -> String {
        limits.kind == .claudeCode
            ? "No limits reported yet. Claude Code reports them during a turn on this connection."
            : "No limits reported yet."
    }

    // MARK: alerts

    public static func alertSummary(_ settings: PlanLimitAlertSettings) -> String {
        guard settings.enabled else { return "Off" }
        return settings.onForecast ? "At \(settings.thresholdPercent)%, and on a forecast" : "At \(settings.thresholdPercent)%"
    }

    /// A save that did not take, and what is still in force: "Not saved: Could
    /// not reach slopcoder. Still at 80%, and on a forecast."
    public static func notSaved(_ reason: String, stored: PlanLimitAlertSettings?) -> String {
        let reason = reason.hasSuffix(".") ? reason : reason + "."
        guard let stored else { return "Not saved: \(reason)" }
        let summary = alertSummary(stored)
        return "Not saved: \(reason) Still \(summary == "Off" ? "off" : summary.prefix(1).lowercased() + summary.dropFirst())."
    }

    public static func clampThreshold(_ value: Int) -> Int {
        let stepped = Int((Double(value) / 5).rounded()) * 5
        return min(95, max(50, stepped))
    }
}

// MARK: - tiles

public struct UsageTile: Equatable, Sendable {
    public var label: String
    public var sublabel: String?
    /// Nil draws a quiet dash, and `reason` says why.
    public var value: String?
    public var reason: String?
    /// A line under the value: "saved $4.20", "4.1B cache re-reads".
    public var note: String?
    public var delta: UsageDelta?

    public var spoken: String {
        var parts = [label + (sublabel.map { " \($0)" } ?? "")]
        parts.append(value ?? (reason ?? "none"))
        if let note { parts.append(note) }
        if let delta { parts.append(delta.spoken) }
        return parts.joined(separator: ", ")
    }
}

public enum UsageTiles {
    public static func isEmpty(_ figures: UsageFigures) -> Bool {
        figures.completions == 0 && figures.newTokens == 0 && figures.cacheReadTokens == 0
    }

    public static func all(_ a: UsageAnalytics) -> [UsageTile] {
        [apiSpend(a), planUsage(a), tokens(a), cache(a)]
    }

    /// Whether any connection of this sort did work in the range — which is how
    /// a zero says "you have none" rather than "you spent none".
    private static func used(_ a: UsageAnalytics, byPlan: Bool) -> Bool {
        a.byConnection.contains { ($0.providerKind?.billsByPlan ?? false) == byPlan && $0.figures.newTokens > 0 }
    }

    public static func apiSpend(_ a: UsageAnalytics) -> UsageTile {
        var tile = UsageTile(label: "API spend")
        let empty = isEmpty(a.totals)
        if a.totals.meteredCost > 0 {
            tile.value = UsageNumbers.money(a.totals.meteredCost)
            tile.delta = UsageDeltas.change(a.totals.meteredCost, previous: a.previous?.meteredCost, range: a.range)
        } else if empty {
            tile.reason = "Nothing in this range"
        } else if used(a, byPlan: false) {
            tile.reason = "No priced API-key usage"
        } else {
            tile.reason = "No API-key usage"
        }
        return tile
    }

    public static func planUsage(_ a: UsageAnalytics) -> UsageTile {
        var tile = UsageTile(label: "Plan usage", sublabel: "at API prices")
        if !a.known.contains(.planEquivalent) {
            tile.reason = "Needs a newer server"
        } else if a.totals.planEquivalentCost > 0 {
            tile.value = UsageNumbers.money(a.totals.planEquivalentCost)
            tile.delta = UsageDeltas.change(a.totals.planEquivalentCost, previous: a.previous?.planEquivalentCost, range: a.range)
        } else if isEmpty(a.totals) {
            tile.reason = "Nothing in this range"
        } else if used(a, byPlan: true) {
            tile.reason = "No priced plan usage"
        } else {
            tile.reason = "No subscription usage"
        }
        return tile
    }

    public static func tokens(_ a: UsageAnalytics) -> UsageTile {
        var tile = UsageTile(label: "Tokens", sublabel: "new")
        guard !isEmpty(a.totals) else {
            tile.reason = "Nothing in this range"
            return tile
        }
        tile.value = UsageNumbers.tokens(a.totals.newTokens)
        if a.totals.cacheReadTokens > 0 { tile.note = "\(UsageNumbers.tokens(a.totals.cacheReadTokens)) cache re-reads" }
        tile.delta = UsageDeltas.change(Double(a.totals.newTokens), previous: a.previous.map { Double($0.newTokens) }, range: a.range)
        return tile
    }

    public static func cache(_ a: UsageAnalytics) -> UsageTile {
        var tile = UsageTile(label: "Cache hit rate")
        let rate = a.known.contains(.cache) ? (a.cache.hitRate ?? a.totals.cacheHitRate) : a.totals.cacheHitRate
        guard let rate else {
            tile.reason = isEmpty(a.totals) ? "Nothing in this range" : "No prompts to cache"
            return tile
        }
        tile.value = UsageNumbers.percent(rate * 100)
        if a.known.contains(.cache), a.cache.saved > 0 { tile.note = "saved \(UsageNumbers.money(a.cache.saved))" }
        tile.delta = UsageDeltas.points(rate, previous: a.previous?.cacheHitRate, range: a.range)
        return tile
    }

    /// The muted line under the tiles: information, not an error.
    public static func coverageNote(_ a: UsageAnalytics) -> String? {
        if !a.known.contains(.planEquivalent) {
            return isEmpty(a.totals) ? nil : "This server prices API-key usage only; plan usage is counted in tokens."
        }
        guard a.totals.unpricedTokens > 0 else { return nil }
        return "\(UsageNumbers.tokens(a.totals.unpricedTokens)) tokens are on models with no known price; neither dollar figure includes them."
    }
}

// MARK: - breakdown

public enum UsageBreakdownKind: String, CaseIterable, Sendable {
    case models, connections, sources, sessions

    public var title: String {
        switch self {
        case .models: return "Models"
        case .connections: return "Connections"
        case .sources: return "Sources"
        case .sessions: return "Sessions"
        }
    }
}

public struct UsageRow: Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var detail: String?
    /// The bar's length, 0 to 1, against the list's largest row.
    public var share: Double
    /// "$12.40 API", "≈ $3.10 plan": the two figures, never summed.
    public var amounts: [String]
    public var tokens: String
    /// The session it opens, when it can.
    public var opens: String?
    /// A session that has since been deleted: shown, and visibly not a link.
    public var gone: Bool

    public var spoken: String {
        ([title, detail].compactMap { $0 } + amounts.map(spokenAmount) + [tokens] + (gone ? ["deleted"] : []))
            .joined(separator: ", ")
    }

    private func spokenAmount(_ text: String) -> String {
        text.replacingOccurrences(of: "≈ ", with: "about ").replacingOccurrences(of: " API", with: " API spend")
            .replacingOccurrences(of: " plan", with: " plan usage at API prices")
    }
}

public enum UsageRows {
    public static let shownByDefault = 10

    /// Whether this response can fill the list at all.
    public static func available(_ kind: UsageBreakdownKind, in a: UsageAnalytics) -> Bool {
        switch kind {
        case .sources: return a.known.contains(.sources)
        case .sessions: return a.known.contains(.sessions)
        default: return true
        }
    }

    public static func rows(_ kind: UsageBreakdownKind, in a: UsageAnalytics, context: TimeContext) -> [UsageRow] {
        switch kind {
        case .models: return slices(a.byModel) { slice in
            [slice.detail, calls(slice.figures.completions)].compactMap { $0 }.joined(separator: " · ")
        }
        case .connections: return slices(a.byConnection) { slice in
            [slice.detail ?? slice.providerKind.flatMap(providerName), calls(slice.figures.completions)].compactMap { $0 }.joined(separator: " · ")
        }
        case .sources: return slices(a.bySource) { slice in calls(slice.figures.completions) ?? "" }
        case .sessions: return sessions(a.topSessions, context: context)
        }
    }

    private static func calls(_ count: Int) -> String? {
        count > 0 ? "\(UsageNumbers.grouped(count)) \(count == 1 ? "call" : "calls")" : nil
    }

    static func providerName(_ kind: ProviderKind) -> String? {
        switch kind {
        case .anthropic: return "Anthropic API"
        case .openAICompatible: return "OpenAI-compatible"
        case .openAICodex: return "ChatGPT plan"
        case .claudeCode: return "Claude plan"
        case .kimiCode: return "Kimi Code plan"
        default: return nil
        }
    }

    /// Bars follow API value, unless nothing in the list is priced; then tokens.
    private static func measure(_ figures: [UsageFigures]) -> (UsageFigures) -> Double {
        figures.contains { $0.apiValue > 0 } ? { $0.apiValue } : { Double($0.newTokens) }
    }

    public static func amounts(_ f: UsageFigures) -> [String] {
        var out: [String] = []
        if f.meteredCost > 0 { out.append("\(UsageNumbers.money(f.meteredCost)) API") }
        if f.planEquivalentCost > 0 { out.append("≈ \(UsageNumbers.money(f.planEquivalentCost)) plan") }
        if out.isEmpty, f.newTokens > 0, f.unpricedTokens > 0 { out.append("no price") }
        return out
    }

    private static func slices(_ list: [UsageSlice], detail: (UsageSlice) -> String) -> [UsageRow] {
        let value = measure(list.map(\.figures))
        let top = list.map { value($0.figures) }.max() ?? 0
        return list.enumerated().map { index, slice in
            let text = detail(slice)
            return UsageRow(
                id: slice.key.isEmpty ? "\(index)" : slice.key,
                title: slice.label.isEmpty ? "Unknown" : slice.label,
                detail: text.isEmpty ? nil : text,
                share: top > 0 ? value(slice.figures) / top : 0,
                amounts: amounts(slice.figures),
                tokens: "\(UsageNumbers.tokens(slice.figures.newTokens)) tokens",
                opens: nil,
                gone: false
            )
        }
    }

    private static func sessions(_ list: [UsageSessionRow], context: TimeContext) -> [UsageRow] {
        let value = measure(list.map(\.figures))
        let top = list.map { value($0.figures) }.max() ?? 0
        return list.enumerated().map { index, row in
            var detail: [String] = []
            switch row.source {
            case .subSession: detail.append("sub-session")
            case .routine: detail.append("routine")
            case .codeReview: detail.append("code review")
            default: break
            }
            if row.subSessions > 0 { detail.append("\(row.subSessions) sub-session\(row.subSessions == 1 ? "" : "s")") }
            if !row.lastUsedAt.isEmpty { detail.append(RoutineFormat.when(row.lastUsedAt, in: context)) }
            if !row.exists { detail.append("deleted") }
            return UsageRow(
                id: row.sessionId.isEmpty ? "\(index)" : row.sessionId,
                title: row.title.isEmpty ? "Untitled session" : row.title,
                detail: detail.filter { !$0.isEmpty }.joined(separator: " · "),
                share: top > 0 ? value(row.figures) / top : 0,
                amounts: amounts(row.figures),
                tokens: "\(UsageNumbers.tokens(row.figures.newTokens)) tokens",
                opens: row.opens ? row.sessionId : nil,
                gone: !row.exists
            )
        }
    }
}

// MARK: - daily chart

public enum UsageChartMetric: String, CaseIterable, Sendable {
    case cost, tokens
    /// "Dollars", not "Cost": the columns may add what was owed to what a plan
    /// absorbed, and that sum is API value, not a cost.
    public var title: String { self == .cost ? "Dollars" : "Tokens" }
}

public enum UsageChartSplit: String, CaseIterable, Sendable {
    case billing, model
    public var title: String { self == .billing ? "By billing" : "By model" }
}

public struct UsageChartSeries: Equatable, Identifiable, Sendable {
    public var id: String
    public var label: String
    /// The categorical slot, 0 to 5, in the theme's fixed order; nil for
    /// `other`, which is always the neutral grey.
    public var slot: Int?
}

public struct UsageChartColumn: Equatable, Identifiable, Sendable {
    public var id: Int { index }
    public var index: Int
    public var day: String
    /// One per series, in series order.
    public var values: [Double]
    public var total: Double { values.reduce(0, +) }
}

public struct UsageChart: Equatable, Sendable {
    public var metric: UsageChartMetric
    /// What the chart shows, after any fallback (no model series → by billing).
    public var split: UsageChartSplit?
    public var series: [UsageChartSeries]
    public var columns: [UsageChartColumn]
    public var ticks: [Double]
    /// First, middle and last columns, with their dates.
    public var xLabels: [(index: Int, label: String)]

    public static func == (a: UsageChart, b: UsageChart) -> Bool {
        a.metric == b.metric && a.split == b.split && a.series == b.series && a.columns == b.columns
            && a.ticks == b.ticks && a.xLabels.map(\.index) == b.xLabels.map(\.index) && a.xLabels.map(\.label) == b.xLabels.map(\.label)
    }

    public var top: Double { ticks.last ?? 1 }
    public var isEmpty: Bool { columns.allSatisfy { $0.total == 0 } }

    public func format(_ value: Double) -> String {
        metric == .cost ? UsageNumbers.money(value) : UsageNumbers.tokens(Int(value.rounded()))
    }

    public func tick(_ value: Double) -> String {
        let step = ticks.count > 1 ? ticks[1] - ticks[0] : nil
        return metric == .cost ? UsageNumbers.moneyTick(value, step: step) : UsageNumbers.tokenTick(value)
    }

    /// What a column's whole height is called. In dollars with two or more
    /// series it adds owed to not-owed, which is API value — never "cost".
    public var sumName: String? {
        switch metric {
        case .cost: return series.count > 1 ? "API value" : series.first?.label
        case .tokens: return series.count > 1 ? "total" : nil
        }
    }
}

/// The callout for one day: its date and every series' figure.
public struct UsageChartCallout: Equatable, Sendable {
    public var title: String
    public var rows: [Row]
    public var total: String?

    public struct Row: Equatable, Sendable {
        public var label: String
        public var slot: Int?
        public var value: String
    }

    public var spoken: String {
        ([title] + rows.map { "\($0.label) \($0.value)" } + (total.map { [$0] } ?? [])).joined(separator: ", ")
    }
}

public enum UsageCharts {
    /// Nil when the response cannot draw this metric: an older server's days
    /// carry tokens and no dollars.
    public static func chart(_ a: UsageAnalytics, metric: UsageChartMetric, split: UsageChartSplit, context: TimeContext) -> UsageChart? {
        if metric == .cost, !a.known.contains(.dailyCost) { return nil }
        guard !a.daily.isEmpty else { return nil }

        let modelSeries = a.series.enumerated().map { index, series in
            UsageChartSeries(id: series.key, label: series.label.isEmpty ? series.key : series.label, slot: series.isOther ? nil : min(index, 5))
        }
        let hasParts = !modelSeries.isEmpty && a.daily.contains { !$0.parts.isEmpty }

        var series: [UsageChartSeries]
        var shownSplit: UsageChartSplit?
        var values: (UsageDay) -> [Double]

        func byModel(_ measure: @escaping (UsageDayPart) -> Double) -> (UsageDay) -> [Double] {
            { day in
                modelSeries.map { series in day.parts.filter { $0.series == series.id }.reduce(0) { $0 + measure($1) } }
            }
        }

        switch metric {
        case .cost where split == .model && hasParts:
            series = modelSeries
            shownSplit = .model
            values = byModel(\.apiValue)
        case .cost:
            series = [UsageChartSeries(id: "metered", label: "API spend", slot: 0)]
            if a.known.contains(.planEquivalent) { series.append(UsageChartSeries(id: "plan", label: "Plan usage", slot: 1)) }
            shownSplit = .billing
            let withPlan = series.count > 1
            values = { day in withPlan ? [day.figures.meteredCost, day.figures.planEquivalentCost] : [day.figures.meteredCost] }
        case .tokens where hasParts:
            series = modelSeries
            shownSplit = .model
            values = byModel { Double($0.newTokens) }
        case .tokens:
            series = [UsageChartSeries(id: "tokens", label: "New tokens", slot: 0)]
            shownSplit = nil
            values = { day in [Double(day.figures.newTokens)] }
        }

        let columns = a.daily.enumerated().map { index, day in UsageChartColumn(index: index, day: day.day, values: values(day)) }
        let peak = columns.map(\.total).max() ?? 0
        let long = columns.count > 180
        var labelled = [0, columns.count / 2, columns.count - 1]
        labelled = labelled.enumerated().filter { offset, value in !labelled.prefix(offset).contains(value) }.map(\.element)
        return UsageChart(
            metric: metric,
            split: shownSplit,
            series: series,
            columns: columns,
            ticks: UsageNumbers.ticks(covering: peak),
            xLabels: labelled.map { ($0, UsageTimes.day(columns[$0].day, template: long ? "MMMyy" : "MMMd", in: context)) }
        )
    }

    public static func callout(_ chart: UsageChart, index: Int, context: TimeContext) -> UsageChartCallout? {
        guard chart.columns.indices.contains(index) else { return nil }
        let column = chart.columns[index]
        let rows = chart.series.enumerated().map { offset, series in
            UsageChartCallout.Row(label: series.label, slot: series.slot, value: chart.format(column.values[offset]))
        }
        // By billing, the two rows are owed and not owed, and are not summed
        // here at all. By model, the sum is named for what it is: API value in
        // dollars ("API value $6.75"), a plain total in tokens.
        var total: String?
        if chart.series.count > 1, chart.split != .billing, let name = chart.sumName {
            total = "\(name) \(chart.format(column.total))"
        }
        return UsageChartCallout(title: UsageTimes.day(column.day, template: "EEEMMMd", in: context), rows: rows, total: total)
    }

    /// The chart's heading: what its columns are.
    public static func title(_ chart: UsageChart) -> String {
        switch (chart.metric, chart.split) {
        case (.cost, .billing): return chart.series.count > 1 ? "API spend and plan usage" : "API spend"
        case (.cost, _): return "API value by model"
        case (.tokens, .model): return "New tokens by model"
        default: return "New tokens"
        }
    }

    /// The audio graph's title. In dollars a column's height is the sum of the
    /// two bases, by billing as much as by model, so it is API value.
    public static func descriptorTitle(_ chart: UsageChart) -> String {
        chart.metric == .cost ? "Daily API value" : "Daily new tokens"
    }

    public static func axisTitle(_ chart: UsageChart) -> String {
        chart.metric == .cost ? "API value in dollars" : "New tokens"
    }

    /// One sentence for VoiceOver: what is plotted, over when, and the peak.
    public static func summary(_ chart: UsageChart, context: TimeContext) -> String {
        guard let first = chart.columns.first, let last = chart.columns.last else { return "No days to show." }
        let what: String
        switch (chart.metric, chart.split) {
        case (.cost, .billing): what = chart.series.count > 1 ? "Daily API spend and plan usage at API prices" : "Daily API spend"
        case (.cost, _): what = "Daily API value by model"
        case (.tokens, .model): what = "Daily new tokens by model"
        default: what = "Daily new tokens"
        }
        let span = "\(UsageTimes.day(first.day, in: context)) to \(UsageTimes.day(last.day, in: context))"
        guard let peak = chart.columns.max(by: { $0.total < $1.total }), peak.total > 0 else {
            return "\(what), \(span). Nothing in this range."
        }
        let of = chart.metric == .cost && chart.series.count > 1 ? " of API value" : ""
        return "\(what), \(span). Busiest day \(UsageTimes.day(peak.day, in: context)), \(chart.format(peak.total))\(of)."
    }
}

// MARK: - hour of week

public struct UsageHourGrid: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        /// 0 is Sunday.
        public var dayOfWeek: Int
        public var label: String
        /// 24 values, one per hour.
        public var values: [Double]
        /// 24 steps on the ramp: 0 is none, 1 to 5 light to dark.
        public var levels: [Int]
    }

    public var rows: [Row]
    public var byMoney: Bool
    public var sentence: String

    public static let levels = 5
}

public enum UsageHours {
    /// Said by the grid when the days and hours are not in the zone the phone
    /// asked for — the server did not know it and fell back, or it is an older
    /// server that buckets in UTC — so a shifted grid is never unexplained.
    public static func zoneNote(_ a: UsageAnalytics, asked: String?) -> String? {
        guard let asked, !asked.isEmpty, !a.timeZoneId.isEmpty, a.timeZoneId != asked else { return nil }
        // "UTC" and "Etc/UTC" and "GMT" name the same clock.
        let same = TimeZone(identifier: a.timeZoneId).flatMap { got in
            TimeZone(identifier: asked).map { $0.identifier == got.identifier }
        } ?? false
        if same { return nil }
        return "Hours and days in \(a.timeZoneId), not this phone's time zone."
    }

    public static func grid(_ a: UsageAnalytics, context: TimeContext) -> UsageHourGrid {
        let byMoney = a.hours.contains { $0.apiValue > 0 }
        var table = Array(repeating: Array(repeating: 0.0, count: 24), count: 7)
        for cell in a.hours where (0..<7).contains(cell.dayOfWeek) && (0..<24).contains(cell.hour) {
            table[cell.dayOfWeek][cell.hour] += byMoney ? cell.apiValue : Double(cell.newTokens)
        }
        let peak = table.flatMap { $0 }.max() ?? 0
        // The week starts where the phone's calendar says it does.
        let first = max(0, context.calendar.firstWeekday - 1) % 7
        let names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        let rows = (0..<7).map { offset -> UsageHourGrid.Row in
            let day = (first + offset) % 7
            let values = table[day]
            let levels = values.map { value -> Int in
                guard value > 0, peak > 0 else { return 0 }
                return min(UsageHourGrid.levels, 1 + Int(value / peak * Double(UsageHourGrid.levels - 1) + 0.5))
            }
            return UsageHourGrid.Row(dayOfWeek: day, label: names[day], values: values, levels: levels)
        }
        return UsageHourGrid(rows: rows, byMoney: byMoney, sentence: sentence(table, peak: peak, byMoney: byMoney))
    }

    private static func sentence(_ table: [[Double]], peak: Double, byMoney: Bool) -> String {
        guard peak > 0 else { return "Nothing in this range." }
        var best = (day: 0, hour: 0)
        outer: for day in 0..<7 {
            for hour in 0..<24 where table[day][hour] == peak {
                best = (day, hour)
                break outer
            }
        }
        let days = ["Sundays", "Mondays", "Tuesdays", "Wednesdays", "Thursdays", "Fridays", "Saturdays"]
        let hour = String(format: "%02d:00", best.hour)
        let next = String(format: "%02d:00", (best.hour + 1) % 24)
        let amount = byMoney ? "\(UsageNumbers.money(peak)) of API value" : "\(UsageNumbers.tokens(Int(peak))) new tokens"
        return "Busiest on \(days[best.day]) \(hour)–\(next): \(amount) over this range."
    }
}

// MARK: - an older server

/// An older server's answers, mapped into the new shapes so the screen has one
/// way to draw. They know less, and say so through `known` and `forecasts`.
public enum UsageLegacy {
    /// The dashboard priced only metered API routes (`estimatedCost`), counted
    /// subscriptions as unpriced, and carried no dollars per day.
    public static func analytics(_ old: UsageDashboard, range: UsageRange, timeZoneId: String = "UTC") -> UsageAnalytics {
        func figures(_ t: UsageTotals) -> UsageFigures {
            UsageFigures(
                inputTokens: t.inputTokens, outputTokens: t.outputTokens,
                cacheReadTokens: t.cacheReadTokens, cacheWriteTokens: t.cacheWriteTokens,
                completions: t.completions, meteredCost: t.estimatedCost ?? 0
            )
        }

        var models: [String: (figures: UsageFigures, connections: [String])] = [:]
        var modelOrder: [String] = []
        var connections: [String: (figures: UsageFigures, kind: ProviderKind?)] = [:]
        var connectionOrder: [String] = []
        for row in old.breakdown {
            let f = figures(row.totals)
            if models[row.model] == nil { modelOrder.append(row.model) }
            var model = models[row.model] ?? (UsageFigures(), [])
            model.figures = model.figures.plus(f)
            if let name = row.connectionName, !model.connections.contains(name) { model.connections.append(name) }
            models[row.model] = model

            let name = row.connectionName ?? ""
            if connections[name] == nil { connectionOrder.append(name) }
            var connection = connections[name] ?? (UsageFigures(), row.providerKind.map(ProviderKind.init(rawValue:)))
            connection.figures = connection.figures.plus(f)
            connections[name] = connection
        }

        func ranked(_ slices: [UsageSlice]) -> [UsageSlice] {
            slices.stableSorted { left, right in
                left.figures.apiValue != right.figures.apiValue
                    ? left.figures.apiValue > right.figures.apiValue
                    : left.figures.newTokens > right.figures.newTokens
            }
        }

        let byModel = ranked(modelOrder.map { key in
            let model = models[key]!
            return UsageSlice(key: key, label: key, detail: model.connections.count == 1 ? model.connections[0] : nil, figures: model.figures)
        })
        let byConnection = ranked(connectionOrder.map { key in
            let connection = connections[key]!
            return UsageSlice(
                key: key.isEmpty ? "unknown" : key,
                label: key.isEmpty ? "Unknown connection" : key,
                detail: connection.kind.flatMap(UsageRows.providerName),
                providerKind: connection.kind,
                figures: connection.figures
            )
        })

        return UsageAnalytics(
            range: range,
            timeZoneId: timeZoneId,
            from: old.daily.first?.day ?? "",
            to: old.daily.last?.day ?? "",
            totals: figures(old.totals),
            previous: nil,
            series: [],
            daily: old.daily.map { UsageDay(day: $0.day, figures: figures($0.totals)) },
            byModel: byModel,
            byConnection: byConnection,
            known: [],
            legacyHasUnpriced: old.totals.hasUnpriced
        )
    }

    /// Plan quotas have no pace, projection or history. What the client can
    /// tell for itself it does: a spent window is exhausted, a reset that has
    /// passed has passed, and with a window length the pace mark is arithmetic.
    public static func limits(_ old: [PlanQuotaSummary], now: Date) -> [PlanLimits] {
        old.map { quota in
            PlanLimits(
                connectionId: quota.connectionId,
                connectionName: quota.connectionName,
                kind: quota.kind,
                planType: quota.planType,
                meters: quota.windows.map { meter($0, now: now) },
                observedAt: quota.observedAt,
                isStale: quota.isStale,
                error: quota.error,
                canRefresh: quota.canRefresh,
                forecasts: false
            )
        }
    }

    public static func meter(_ window: LimitWindow, now: Date) -> PlanLimitMeter {
        let resets = WireDate.parse(window.resetsAt)
        var elapsed: Double?
        if let resets, let length = window.windowSeconds, length > 0 {
            elapsed = min(100, max(0, (1 - resets.timeIntervalSince(now) / Double(length)) * 100))
        }
        let hasReset = resets.map { $0 <= now } ?? false
        return PlanLimitMeter(
            key: window.key ?? slug(window.label),
            // The old labels are all there is; they go through as they came.
            label: window.label,
            usedPercent: window.usedPercent,
            resetsAt: window.resetsAt,
            windowSeconds: window.windowSeconds,
            elapsedPercent: hasReset ? nil : elapsed,
            status: (window.usedPercent ?? 0) >= 100 ? .exhausted : .unknown,
            hasReset: hasReset
        )
    }

    static func slug(_ label: String) -> String {
        label.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: "_")
    }
}

// MARK: - one session

/// A session's spend, in the Usage page's vocabulary: API spend is owed; plan
/// usage is marked as what the plan absorbed.
public enum SessionSpend {
    public struct Line: Equatable, Sendable {
        public var figure: String
        public var meaning: String
    }

    /// The short value on the session panel's Usage row.
    public static func panel(_ usage: UsageSummary) -> String? {
        guard usage.basisKnown else {
            return usage.estimatedCost.map { "≈ \(UsageNumbers.money($0)) at API prices" }
        }
        let metered = usage.estimatedCost.flatMap { $0 > 0 ? $0 : nil }
        let plan = usage.planEquivalentCost.flatMap { $0 > 0 ? $0 : nil }
        switch (metered, plan) {
        case let (metered?, plan?): return "\(UsageNumbers.money(metered)) · ≈ \(UsageNumbers.money(plan)) plan"
        case let (metered?, nil): return UsageNumbers.money(metered)
        case let (nil, plan?): return "≈ \(UsageNumbers.money(plan)) at API prices"
        default: return usage.estimatedCost.map(UsageNumbers.money)
        }
    }

    /// The lines under the per-model list in the session's usage sheet.
    public static func lines(_ usage: UsageSummary) -> [Line] {
        var lines: [Line] = []
        if !usage.basisKnown {
            if let cost = usage.estimatedCost {
                lines.append(Line(figure: "≈ \(UsageNumbers.money(cost))", meaning: "at API list prices; this server does not say which part a plan covered"))
            }
            return lines
        }
        if let metered = usage.estimatedCost, metered > 0 || usage.planEquivalentCost == nil {
            lines.append(Line(figure: UsageNumbers.money(metered), meaning: "API spend, at list price"))
        }
        if let plan = usage.planEquivalentCost, plan > 0 {
            lines.append(Line(figure: "≈ \(UsageNumbers.money(plan))", meaning: "at API prices, covered by your plan rather than billed"))
        }
        if usage.unpricedTokens > 0 {
            lines.append(Line(figure: UsageNumbers.tokens(usage.unpricedTokens), meaning: "tokens on models with no known price, in neither figure"))
        }
        return lines
    }

    /// One model's figure, beside its tokens; nil when it has none.
    public static func model(_ usage: ModelUsage, basisKnown: Bool) -> String? {
        guard basisKnown else { return nil }
        return UsageRows.amounts(UsageFigures(meteredCost: usage.meteredCost, planEquivalentCost: usage.planEquivalentCost)).first.map { _ in
            UsageRows.amounts(UsageFigures(meteredCost: usage.meteredCost, planEquivalentCost: usage.planEquivalentCost)).joined(separator: " · ")
        }
    }
}
