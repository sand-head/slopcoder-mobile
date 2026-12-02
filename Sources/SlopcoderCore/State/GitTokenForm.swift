// The Connections page's token form: connect GitHub or a Forgejo with a
// personal access token, or replace the token of a token connection.
//
// A port of the web's form (`Connections.razor`, `GitTokenInput` and
// `ConnectTokenAsync`). The server decides almost everything — whether the
// token works, whether an unregistered instance is public, whether the account
// is already connected through OAuth — and says so in a sentence, which is
// shown as it came. What is decided here is only what needs no server: a token
// is there, a Forgejo has a URL, a replacement keeps its service and instance,
// and one submission at a time.
//
// The token lives in `token` and nowhere else: not in an error, not in a
// description of the form or its request, not on disk. It is emptied the
// moment the server has it stored, and by `forget()` when the sheet goes, so
// it lasts no longer than the form.

import Foundation
import Observation

/// What a token submission did, said in the page's note.
public enum GitTokenOutcome: Equatable, Sendable {
    case connected
    /// The token replaced the one of the connection the form was opened from.
    case replaced

    public var note: String { self == .replaced ? "Token replaced." : "Connected." }
}

@MainActor
@Observable
public final class GitTokenForm {
    public private(set) var kind: GitServiceKind
    /// The Forgejo instance, as typed or picked. Ignored for GitHub.
    public var baseUrl: String
    /// The secret. Never logged, never kept: see the file's header.
    public var token = ""
    /// The token connection whose token this replaces, when opened from one.
    public let replacing: GitConnectionSummary?
    /// The registered Forgejo instances, offered beside the typed URL.
    public let instances: [GitAppSummary]
    public private(set) var busy = false
    /// The server's sentence, or this form's, about the last submission.
    public private(set) var error: String?

    @ObservationIgnored private let seam: @MainActor () -> Seam?
    @ObservationIgnored private let feedback: Feedback

    /// - Parameters:
    ///   - replacing: the troubled token connection to replace the token of;
    ///     nil for a new connection.
    ///   - apps: the registered git apps (`GET /git/apps`); only the Forgejo
    ///     ones are offered.
    public init(
        replacing: GitConnectionSummary? = nil, apps: [GitAppSummary] = [],
        seam: @escaping @MainActor () -> Seam?, feedback: Feedback = .silent
    ) {
        self.replacing = replacing
        self.kind = replacing?.kind ?? .gitHub
        self.baseUrl = replacing?.kind == .forgejo ? replacing?.baseUrl ?? "" : ""
        self.instances = SettingsLogic.gitTokenInstances(apps)
        self.seam = seam
        self.feedback = feedback
    }

    /// A replacement is for the same account: its service and instance are fixed.
    public var locked: Bool { replacing != nil }

    public var title: String { locked ? "Replace the token" : "Connect with a token" }

    public var confirm: String { busy ? "Validating…" : locked ? "Validate & replace" : "Validate & connect" }

    /// The web dialog's description.
    public static let description =
        "A personal access token, validated with the service before it is stored. It never comes back to this page."

    /// Whether cancelling throws something away.
    public var dirty: Bool { !token.isEmpty || (!locked && kind == .forgejo && !baseUrl.isEmpty) }

    /// The instance URL is asked for.
    public var asksForInstance: Bool { kind == .forgejo }

    public var scopes: String { SettingsLogic.gitTokenScopes(kind) }

    /// The registered instance the typed URL is, if it is one.
    public var pickedInstance: GitAppSummary? {
        let typed = Self.comparable(baseUrl)
        guard !typed.isEmpty else { return nil }
        return instances.first { Self.comparable($0.baseUrl ?? "") == typed }
    }

    /// What a token can connect. Tangled signs in with an app password or
    /// OAuth instead; the server refuses a token for it.
    public nonisolated static let services: [GitServiceKind] = [.gitHub, .forgejo]

    public func choose(_ kind: GitServiceKind) {
        guard !locked, !busy, kind != self.kind, Self.services.contains(kind) else { return }
        self.kind = kind
        error = nil
    }

    public func pick(_ instance: GitAppSummary) {
        guard !locked, !busy, let url = instance.baseUrl else { return }
        baseUrl = url
        error = nil
    }

    /// Why the form can't be sent as it stands, or nil when it can. Only what
    /// needs no server; the wording of the first is the server's own.
    public var problem: String? {
        if token.jsTrim.isEmpty { return "Paste a token." }
        if kind == .forgejo, baseUrl.jsTrim.isEmpty { return "Enter the Forgejo instance's URL." }
        return nil
    }

    /// The body to send: GitHub has no instance, so none is sent.
    public var request: ConnectGitTokenRequest? {
        guard problem == nil else { return nil }
        return ConnectGitTokenRequest(
            kind: kind, baseUrl: kind == .forgejo ? baseUrl.jsTrim : nil, token: token.jsTrim
        )
    }

    /// Send it. Nil while it is refused, already running or there is no server
    /// to send to; the outcome once the server has stored the token, which is
    /// then forgotten here.
    public func submit() async -> GitTokenOutcome? {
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
        do {
            let result = try await seam.connectGitToken(request)
            guard let id = result.id, result.error == nil else {
                feedback.error()
                error = result.error ?? "The server refused that token."
                return nil
            }
            token = ""
            feedback.success()
            // A token for another account than the one being replaced connects
            // that account instead; say what happened rather than pretend.
            return replacing?.id.lowercased() == id.lowercased() ? .replaced : .connected
        } catch {
            if isCancellation(error) { return nil }
            feedback.error()
            // As the other settings editors say it (`problemText`). A
            // SeamError's message names the method, the path and the status —
            // never the body this request carried.
            self.error = describe(error)
            return nil
        }
    }

    /// Drop the secret: the sheet is going.
    public func forget() {
        token = ""
    }

    /// A URL as compared with another: trimmed, without its trailing slashes,
    /// case-folded. Only for telling which registered instance was typed; the
    /// server canonicalises for real.
    private static func comparable(_ url: String) -> String {
        trimTrailingSlashes(url.jsTrim).lowercased()
    }
}
