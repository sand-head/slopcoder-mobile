// The Connections page's token form: connect a git service with a personal
// access token, or replace the token of a token connection.
//
// A port of the web's form (`Connections.razor`, `GitTokenInput` and
// `ConnectTokenAsync`), built from the server's descriptors
// (`GET /git/kinds`, `GitKindSignIn`): which kinds take a token, whether each
// asks for an instance (fixed, optional with a default, required), what the
// token needs. A server from before that route gets `GitKindSignIn.fallback`,
// today's GitHub and Forgejo. The server decides almost everything else —
// whether the token works, whether an instance is acceptable (GitLab's must be
// https), whether the account is already connected through OAuth — and says
// so in a sentence, which is shown as it came. What is decided here is only
// what needs no server: a token is there, a required instance is, a
// replacement keeps its service and instance, and one submission at a time.
//
// The token lives in `token` and nowhere else: not in an error, not in a
// description of the form or its request, not on disk. It is emptied the
// moment the server has it stored, and by `forget()` when the sheet goes, so
// it lasts no longer than the form.

import Foundation
import Observation

/// Where a sign-in form sends what was typed: the old Connections routes, or
/// the Connectors page's (`POST connectors`, or `PUT connectors/{id}` to
/// replace a connector's secret).
public enum SignInDestination: Equatable, Sendable {
    case legacy
    case connector(definitionKey: String, replacing: String?)

    public var replacingConnector: String? {
        if case .connector(_, let id) = self { return id }
        return nil
    }
}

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
    /// The instance, as typed or picked. Not sent where the kind's is fixed,
    /// nor when left empty where it is optional.
    public var baseUrl: String
    /// The secret. Never logged, never kept: see the file's header.
    public var token = ""
    /// The username sent with the token, for a kind whose descriptor asks for one (a plain git host).
    public var username = ""
    /// The token connection whose token this replaces, when opened from one.
    public let replacing: GitConnectionSummary?
    /// The kinds a token connects, in the server's order.
    public let services: [GitKindSignIn]
    /// The registered apps (`GET /git/apps`): their instances are offered beside the typed URL.
    public let apps: [GitAppSummary]
    public private(set) var busy = false
    /// The server's sentence, or this form's, about the last submission.
    public private(set) var error: String?
    /// Where it is sent.
    public let destination: SignInDestination

    @ObservationIgnored private let seam: @MainActor () -> Seam?
    @ObservationIgnored private let feedback: Feedback

    /// - Parameters:
    ///   - replacing: the troubled token connection to replace the token of;
    ///     nil for a new connection.
    ///   - apps: the registered git apps (`GET /git/apps`).
    ///   - kinds: `GET /git/kinds`; nil from a server without the route, which
    ///     connects GitHub and Forgejo only (`GitKindSignIn.fallback`).
    public init(
        replacing: GitConnectionSummary? = nil, apps: [GitAppSummary] = [], kinds: [GitKindSignIn]? = nil,
        seam: @escaping @MainActor () -> Seam?, feedback: Feedback = .silent
    ) {
        self.replacing = replacing
        self.apps = apps
        destination = .legacy
        let services = Self.tokenKinds(kinds)
        self.services = services
        self.kind = replacing?.kind ?? services.first?.kind ?? .gitHub
        self.seam = seam
        self.feedback = feedback
        self.baseUrl = ""
        if let replacing, descriptor.instanceMode != .fixed { baseUrl = replacing.baseUrl ?? "" }
    }

    /// The Connectors page's form for one directory entry; `connector` is the
    /// one whose token it replaces (`replaceToken`, a reconnect without a browser).
    public init(
        entry: ConnectorDirectoryEntry, replacing connector: ConnectorSummary? = nil,
        seam: @escaping @MainActor () -> Seam?, feedback: Feedback = .silent
    ) {
        replacing = nil
        apps = []
        let descriptor = ConnectorWords.gitKind(entry)
        services = descriptor.map { [$0] } ?? []
        kind = descriptor?.kind ?? .gitHub
        destination = .connector(definitionKey: entry.key, replacing: connector?.id)
        self.seam = seam
        self.feedback = feedback
        baseUrl = ""
        if connector != nil, self.descriptor.instanceMode != .fixed { baseUrl = connector?.baseUrl ?? "" }
    }

    /// The kinds a token signs in to; a descriptor without `token` (Tangled) has its own form.
    public nonisolated static func tokenKinds(_ kinds: [GitKindSignIn]?) -> [GitKindSignIn] {
        (kinds ?? GitKindSignIn.fallback).filter(\.signsInWithToken)
    }

    /// The chosen kind's descriptor. A replacement's kind that the list lacks
    /// (an older server's, or one no longer offered) gets one from what the
    /// row says: an instance when it has one.
    public var descriptor: GitKindSignIn {
        if let found = services.first(where: { $0.kind == kind }) { return found }
        if let known = GitKindSignIn.fallback.first(where: { $0.kind == kind }) { return known }
        let typed = replacing?.baseUrl.truthy
        return GitKindSignIn(kind: kind, label: kind.label ?? "", instance: typed == nil ? .fixed : .required)
    }

    /// A replacement is for the same account: its service and instance are fixed.
    public var locked: Bool { replacing != nil || destination.replacingConnector != nil }

    public var title: String { locked ? "Replace the token" : "Connect with a token" }

    public var confirm: String { busy ? "Validating…" : locked ? "Validate & replace" : "Validate & connect" }

    /// The web dialog's description.
    public static let description =
        "A personal access token, validated with the service before it is stored. It never comes back to this page."

    /// Whether cancelling throws something away.
    public var dirty: Bool {
        !token.isEmpty || (!locked && asksForInstance && !baseUrl.isEmpty) || (asksForUsername && !username.isEmpty)
    }

    /// The instance URL is asked for.
    public var asksForInstance: Bool { descriptor.instanceMode != .fixed }

    /// It must be typed: there is no default.
    public var requiresInstance: Bool { descriptor.instanceMode == .required }

    /// What the empty field means, or an example where it must be typed.
    public var instancePlaceholder: String {
        if let example = SettingsLogic.gitTokenInstanceExample(kind) { return example }
        return descriptor.instanceMode == .optional ? descriptor.defaultInstance ?? "" : "https://git.example.com"
    }

    /// The instance field's name: what the web calls it for the kind.
    public var instanceLabel: String { SettingsLogic.gitTokenInstanceLabel(kind) }

    /// A secret that goes with a username is a password as often as a token
    /// (a plain git host's): it is sent as typed, spaces and all, and called so.
    public var takesPassword: Bool { asksForUsername }

    /// The secret field's name.
    public var tokenLabel: String { takesPassword ? "password or token" : "token" }

    /// The instance field's hint, the web form's words made per kind.
    public var instanceHint: String { SettingsLogic.gitTokenInstanceHint(descriptor) }

    /// The username is asked for (`GitKindSignIn.username` is not `none`).
    public var asksForUsername: Bool { descriptor.usernameMode != .none }

    /// It must be typed.
    public var requiresUsername: Bool { descriptor.usernameMode == .required }

    /// What the token needs: the server's sentence.
    public var scopes: String { descriptor.tokenHint ?? "" }

    /// Where a browser sign-in for this kind is, when the server offers one and an app is registered for it.
    public func oAuthHint(server: String?) -> String? {
        // The Connectors page offers the sign-in itself.
        guard destination == .legacy, descriptor.methods.contains(.oAuth), apps.contains(where: { $0.kind == kind }) else { return nil }
        let page = server.map { "\(trimTrailingSlashes($0))/settings/connections" } ?? "slopcoder's settings"
        return "Or sign in to \(descriptor.name) instead: that round trip lands in a browser, so open \(page) on a computer and press Connect there."
    }

    /// The registered instances of the chosen kind, each always allowed, private network or not.
    public var instances: [GitAppSummary] {
        asksForInstance ? SettingsLogic.gitTokenInstances(apps, kind: kind) : []
    }

    /// The registered instance the typed URL is, if it is one.
    public var pickedInstance: GitAppSummary? {
        let typed = Self.comparable(baseUrl)
        guard !typed.isEmpty else { return nil }
        return instances.first { Self.comparable($0.baseUrl ?? "") == typed }
    }

    public func choose(_ kind: GitServiceKind) {
        guard !locked, !busy, kind != self.kind, services.contains(where: { $0.kind == kind }) else { return }
        self.kind = kind
        error = nil
    }

    public func pick(_ instance: GitAppSummary) {
        guard !locked, !busy, asksForInstance, instance.kind == kind, let url = instance.baseUrl else { return }
        baseUrl = url
        error = nil
    }

    /// Why the form can't be sent as it stands, or nil when it can. Only what
    /// needs no server; the wording of the first is the server's own.
    public var problem: String? {
        if token.jsTrim.isEmpty { return takesPassword ? "Paste the password or token." : "Paste a token." }
        if requiresInstance, baseUrl.jsTrim.isEmpty {
            // The server's sentence where the field is not an instance's.
            switch kind {
            case .git: return "Enter the repository's https URL, or a prefix ending in /."
            // `AzureDevOpsForge.NoOrganization`.
            case .azureDevOps: return "Enter the organization's URL, such as https://dev.azure.com/your-organization."
            default: return "Enter the \(descriptor.name) instance's URL."
            }
        }
        // `PlainGitForge.ValidateTokenAsync`'s sentence.
        if requiresUsername, username.jsTrim.isEmpty { return "Enter the username that goes with the secret." }
        return nil
    }

    /// The body to send: no instance where it is fixed, or optional and left
    /// empty (the server reads that as the default); no username unless asked.
    public var request: ConnectGitTokenRequest? {
        guard problem == nil else { return nil }
        let typed = baseUrl.jsTrim
        return ConnectGitTokenRequest(
            kind: kind, baseUrl: asksForInstance && !typed.isEmpty ? typed : nil, token: takesPassword ? token : token.jsTrim,
            username: asksForUsername && !username.jsTrim.isEmpty ? username.jsTrim : nil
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
            if case .connector(let key, let replacingId) = destination {
                return try await sendToConnectors(seam, request, key: key, replacing: replacingId)
            }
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

    private func sendToConnectors(_ seam: Seam, _ request: ConnectGitTokenRequest, key: String, replacing: String?) async throws -> GitTokenOutcome? {
        let why: String?
        if let replacing {
            why = try await seam.updateConnector(replacing, UpdateConnectorRequest(token: request.token))
        } else {
            let made = try await seam.createConnector(CreateConnectorRequest(
                definitionKey: key, instance: request.baseUrl, token: request.token, username: request.username
            ))
            why = made.error ?? (made.id == nil ? "The server didn't add it." : nil)
        }
        if let why {
            feedback.error()
            error = why
            return nil
        }
        token = ""
        feedback.success()
        return replacing == nil ? .connected : .replaced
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
