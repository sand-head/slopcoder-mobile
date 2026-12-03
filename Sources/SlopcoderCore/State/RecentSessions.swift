// The sidebar's recent sessions: the first few of the same list the sessions
// page shows, kept current by the same registry push, for as long as the
// sidebar is on screen.

import Foundation
import Observation

@MainActor
@Observable
public final class RecentSessions {
    /// Enough to fill the sidebar of an unfolded Duo, few enough to read at a glance.
    public static let limit = 12

    /// The most recent sessions, in the server's order; nil until first read.
    public private(set) var sessions: [SessionSummary]?

    @ObservationIgnored private let seam: @MainActor () -> Seam?
    @ObservationIgnored private let hub: @MainActor () -> SessionHub?
    @ObservationIgnored private var registry: (@Sendable () -> Void)?
    @ObservationIgnored private var refresh: SerialRefresh?

    public init(seam: @escaping @MainActor () -> Seam?, hub: @escaping @MainActor () -> SessionHub?) {
        self.seam = seam
        self.hub = hub
    }

    /// The sidebar appeared: listen for the registry, and read the list.
    public func opened() async {
        if refresh == nil {
            refresh = SerialRefresh { [weak self] in await self?.load() }
        }
        if registry == nil, let hub = hub() {
            let refresh = self.refresh
            registry = hub.addRegistryListener {
                Task { @MainActor in refresh?() }
            }
        }
        await load()
    }

    /// The sidebar went: stop listening.
    public func close() {
        registry?()
        registry = nil
    }

    /// A failed read keeps what was there: the sidebar is a shortcut, and the
    /// sessions page is where an error is explained.
    public func load() async {
        guard let seam = seam() else { return }
        guard let all = try? await seam.sessions() else { return }
        sessions = Array(all.prefix(Self.limit))
    }

    /// Signed out: nothing of the last account's stays on screen.
    public func reset() {
        close()
        sessions = nil
    }
}
