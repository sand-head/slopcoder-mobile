// The Usage page: the costed-analytics and plan-limits contracts, the seam's
// fallbacks to an older server, and every sentence and figure the page shows —
// against a pinned clock and zone, so "Thu 03:00" means the same on every run.

import Foundation
import Testing
@testable import SlopcoderCore

/// The JSON these tests decode.
///
/// `analytics()` and `limits()` are the server's own output, recorded by its
/// serializer; the contract tests decode them and pin their values, so a
/// misspelled key fails rather than decoding leniently to a zero. The
/// `composed…` documents are written from the contract by hand, for the
/// wording tests, which need figures chosen to exercise each sentence.
enum UsageFixtures {
    /// Recorded from the server: `tests/fixtures/usage-analytics.json` in slopcoder, written by its
    /// own serializer. Copy it again when the contract changes.
    static func analytics() throws -> Data { try fixture("usage-analytics.recorded.json") }
    /// Recorded from the server likewise: `tests/fixtures/plan-limits.json`.
    static func limits() throws -> Data { try fixture("plan-limits.recorded.json") }

    static func composedAnalytics() throws -> Data { try fixture("usage-analytics.composed.json") }
    static func composedLimits() throws -> Data { try fixture("plan-limits.composed.json") }
}

/// Sunday 29 November 2026, noon in London (UTC in winter).
private let noon = TimeContext.fixed("2026-11-29T12:00:00Z", zone: "Europe/London")

private func figures(metered: Double = 0, plan: Double = 0, tokens: Int = 0, unpriced: Int = 0, read: Int = 0) -> UsageFigures {
    UsageFigures(inputTokens: tokens, cacheReadTokens: read, completions: tokens > 0 ? 1 : 0, meteredCost: metered, planEquivalentCost: plan, unpricedTokens: unpriced)
}

@Suite struct UsageContractTests {
    @Test func decodesTheAnalyticsDocument() throws {
        let a = try Wire.decode(UsageAnalytics.self, from: UsageFixtures.analytics())
        #expect(UsageRange.allKnown.contains(a.range))
        #expect(!a.timeZoneId.isEmpty)
        #expect(!a.daily.isEmpty)
        #expect(a.known == .everything)
        // Computed figures are worked out here, whatever the wire said.
        #expect(abs(a.totals.apiValue - (a.totals.meteredCost + a.totals.planEquivalentCost)) < 1e-9)
        #expect(a.totals.newTokens == a.totals.inputTokens + a.totals.cacheWriteTokens + a.totals.outputTokens)
        // Every part names a series the document lists.
        let keys = Set(a.series.map(\.key))
        #expect(a.daily.allSatisfy { day in day.parts.allSatisfy { keys.contains($0.series) } })
        #expect(a.hours.allSatisfy { (0..<7).contains($0.dayOfWeek) && (0..<24).contains($0.hour) })
        #expect(a.topSessions.allSatisfy { !$0.sessionId.isEmpty && WireDate.isValid($0.lastUsedAt) })
    }

    @Test func decodesThePlanLimitsDocument() throws {
        let limits = try Wire.decode([PlanLimits].self, from: UsageFixtures.limits())
        #expect(!limits.isEmpty)
        for plan in limits {
            #expect(!plan.connectionId.isEmpty)
            #expect(plan.forecasts)
            for meter in plan.meters {
                #expect(!meter.key.isEmpty && !meter.label.isEmpty)
                #expect(PlanLimitStatus.allKnown.contains(meter.status))
                #expect(meter.resetsAt.map(WireDate.isValid) ?? true)
                #expect(meter.history.allSatisfy { WireDate.isValid($0.at) })
            }
        }
    }

    /// The recorded analytics, value by value: every key the client reads is
    /// spelled as the server spells it.
    @Test func readsTheRecordedAnalytics() throws {
        let a = try Wire.decode(UsageAnalytics.self, from: UsageFixtures.analytics())
        #expect(a.range == .days7)
        #expect(a.timeZoneId == "America/New_York")
        #expect(a.from == "2026-11-23" && a.to == "2026-11-29")
        #expect(a.totals.inputTokens == 36_300 && a.totals.cacheReadTokens == 130_000 && a.totals.completions == 10)
        #expect(a.totals.meteredCost == 0.1513 && a.totals.planEquivalentCost == 0.0407 && a.totals.unpricedTokens == 3_500)
        let previous = try #require(a.previous)
        #expect(previous.meteredCost == 0.012 && previous.outputTokens == 500)
        #expect(a.cache.hitRate.map { abs($0 - 0.7458405048766494) < 1e-12 } == true)
        #expect(a.cache.saved == 0.16575)
        #expect(a.series.count == 7)
        #expect(a.series.first == UsageSeries(key: "claude-haiku-4-5", label: "Claude Haiku 4.5"))
        #expect(a.series.last?.isOther == true && a.series.last?.label == "Other models")
        #expect(a.daily.count == 7)
        #expect(a.daily[0].day == "2026-11-23")
        #expect(a.daily[0].parts.map(\.series) == ["model-e", "model-f", "model-g", "other"])
        #expect(a.daily[0].parts[0] == UsageDayPart(series: "model-e", meteredCost: 0.0003, planEquivalentCost: 0, newTokens: 300))
        #expect(a.byConnection.map(\.providerKind) == [.anthropic, .claudeCode, .openAICompatible])
        #expect(a.byConnection[1].label == "Claude Max" && a.byConnection[1].detail == "Claude Code")
        #expect(a.bySource.map(\.key) == ["codereview", "session", "subsession", "routine"])
        #expect(a.byModel.count == 9 && a.byModel[0].key == "claude-sonnet-5-5")
        #expect(a.topSessions.count == 9)
        #expect(a.topSessions[0].title == "Usage analytics" && a.topSessions[0].source == .session)
        #expect(a.topSessions[0].exists && a.topSessions[0].subSessions == 1)
        #expect(a.topSessions[1].source == .codeReview && a.topSessions[1].exists && !a.topSessions[1].opens)
        #expect(a.topSessions[2].exists == false && a.topSessions[3].source == .routine)
        #expect(a.hours.count == 10)
        #expect(a.hours[0] == UsageHourCell(dayOfWeek: 0, hour: 9, apiValue: 0.0548, newTokens: 5_000, completions: 1))
    }

    /// The recorded plan limits, value by value.
    @Test func readsTheRecordedPlanLimits() throws {
        let plans = try Wire.decode([PlanLimits].self, from: UsageFixtures.limits())
        #expect(plans.map(\.kind) == [.openAICodex, .claudeCode])
        let codex = plans[0]
        #expect(codex.connectionName == "ChatGPT Pro" && codex.planType == "pro" && codex.canRefresh)
        #expect(codex.observedAt == "2026-12-01T11:58:00+00:00" && !codex.isStale && codex.error == nil)
        #expect(codex.manageUrl == "https://chatgpt.com/codex/settings/usage")
        #expect(codex.notes == ["42.50 credits left. Codex spends them once a limit is reached."])
        #expect(codex.meters.map(\.label) == ["5-hour", "5-hour · GPT-5.3-Codex-Spark", "Weekly"])
        let five = codex.meters[0]
        #expect(five.key == "primary" && five.usedPercent == 64 && five.status == .willRunOut)
        #expect(five.projectedPercent == 107.1 && five.runsOutAt == "2026-12-01T13:40:07+00:00")
        #expect(five.resetsAt == "2026-12-01T14:00:00+00:00" && five.windowSeconds == 18_000 && five.elapsedPercent == 60)
        #expect(five.history == [PlanLimitPoint(at: "2026-12-01T11:58:00+00:00", usedPercent: 64)])
        #expect(codex.meters[1].projectedPercent == nil && codex.meters[1].runsOutAt == nil && codex.meters[1].status == .comfortable)
        #expect(codex.meters[2].projectedPercent == 52.5)

        let claude = plans[1]
        #expect(claude.planType == nil && claude.canRefresh == false)
        #expect(claude.meters[0].usedPercent == 105 && claude.meters[0].status == .exhausted && !claude.meters[0].hasReset)
        #expect(claude.meters[0].history.count == 3 && claude.meters[0].history.last?.usedPercent == 105)
        #expect(claude.meters[2].label == "Weekly · Fable" && claude.meters[2].projectedPercent == 16.8)
        #expect(claude.notes.count == 1)
    }

    @Test func readsTheComposedValuesThrough() throws {
        let a = try Wire.decode(UsageAnalytics.self, from: UsageFixtures.composedAnalytics())
        #expect(a.range == .days30)
        #expect(a.totals.meteredCost == 12.4)
        #expect(a.totals.planEquivalentCost == 184.2)
        #expect(a.totals.unpricedTokens == 25_000)
        #expect(a.previous?.newTokens == 1_650_000)
        #expect(a.series.last?.isOther == true)
        #expect(a.byConnection.first?.providerKind == .claudeCode)
        #expect(a.topSessions[1].source == .codeReview)
        #expect(a.cache.hitRate == 0.8571)

        let limits = try Wire.decode([PlanLimits].self, from: UsageFixtures.composedLimits())
        #expect(limits[0].meters[0].status == .comfortable)
        #expect(limits[0].meters[1].usedPercent == 112)
        #expect(limits[0].manageUrl == "https://claude.ai/settings/usage")
    }

    /// A field a server does not send takes its zero; an unknown enum member survives.
    @Test func decodesLeniently() throws {
        let a = try Wire.decode(UsageAnalytics.self, from: Data(#"{"range":7,"totals":{"meteredCost":"x"},"previous":null,"daily":[{}]}"#.utf8))
        #expect(a.range.rawValue == 7)
        #expect(a.range.name == nil)
        #expect(a.totals.meteredCost == 0)
        #expect(a.previous == nil)
        #expect(a.daily.count == 1 && a.daily[0].parts.isEmpty)

        let meter = try Wire.decode(PlanLimitMeter.self, from: Data(#"{"status":9,"usedPercent":40}"#.utf8))
        #expect(meter.status.rawValue == 9)
        #expect(meter.history.isEmpty && meter.resetsAt == nil)

        let alerts = try Wire.decode(PlanLimitAlertSettings.self, from: Data("{}".utf8))
        #expect(alerts == .default)
        #expect(alerts.enabled && alerts.thresholdPercent == 80 && alerts.onForecast)
    }

    @Test func readsTheNewFieldsOnOldTypes() throws {
        let summary = try Wire.decode(UsageSummary.self, from: Data(#"{"models":[{"model":"m","meteredCost":0.5,"planEquivalentCost":1.25,"unpricedTokens":40}],"estimatedCost":0.5,"planEquivalentCost":1.25}"#.utf8))
        #expect(summary.basisKnown)
        #expect(summary.apiValue == 1.75)
        #expect(summary.unpricedTokens == 40)
        #expect(summary.models[0].planEquivalentCost == 1.25)

        // The server writes nulls, so a new one always sends the key; an old one never does.
        #expect(try Wire.decode(UsageSummary.self, from: Data(#"{"estimatedCost":1,"planEquivalentCost":null}"#.utf8)).basisKnown)
        #expect(try Wire.decode(UsageSummary.self, from: Data(#"{"estimatedCost":1}"#.utf8)).basisKnown == false)

        let report = try Wire.decode(UsageReport.self, from: Data(#"{"inputTokens":3,"cost":0.02,"basis":2}"#.utf8))
        #expect(report.cost == 0.02 && report.basis == .planEquivalent)

        let window = try Wire.decode(LimitWindow.self, from: Data(#"{"label":"5-hour","key":"five_hour","windowSeconds":18000}"#.utf8))
        #expect(window.key == "five_hour" && window.windowSeconds == 18_000)
    }

    @Test func encodesAlertSettingsAsTheServerReadsThem() throws {
        let body = JSONValue.parse(try Wire.encode(PlanLimitAlertSettings(enabled: false, thresholdPercent: 90, onForecast: true)))
        #expect(body == ["enabled": false, "thresholdPercent": 90, "onForecast": true])
    }
}

@Suite struct UsageSeamTests {
    func seam(_ transport: FakeTransport) -> Seam { Seam(baseUrl: "https://s", apiKey: "k", transport: transport) }

    @Test func asksForAnalyticsInTheDevicesZone() async throws {
        let transport = FakeTransport(.json(200, String(decoding: try UsageFixtures.composedAnalytics(), as: UTF8.self)))
        let a = try await seam(transport).usageAnalytics(.days90, timeZoneId: "America/New_York")
        #expect(transport.url(0) == "https://s/api/seam/usage/analytics?range=Days90&tz=America%2FNew_York")
        #expect(a?.known == .everything)
    }

    /// An older server has no analytics route; its dashboard is mapped in.
    @Test func fallsBackToTheDashboard() async throws {
        let old = #"{"range":0,"totals":{"inputTokens":10,"outputTokens":5,"completions":2,"estimatedCost":0.4,"hasUnpriced":true},"daily":[{"day":"2026-11-29","totals":{"inputTokens":10}}],"breakdown":[]}"#
        let transport = FakeTransport(.json(404), .json(200, old))
        let a = try #require(try await seam(transport).usageAnalytics(.days7, timeZoneId: "UTC"))
        #expect(transport.url(1) == "https://s/api/seam/usage?range=Days7")
        #expect(a.known.isEmpty)
        #expect(a.totals.meteredCost == 0.4)
        #expect(a.legacyHasUnpriced)
        #expect(a.daily.map(\.day) == ["2026-11-29"])
    }

    @Test func saysWhenNeitherRouteExists() async throws {
        let transport = FakeTransport(.json(404), .json(404))
        #expect(try await seam(transport).usageAnalytics(.days7, timeZoneId: "UTC") == nil)
    }

    /// A body that is there and unreadable is an error, not an empty page.
    @Test func throwsOnAnUnreadableAnswer() async {
        await #expect(throws: SeamError.self) { try await seam(FakeTransport(.json(200, "<html>"))).usageAnalytics(.days7, timeZoneId: "UTC") }
        await #expect(throws: SeamError.self) { try await seam(FakeTransport(.json(200, "{}"))).planLimits() }
    }

    @Test func readsLimitsAndFallsBackThroughBothOlderRoutes() async throws {
        let transport = FakeTransport(.json(200, String(decoding: try UsageFixtures.composedLimits(), as: UTF8.self)))
        let limits = try await seam(transport).planLimits(refresh: true)
        #expect(transport.url(0) == "https://s/api/seam/usage/limits?refresh=true")
        #expect(limits.first?.forecasts == true)

        let quota = #"[{"connectionId":"c","connectionName":"plan","kind":2,"canRefresh":true,"windows":[{"label":"seven day overage included","usedPercent":30}]}]"#
        transport.reset(.json(404), .json(200, quota))
        let older = try await seam(transport).planLimits(refresh: false)
        #expect(transport.url(1) == "https://s/api/seam/usage/plan-quotas?refresh=false")
        #expect(older.first?.forecasts == false)
        #expect(older.first?.meters.first?.label == "seven day overage included")

        transport.reset(.json(404), .json(404), .json(200, #"[{"connectionId":"c","windows":[]}]"#))
        let oldest = try await seam(transport).planLimits()
        #expect(transport.url(2) == "https://s/api/seam/usage/codex-quotas?refresh=false")
        #expect(oldest.first?.kind == .openAICodex)
    }

    @Test func readsAndSavesAlertSettings() async throws {
        let transport = FakeTransport(.json(200, #"{"enabled":true,"thresholdPercent":85,"onForecast":false}"#))
        let read = try await seam(transport).limitAlerts()
        #expect(read?.thresholdPercent == 85)
        #expect(transport.url(0) == "https://s/api/seam/usage/limit-alerts")

        transport.reset(.json(200, #"{"enabled":true,"thresholdPercent":95,"onForecast":true}"#))
        let saved = try await seam(transport).saveLimitAlerts(PlanLimitAlertSettings(thresholdPercent: 99))
        #expect(transport.method() == "PUT")
        #expect(transport.body() == ["enabled": true, "thresholdPercent": 99, "onForecast": true])
        #expect(saved?.thresholdPercent == 95)

        transport.reset(.json(404))
        #expect(try await seam(transport).limitAlerts() == nil)
        #expect(try await seam(transport).saveLimitAlerts(.default) == nil)
    }

    /// An answer that cannot be read is an error, never the defaults: shown as
    /// stored, they would be written over what the server has by the next switch.
    @Test func treatsAnUnreadableAlertAnswerAsAnError() async {
        await #expect(throws: SeamError.self) { try await seam(FakeTransport(.json(200, "<html>"))).limitAlerts() }
        await #expect(throws: SeamError.self) { try await seam(FakeTransport(.json(200, ""))).limitAlerts() }
        await #expect(throws: SeamError.self) { try await seam(FakeTransport(.json(200, "[1]"))).saveLimitAlerts(.default) }
        await #expect(throws: SeamError.self) { try await seam(FakeTransport(.json(204))).saveLimitAlerts(.default) }
    }
}

@Suite struct UsageNumberTests {
    @Test func wordsMoney() {
        #expect(UsageNumbers.money(0) == "$0.00")
        #expect(UsageNumbers.money(0.004) == "$0.004")
        #expect(UsageNumbers.money(0.0004) == "<$0.001")
        #expect(UsageNumbers.money(0.4) == "$0.40")
        #expect(UsageNumbers.money(12.4) == "$12.40")
        #expect(UsageNumbers.money(202.61) == "$202.61")
        #expect(UsageNumbers.money(999.996) == "$1,000")
        #expect(UsageNumbers.money(1_840) == "$1,840")
        #expect(UsageNumbers.money(12_400) == "$12.4K")
        #expect(UsageNumbers.money(120_000) == "$120K")
        #expect(UsageNumbers.money(1_200_000) == "$1.2M")
        #expect(UsageNumbers.money(-1.2) == "−$1.20")
    }

    @Test func compactsTokens() {
        #expect([0, 812, 8_250, 38_400, 999_700, 2_400_000, 672_000_000, 1_234_567_890].map(UsageNumbers.tokens)
            == ["0", "812", "8.3K", "38K", "1M", "2.4M", "672M", "1.2B"])
        #expect(UsageNumbers.tokens(1_000) == "1K")
    }

    @Test func picksRoundTicks() {
        #expect(UsageNumbers.ticks(covering: 13) == [0, 5, 10, 15])
        #expect(UsageNumbers.ticks(covering: 2_400_000) == [0, 1_000_000, 2_000_000, 3_000_000])
        #expect(UsageNumbers.ticks(covering: 0) == [0, 1])
        #expect([0, 0.25, 5, 2_500].map { UsageNumbers.moneyTick($0) } == ["$0", "$0.25", "$5", "$2.5K"])
        #expect([0, 500, 1_000_000].map(UsageNumbers.tokenTick) == ["0", "500", "1M"])
    }

    @Test func wordsDurations() {
        #expect(UsageNumbers.duration(30) == "<1m")
        #expect(UsageNumbers.duration(45 * 60) == "45m")
        #expect(UsageNumbers.duration(2 * 3_600 + 10 * 60) == "2h 10m")
        #expect(UsageNumbers.duration(3 * 3_600) == "3h")
        #expect(UsageNumbers.duration(2 * 86_400 + 4 * 3_600 + 59) == "2d 4h")
    }

    @Test func comparesWithThePeriodBefore() {
        #expect(UsageDeltas.change(112, previous: 100, range: .days30)?.text == "▲ 12% vs prior 30 days")
        #expect(UsageDeltas.change(112, previous: 100, range: .days30)?.spoken == "Up 12% on the prior 30 days")
        #expect(UsageDeltas.change(80, previous: 100, range: .days7)?.text == "▼ 20% vs prior 7 days")
        #expect(UsageDeltas.change(100.2, previous: 100, range: .days90)?.text == "Level with prior 90 days")
        // Against a tiny period before, the ratio is capped in words.
        #expect(UsageDeltas.change(1_200, previous: 100, range: .days30)?.text == "▲ over 10× vs prior 30 days")
        #expect(UsageDeltas.change(50_000, previous: 1, range: .days30)?.text == "▲ over 10× vs prior 30 days")
        #expect(UsageDeltas.change(50_000, previous: 1, range: .days30)?.spoken == "Up over 10 times on the prior 30 days")
        #expect(UsageDeltas.change(950, previous: 100, range: .days30)?.text == "▲ 850% vs prior 30 days")
        // Nothing at all when there is nothing to compare with.
        #expect(UsageDeltas.change(5, previous: nil, range: .days30) == nil)
        #expect(UsageDeltas.change(5, previous: 0, range: .days30) == nil)
        #expect(UsageDeltas.change(5, previous: 4, range: .all) == nil)

        #expect(UsageDeltas.points(0.86, previous: 0.82, range: .days30)?.text == "▲ 4 pts vs prior 30 days")
        #expect(UsageDeltas.points(0.81, previous: 0.82, range: .days30)?.text == "▼ 1 pt vs prior 30 days")
        #expect(UsageDeltas.points(0.8, previous: nil, range: .days30) == nil)
    }
}

@Suite struct PlanLimitWordTests {
    @Test func wordsTheResetSoTheDayIsNeverInDoubt() {
        #expect(UsageTimes.reset("2026-11-29T14:10:00Z", in: noon) == "resets in 2h 10m")
        #expect(UsageTimes.reset("2026-12-03T03:00:00Z", in: noon) == "resets Thu 03:00 · in 3d 15h")
        #expect(UsageTimes.reset("2026-12-12T03:00:00Z", in: noon) == "resets Dec 12 03:00 · in 12d 15h")
        #expect(UsageTimes.reset(nil, in: noon) == "no reset time")
        #expect(UsageTimes.reset("2026-11-29T11:00:00Z", in: noon) == "reset due")
        // In the device's zone: 03:00 UTC on Thursday is 22:00 on Wednesday in New York.
        let york = TimeContext.fixed("2026-11-29T12:00:00Z", zone: "America/New_York")
        #expect(UsageTimes.reset("2026-12-03T03:00:00Z", in: york) == "resets Wed 22:00 · in 3d 15h")
    }

    @Test func saysHowOldAReadingIs() {
        #expect(UsageTimes.asOf("2026-11-29T09:12:00Z", stale: false, in: noon) == "as of 09:12")
        #expect(UsageTimes.asOf("2026-11-28T14:34:00Z", stale: false, in: noon) == "as of yesterday 14:34")
        #expect(UsageTimes.asOf("2026-11-25T14:34:00Z", stale: true, in: noon) == "as of Wed 14:34 · may be out of date")
        #expect(UsageTimes.asOf("2026-11-02T14:34:00Z", stale: false, in: noon) == "as of Nov 2")
        #expect(UsageTimes.asOf(nil, stale: true, in: noon) == "not read yet")
    }

    @Test func forecastsEachStatus() {
        let reset = "2026-12-03T03:00:00Z"
        func meter(_ status: PlanLimitStatus, used: Double? = 60, projected: Double? = nil, out: String? = nil, resets: String? = reset) -> PlanLimitMeter {
            PlanLimitMeter(key: "weekly", label: "Weekly", usedPercent: used, resetsAt: resets, windowSeconds: 604_800, projectedPercent: projected, runsOutAt: out, status: status)
        }
        #expect(PlanLimitWords.forecast(meter(.comfortable, projected: 85.2), in: noon) == "On pace to use about 85% by reset.")
        #expect(PlanLimitWords.forecast(meter(.comfortable), in: noon) == "Comfortable at the recent rate.")
        #expect(PlanLimitWords.forecast(meter(.tight, projected: 96), in: noon) == "Cutting it close: on pace for about 96% by reset.")
        // A projection far past the cap is not printed to the percent.
        #expect(PlanLimitWords.forecast(meter(.tight, projected: 340), in: noon) == "Cutting it close: on pace for over 150% by reset.")
        #expect(PlanLimitWords.forecast(meter(.willRunOut, out: "2026-12-02T21:00:00Z"), in: noon) == "At this rate it runs out Wed 21:00, 6h before reset.")
        #expect(PlanLimitWords.forecast(meter(.willRunOut), in: noon) == "At this rate it runs out before reset.")
        #expect(PlanLimitWords.forecast(meter(.exhausted, used: 100), in: noon) == "Used up. Back Thu 03:00.")
        #expect(PlanLimitWords.forecast(meter(.exhausted, used: 100, resets: nil), in: noon) == "Used up.")
        #expect(PlanLimitWords.forecast(meter(.unknown, used: nil), in: noon) == "Usage not reported.")
        #expect(PlanLimitWords.forecast(meter(.unknown, resets: nil), in: noon) == "No reset time reported, so no forecast.")
        #expect(PlanLimitWords.forecast(meter(.unknown), in: noon) == "Too early to forecast.")
        #expect(PlanLimitWords.forecast(meter(.unknown), forecasts: false, in: noon) == "This server does not forecast.")

        var overtaken = meter(.exhausted, used: 100)
        overtaken.hasReset = true
        #expect(PlanLimitWords.forecast(overtaken, in: noon) == "Reset since last checked; no reading of the new window yet.")
        #expect(PlanLimitWords.used(overtaken, in: noon) == "reset")
        #expect(PlanLimitWords.tone(overtaken, in: noon) == .reset)
        #expect(PlanLimitWords.shape(overtaken, in: noon).fill == nil)
    }

    /// A reset the phone's clock has passed since the fetch counts as one, as
    /// if the server had said `hasReset`: the old figure is not drawn as current.
    @Test func treatsAResetThatHasPassedAsAReset() {
        let meter = PlanLimitMeter(
            label: "5-hour", usedPercent: 100, resetsAt: "2026-11-29T11:00:00Z", windowSeconds: 18_000,
            elapsedPercent: 100, status: .exhausted, history: [
                PlanLimitPoint(at: "2026-11-29T07:00:00Z", usedPercent: 20),
                PlanLimitPoint(at: "2026-11-29T09:00:00Z", usedPercent: 60),
                PlanLimitPoint(at: "2026-11-29T10:30:00Z", usedPercent: 100),
            ]
        )
        let before = TimeContext.fixed("2026-11-29T10:59:00Z", zone: "Europe/London")
        #expect(PlanLimitWords.tone(meter, in: before) == .exhausted)
        #expect(PlanLimitWords.used(meter, in: before) == "100% used")
        #expect(PlanLimitWords.shape(meter, in: before).fill == 1)
        #expect(PlanLimitWords.shape(meter, in: before).history.count == 3)

        for after in [TimeContext.fixed("2026-11-29T11:00:00Z", zone: "Europe/London"), noon] {
            #expect(PlanLimitWords.overtaken(meter, in: after))
            #expect(PlanLimitWords.tone(meter, in: after) == .reset)
            #expect(PlanLimitWords.used(meter, in: after) == "reset")
            #expect(PlanLimitWords.forecast(meter, in: after) == "Reset since last checked; no reading of the new window yet.")
            #expect(PlanLimitWords.shape(meter, in: after) == MeterShape(fill: nil, pace: nil, history: []))
            #expect(PlanLimitWords.spoken(meter, in: after) == "5-hour window, reset due. Reset since last checked; no reading of the new window yet.")
        }
    }

    /// Use can run past a window's cap: the bar stops at full, the words do not.
    @Test func printsUseBeyondTheCapAndClampsTheBar() {
        let over = PlanLimitMeter(label: "Weekly · Fable", usedPercent: 112, elapsedPercent: 140, status: .exhausted)
        #expect(PlanLimitWords.used(over, in: noon) == "112% used")
        #expect(PlanLimitWords.shape(over, in: noon).fill == 1)
        #expect(PlanLimitWords.shape(over, in: noon).pace == 1)
        #expect(PlanLimitWords.used(PlanLimitMeter(usedPercent: 61.6), in: noon) == "62% used")
        #expect(PlanLimitWords.used(PlanLimitMeter(), in: noon) == "not reported")
        #expect(PlanLimitWords.shape(PlanLimitMeter(), in: noon).fill == nil)
        #expect(PlanLimitWords.shape(PlanLimitMeter(), in: noon).pace == nil)
    }

    @Test func drawsHistoryOnlyFromThreeReadings() throws {
        let limits = try Wire.decode([PlanLimits].self, from: UsageFixtures.composedLimits())
        var meter = limits[0].meters[0]
        meter.resetsAt = "2026-11-29T14:00:00Z"
        meter.windowSeconds = 18_000
        meter.history = [
            PlanLimitPoint(at: "2026-11-29T09:00:00Z", usedPercent: 0),
            PlanLimitPoint(at: "2026-11-29T10:15:00Z", usedPercent: 20),
            PlanLimitPoint(at: "2026-11-29T11:30:00Z", usedPercent: 50),
        ]
        let points = PlanLimitWords.shape(meter, in: TimeContext.fixed("2026-11-29T11:45:00Z")).history
        #expect(points.map(\.x) == [0, 0.25, 0.5])
        #expect(points.map(\.y) == [0, 0.2, 0.5])
        meter.history.removeLast()
        #expect(PlanLimitWords.shape(meter, in: TimeContext.fixed("2026-11-29T11:45:00Z")).history.isEmpty)
    }

    @Test func readsAMeterAsOneSentence() {
        let meter = PlanLimitMeter(
            label: "5-hour", usedPercent: 62, resetsAt: "2026-11-29T14:10:00Z", windowSeconds: 18_000,
            elapsedPercent: 56.7, projectedPercent: 85, status: .comfortable
        )
        #expect(PlanLimitWords.spoken(meter, in: noon)
            == "5-hour window, 62% used, 57% of the window gone, resets in 2h 10m. On pace to use about 85% by reset.")
    }

    @Test func namesThePlan() {
        #expect(PlanLimitWords.plan(PlanLimits(kind: .claudeCode, planType: "max")) == "Claude Max")
        #expect(PlanLimitWords.plan(PlanLimits(kind: .openAICodex, planType: "plus")) == "ChatGPT Plus")
        #expect(PlanLimitWords.plan(PlanLimits(kind: .kimiCode)) == "Kimi Code")
        #expect(PlanLimitWords.alertSummary(PlanLimitAlertSettings(enabled: false)) == "Off")
        #expect(PlanLimitWords.alertSummary(PlanLimitAlertSettings(thresholdPercent: 85, onForecast: true)) == "At 85%, and on a forecast")
        #expect([10, 52, 83, 99].map(PlanLimitWords.clampThreshold) == [50, 50, 85, 95])
        #expect(PlanLimitWords.notSaved("Could not reach slopcoder.", stored: PlanLimitAlertSettings(thresholdPercent: 85, onForecast: false))
            == "Not saved: Could not reach slopcoder. Still at 85%.")
        #expect(PlanLimitWords.notSaved("boom", stored: PlanLimitAlertSettings(enabled: false)) == "Not saved: boom. Still off.")
    }

    /// Plan quotas have no pace or forecast. What the client can tell it does,
    /// and the old labels pass through untouched.
    @Test func mapsAnOlderServersQuotas() {
        let quota = PlanQuotaSummary(
            connectionId: "c", connectionName: "Codex", planType: "pro",
            windows: [
                LimitWindow(label: "seven day overage included", usedPercent: 40, resetsAt: "2026-12-03T03:00:00Z", windowSeconds: 604_800),
                LimitWindow(label: "5-hour", usedPercent: 100, resetsAt: "2026-11-29T14:00:00Z"),
                LimitWindow(label: "five hour", usedPercent: 90, resetsAt: "2026-11-29T11:00:00Z"),
            ],
            observedAt: "2026-11-29T08:00:00Z", kind: .openAICodex, canRefresh: true
        )
        let plan = UsageLegacy.limits([quota], now: noon.now)[0]
        #expect(plan.forecasts == false)
        #expect(plan.canRefresh && plan.planType == "pro")
        #expect(plan.meters.map(\.label) == ["seven day overage included", "5-hour", "five hour"])
        #expect(plan.meters[0].key == "seven_day_overage_included")
        // 3d 15h of a 7-day window left: 48.2% gone.
        #expect(abs((plan.meters[0].elapsedPercent ?? 0) - 48.21) < 0.01)
        #expect(plan.meters[0].status == .unknown)
        #expect(plan.meters[1].status == .exhausted && plan.meters[1].elapsedPercent == nil)
        #expect(plan.meters[2].hasReset)
        #expect(PlanLimitWords.forecast(plan.meters[0], forecasts: plan.forecasts, in: noon) == "This server does not forecast.")
    }
}

@Suite struct UsageTileTests {
    @Test func tilesTheTotals() throws {
        let a = try Wire.decode(UsageAnalytics.self, from: UsageFixtures.composedAnalytics())
        let tiles = UsageTiles.all(a)
        #expect(tiles.map(\.label) == ["API spend", "Plan usage", "Tokens", "Cache hit rate"])
        #expect(tiles[0].value == "$12.40")
        #expect(tiles[0].delta?.text == "▲ 13% vs prior 30 days")
        #expect(tiles[1].value == "$184.20" && tiles[1].sublabel == "at API prices")
        #expect(tiles[1].delta?.text == "▲ 23% vs prior 30 days")
        #expect(tiles[2].value == "2M" && tiles[2].note == "9M cache re-reads")
        #expect(tiles[2].delta?.text == "▲ 21% vs prior 30 days")
        #expect(tiles[3].value == "86%" && tiles[3].note == "saved $41.30")
        #expect(UsageTiles.coverageNote(a) == "25K tokens are on models with no known price; neither dollar figure includes them.")
    }

    /// A zero that means "you have no such connection" is a quiet dash and a reason.
    @Test func saysWhyAFigureIsEmpty() {
        var a = UsageAnalytics(range: .days7, totals: figures(plan: 3, tokens: 100))
        a.byConnection = [UsageSlice(providerKind: .claudeCode, figures: figures(plan: 3, tokens: 100))]
        #expect(UsageTiles.apiSpend(a).value == nil)
        #expect(UsageTiles.apiSpend(a).reason == "No API-key usage")
        a.byConnection.append(UsageSlice(providerKind: .openAICompatible, figures: figures(tokens: 50, unpriced: 50)))
        #expect(UsageTiles.apiSpend(a).reason == "No priced API-key usage")

        let metered = UsageAnalytics(range: .days7, totals: figures(metered: 2, tokens: 100), byConnection: [UsageSlice(providerKind: .anthropic, figures: figures(metered: 2, tokens: 100))])
        #expect(UsageTiles.planUsage(metered).reason == "No subscription usage")

        let nothing = UsageAnalytics(range: .days7)
        #expect(UsageTiles.all(nothing).map(\.reason) == ["Nothing in this range", "Nothing in this range", "Nothing in this range", "Nothing in this range"])
        #expect(UsageTiles.coverageNote(nothing) == nil)
        #expect(UsageTiles.apiSpend(metered).spoken == "API spend, $2.00")
    }

    @Test func degradesForAnOlderServer() {
        let old = UsageDashboard(
            range: .days30,
            totals: UsageTotals(inputTokens: 100, outputTokens: 20, cacheReadTokens: 300, completions: 2, estimatedCost: 1.5, hasUnpriced: true),
            daily: [UsageBucket(day: "2026-11-29", totals: UsageTotals(inputTokens: 100))],
            breakdown: [
                UsageBreakdown(providerKind: 0, connectionName: "Work key", model: "opus", totals: UsageTotals(inputTokens: 60, estimatedCost: 1.5)),
                UsageBreakdown(providerKind: 3, connectionName: "Claude Max", model: "opus", totals: UsageTotals(inputTokens: 40)),
                UsageBreakdown(providerKind: 2, connectionName: "Codex", model: "gpt", totals: UsageTotals(inputTokens: 500)),
            ]
        )
        let a = UsageLegacy.analytics(old, range: .days30)
        let tiles = UsageTiles.all(a)
        #expect(tiles[0].value == "$1.50" && tiles[0].delta == nil)
        #expect(tiles[1].value == nil && tiles[1].reason == "Needs a newer server")
        // Hit rate is arithmetic on token counts, which an old server sends; savings are not.
        #expect(tiles[3].value == "75%" && tiles[3].note == nil)
        #expect(UsageTiles.coverageNote(a) == "This server prices API-key usage only; plan usage is counted in tokens.")

        #expect(a.byModel.map(\.key) == ["opus", "gpt"])
        #expect(a.byModel[0].figures.inputTokens == 100 && a.byModel[0].detail == nil)
        #expect(a.byConnection.map(\.label) == ["Work key", "Codex", "Claude Max"])
        #expect(a.byConnection[0].detail == "Anthropic API")
        #expect(UsageRows.available(.sessions, in: a) == false)
        #expect(UsageRows.available(.models, in: a))
        #expect(UsageCharts.chart(a, metric: .cost, split: .billing, context: noon) == nil)
        #expect(UsageCharts.chart(a, metric: .tokens, split: .billing, context: noon)?.series.map(\.label) == ["New tokens"])
    }
}

@Suite struct UsageBreakdownTests {
    @Test func ranksRowsByApiValue() throws {
        let a = try Wire.decode(UsageAnalytics.self, from: UsageFixtures.composedAnalytics())
        let models = UsageRows.rows(.models, in: a, context: noon)
        #expect(models[0].title == "Opus 5.5")
        #expect(models[0].amounts == ["$12.40 API", "≈ $120.00 plan"])
        #expect(models[0].tokens == "1.3M tokens")
        #expect(models[0].detail == "210 calls")
        #expect(models[0].share == 1)

        let sessions = UsageRows.rows(.sessions, in: a, context: noon)
        #expect(sessions[0].opens == "0b8d6f4e-0000-4000-8000-000000000002")
        #expect(sessions[0].detail == "2 sub-sessions · yesterday 16:20")
        #expect(sessions[0].amounts == ["≈ $1.84 plan"])
        // A deleted session, and a code review, open nothing.
        #expect(sessions[1].opens == nil && sessions[1].gone)
        #expect(sessions[1].detail == "code review · Nov 20 · deleted")
        #expect(abs(sessions[1].share - 0.01 / 1.84) < 1e-9)
    }

    /// When nothing in the list is priced, the bars follow tokens instead.
    @Test func fallsBackToTokensWhenNothingIsPriced() {
        let a = UsageAnalytics(byModel: [
            UsageSlice(key: "a", label: "local", figures: figures(tokens: 400, unpriced: 400)),
            UsageSlice(key: "b", label: "other", figures: figures(tokens: 100, unpriced: 100)),
        ])
        let rows = UsageRows.rows(.models, in: a, context: noon)
        #expect(rows.map(\.share) == [1, 0.25])
        #expect(rows[0].amounts == ["no price"])
    }
}

@Suite struct UsageChartTests {
    @Test func stacksByBilling() throws {
        let a = try Wire.decode(UsageAnalytics.self, from: UsageFixtures.composedAnalytics())
        let chart = try #require(UsageCharts.chart(a, metric: .cost, split: .billing, context: noon))
        #expect(chart.series.map(\.label) == ["API spend", "Plan usage"])
        #expect(chart.series.map(\.slot) == [0, 1])
        #expect(chart.columns[0].values == [0.5, 6.25])
        #expect(chart.ticks == [0, 2.5, 5, 7.5])
        #expect(chart.xLabels.map(\.label) == ["Nov 28", "Nov 29"])

        let callout = try #require(UsageCharts.callout(chart, index: 0, context: noon))
        #expect(callout.title == "Sat, Nov 28")
        #expect(callout.rows.map(\.value) == ["$0.50", "$6.25"])
        // Owed and not owed are never summed into a total.
        #expect(callout.total == nil)
        #expect(UsageCharts.summary(chart, context: noon)
            == "Daily API spend and plan usage at API prices, Nov 28 to Nov 29. Busiest day Nov 28, $6.75 of API value.")
        // A column's height adds owed to not owed: that is API value, not cost.
        #expect(UsageCharts.title(chart) == "API spend and plan usage")
        #expect(UsageCharts.descriptorTitle(chart) == "Daily API value")
        #expect(UsageChartMetric.cost.title == "Dollars")
    }

    /// Colour follows the entity: a series keeps its slot, and `other` is grey.
    @Test func stacksByModel() throws {
        let a = try Wire.decode(UsageAnalytics.self, from: UsageFixtures.composedAnalytics())
        let chart = try #require(UsageCharts.chart(a, metric: .cost, split: .model, context: noon))
        #expect(chart.split == .model)
        #expect(chart.series.map(\.slot) == [0, 1, nil])
        #expect(chart.columns[0].values == [4.5, 0, 2.25])
        // Summed across models in dollars, it is called API value.
        #expect(UsageCharts.callout(chart, index: 0, context: noon)?.total == "API value $6.75")
        #expect(UsageCharts.callout(chart, index: 0, context: noon)?.spoken
            == "Sat, Nov 28, Opus 5.5 $4.50, GPT-6 Codex $0.00, Other $2.25, API value $6.75")
        #expect(UsageCharts.title(chart) == "API value by model")
        #expect(UsageCharts.descriptorTitle(chart) == "Daily API value")

        let tokens = try #require(UsageCharts.chart(a, metric: .tokens, split: .billing, context: noon))
        #expect(tokens.columns[0].values == [50_000, 0, 20_000])
        #expect(tokens.tick(50_000) == "50K")
        #expect(UsageCharts.callout(tokens, index: 0, context: noon)?.total == "total 70K")
        #expect(UsageCharts.title(tokens) == "New tokens by model")
        #expect(UsageCharts.descriptorTitle(tokens) == "Daily new tokens")
    }

    /// Ticks a fraction of a cent apart print distinctly.
    @Test func ticksBelowACentKeepTheirDecimals() throws {
        func ticks(_ peak: Double) throws -> [String] {
            let a = UsageAnalytics(daily: [UsageDay(day: "2026-11-29", figures: figures(metered: peak, tokens: 10))])
            let chart = try #require(UsageCharts.chart(a, metric: .cost, split: .billing, context: noon))
            return chart.ticks.map(chart.tick)
        }
        #expect(try ticks(0.0045) == ["$0", "$0.002", "$0.004", "$0.006"])
        #expect(try ticks(0.00004) == ["$0", "$0.00002", "$0.00004"])
        #expect(try ticks(13) == ["$0", "$5", "$10", "$15"])
        #expect(try ticks(7) == ["$0", "$2.5", "$5", "$7.5"])
    }

    @Test func labelsFirstMiddleAndLastDays() {
        let days = (1...30).map { UsageDay(day: String(format: "2026-11-%02d", $0)) }
        let chart = UsageCharts.chart(UsageAnalytics(daily: days), metric: .tokens, split: .model, context: noon)
        #expect(chart?.xLabels.map(\.index) == [0, 15, 29])
        #expect(chart?.xLabels.map(\.label) == ["Nov 1", "Nov 16", "Nov 30"])
        #expect(chart?.isEmpty == true)
        #expect(chart.map { UsageCharts.summary($0, context: noon) } == "Daily new tokens, Nov 1 to Nov 30. Nothing in this range.")
    }
}

@Suite struct UsageHourTests {
    @Test func gridsTheWeekFromTheCalendarsFirstDay() throws {
        let a = try Wire.decode(UsageAnalytics.self, from: UsageFixtures.composedAnalytics())
        var monday = noon
        monday.calendar.firstWeekday = 2
        let grid = UsageHours.grid(a, context: monday)
        #expect(grid.rows.map(\.label) == ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"])
        #expect(grid.byMoney)
        #expect(grid.rows[1].levels[14] == 5)
        #expect(grid.rows[4].levels[9] == 2)
        #expect(grid.rows[0].levels.allSatisfy { $0 == 0 })
        #expect(grid.sentence == "Busiest on Tuesdays 14:00–15:00: $4.20 of API value over this range.")
        #expect(UsageHours.grid(UsageAnalytics(), context: noon).sentence == "Nothing in this range.")
    }

    /// The server fell back to another zone than the one asked for: the grid says so.
    @Test func saysWhenHoursAreInAnotherZone() throws {
        let a = try Wire.decode(UsageAnalytics.self, from: UsageFixtures.analytics())
        #expect(UsageHours.zoneNote(a, asked: "America/New_York") == nil)
        #expect(UsageHours.zoneNote(a, asked: "Europe/London") == "Hours and days in America/New_York, not this phone's time zone.")
        #expect(UsageHours.zoneNote(UsageAnalytics(timeZoneId: "UTC"), asked: "Asia/Tokyo") == "Hours and days in UTC, not this phone's time zone.")
        #expect(UsageHours.zoneNote(a, asked: nil) == nil)
    }
}

@Suite struct SessionSpendTests {
    @Test func marksPlanUsageAsSuch() {
        let plan = UsageSummary(models: [ModelUsage(model: "opus", inputTokens: 10, planEquivalentCost: 1.84)], estimatedCost: nil, planEquivalentCost: 1.84)
        #expect(SessionSpend.panel(plan) == "≈ $1.84 at API prices")
        #expect(SessionSpend.lines(plan) == [SessionSpend.Line(figure: "≈ $1.84", meaning: "at API prices, covered by your plan rather than billed")])
        #expect(SessionSpend.model(plan.models[0], basisKnown: true) == "≈ $1.84 plan")

        let metered = UsageSummary(estimatedCost: 0.42, planEquivalentCost: nil)
        #expect(SessionSpend.panel(metered) == "$0.42")
        #expect(SessionSpend.lines(metered).map(\.meaning) == ["API spend, at list price"])

        let both = UsageSummary(models: [ModelUsage(model: "m", unpricedTokens: 3_000)], estimatedCost: 0.42, planEquivalentCost: 1.84)
        #expect(SessionSpend.panel(both) == "$0.42 · ≈ $1.84 plan")
        #expect(SessionSpend.lines(both).map(\.figure) == ["$0.42", "≈ $1.84", "3K"])

        // An older server priced every model whoever paid: say only what it is.
        let legacy = UsageSummary(estimatedCost: 1.84, basisKnown: false)
        #expect(SessionSpend.panel(legacy) == "≈ $1.84 at API prices")
        #expect(SessionSpend.model(ModelUsage(model: "m"), basisKnown: false) == nil)
        #expect(SessionSpend.panel(UsageSummary()) == nil)
    }
}

@MainActor
@Suite struct UsageModelTests {
    private let analyticsBody = (try? String(decoding: UsageFixtures.composedAnalytics(), as: UTF8.self)) ?? ""

    /// An unreadable limits answer leaves the analytics standing, and the reverse.
    @Test func sectionsFailApart() async {
        let body = analyticsBody
        let transport = RoutedTransport { request in
            if request.url.contains("/limits") { return (200, "<html>") }
            if request.url.contains("/analytics") { return (200, body) }
            if request.url.contains("/limit-alerts") { return (404, "") }
            return (404, "")
        }
        let seam = Seam(baseUrl: "https://s", apiKey: "k", transport: transport)
        let model = UsageModel(seam: { seam }, context: { noon })
        await model.load()
        #expect(model.analytics != nil)
        #expect(model.analyticsTrouble == nil)
        #expect(model.limitsTrouble == .failed("The server's plan limits could not be read."))
        #expect(model.alertsSupported == false)

        transport.route { request in request.url.contains("/analytics") ? (-1, "") : (200, "[]") }
        await model.loadAnalytics()
        #expect(model.analytics != nil)
        #expect(model.analyticsTrouble == .offline)
        await model.loadLimits()
        #expect(model.limits == [] && model.limitsTrouble == nil)
    }

    /// A new range keeps the old one on screen until it arrives, in the device's zone.
    @Test func keepsTheLastRangeWhileTheNextLoads() async {
        let body = analyticsBody
        let transport = RoutedTransport { _ in (200, body) }
        let seam = Seam(baseUrl: "https://s", apiKey: "k", transport: transport)
        let model = UsageModel(seam: { seam }, context: { noon })
        await model.loadAnalytics()
        #expect(transport.urls.last?.hasSuffix("range=Days30&tz=Europe%2FLondon") == true)
        #expect(model.dimmed == false)
        await model.select(.days7)
        #expect(transport.urls.last?.contains("range=Days7") == true)
        #expect(model.range == .days7)
        #expect(model.analytics != nil)
    }

    /// Choosing a range dims what is on screen at once; fetching the same range
    /// again does not — it stays at full strength until the answer lands.
    @Test func dimsForANewRangeAndNotForARefresh() async {
        let transport = GatedTransport(body: analyticsBody)
        let seam = Seam(baseUrl: "https://s", apiKey: "k", transport: transport)
        let model = UsageModel(seam: { seam }, context: { noon })

        let first = Task { await model.loadAnalytics() }
        #expect(await settled { transport.waiting == 1 })
        transport.open()
        await first.value
        #expect(model.shownRange == .days30)

        let refresh = Task { await model.loadAnalytics() }
        #expect(await settled { transport.waiting == 1 })
        #expect(model.analyticsLoading && model.dimmed == false)
        transport.open()
        await refresh.value

        // The picker reads `range`, which has moved before anything loads.
        model.choose(.days90)
        #expect(model.range == .days90)
        #expect(model.dimmed)
        #expect(await settled { transport.waiting == 1 })
        #expect(transport.lastURL.contains("range=Days90"))
        transport.open()
        #expect(await settled { !model.analyticsLoading })
        #expect(model.dimmed == false && model.shownRange == .days90)
    }

    /// The server, as far as alerts go: it stores what it is sent, clamped, and
    /// takes `putDelay` to answer a save — during which, like URLSession, a
    /// cancelled request fails as cancelled.
    private func alertsTransport(failing: Bool = false, putDelay: Duration = .milliseconds(80)) -> RoutedTransport {
        RoutedTransport(delay: { $0.method == "PUT" ? putDelay : .zero }) { request in
            if request.method == "PUT" {
                guard !failing, let body = request.body.flatMap(JSONValue.parse) else { return (500, "") }
                let threshold = min(95, body["thresholdPercent"].int ?? 80)
                return (200, #"{"enabled":\#(body["enabled"].boolValue),"thresholdPercent":\#(threshold),"onForecast":\#(body["onForecast"].boolValue)}"#)
            }
            return (200, #"{"enabled":true,"thresholdPercent":80,"onForecast":true}"#)
        }
    }

    private func puts(_ transport: RoutedTransport) -> [JSONValue] {
        transport.calls.filter { $0.method == "PUT" }.compactMap { $0.body.flatMap(JSONValue.parse) }
    }

    private func alertsModel(_ transport: RoutedTransport, settle: Duration = .milliseconds(60)) -> UsageModel {
        let seam = Seam(baseUrl: "https://s", apiKey: "k", transport: transport)
        return UsageModel(seam: { seam }, context: { noon }, settle: settle)
    }

    @Test func aSwitchSaves() async {
        let transport = alertsTransport()
        let model = alertsModel(transport)
        await model.loadAlerts()
        model.editAlerts(PlanLimitAlertSettings(enabled: false))
        #expect(await settled { !model.alertsSaving && model.alerts?.enabled == false })
        #expect(model.alertsDraft?.enabled == false)
        #expect(model.alertsSaveError == nil)
        #expect(puts(transport).map { $0["enabled"] } == [false])
    }

    @Test func aSettledThresholdSavesOnce() async {
        let transport = alertsTransport()
        let model = alertsModel(transport)
        await model.loadAlerts()
        for threshold in [85, 90, 95] {
            model.editAlerts(PlanLimitAlertSettings(thresholdPercent: threshold), settles: true)
        }
        #expect(model.alertsDraft?.thresholdPercent == 95)
        #expect(await settled { !model.alertsSaving && model.alerts?.thresholdPercent == 95 })
        #expect(model.alertsSaveError == nil)
        #expect(puts(transport).map { $0["thresholdPercent"] } == [95])
    }

    /// The sheet going while a save is on the wire does not cancel it.
    @Test func closingTheSheetMidSaveStillSaves() async {
        let transport = alertsTransport(putDelay: .milliseconds(150))
        let model = alertsModel(transport)
        await model.loadAlerts()
        model.editAlerts(PlanLimitAlertSettings(onForecast: false))
        #expect(await settled { puts(transport).count == 1 })
        // What the sheet does as it goes, from a task that is itself cancelled.
        let closing = Task { await model.flushAlerts() }
        closing.cancel()
        await closing.value
        await model.flushAlerts()
        #expect(model.alerts?.onForecast == false)
        #expect(model.alertsDraft == model.alerts)
        #expect(model.alertsSaveError == nil)
        #expect(puts(transport).count == 1)
    }

    /// An edit made while a save is on the wire is saved after it, not lost.
    @Test func aNewerEditMidSaveIsSavedAfterIt() async {
        let transport = alertsTransport(putDelay: .milliseconds(100))
        let model = alertsModel(transport)
        await model.loadAlerts()
        model.editAlerts(PlanLimitAlertSettings(thresholdPercent: 85))
        #expect(await settled { puts(transport).count == 1 })
        model.editAlerts(PlanLimitAlertSettings(thresholdPercent: 85, onForecast: false))
        #expect(await settled { !model.alertsSaving && model.alerts?.onForecast == false })
        #expect(model.alerts == PlanLimitAlertSettings(thresholdPercent: 85, onForecast: false))
        #expect(model.alertsSaveError == nil)
        #expect(puts(transport).map { [$0["thresholdPercent"], $0["onForecast"]] } == [[85, true], [85, false]])
    }

    /// A threshold still settling when the sheet goes is saved then, once.
    @Test func closingTheSheetSavesAThresholdStillSettling() async {
        let transport = alertsTransport()
        let model = alertsModel(transport, settle: .seconds(30))
        await model.loadAlerts()
        model.editAlerts(PlanLimitAlertSettings(thresholdPercent: 97), settles: true)
        // Clamped as it is edited, as the server would.
        #expect(model.alertsDraft?.thresholdPercent == 95)
        #expect(puts(transport).isEmpty)
        await model.flushAlerts()
        #expect(puts(transport).map { $0["thresholdPercent"] } == [95])
        #expect(model.alerts == model.alertsDraft)
        // Nothing left to save: a second flush sends nothing.
        await model.flushAlerts()
        #expect(puts(transport).count == 1)
    }

    /// Settings that cannot be read are an error, not the defaults; the row
    /// stays to say so, and nothing is shown as stored.
    @Test func unreadableAlertSettingsAreShownAsAnError() async {
        let transport = RoutedTransport { request in request.method == "PUT" ? (200, "nonsense") : (200, "<html>") }
        let model = alertsModel(transport)
        await model.loadAlerts()
        #expect(model.alerts == nil && model.alertsDraft == nil)
        #expect(model.alertsTrouble == .failed("The server's alert settings could not be read."))
        #expect(model.alertsSupported)

        transport.route { request in request.method == "PUT" ? (200, "nonsense") : (200, #"{"enabled":true,"thresholdPercent":80,"onForecast":true}"#) }
        await model.loadAlerts()
        #expect(model.alertsTrouble == nil)
        model.editAlerts(PlanLimitAlertSettings(enabled: false))
        #expect(await settled { model.alertsSaveError != nil })
        #expect(model.alertsDraft == model.alerts && model.alerts?.enabled == true)
        #expect(model.alertsSaveError == "Not saved: The server's alert settings could not be read. Still at 80%, and on a forecast.")
    }

    /// A slow first load landing after a refresh does not put older readings back.
    @Test func aStaleLimitsAnswerDoesNotOverwriteAFresherOne() async {
        let transport = RoutedTransport(delay: { $0.url.contains("refresh=false") ? .milliseconds(150) : .zero }) { request in
            let name = request.url.contains("refresh=true") ? "fresh" : "stale"
            return (200, #"[{"connectionId":"c","connectionName":"\#(name)","kind":2,"meters":[]}]"#)
        }
        let seam = Seam(baseUrl: "https://s", apiKey: "k", transport: transport)
        let model = UsageModel(seam: { seam }, context: { noon })
        let first = Task { await model.loadLimits() }
        #expect(await settled { transport.calls.count == 1 })
        await model.refreshLimits()
        #expect(model.limits?.first?.connectionName == "fresh")
        await first.value
        #expect(model.limits?.first?.connectionName == "fresh")
    }

    /// With no seam nothing loads, so nothing may dim.
    @Test func choosingARangeWithNoSeamDoesNotDim() {
        let model = UsageModel(seam: { nil }, context: { noon })
        model.choose(.days7)
        #expect(model.range == .days7)
        #expect(model.analyticsLoading == false && model.dimmed == false)
    }

    /// The zone asked for is kept beside the answer, for the grid's note.
    @Test func remembersTheZoneItAskedFor() async {
        let body = analyticsBody
        let transport = RoutedTransport { _ in (200, body) }
        let seam = Seam(baseUrl: "https://s", apiKey: "k", transport: transport)
        let model = UsageModel(seam: { seam }, context: { noon })
        await model.loadAnalytics()
        #expect(model.askedZone == "Europe/London")
        #expect(model.analytics.flatMap { UsageHours.zoneNote($0, asked: model.askedZone) } == nil)
    }

    /// A save that fails puts the sheet back to what the server has, and says so.
    @Test func showsAFailedSaveAndWhatIsStillStored() async {
        let transport = alertsTransport(failing: true)
        let seam = Seam(baseUrl: "https://s", apiKey: "k", transport: transport)
        let model = UsageModel(seam: { seam }, context: { noon })
        await model.loadAlerts()
        model.editAlerts(PlanLimitAlertSettings(thresholdPercent: 90, onForecast: false))
        #expect(await settled { model.alertsSaveError != nil })
        #expect(model.alertsDraft == model.alerts)
        #expect(model.alertsDraft?.thresholdPercent == 80)
        #expect(model.alertsSaveError == "Not saved: PUT api/seam/usage/limit-alerts failed: 500. Still at 80%, and on a forecast.")

        transport.route { request in
            request.method == "PUT" ? (200, #"{"enabled":true,"thresholdPercent":85,"onForecast":true}"#) : (200, "{}")
        }
        model.editAlerts(PlanLimitAlertSettings(thresholdPercent: 85))
        #expect(await settled { model.alerts?.thresholdPercent == 85 })
        #expect(model.alertsSaveError == nil)
    }
}

/// Answers every request once `open()` is called, so a test can look at a
/// model while its load is in flight.
final class GatedTransport: HTTPTransport {
    private let body: String
    private let parked = Locked<[CheckedContinuation<Void, Never>]>([])
    private let asked = Locked<[String]>([])

    init(body: String) { self.body = body }

    var waiting: Int { parked.withLock { $0.count } }
    var lastURL: String { asked.withLock { $0.last ?? "" } }

    func open() {
        let resumes = parked.withLock { list -> [CheckedContinuation<Void, Never>] in
            defer { list = [] }
            return list
        }
        resumes.forEach { $0.resume() }
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        asked.withLock { $0.append(request.url) }
        await withCheckedContinuation { continuation in parked.withLock { $0.append(continuation) } }
        return HTTPResponse(status: 200, body: Data(body.utf8))
    }
}

/// Stub mode opens the Usage page on canned figures, through the real seam.
@Suite struct UsageStubTests {
    @Test func answersEveryUsageRoute() async throws {
        let stub = StubServer()
        let seam = Seam(baseUrl: StubMode.credential.server, apiKey: "k", transport: stub)
        let week = try #require(try await seam.usageAnalytics(.days7, timeZoneId: "UTC"))
        #expect(week.daily.count == 7 && week.known == .everything)
        #expect(UsageTiles.all(week).allSatisfy { $0.value != nil })
        #expect(try await seam.usageAnalytics(.all, timeZoneId: "UTC")?.previous == nil)

        let limits = try await seam.planLimits()
        #expect(limits.first?.meters.map(\.status) == [.comfortable, .willRunOut])

        #expect(try await seam.saveLimitAlerts(PlanLimitAlertSettings(thresholdPercent: 98))?.thresholdPercent == 95)
        #expect(try await seam.limitAlerts()?.thresholdPercent == 95)
    }
}
