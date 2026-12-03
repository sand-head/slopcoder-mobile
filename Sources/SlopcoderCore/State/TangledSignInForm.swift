// The Connections page's Tangled form: sign in to an ATProto account with a
// handle and an app password, or sign in again for a troubled connection.
//
// A port of the web's form (`Connections.razor`, `TangledInput` and
// `ConnectTangledAsync`). The server resolves the handle, signs in at the
// account's own server and refuses an account password; its sentence is shown
// as it came. Decided here, without a server: a handle is there and a
// password is — the server's own first two checks (`AtProtoSessions.
// SignInAsync`), with its sentences. Whether it is an app password or the
// account's own is the PDS's to say, after sign-in (app passwords need not
// share one shape across PDS implementations); the server ends such a session
// at once and refuses it.
//
// The password lives in `appPassword` only, and leaves it once the request is
// sent, whatever the answer (as the web form does), and when the sheet goes.
//
// ATProto OAuth is a browser form post to `/git/connect/tangled` on a cookie
// session; this app has a device key, so it is offered as a pointer to the web
// page, as GitHub and Forgejo OAuth are (`oAuthHint`).

import Foundation
import Observation

@MainActor
@Observable
public final class TangledSignInForm {
    public var handle: String
    /// The secret: never logged, never kept.
    public var appPassword = ""
    /// The Tangled connection being signed in again, when opened from one.
    public let again: GitConnectionSummary?
    /// Whether this server also offers the browser sign-in.
    public let oAuth: Bool
    public private(set) var busy = false
    public private(set) var error: String?
    /// Where it is sent.
    public let destination: SignInDestination

    @ObservationIgnored private let seam: @MainActor () -> Seam?
    @ObservationIgnored private let feedback: Feedback

    public init(
        again: GitConnectionSummary? = nil, options: TangledSignInOptions,
        seam: @escaping @MainActor () -> Seam?, feedback: Feedback = .silent
    ) {
        self.again = again
        self.handle = again?.username ?? ""
        self.oAuth = options.oAuth
        destination = .legacy
        self.seam = seam
        self.feedback = feedback
    }

    /// The Connectors page's: add Tangled (`POST connectors`), or sign the
    /// connector `again` in anew with a fresh app password (`PUT connectors/{id}`).
    public init(
        entry: ConnectorDirectoryEntry, again connector: ConnectorSummary? = nil,
        seam: @escaping @MainActor () -> Seam?, feedback: Feedback = .silent
    ) {
        again = nil
        handle = connector?.accountName.map { $0.hasPrefix("@") ? String($0.dropFirst()) : $0 } ?? ""
        // The page offers the browser sign-in itself.
        oAuth = false
        destination = .connector(definitionKey: entry.key, replacing: connector?.id)
        self.seam = seam
        self.feedback = feedback
    }

    public var title: String { again == nil && destination.replacingConnector == nil ? "Connect Tangled" : "Sign in to Tangled again" }

    public var confirm: String { busy ? "Signing in…" : "Sign in" }

    public var dirty: Bool { !appPassword.isEmpty || (again == nil && !handle.isEmpty) }

    /// `AtProtoSessions.NotAnAppPassword`: the PDS reported the account password.
    public nonisolated static let notAnAppPassword =
        "That is not an app password. Create one in your account's settings "
        + "and sign in with that; your account password is never accepted here."

    /// The longest password the server will send (`AtProtoSessions.SignInAsync`).
    public nonisolated static let maxPasswordLength = 1024

    /// The handle as the server reads it: trimmed, without a leading `@`.
    public var identifier: String {
        var text = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasPrefix("@") { text.removeFirst() }
        return text
    }

    /// The server's sentence for a password it won't send, or nil: one is there
    /// and not absurdly long (C#'s `Length`, UTF-16 units).
    public nonisolated static func passwordProblem(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.utf16.count > maxPasswordLength ? "Type an app password." : nil
    }

    /// Why it can't be sent, in the server's words, or nil when it can.
    public var problem: String? {
        if identifier.isEmpty { return "Type your handle." }
        return Self.passwordProblem(appPassword)
    }

    public var request: ConnectTangledRequest? {
        guard problem == nil else { return nil }
        return ConnectTangledRequest(handle: identifier, appPassword: appPassword.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Where the browser sign-in is, when the server offers it.
    public func oAuthHint(server: String?) -> String? {
        guard oAuth else { return nil }
        let page = server.map { "\(trimTrailingSlashes($0))/settings/connections" } ?? "slopcoder's settings"
        return "Or sign in through your account's server instead: that round trip lands in a browser, so open \(page) on a computer and press Connect Tangled there."
    }

    /// Send it. The note to show once connected, or nil while refused, running
    /// or with no server.
    public func submit() async -> String? {
        guard !busy else { return nil }
        guard let request else {
            feedback.error()
            error = problem
            return nil
        }
        guard let seam = seam() else { return nil }
        busy = true
        error = nil
        defer { busy = false }
        // The password leaves the form's state either way.
        appPassword = ""
        do {
            if case .connector(let key, let replacing) = destination {
                let why: String?
                if let replacing {
                    why = try await seam.updateConnector(replacing, UpdateConnectorRequest(appPassword: request.appPassword))
                } else {
                    let made = try await seam.createConnector(CreateConnectorRequest(
                        definitionKey: key, handle: request.handle, appPassword: request.appPassword
                    ))
                    why = made.error ?? (made.id == nil ? "The server didn't add it." : nil)
                }
                if let why {
                    feedback.error()
                    error = why
                    return nil
                }
                feedback.success()
                return "Connected to Tangled."
            }
            let result = try await seam.connectTangled(request)
            guard result.id != nil, result.error == nil else {
                feedback.error()
                error = result.error ?? "The server refused that sign-in."
                return nil
            }
            feedback.success()
            return "Connected to Tangled."
        } catch {
            if isCancellation(error) { return nil }
            feedback.error()
            self.error = describe(error)
            return nil
        }
    }

    public func forget() {
        appPassword = ""
    }
}
