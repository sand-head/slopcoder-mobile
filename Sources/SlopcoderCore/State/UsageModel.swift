// The Usage page's data and work: plan limits, the analytics for the chosen
// range, and the limit-alert settings.
//
// The three load independently and fail independently: a limits response that
// cannot be read leaves the analytics standing, and the reverse.
//
// Two kinds of reload, told apart. Choosing another range keeps the last one
// on screen, dimmed, because it is about to be replaced by something
// different. Fetching the same range again — the tab reappearing, a pull to
// refresh — happens quietly behind content at full strength, and replaces it
// only when the answer arrives. An answer for a range that has since been
// changed is dropped.
//
// Alert settings are edited as a draft the sheet shows, and saved once the
// value settles: at once for a switch, after a short pause for the threshold,
// and whatever is left when the sheet goes. Two tasks, owned apart: the pause
// may be cancelled by a newer edit, the save never is — not by a newer edit,
// not by the sheet going — and it goes round again for any draft newer than
// the one it sent. A failed save puts the draft back to what the server has
// and says so, so the sheet never shows a setting that is not stored.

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

    /// The range chosen. Set at once by `choose`, so a picker bound to it never
    /// shows the old selection while the new range loads.
    public private(set) var range: UsageRange = .days30

    /// The last analytics that arrived, kept while another range loads.
    public private(set) var analytics: UsageAnalytics?
    /// The range `analytics` was asked for.
    public private(set) var shownRange: UsageRange?
    /// The time zone `analytics` was asked to bucket in; compare `timeZoneId`.
    public private(set) var askedZone: String?
    public private(set) var analyticsLoading = false
    public private(set) var analyticsTrouble: Trouble?
    /// Both the new and the old route are missing: this server reports no usage.
    public private(set) var analyticsUnsupported = false

    public private(set) var limits: [PlanLimits]?
    public private(set) var limitsLoading = false
    public private(set) var limitsRefreshing = false
    public private(set) var limitsTrouble: Trouble?

    /// What the server has stored. Nil until asked, and on a server without alerts.
    public private(set) var alerts: PlanLimitAlertSettings?
    /// What the sheet shows: the stored settings, or an edit not yet saved.
    public private(set) var alertsDraft: PlanLimitAlertSettings?
    /// False once a server has said it has no alerts; the row is then hidden.
    public private(set) var alertsSupported = true
    public private(set) var alertsSaving = false
    /// Why the settings could not be read.
    public private(set) var alertsTrouble: Trouble?
    /// Why the last save did not take, and what is still stored. Cleared by the next save that does.
    public private(set) var alertsSaveError: String?

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var limitsGeneration = 0
    @ObservationIgnored private var pendingAnalytics: Task<Void, Never>?
    /// Waiting for a threshold to sit still. Cancelled by a newer edit; it has sent nothing.
    @ObservationIgnored private var settling: Task<Void, Never>?
    /// The save running now. Never cancelled.
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private let seam: @MainActor () -> Seam?
    @ObservationIgnored private let context: @MainActor () -> TimeContext
    @ObservationIgnored private let settle: Duration

    /// `settle` is how long a threshold must sit still before it is saved.
    public init(
        seam: @escaping @MainActor () -> Seam?,
        context: @escaping @MainActor () -> TimeContext = { .current },
        settle: Duration = .milliseconds(800)
    ) {
        self.seam = seam
        self.context = context
        self.settle = settle
    }

    /// What is on screen is for another range than the one chosen, and the
    /// chosen one is on its way. A refresh of the same range does not dim.
    public var dimmed: Bool { analyticsLoading && analytics != nil && shownRange != range }

    /// Whatever the page shows the first time, when it reappears, or on a pull to refresh.
    public func load() async {
        async let limits: Void = loadLimits()
        async let analytics: Void = loadAnalytics()
        async let alerts: Void = loadAlerts()
        _ = await (limits, analytics, alerts)
    }

    // MARK: analytics

    /// Changes the range now and starts its load; what is on screen stays,
    /// dimmed, until the answer arrives.
    public func choose(_ range: UsageRange) {
        guard range != self.range else { return }
        self.range = range
        // With nothing to ask, nothing loads and nothing dims.
        guard seam() != nil else { return }
        // Dimmed from this moment, and nothing the old range's load does on its
        // way out can undo that.
        generation += 1
        analyticsLoading = true
        pendingAnalytics?.cancel()
        pendingAnalytics = Task { await self.loadAnalytics() }
    }

    /// `choose`, waiting for the load.
    public func select(_ range: UsageRange) async {
        choose(range)
        await pendingAnalytics?.value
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
            shownRange = range
            askedZone = zone
            analyticsUnsupported = answer == nil
            analyticsTrouble = nil
        } catch {
            guard mine == generation, let trouble = Self.trouble(error) else { return }
            analyticsTrouble = trouble
        }
    }

    // MARK: limits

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

    /// The answer to the latest ask wins: a slow first load landing after a
    /// refresh does not put older readings back.
    private func fetchLimits(_ seam: Seam, refresh: Bool) async {
        limitsGeneration += 1
        let mine = limitsGeneration
        do {
            let answer = try await seam.planLimits(refresh: refresh, now: context().now)
            guard mine == limitsGeneration else { return }
            limits = answer
            limitsTrouble = nil
        } catch {
            guard mine == limitsGeneration, let trouble = Self.trouble(error) else { return }
            limitsTrouble = trouble
        }
    }

    // MARK: alerts

    public func loadAlerts() async {
        guard let seam = seam() else { return }
        do {
            let stored = try await seam.limitAlerts()
            // An edit still waiting to be saved is kept; otherwise the sheet
            // shows what the server has.
            if alertsDraft == nil || alertsDraft == alerts { alertsDraft = stored }
            alerts = stored
            alertsSupported = stored != nil
            alertsTrouble = nil
        } catch {
            if let trouble = Self.trouble(error) { alertsTrouble = trouble }
        }
    }

    /// The sheet changed something. `settles` is for a value that moves in
    /// steps (the threshold): it is saved once it has sat still for a moment.
    /// A switch is saved at once.
    public func editAlerts(_ settings: PlanLimitAlertSettings, settles: Bool = false) {
        var next = settings
        next.thresholdPercent = PlanLimitWords.clampThreshold(settings.thresholdPercent)
        alertsDraft = next
        settling?.cancel()
        settling = nil
        guard settles, settle > .zero else {
            startSaving()
            return
        }
        let pause = settle
        settling = Task {
            try? await Task.sleep(for: pause)
            // A newer edit replaced this pause; it will start its own.
            if Task.isCancelled { return }
            self.settling = nil
            self.startSaving()
        }
    }

    /// Saves whatever the sheet shows that the server does not have yet, and
    /// waits for it: when the sheet goes. A pause still running is cut short;
    /// a save already running is joined, never cancelled.
    public func flushAlerts() async {
        settling?.cancel()
        settling = nil
        startSaving()
        await saving?.value
    }

    /// One save at a time, in a task of its own that nothing cancels. A save
    /// already running picks up a newer draft when it lands.
    private func startSaving() {
        guard saving == nil, let seam = seam(), let draft = alertsDraft, draft != alerts else { return }
        alertsSaving = true
        saving = Task { await self.save(seam) }
    }

    private func save(_ seam: Seam) async {
        defer {
            saving = nil
            alertsSaving = false
        }
        while let wanted = alertsDraft, wanted != alerts {
            do {
                guard let stored = try await seam.saveLimitAlerts(wanted) else {
                    alertsSupported = false
                    alerts = nil
                    alertsDraft = nil
                    return
                }
                alerts = stored
                alertsSaveError = nil
                // The server's answer is the truth (it clamps); a newer edit made
                // while this one was saving goes round the loop again.
                if alertsDraft == wanted { alertsDraft = stored }
            } catch {
                // Back to what is stored, newer edits included: the sheet must
                // not go on showing something the server does not have.
                alertsDraft = alerts
                alertsSaveError = PlanLimitWords.notSaved(Self.trouble(error)?.text ?? describe(error), stored: alerts)
                return
            }
        }
    }

    private static func trouble(_ error: Error) -> Trouble? {
        if error is CancellationError { return nil }
        if error is OfflineError { return .offline }
        return .failed(describe(error))
    }
}
