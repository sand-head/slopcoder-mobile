// The Usage page's data and work: plan limits, the analytics for the chosen
// range, and the limit-alert settings.
//
// The three load independently and fail independently: a limits response that
// cannot be read leaves the analytics standing, and the reverse. Changing the
// range keeps what is on screen until the new range arrives — the view dims it
// rather than swapping in a skeleton — and an answer for a range that has since
// been changed is dropped.

import Foundation
import Observation

@MainActor
@Observable
public final class UsageModel {
    /// How a section stands when it has nothing to show, or something to add.
    public enum Trouble: Equatable, Sendable {
        case offline
        case failed(String)

        public var text: String {
            switch self {
            case .offline: return "Could not reach slopcoder."
            case .failed(let message): return message
            }
        }
    }

    public private(set) var range: UsageRange = .days30

    /// The last analytics that arrived, kept while another range loads.
    public private(set) var analytics: UsageAnalytics?
    public private(set) var analyticsLoading = false
    public private(set) var analyticsTrouble: Trouble?
    /// Both the new and the old route are missing: this server reports no usage.
    public private(set) var analyticsUnsupported = false

    public private(set) var limits: [PlanLimits]?
    public private(set) var limitsLoading = false
    public private(set) var limitsRefreshing = false
    public private(set) var limitsTrouble: Trouble?

    /// Nil until asked, and stays nil on a server without alerts.
    public private(set) var alerts: PlanLimitAlertSettings?
    /// False once a server has said it has no alerts; the row is then hidden.
    public private(set) var alertsSupported = true
    public private(set) var alertsSaving = false
    public private(set) var alertsTrouble: Trouble?

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let seam: @MainActor () -> Seam?
    @ObservationIgnored private let context: @MainActor () -> TimeContext

    public init(seam: @escaping @MainActor () -> Seam?, context: @escaping @MainActor () -> TimeContext = { .current }) {
        self.seam = seam
        self.context = context
    }

    /// What is on screen belongs to another range, or is being fetched again.
    public var dimmed: Bool { analyticsLoading && analytics != nil }

    /// Whatever the page shows the first time, or on a pull to refresh.
    public func load() async {
        async let limits: Void = loadLimits()
        async let analytics: Void = loadAnalytics()
        async let alerts: Void = loadAlerts()
        _ = await (limits, analytics, alerts)
    }

    public func select(_ range: UsageRange) async {
        guard range != self.range else { return }
        self.range = range
        await loadAnalytics()
    }

    public func loadAnalytics() async {
        guard let seam = seam() else { return }
        generation += 1
        let mine = generation
        let range = self.range
        let zone = context().calendar.timeZone.identifier
        analyticsLoading = true
        defer { if mine == generation { analyticsLoading = false } }
        do {
            let answer = try await seam.usageAnalytics(range, timeZoneId: zone)
            guard mine == generation else { return }
            analytics = answer
            analyticsUnsupported = answer == nil
            analyticsTrouble = nil
        } catch {
            guard mine == generation, let trouble = Self.trouble(error) else { return }
            analyticsTrouble = trouble
        }
    }

    public func loadLimits() async {
        guard let seam = seam() else { return }
        limitsLoading = true
        defer { limitsLoading = false }
        await fetchLimits(seam, refresh: false)
    }

    /// Asks the provider again, for connections where that can learn anything.
    public func refreshLimits() async {
        guard let seam = seam(), !limitsRefreshing else { return }
        limitsRefreshing = true
        defer { limitsRefreshing = false }
        await fetchLimits(seam, refresh: true)
    }

    private func fetchLimits(_ seam: Seam, refresh: Bool) async {
        do {
            limits = try await seam.planLimits(refresh: refresh, now: context().now)
            limitsTrouble = nil
        } catch {
            if let trouble = Self.trouble(error) { limitsTrouble = trouble }
        }
    }

    public func loadAlerts() async {
        guard let seam = seam() else { return }
        do {
            alerts = try await seam.limitAlerts()
            alertsSupported = alerts != nil
            alertsTrouble = nil
        } catch {
            if let trouble = Self.trouble(error) { alertsTrouble = trouble }
        }
    }

    /// Saves at once; the server's answer, with its clamped threshold, is what
    /// stays. A failed save puts the last stored settings back.
    public func saveAlerts(_ settings: PlanLimitAlertSettings) async {
        guard let seam = seam() else { return }
        let before = alerts
        var wanted = settings
        wanted.thresholdPercent = PlanLimitWords.clampThreshold(settings.thresholdPercent)
        alerts = wanted
        alertsSaving = true
        defer { alertsSaving = false }
        do {
            if let stored = try await seam.saveLimitAlerts(wanted) {
                alerts = stored
                alertsTrouble = nil
            } else {
                alertsSupported = false
                alerts = nil
            }
        } catch {
            alerts = before
            if let trouble = Self.trouble(error) { alertsTrouble = trouble }
        }
    }

    private static func trouble(_ error: Error) -> Trouble? {
        if error is CancellationError { return nil }
        if error is OfflineError { return .offline }
        return .failed(describe(error))
    }
}
