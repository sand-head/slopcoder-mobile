// The phone sign-in hand-off (docs/connectors-page.md, "Phone sign-in
// hand-off"), the same for git kinds, Tangled and MCP:
//
//   1. make a verifier, send its S256 challenge with `oauth/start` (`channel: app`);
//   2. open `beginUrl` in an ephemeral `ASWebAuthenticationSession` that
//      returns on the `slopcoder` scheme (`WebAuthenticator`);
//   3. read `slopcoder://connectors/oauth?flow=<id>[&error=<code>]`;
//   4. `oauth/complete` with the verifier.
//
// The verifier is a local of `run`: never a property, never in a phase, an
// error, a description or a log, and gone when the flow ends. A server
// without the route (404 on `oauth/start`) gets `.webOnly`, the old "open the
// web page" hint.

import Foundation
import Observation

/// Opens a sign-in page and returns the URL it came back on.
/// The app's is `ASWebAuthenticationSession` with an ephemeral browser session.
public protocol WebAuthenticator: Sendable {
    /// Throws `WebAuthenticationCancelled` when the person closes it, and must
    /// close the page when the calling task is cancelled.
    @MainActor func authenticate(url: URL, callbackScheme: String) async throws -> URL
}

/// The person closed the sign-in page.
public struct WebAuthenticationCancelled: Error, Equatable {
    public init() {}
}

/// What the browser came back with.
public struct ConnectorOAuthCallback: Equatable, Sendable {
    public var flowId: String
    public var error: ConnectorOAuthError?

    /// Reads the fixed return target; nil for anything else.
    public static func parse(_ url: URL) -> ConnectorOAuthCallback? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == ConnectorRoutes.callbackScheme,
              parts.host?.lowercased() == "connectors",
              parts.path == "/oauth" || parts.path == "/oauth/"
        else { return nil }
        let items = parts.queryItems ?? []
        guard let flow = items.first(where: { $0.name == "flow" })?.value, !flow.isEmpty else { return nil }
        let error = items.first(where: { $0.name == "error" })?.value.flatMap { $0.isEmpty ? nil : ConnectorOAuthError(rawValue: $0) }
        return ConnectorOAuthCallback(flowId: flow, error: error)
    }
}

@MainActor
@Observable
public final class ConnectorOAuthFlow {
    public enum Phase: Equatable, Sendable {
        case idle
        /// Asking the server for a flow.
        case starting
        /// The sign-in page is open.
        case browsing
        /// Back from the page; finishing with the verifier.
        case completing
        case done(connectorId: String, accountName: String?)
        /// `error` is nil for a failure without a code (offline, an odd answer).
        case failed(error: ConnectorOAuthError?, title: String, message: String)
        /// The person closed the page; nothing to say.
        case cancelled
        /// The server has no app sign-in (404): the old hint.
        case webOnly(String)

        public var isRunning: Bool {
            switch self {
            case .starting, .browsing, .completing: return true
            default: return false
            }
        }
    }

    public private(set) var phase: Phase = .idle

    /// The server's whole sign-in window (`oauth/complete` within 10 minutes of the start).
    public nonisolated static let window: Duration = .seconds(600)

    @ObservationIgnored private let seam: @MainActor () -> Seam?
    @ObservationIgnored private let authenticator: any WebAuthenticator
    @ObservationIgnored private let server: String?
    @ObservationIgnored private let timeout: Duration
    @ObservationIgnored private let makeVerifier: @Sendable () -> String
    @ObservationIgnored private let feedback: Feedback

    public init(
        seam: @escaping @MainActor () -> Seam?, authenticator: any WebAuthenticator, server: String?,
        timeout: Duration = ConnectorOAuthFlow.window, makeVerifier: @escaping @Sendable () -> String = Pkce.makeVerifier,
        feedback: Feedback = .silent
    ) {
        self.seam = seam
        self.authenticator = authenticator
        self.server = server
        self.timeout = timeout
        self.makeVerifier = makeVerifier
        self.feedback = feedback
    }

    public func reset() {
        if !phase.isRunning { phase = .idle }
    }

    /// Runs one sign-in for `target` (its `channel` and `appChallenge` are set
    /// here) and ends in `done`, `failed`, `cancelled` or `webOnly`.
    @discardableResult
    public func run(_ target: StartConnectorOAuthRequest) async -> Phase {
        guard !phase.isRunning else { return phase }
        phase = .starting
        let ended = await steps(target)
        phase = ended
        switch ended {
        case .done: feedback.success()
        case .failed: feedback.error()
        default: break
        }
        return ended
    }

    private func steps(_ target: StartConnectorOAuthRequest) async -> Phase {
        guard let seam = seam() else { return Self.failure(nil, "You're signed out.") }
        // 1. The verifier lives in this frame only.
        let verifier = makeVerifier()
        var request = target
        request.channel = .app
        request.appChallenge = Pkce.challenge(for: verifier)

        let started: StartConnectorOAuthResult
        do {
            guard let answer = try await seam.startConnectorOAuth(request) else {
                return .webOnly(ConnectorWords.webFallback(server: server))
            }
            started = answer
        } catch {
            return Self.failure(nil, Self.words(error))
        }
        if started.error != nil || started.flowId?.isEmpty != false {
            return Self.failure(started.error, started.message)
        }
        let flowId = started.flowId ?? ""
        if let raw = started.beginUrl, Self.hasUserInfoOrBackslash(raw) { return Self.failure(nil, Self.foreignPage) }
        guard let begin = started.beginUrl.flatMap(URL.init(string:)),
              let scheme = begin.scheme?.lowercased(), scheme == "https" || scheme == "http", begin.host != nil
        else { return Self.failure(nil, "The server's sign-in address isn't one the app can open.") }
        // The page must be the server's own: same scheme, host and port as the one
        // this app is signed in to. Anything else could be anyone's page.
        guard Self.sameOrigin(begin, server) else { return Self.failure(nil, Self.foreignPage) }

        // 2. The page, until it comes back, the person closes it, or time runs out.
        phase = .browsing
        let returned: URL
        do {
            returned = try await browse(begin)
        } catch is WebAuthenticationCancelled {
            return .cancelled
        } catch is TimedOut {
            return Self.failure(.expired, nil)
        } catch is CancellationError {
            return .cancelled
        } catch {
            return Self.failure(nil, "The sign-in page couldn't open: \(error.localizedDescription)")
        }

        // 3. Where it came back: only the fixed target, for this flow.
        guard let callback = ConnectorOAuthCallback.parse(returned) else {
            return Self.failure(nil, "The sign-in came back somewhere unexpected, so nothing was connected.")
        }
        guard callback.flowId == flowId else { return Self.failure(.stateMismatch, nil) }
        if let code = callback.error {
            // The server's sentence about it, when it can still say.
            let status = try? await seam.connectorOAuthStatus(flowId)
            return Self.failure(code, status?.error == code ? status?.message : nil)
        }

        // 4. Finish with the verifier.
        phase = .completing
        do {
            let finished = try await seam.completeConnectorOAuth(CompleteConnectorOAuthRequest(flowId: flowId, appVerifier: verifier))
            if finished.error == nil, let id = finished.connectorId, !id.isEmpty {
                return .done(connectorId: id, accountName: finished.accountName)
            }
            return Self.failure(finished.error, finished.message)
        } catch {
            return Self.failure(nil, Self.words(error))
        }
    }

    private struct TimedOut: Error {}

    /// A backslash anywhere (or its encoding), or an `@` in the authority (between `//` and the first
    /// `/`, `?` or `#`): userinfo, even an empty one.
    static func hasUserInfoOrBackslash(_ raw: String) -> Bool {
        // A URL type may have encoded it already.
        if raw.contains("\\") || raw.lowercased().contains("%5c") { return true }
        guard let start = raw.range(of: "//") else { return false }
        let authority = raw[start.upperBound...].prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        return authority.contains("@")
    }

    static let foreignPage = "The server sent a sign-in page on another address, so the app didn't open it. Nothing was connected."

    /// Scheme, host and port equal (a missing port read as the scheme's default).
    static func sameOrigin(_ url: URL, _ server: String?) -> Bool {
        guard let server, let home = URL(string: server) else { return false }
        // `https://evil@server/…` names the server's host, but is someone else's
        // address; a backslash is read differently by different parsers.
        if url.user != nil || url.password != nil || hasUserInfoOrBackslash(url.absoluteString) { return false }
        func origin(_ url: URL) -> (String, String, Int)? {
            guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else { return nil }
            let port = url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : -1)
            return (scheme, host, port)
        }
        guard let a = origin(url), let b = origin(home) else { return false }
        return a == b
    }

    /// The page, raced against the window: when time runs out the page is
    /// cancelled, which closes it.
    private func browse(_ url: URL) async throws -> URL {
        let authenticator = self.authenticator
        let page = Task { @MainActor in
            try await authenticator.authenticate(url: url, callbackScheme: ConnectorRoutes.callbackScheme)
        }
        let clock = Clock()
        let timeout = self.timeout
        let timer = Task {
            try await Task.sleep(for: timeout)
            clock.ran = true
            page.cancel()
        }
        defer { timer.cancel() }
        do {
            return try await withTaskCancellationHandler {
                try await page.value
            } onCancel: {
                page.cancel()
            }
        } catch {
            if clock.ran { throw TimedOut() }
            throw error
        }
    }

    @MainActor private final class Clock { var ran = false }

    static func failure(_ error: ConnectorOAuthError?, _ message: String?) -> Phase {
        .failed(error: error, title: ConnectorWords.oAuthTitle(error), message: ConnectorWords.oAuthMessage(error, message))
    }

    private static func words(_ error: Error) -> String {
        if error is OfflineError { return "The server couldn't be reached. Check the connection and try again." }
        if let seam = error as? SeamError, seam.fromServer { return seam.message }
        return "The sign-in didn't finish. Try again."
    }
}
