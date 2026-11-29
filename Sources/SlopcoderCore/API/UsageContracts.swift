// The Usage page's wire types: costed analytics and plan limits, hand-ported from
// `src/SlopCoder.Contracts/UsageAnalytics.cs` and `PlanLimits.cs`.
//
// The same rules as `Contracts.swift`: camelCase names, enums as integers in a
// struct (so a member a newer server adds survives), `DateOnly` and
// `DateTimeOffset` as strings, decimals as `Double`, and every field lenient.
//
// The two dollar figures mean different things and must never be added into
// something called "cost". `meteredCost` is usage on API-key connections, priced
// at list: money owed, as near as a list price can say. `planEquivalentCost` is
// usage a subscription absorbed, priced the same way: what it *would* have cost,
// not money owed. Their sum is only ever "API value".

import Foundation

// ---- enums ----

/// How a completion's dollar figure relates to money actually owed. Mirrors `CostBasis`.
public struct CostBasis: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// No list price is known for this model on this route.
    public static let unpriced = CostBasis(rawValue: 0)
    /// A metered API connection: the list-price estimate of what the provider charges.
    public static let metered = CostBasis(rawValue: 1)
    /// A subscription connection: the API list price of usage the plan absorbed.
    public static let planEquivalent = CostBasis(rawValue: 2)

    public static let allKnown: [CostBasis] = [.unpriced, .metered, .planEquivalent]

    public var name: String? {
        switch rawValue {
        case 0: return "Unpriced"
        case 1: return "Metered"
        case 2: return "PlanEquivalent"
        default: return nil
        }
    }
}

/// What kind of work a completion was part of. Mirrors `UsageSource`.
public struct UsageSource: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let session = UsageSource(rawValue: 0)
    public static let subSession = UsageSource(rawValue: 1)
    public static let routine = UsageSource(rawValue: 2)
    /// A code review worker. These have no session.
    public static let codeReview = UsageSource(rawValue: 3)

    public static let allKnown: [UsageSource] = [.session, .subSession, .routine, .codeReview]

    public var name: String? {
        switch rawValue {
        case 0: return "Session"
        case 1: return "SubSession"
        case 2: return "Routine"
        case 3: return "CodeReview"
        default: return nil
        }
    }
}

/// Where a limit window stands, worst last. Mirrors `PlanLimitStatus`.
public struct PlanLimitStatus: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Not enough is known to say: no usage figure, or no reset time.
    public static let unknown = PlanLimitStatus(rawValue: 0)
    public static let comfortable = PlanLimitStatus(rawValue: 1)
    public static let tight = PlanLimitStatus(rawValue: 2)
    /// At the recent rate the window runs out before it resets; see `runsOutAt`.
    public static let willRunOut = PlanLimitStatus(rawValue: 3)
    public static let exhausted = PlanLimitStatus(rawValue: 4)

    public static let allKnown: [PlanLimitStatus] = [.unknown, .comfortable, .tight, .willRunOut, .exhausted]

    public var name: String? {
        switch rawValue {
        case 0: return "Unknown"
        case 1: return "Comfortable"
        case 2: return "Tight"
        case 3: return "WillRunOut"
        case 4: return "Exhausted"
        default: return nil
        }
    }
}

/// What a limit alert was about. Mirrors `PlanLimitAlertKind`.
public struct PlanLimitAlertKind: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let threshold = PlanLimitAlertKind(rawValue: 0)
    public static let forecast = PlanLimitAlertKind(rawValue: 1)
    public static let exhausted = PlanLimitAlertKind(rawValue: 2)

    public static let allKnown: [PlanLimitAlertKind] = [.threshold, .forecast, .exhausted]

    public var name: String? {
        switch rawValue {
        case 0: return "Threshold"
        case 1: return "Forecast"
        case 2: return "Exhausted"
        default: return nil
        }
    }
}

// ---- analytics ----

/// Token and dollar totals for some slice of the usage ledger. Mirrors `UsageFigures`.
public struct UsageFigures: Codable, Hashable, Sendable, TokenCounts {
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheReadTokens: Int
    public var cacheWriteTokens: Int
    public var completions: Int
    /// List-price cost of usage on metered API connections: money owed.
    public var meteredCost: Double
    /// List-price cost of usage a subscription absorbed: not money owed.
    public var planEquivalentCost: Double
    /// New tokens on completions with no known price, which neither figure includes.
    public var unpricedTokens: Int

    public static let zero = UsageFigures()

    public init(
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cacheReadTokens: Int = 0,
        cacheWriteTokens: Int = 0,
        completions: Int = 0,
        meteredCost: Double = 0,
        planEquivalentCost: Double = 0,
        unpricedTokens: Int = 0
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.completions = completions
        self.meteredCost = meteredCost
        self.planEquivalentCost = planEquivalentCost
        self.unpricedTokens = unpricedTokens
    }

    enum CodingKeys: String, CodingKey {
        case inputTokens, outputTokens, cacheReadTokens, cacheWriteTokens, completions
        case meteredCost, planEquivalentCost, unpricedTokens
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        inputTokens = c.lenient(.inputTokens) ?? 0
        outputTokens = c.lenient(.outputTokens) ?? 0
        cacheReadTokens = c.lenient(.cacheReadTokens) ?? 0
        cacheWriteTokens = c.lenient(.cacheWriteTokens) ?? 0
        completions = c.lenient(.completions) ?? 0
        meteredCost = c.lenient(.meteredCost) ?? 0
        planEquivalentCost = c.lenient(.planEquivalentCost) ?? 0
        unpricedTokens = c.lenient(.unpricedTokens) ?? 0
    }

    /// Everything at API list price, whoever paid. Computed here, never read off the wire.
    public var apiValue: Double { meteredCost + planEquivalentCost }

    /// Cache-read tokens as a fraction of all prompt tokens; nil when there were none.
    public var cacheHitRate: Double? {
        let prompt = inputTokens + cacheReadTokens + cacheWriteTokens
        return prompt > 0 ? Double(cacheReadTokens) / Double(prompt) : nil
    }

    public func plus(_ other: UsageFigures) -> UsageFigures {
        UsageFigures(
            inputTokens: inputTokens + other.inputTokens,
            outputTokens: outputTokens + other.outputTokens,
            cacheReadTokens: cacheReadTokens + other.cacheReadTokens,
            cacheWriteTokens: cacheWriteTokens + other.cacheWriteTokens,
            completions: completions + other.completions,
            meteredCost: meteredCost + other.meteredCost,
            planEquivalentCost: planEquivalentCost + other.planEquivalentCost,
            unpricedTokens: unpricedTokens + other.unpricedTokens
        )
    }
}

/// One model series of the daily chart. `key` is stable for the entity — the
/// model id, or `other` — so colour can follow it.
public struct UsageSeries: Codable, Hashable, Sendable {
    public var key: String
    public var label: String

    public static let otherKey = "other"

    public init(key: String = "", label: String = "") {
        self.key = key
        self.label = label
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = c.lenient(.key) ?? ""
        label = c.lenient(.label) ?? ""
    }

    public var isOther: Bool { key == UsageSeries.otherKey }
}

/// One series' share of one day.
public struct UsageDayPart: Codable, Hashable, Sendable {
    public var series: String
    public var meteredCost: Double
    public var planEquivalentCost: Double
    public var newTokens: Int

    public init(series: String = "", meteredCost: Double = 0, planEquivalentCost: Double = 0, newTokens: Int = 0) {
        self.series = series
        self.meteredCost = meteredCost
        self.planEquivalentCost = planEquivalentCost
        self.newTokens = newTokens
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        series = c.lenient(.series) ?? ""
        meteredCost = c.lenient(.meteredCost) ?? 0
        planEquivalentCost = c.lenient(.planEquivalentCost) ?? 0
        newTokens = c.lenient(.newTokens) ?? 0
    }

    public var apiValue: Double { meteredCost + planEquivalentCost }
}

/// One calendar day in the caller's time zone.
public struct UsageDay: Codable, Hashable, Sendable {
    /// `DateOnly`: "yyyy-MM-dd".
    public var day: String
    public var figures: UsageFigures
    /// The day split by `UsageAnalytics.series`, in that order, omitting empty ones.
    public var parts: [UsageDayPart]

    public init(day: String = "", figures: UsageFigures = UsageFigures(), parts: [UsageDayPart] = []) {
        self.day = day
        self.figures = figures
        self.parts = parts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        day = c.lenient(.day) ?? ""
        figures = c.lenient(.figures) ?? UsageFigures()
        parts = c.lenient(.parts) ?? []
    }
}

/// One row of a breakdown: a model, a connection or a source.
public struct UsageSlice: Codable, Hashable, Sendable {
    public var key: String
    public var label: String
    /// A second line when the name alone is ambiguous, e.g. a connection's provider.
    public var detail: String?
    /// The provider behind a connection row; nil elsewhere and for legacy rows.
    public var providerKind: ProviderKind?
    public var figures: UsageFigures

    public init(key: String = "", label: String = "", detail: String? = nil, providerKind: ProviderKind? = nil, figures: UsageFigures = UsageFigures()) {
        self.key = key
        self.label = label
        self.detail = detail
        self.providerKind = providerKind
        self.figures = figures
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = c.lenient(.key) ?? ""
        label = c.lenient(.label) ?? ""
        detail = c.lenient(.detail)
        providerKind = c.lenient(.providerKind)
        figures = c.lenient(.figures) ?? UsageFigures()
    }
}

/// A session's usage in the range, sub-sessions rolled in.
public struct UsageSessionRow: Codable, Hashable, Sendable {
    /// The root session; for a code review, its work item.
    public var sessionId: String
    public var title: String
    public var source: UsageSource
    /// False when the session has since been deleted.
    public var exists: Bool
    public var lastUsedAt: String
    public var subSessions: Int
    public var figures: UsageFigures

    public init(
        sessionId: String = "",
        title: String = "",
        source: UsageSource = .session,
        exists: Bool = false,
        lastUsedAt: String = "",
        subSessions: Int = 0,
        figures: UsageFigures = UsageFigures()
    ) {
        self.sessionId = sessionId
        self.title = title
        self.source = source
        self.exists = exists
        self.lastUsedAt = lastUsedAt
        self.subSessions = subSessions
        self.figures = figures
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = c.lenient(.sessionId) ?? ""
        title = c.lenient(.title) ?? ""
        source = c.lenient(.source) ?? .session
        exists = c.lenient(.exists) ?? false
        lastUsedAt = c.lenient(.lastUsedAt) ?? ""
        subSessions = c.lenient(.subSessions) ?? 0
        figures = c.lenient(.figures) ?? UsageFigures()
    }

    /// Whether tapping the row can open anything. A code review's id is its work
    /// item, not a session, so even a live one has nothing to open here.
    public var opens: Bool { exists && source != .codeReview && !sessionId.isEmpty }
}

/// One hour-of-week cell, in the caller's time zone. `dayOfWeek` 0 is Sunday.
public struct UsageHourCell: Codable, Hashable, Sendable {
    public var dayOfWeek: Int
    public var hour: Int
    public var apiValue: Double
    public var newTokens: Int
    public var completions: Int

    public init(dayOfWeek: Int = 0, hour: Int = 0, apiValue: Double = 0, newTokens: Int = 0, completions: Int = 0) {
        self.dayOfWeek = dayOfWeek
        self.hour = hour
        self.apiValue = apiValue
        self.newTokens = newTokens
        self.completions = completions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dayOfWeek = c.lenient(.dayOfWeek) ?? 0
        hour = c.lenient(.hour) ?? 0
        apiValue = c.lenient(.apiValue) ?? 0
        newTokens = c.lenient(.newTokens) ?? 0
        completions = c.lenient(.completions) ?? 0
    }
}

/// What prompt caching did over the range.
public struct UsageCacheStats: Codable, Hashable, Sendable {
    /// Cache-read tokens as a fraction (0 to 1) of all prompt tokens; nil when there were none.
    public var hitRate: Double?
    /// Net list-price dollars caching saved on priced completions. Can be negative.
    public var saved: Double

    public init(hitRate: Double? = nil, saved: Double = 0) {
        self.hitRate = hitRate
        self.saved = saved
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hitRate = c.lenient(.hitRate)
        saved = c.lenient(.saved) ?? 0
    }
}

/// What a response could say. Everything, from `analytics`; less from an older
/// server's dashboard, mapped into the same shape so the screen has one path —
/// and the screen asks this rather than mistake a zero it was never sent for a fact.
public struct UsageKnown: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// `planEquivalentCost` is real: the server prices plan usage.
    public static let planEquivalent = UsageKnown(rawValue: 1 << 0)
    /// Each day carries dollar figures, not only tokens.
    public static let dailyCost = UsageKnown(rawValue: 1 << 1)
    /// `unpricedTokens` is a count, not merely a zero.
    public static let unpricedCount = UsageKnown(rawValue: 1 << 2)
    public static let sources = UsageKnown(rawValue: 1 << 3)
    public static let sessions = UsageKnown(rawValue: 1 << 4)
    public static let hours = UsageKnown(rawValue: 1 << 5)
    public static let cache = UsageKnown(rawValue: 1 << 6)

    public static let everything: UsageKnown = [.planEquivalent, .dailyCost, .unpricedCount, .sources, .sessions, .hours, .cache]
}

/// Everything the Usage page draws, for one range in one time zone. Mirrors `UsageAnalytics`.
public struct UsageAnalytics: Codable, Hashable, Sendable {
    public var range: UsageRange
    /// The IANA zone days and hours were bucketed in.
    public var timeZoneId: String
    /// First and last local day of `daily`, "yyyy-MM-dd".
    public var from: String
    public var to: String
    public var totals: UsageFigures
    /// The equal-length period before the range; nil for `all`.
    public var previous: UsageFigures?
    /// At most six models by API value, then `other`; fixed order, so colour follows position.
    public var series: [UsageSeries]
    public var daily: [UsageDay]
    public var byModel: [UsageSlice]
    public var byConnection: [UsageSlice]
    public var bySource: [UsageSlice]
    public var topSessions: [UsageSessionRow]
    /// Cells with usage; absent cells are zero.
    public var hours: [UsageHourCell]
    public var cache: UsageCacheStats

    /// Not on the wire: what this response could say. See `UsageKnown`.
    public var known: UsageKnown
    /// Not on the wire: an older server's "some of this has no price" flag, when
    /// there is no count to say how much.
    public var legacyHasUnpriced: Bool

    public init(
        range: UsageRange = .days30,
        timeZoneId: String = "UTC",
        from: String = "",
        to: String = "",
        totals: UsageFigures = UsageFigures(),
        previous: UsageFigures? = nil,
        series: [UsageSeries] = [],
        daily: [UsageDay] = [],
        byModel: [UsageSlice] = [],
        byConnection: [UsageSlice] = [],
        bySource: [UsageSlice] = [],
        topSessions: [UsageSessionRow] = [],
        hours: [UsageHourCell] = [],
        cache: UsageCacheStats = UsageCacheStats(),
        known: UsageKnown = .everything,
        legacyHasUnpriced: Bool = false
    ) {
        self.range = range
        self.timeZoneId = timeZoneId
        self.from = from
        self.to = to
        self.totals = totals
        self.previous = previous
        self.series = series
        self.daily = daily
        self.byModel = byModel
        self.byConnection = byConnection
        self.bySource = bySource
        self.topSessions = topSessions
        self.hours = hours
        self.cache = cache
        self.known = known
        self.legacyHasUnpriced = legacyHasUnpriced
    }

    enum CodingKeys: String, CodingKey {
        case range, timeZoneId, from, to, totals, previous, series, daily
        case byModel, byConnection, bySource, topSessions, hours, cache
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        range = c.lenient(.range) ?? .days30
        timeZoneId = c.lenient(.timeZoneId) ?? "UTC"
        from = c.lenient(.from) ?? ""
        to = c.lenient(.to) ?? ""
        totals = c.lenient(.totals) ?? UsageFigures()
        previous = c.lenient(.previous)
        series = c.lenient(.series) ?? []
        daily = c.lenient(.daily) ?? []
        byModel = c.lenient(.byModel) ?? []
        byConnection = c.lenient(.byConnection) ?? []
        bySource = c.lenient(.bySource) ?? []
        topSessions = c.lenient(.topSessions) ?? []
        hours = c.lenient(.hours) ?? []
        cache = c.lenient(.cache) ?? UsageCacheStats()
        known = .everything
        legacyHasUnpriced = false
    }
}

// ---- plan limits ----

/// One past reading of a window.
public struct PlanLimitPoint: Codable, Hashable, Sendable {
    public var at: String
    public var usedPercent: Double

    public init(at: String = "", usedPercent: Double = 0) {
        self.at = at
        self.usedPercent = usedPercent
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        at = c.lenient(.at) ?? ""
        usedPercent = c.lenient(.usedPercent) ?? 0
    }
}

/// One limit window, with where it stands against an even pace and where the
/// recent rate is taking it. Mirrors `PlanLimitMeter`: the fill is
/// `usedPercent`, the pace mark `elapsedPercent`, the sentence from `status`,
/// `projectedPercent` and `runsOutAt` — all worked out by the server, once.
public struct PlanLimitMeter: Codable, Hashable, Sendable {
    /// Stable identity of the window kind, e.g. `five_hour`, `weekly`.
    public var key: String
    /// "5-hour", "Weekly", "Weekly · Opus".
    public var label: String
    public var usedPercent: Double?
    public var resetsAt: String?
    public var windowSeconds: Int?
    public var elapsedPercent: Double?
    /// Use at reset if the recent rate holds; can exceed 100.
    public var projectedPercent: Double?
    public var runsOutAt: String?
    public var status: PlanLimitStatus
    /// The reset has passed since this was observed: `usedPercent` is the window before.
    public var hasReset: Bool
    /// Readings within the current window, oldest first.
    public var history: [PlanLimitPoint]

    public init(
        key: String = "",
        label: String = "",
        usedPercent: Double? = nil,
        resetsAt: String? = nil,
        windowSeconds: Int? = nil,
        elapsedPercent: Double? = nil,
        projectedPercent: Double? = nil,
        runsOutAt: String? = nil,
        status: PlanLimitStatus = .unknown,
        hasReset: Bool = false,
        history: [PlanLimitPoint] = []
    ) {
        self.key = key
        self.label = label
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.windowSeconds = windowSeconds
        self.elapsedPercent = elapsedPercent
        self.projectedPercent = projectedPercent
        self.runsOutAt = runsOutAt
        self.status = status
        self.hasReset = hasReset
        self.history = history
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = c.lenient(.key) ?? ""
        label = c.lenient(.label) ?? ""
        usedPercent = c.lenient(.usedPercent)
        resetsAt = c.lenient(.resetsAt)
        windowSeconds = c.lenient(.windowSeconds)
        elapsedPercent = c.lenient(.elapsedPercent)
        projectedPercent = c.lenient(.projectedPercent)
        runsOutAt = c.lenient(.runsOutAt)
        status = c.lenient(.status) ?? .unknown
        hasReset = c.lenient(.hasReset) ?? false
        history = c.lenient(.history) ?? []
    }
}

/// One subscription connection's limits. Mirrors `PlanLimits`.
public struct PlanLimits: Codable, Hashable, Sendable {
    public var connectionId: String
    public var connectionName: String
    public var kind: ProviderKind
    public var planType: String?
    /// Shortest first.
    public var meters: [PlanLimitMeter]
    /// Things the provider said that are not a window, as finished sentences.
    public var notes: [String]
    public var observedAt: String?
    public var isStale: Bool
    public var error: String?
    public var canRefresh: Bool
    /// The provider's own usage page, which is the authority.
    public var manageUrl: String?

    /// Not on the wire: false when this came from an older server's plan-quotas,
    /// which has no pace and no forecast, so `status` is only what the client
    /// could tell for itself.
    public var forecasts: Bool

    public init(
        connectionId: String = "",
        connectionName: String = "",
        kind: ProviderKind = ProviderKind(rawValue: 0),
        planType: String? = nil,
        meters: [PlanLimitMeter] = [],
        notes: [String] = [],
        observedAt: String? = nil,
        isStale: Bool = false,
        error: String? = nil,
        canRefresh: Bool = false,
        manageUrl: String? = nil,
        forecasts: Bool = true
    ) {
        self.connectionId = connectionId
        self.connectionName = connectionName
        self.kind = kind
        self.planType = planType
        self.meters = meters
        self.notes = notes
        self.observedAt = observedAt
        self.isStale = isStale
        self.error = error
        self.canRefresh = canRefresh
        self.manageUrl = manageUrl
        self.forecasts = forecasts
    }

    enum CodingKeys: String, CodingKey {
        case connectionId, connectionName, kind, planType, meters, notes
        case observedAt, isStale, error, canRefresh, manageUrl
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        connectionId = c.lenient(.connectionId) ?? ""
        connectionName = c.lenient(.connectionName) ?? ""
        kind = c.lenient(.kind) ?? ProviderKind(rawValue: 0)
        planType = c.lenient(.planType)
        meters = c.lenient(.meters) ?? []
        notes = c.lenient(.notes) ?? []
        observedAt = c.lenient(.observedAt)
        isStale = c.lenient(.isStale) ?? false
        error = c.lenient(.error)
        canRefresh = c.lenient(.canRefresh) ?? false
        manageUrl = c.lenient(.manageUrl)
        forecasts = true
    }
}

/// Whether and when plan limits notify. Each alert fires once per window, per reset.
public struct PlanLimitAlertSettings: Codable, Hashable, Sendable {
    public var enabled: Bool
    /// 50 to 95; the server clamps.
    public var thresholdPercent: Int
    public var onForecast: Bool

    public static let `default` = PlanLimitAlertSettings()
    public static let thresholds = Array(stride(from: 50, through: 95, by: 5))

    public init(enabled: Bool = true, thresholdPercent: Int = 80, onForecast: Bool = true) {
        self.enabled = enabled
        self.thresholdPercent = thresholdPercent
        self.onForecast = onForecast
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = c.lenient(.enabled) ?? true
        thresholdPercent = c.lenient(.thresholdPercent) ?? 80
        onForecast = c.lenient(.onForecast) ?? true
    }
}

extension ProviderKind {
    /// A subscription, paid for by a plan rather than by the token. Only used to
    /// word why a dollar figure is empty; which figure a completion lands in is
    /// the server's call (`CostBasis`), never the client's.
    public var billsByPlan: Bool { self == .openAICodex || self == .claudeCode || self == .kimiCode }
}
