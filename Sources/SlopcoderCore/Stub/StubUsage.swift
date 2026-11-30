// The stub's Usage page: a month of made-up spend on one API key and one Claude
// plan, and two plan windows, so the page can be opened and looked at in stub
// mode with every section filled. Deterministic: no clock, no randomness.

import Foundation

extension StubWorld {
    /// The days end on the stub's own "today", whatever the range asked for.
    public static func usage(_ range: UsageRange) -> UsageAnalytics {
        let count: Int
        switch range {
        case .days7: count = 7
        case .days90: count = 90
        case .all: count = 365
        default: count = 30
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let today = calendar.date(from: DateComponents(year: 2026, month: 11, day: 27))!
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = .gmt
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"

        var daily: [UsageDay] = []
        var totals = UsageFigures()
        for offset in (0..<count).reversed() {
            let date = calendar.date(byAdding: .day, value: -offset, to: today)!
            // A weekly rhythm with a slow climb; weekends quiet.
            let weekday = calendar.component(.weekday, from: date)
            let weekend = weekday == 1 || weekday == 7
            let wave = Double((offset * 7) % 11) / 11
            let scale = weekend ? 0.15 : 0.6 + wave
            let opus = UsageDayPart(series: "claude-opus-5-5", meteredCost: 0, planEquivalentCost: 6.2 * scale, newTokens: Int(310_000 * scale))
            let sonnet = UsageDayPart(series: "claude-sonnet-5-5", meteredCost: 0.9 * scale, planEquivalentCost: 0, newTokens: Int(160_000 * scale))
            let local = UsageDayPart(series: "other", newTokens: Int(40_000 * scale))
            let figures = UsageFigures(
                inputTokens: opus.newTokens + sonnet.newTokens + local.newTokens - Int(60_000 * scale),
                outputTokens: Int(60_000 * scale),
                cacheReadTokens: Int(3_400_000 * scale),
                completions: Int(90 * scale),
                meteredCost: sonnet.meteredCost,
                planEquivalentCost: opus.planEquivalentCost,
                unpricedTokens: local.newTokens
            )
            totals = totals.plus(figures)
            daily.append(UsageDay(day: formatter.string(from: date), figures: figures, parts: [opus, sonnet, local]))
        }

        func share(_ fraction: Double) -> UsageFigures {
            UsageFigures(
                inputTokens: Int(Double(totals.inputTokens) * fraction), outputTokens: Int(Double(totals.outputTokens) * fraction),
                cacheReadTokens: Int(Double(totals.cacheReadTokens) * fraction), completions: Int(Double(totals.completions) * fraction),
                meteredCost: totals.meteredCost * fraction, planEquivalentCost: totals.planEquivalentCost * fraction,
                unpricedTokens: Int(Double(totals.unpricedTokens) * fraction)
            )
        }

        var previous = share(0.82)
        previous.planEquivalentCost = totals.planEquivalentCost * 0.74
        var hours: [UsageHourCell] = []
        for day in 1...5 {
            for hour in 9...18 {
                let weight = Double((day * 3 + hour * 5) % 7 + 1) / 7
                hours.append(UsageHourCell(dayOfWeek: day, hour: hour, apiValue: weight * 2.4, newTokens: Int(weight * 90_000), completions: Int(weight * 12)))
            }
        }
        hours.append(UsageHourCell(dayOfWeek: 6, hour: 11, apiValue: 0.4, newTokens: 9_000, completions: 2))

        return UsageAnalytics(
            range: range,
            timeZoneId: "UTC",
            from: daily.first?.day ?? "",
            to: daily.last?.day ?? "",
            totals: totals,
            previous: range == .all ? nil : previous,
            series: [
                UsageSeries(key: "claude-opus-5-5", label: "Opus 5.5"),
                UsageSeries(key: "claude-sonnet-5-5", label: "Sonnet 5.5"),
                UsageSeries(key: "other", label: "Other"),
            ],
            daily: daily,
            byModel: [
                UsageSlice(key: "claude-opus-5-5", label: "Opus 5.5", figures: share(0.62)),
                UsageSlice(key: "claude-sonnet-5-5", label: "Sonnet 5.5", figures: share(0.3)),
                UsageSlice(key: "qwen-local", label: "qwen3-coder (local)", figures: UsageFigures(inputTokens: totals.unpricedTokens, unpricedTokens: totals.unpricedTokens)),
            ],
            byConnection: [
                UsageSlice(key: "c2", label: "Claude Max", detail: "Claude plan", providerKind: .claudeCode, figures: share(0.62)),
                UsageSlice(key: "c1", label: "Anthropic", detail: "Anthropic API", providerKind: .anthropic, figures: share(0.3)),
            ],
            bySource: [
                UsageSlice(key: "session", label: "Sessions", figures: share(0.7)),
                UsageSlice(key: "subsession", label: "Sub-sessions", figures: share(0.2)),
                UsageSlice(key: "routine", label: "Routines", figures: share(0.1)),
            ],
            topSessions: [
                UsageSessionRow(sessionId: runningId, title: runningTitle, source: .session, exists: true, lastUsedAt: later, subSessions: 2, figures: share(0.3)),
                UsageSessionRow(sessionId: idleId, title: idleTitle, source: .session, exists: true, lastUsedAt: morning, figures: share(0.18)),
                UsageSessionRow(sessionId: "gone", title: "Try the old relay", source: .session, exists: false, lastUsedAt: "2026-11-20T10:00:00Z", figures: share(0.05)),
            ],
            hours: hours,
            cache: UsageCacheStats(hitRate: totals.cacheHitRate, saved: totals.apiValue * 0.6)
        )
    }

    public static let limits: [PlanLimits] = [
        PlanLimits(
            connectionId: "c2", connectionName: "Claude Max", kind: .claudeCode, planType: "max",
            meters: [
                PlanLimitMeter(
                    key: "five_hour", label: "5-hour", usedPercent: 62, resetsAt: "2026-11-27T11:10:00Z", windowSeconds: 18_000,
                    elapsedPercent: 56, projectedPercent: 88, status: .comfortable,
                    history: [
                        PlanLimitPoint(at: "2026-11-27T06:20:00Z", usedPercent: 4),
                        PlanLimitPoint(at: "2026-11-27T07:30:00Z", usedPercent: 22),
                        PlanLimitPoint(at: "2026-11-27T08:15:00Z", usedPercent: 41),
                        PlanLimitPoint(at: "2026-11-27T09:00:00Z", usedPercent: 62),
                    ]
                ),
                PlanLimitMeter(
                    key: "weekly", label: "Weekly", usedPercent: 71, resetsAt: "2026-11-29T03:00:00Z", windowSeconds: 604_800,
                    elapsedPercent: 64, projectedPercent: 112, runsOutAt: "2026-11-28T19:00:00Z", status: .willRunOut
                ),
            ],
            notes: ["Extra usage is on."],
            observedAt: morning, isStale: true, canRefresh: false, manageUrl: "https://claude.ai/settings/usage"
        ),
    ]
}
