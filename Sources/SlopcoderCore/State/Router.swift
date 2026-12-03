// Where the app is, and where a link takes it.
//
// Navigation state lives here, not in the views, so that the part of it that
// is a contract — `slopcoder://session/<id>` from a notification, from Siri,
// from a pasted link — can be tested without a screen. A route that spans
// Swift and the server's own URLs with nothing in between is exactly the kind
// of thing that breaks silently.

import Foundation
import Observation

/// The pages the tab bar switches between.
///
/// Usage was a tab of its own; it is a page of Settings now, so that the bar
/// holds the places work happens and Settings holds the places you look in on.
public enum AppTab: Hashable, Sendable {
    case sessions, routines, artifacts, settings
}

/// The settings pages, by the web's own path segment so a link lands on its screen.
///
/// `usage` is the web's own top-level `/usage`, filed here; `storage` is for
/// admins only, and the hub shows its row only to them.
public enum SettingsPage: String, Hashable, CaseIterable, Sendable {
    case usage
    case storage
    /// The Connectors page: git services, channels and MCP servers in one list.
    case connectors
    /// Model providers: what was Connections before the Connectors page.
    case models
    /// The pages the Connectors page replaced, kept for a server without it.
    case connections
    case mcp
    case nodes
    case terminal
    case gitIdentity = "git-identity"
    case facets
    case hooks
    case memory
    case skills
    case channels
    case apiKeys = "api-keys"
}

/// A screen you *enter*, pushed over a tab.
public enum Route: Hashable, Sendable {
    case session(id: String)
    case reviews(sessionId: String)
    case review(id: String)
    /// A session's 3D scenes. `sceneId` or `path` names the one to open on.
    case studio(sessionId: String, sceneId: String?, path: String?)
    case routine(id: String, run: String?)
    case artifact(id: String, version: Int?)
    case settings(SettingsPage)
    /// One connector of the Connectors page.
    case connector(id: String)
    /// A directory of a browsable workspace on the Storage page: the root the
    /// report named, and the names walked through to get here.
    case storageTree(rootId: String, path: StoragePath)
}

/// Where the app is: which tab, and what is pushed on each.
///
/// Each tab is a stack of its own so the page owns a real navigation bar: the
/// large title that collapses, the search field, the trailing button. Screens
/// that are entered — a session, a routine — are pushed on the tab they were
/// opened from, with the tab bar hidden, because a composer wants the bottom
/// edge to itself.
@MainActor
@Observable
public final class Router {
    public init() {}

    public var tab: AppTab = .sessions
    public var sessions: [Route] = []
    public var routines: [Route] = []
    public var artifacts: [Route] = []
    public var settings: [Route] = []

    /// Push onto whichever tab is showing.
    public func push(_ route: Route) {
        switch tab {
        case .sessions: sessions.append(route)
        case .routines: routines.append(route)
        case .artifacts: artifacts.append(route)
        case .settings: settings.append(route)
        }
    }

    /// Choose `route` from the current tab's own list: it becomes the one thing
    /// open on that tab.
    ///
    /// On a narrow screen a tab's list is only ever visible with nothing pushed,
    /// so this is the same as a push. On a wide one the list stays on screen
    /// beside what it opened, and picking a second row has to replace the first
    /// rather than stack on top of it.
    public func select(_ route: Route) {
        setStack(tab, [route])
    }

    /// Go to a page from the app's own navigation: a tab bar, or the sidebar
    /// that stands in for one.
    ///
    /// Another page is shown as it was left, so coming back to a session you
    /// were reading finds you still in it. The page already showing goes back
    /// to its list, as tapping the current tab does.
    public func choose(_ next: AppTab) {
        if next == tab {
            setStack(next, [])
        } else {
            tab = next
        }
    }

    /// The sessions page with nothing open: the launcher, where a session starts.
    public func startNewSession() {
        tab = .sessions
        sessions = []
    }

    /// The session the current tab is inside, if it is inside one: the nearest
    /// session screen under whatever is on top. A transcript card uses it to
    /// link into its own session (a scene's studio) without being told whose
    /// transcript it is in.
    public var currentSessionId: String? {
        for route in stack(tab).reversed() {
            if case .session(let id) = route { return id }
        }
        return nil
    }

    /// What is open on a tab, if anything: the screen its list led to.
    public func selection(on tab: AppTab) -> Route? { stack(tab).first }

    /// Leave the screen on top of the current tab.
    public func pop() {
        switch tab {
        case .sessions: _ = sessions.popLast()
        case .routines: _ = routines.popLast()
        case .artifacts: _ = artifacts.popLast()
        case .settings: _ = settings.popLast()
        }
    }

    public func reset() {
        tab = .sessions
        sessions = []
        routines = []
        artifacts = []
        settings = []
    }

    private func stack(_ tab: AppTab) -> [Route] {
        switch tab {
        case .sessions: return sessions
        case .routines: return routines
        case .artifacts: return artifacts
        case .settings: return settings
        }
    }

    private func setStack(_ tab: AppTab, _ routes: [Route]) {
        switch tab {
        case .sessions: sessions = routes
        case .routines: routines = routes
        case .artifacts: artifacts = routes
        case .settings: settings = routes
        }
    }

    /// Show `route` on the current tab: back to it when it is already in the
    /// stack, pushed when it is not. Opening artifact A, then B, then A again is
    /// two screens, not three — and the A you return to is the one you left.
    public func show(_ route: Route) {
        var routes = stack(tab)
        if let existing = routes.lastIndex(of: route) {
            routes.removeSubrange((existing + 1)...)
        } else {
            routes.append(route)
        }
        setStack(tab, routes)
    }

    /// Open a directory of a browsable workspace over the current tab — the
    /// Storage page, or the directory above it.
    ///
    /// A directory is one route per root and path, so one already on the stack
    /// is an ancestor: going to it is going back up, and the stack is cut to it
    /// as Back would cut it (`show`). Anything else is pushed, however deep, so
    /// Back walks up the tree a level at a time and, past the top, to Storage.
    public func browse(rootId: String, path: StoragePath) {
        show(.storageTree(rootId: rootId, path: path))
    }

    /// Go where a link points. Each lands with its tab's root underneath, so back
    /// goes somewhere — a session opened from a notification or from Siri must
    /// not be a dead end.
    @discardableResult
    public func open(_ target: LinkTarget) -> Bool {
        switch target {
        case .session(let id):
            tab = .sessions
            sessions = [.session(id: id)]
        case .studio(let sessionId, let sceneId, let path):
            // Over its session, so back from the studio is the conversation.
            tab = .sessions
            sessions = [.session(id: sessionId), .studio(sessionId: sessionId, sceneId: sceneId, path: path)]
        case .routine(let id):
            tab = .routines
            routines = [.routine(id: id, run: nil)]
        case .artifact(let id, let version):
            // An edition is a screen of its own, so a link to v2 does not replace
            // the latest's. Inside a session it opens over the session; from
            // anywhere else it opens on the artifacts tab.
            if stack(tab).isEmpty { tab = .artifacts }
            show(.artifact(id: id, version: version))
        case .external, .unsupported:
            return false
        }
        return true
    }

    /// `slopcoder://…` — the scheme notifications, Siri and pasted links open.
    ///
    /// The paths are the web's own (`session/<id>`, `artifacts/<id>?v=2`,
    /// `routines/<id>`, `settings/api-keys`), so the server never has to know
    /// how a phone spells its screens.
    @discardableResult
    public func open(url: URL, baseUrl: String? = nil) -> Bool {
        let text = url.absoluteString
        guard text.lowercased().hasPrefix("slopcoder://") else { return false }
        let rest = String(text.dropFirst("slopcoder://".count))
        let withoutFragment = rest.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let parts = withoutFragment.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let segments = (parts.first ?? "").split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
        let query = parseQuery(parts.count > 1 ? parts[1] : "")

        guard let head = segments.first else { return false }
        let id = segments.count > 1 ? segments[1] : nil

        switch (head, id) {
        case ("sessions", _):
            tab = .sessions
            sessions = []
        case ("session", let id?):
            tab = .sessions
            sessions = [.session(id: id)]
            // `session/<id>/studio?scene=<id>` or `?path=models/table`: the web's own route.
            if segments.count > 2, segments[2] == "studio" {
                sessions.append(.studio(
                    sessionId: id,
                    sceneId: query["scene"].flatMap { $0.isEmpty ? nil : $0.lowercased() },
                    path: query["path"].flatMap { $0.isEmpty ? nil : $0 }
                ))
            }
        case ("routines", nil):
            tab = .routines
            routines = []
        case ("routines", let id?):
            tab = .routines
            routines = [.routine(id: id, run: query["run"])]
        case ("artifacts", nil):
            tab = .artifacts
            artifacts = []
        case ("artifacts", let id?):
            // `?v=N` is the web's spelling of an edition.
            let version = query["v"].flatMap { Int($0) }.flatMap { $0 >= 1 ? $0 : nil }
            return open(.artifact(id: id, version: version))
        case ("usage", _):
            // The web's `/usage`, and what a plan-limit alert's push carries:
            // the page, with the Settings hub underneath so back goes somewhere.
            tab = .settings
            settings = [.settings(.usage)]
        case ("settings", "connectors") where segments.count > 2:
            // The web's `/settings/connectors/<id>`.
            tab = .settings
            settings = [.settings(.connectors), .connector(id: segments[2])]
        case ("settings", let page):
            tab = .settings
            settings = page.flatMap(SettingsPage.init(rawValue:)).map { [.settings($0)] } ?? []
        default:
            return false
        }
        return true
    }
}
