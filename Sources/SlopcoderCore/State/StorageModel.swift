// The Storage page's data and work: the last measurement, a new one asked for,
// and the polling while one runs.
//
// A measurement takes a while on a server with a lot on disk, so the server
// never makes the page wait for one: asking for a refresh answers at once,
// `measuring` set, with the previous figures. While `measuring` holds, the page
// asks again every few seconds — only while it is on screen, which the view
// says by running `watch()` in a task SwiftUI cancels when it goes — and less
// often once a minute has passed, since a measurement that long will take
// longer still.
//
// What the page can be in is one value, `phase`, so the screen is a switch and
// not a tangle of flags. A refresh or a poll that fails over figures already
// on screen keeps them and says why beside them; only a page with nothing to
// show is a failure.

import Foundation
import Observation

@MainActor
@Observable
public final class StorageModel {
    public enum Phase: Equatable, Sendable {
        /// The first answer is on its way.
        case loading
        /// The server says this key is not an admin's.
        case notAdmin
        /// A server from before the page.
        case unsupported
        /// Nothing has ever been measured, and nothing is being.
        case unmeasured
        /// The first measurement is running: there are no figures yet.
        case measuringFirst
        /// A new measurement is running over the previous figures.
        case measuringAgain
        case measured
        /// Nothing to show, and why.
        case failed(String)
    }

    public private(set) var report: StorageReport?
    public private(set) var notAdmin = false
    public private(set) var unsupported = false
    /// Why the last ask did not land. Over figures, a line beside them.
    public private(set) var trouble: String?
    public private(set) var loading = false
    /// A refresh has been asked for and not yet answered.
    public private(set) var refreshing = false

    @ObservationIgnored private let seam: @MainActor () -> Seam?
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var generation = 0

    public init(
        seam: @escaping @MainActor () -> Seam?,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.seam = seam
        self.sleep = sleep
    }

    public var phase: Phase {
        if notAdmin { return .notAdmin }
        if unsupported { return .unsupported }
        guard let report else {
            if let trouble, !loading { return .failed(trouble) }
            return .loading
        }
        // Nothing measured is not "0 bytes": it is a measurement to wait for.
        if report.measuredAt == nil, report.totalBytes == 0, report.categories.isEmpty {
            return report.measuring ? .measuringFirst : .unmeasured
        }
        return report.measuring ? .measuringAgain : .measured
    }

    /// Whether the page should keep asking: a measurement is running.
    public var polls: Bool {
        !notAdmin && !unsupported && report?.measuring == true
    }

    /// The pause before the `attempt`th poll (from 0): three seconds for the
    /// first minute, then ten.
    public static func pollDelay(attempt: Int) -> Duration {
        attempt < 20 ? .seconds(3) : .seconds(10)
    }

    /// The page appearing, or a pull that only wants the latest figures.
    public func load() async {
        loading = true
        defer { loading = false }
        await fetch(refresh: false)
    }

    /// Starts a new measurement. The answer is immediate and says `measuring`;
    /// `watch()` follows it to the end.
    public func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        await fetch(refresh: true)
    }

    /// Asks again every few seconds for as long as a measurement runs and the
    /// task is not cancelled.
    public func watch() async {
        var attempt = 0
        while polls, !Task.isCancelled {
            do { try await sleep(Self.pollDelay(attempt: attempt)) } catch { return }
            if Task.isCancelled { return }
            await fetch(refresh: false)
            attempt += 1
        }
    }

    /// The latest ask wins: a slow load landing after a refresh does not put
    /// older figures back.
    private func fetch(refresh: Bool) async {
        guard let seam = seam() else { return }
        generation += 1
        let mine = generation
        do {
            let answer = try await seam.storage(refresh: refresh)
            guard mine == generation else { return }
            trouble = nil
            switch answer {
            case .report(let report):
                self.report = report
                notAdmin = false
                unsupported = false
            case .notAdmin:
                notAdmin = true
            case .unsupported:
                unsupported = true
            }
        } catch {
            guard mine == generation, !(error is CancellationError) else { return }
            trouble = error is OfflineError ? "Could not reach slopcoder." : describe(error)
        }
    }
}

extension StorageModel.Phase {
    /// The icon beside the sentence, by its name in the Kubai set.
    public var icon: String {
        switch self {
        case .notAdmin: return "lock"
        case .unsupported: return "history"
        case .failed: return "circle-x"
        default: return "hard-drive"
        }
    }

    /// The sentence for a phase with nothing else to show; nil for one with figures.
    public var sentence: String? {
        switch self {
        case .loading: return nil
        case .notAdmin: return "Storage is for admins. An admin of this server can see what slopcoder takes up here."
        case .unsupported: return "This server does not report its storage. It needs a newer version of slopcoder."
        case .unmeasured: return "Nothing has been measured yet."
        case .measuringFirst:
            return "Measuring for the first time. On a server with a lot on disk this can take a few minutes; the page updates by itself."
        case .measuringAgain, .measured: return nil
        case .failed(let message): return message
        }
    }
}
