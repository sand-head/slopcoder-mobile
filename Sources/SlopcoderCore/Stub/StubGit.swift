// The stub's git accounts: two registered apps, an account signed in through
// OAuth and one connected by a token that is about to expire, so the
// Connections page shows both kinds of row — and "replace token" — in stub mode.
//
// Token sign-in follows the server's rules (`GitConnectionService.
// ConnectWithTokenAsync` and `docs/forges.md` in slopcoder), with its
// sentences: a blank or malformed token, a GitHub token with an instance URL,
// a Forgejo URL that is not one, a token the forge rejects, an unregistered
// Forgejo on a private network, a link-local or reserved address (registered
// or not), an account already connected through OAuth —
// each refused; a token for an account already connected by token replaces it
// in place; anything else connects. Two things are stand-ins. Whose a token is
// comes from `gitTokenLogins` (anything else is the stub's own account, and a
// token with "dead" in it is rejected). And the stub cannot resolve a name, so
// where a host is is decided from the host as written (`hostReach`), where the
// server vets the address its socket actually connects to. The refusals are the
// server's fixed sentences (`ForgejoClient.PrivateRefusal`, `ReservedRefusal`,
// pinned by its `GitTokenOriginTests`). Nothing in the stub answers with a
// redirect, so `ForgejoClient.RedirectRefusal` is quoted here but never said.

import Foundation

extension StubWorld {
    public static let gitHubAppId = "0199aa00-0000-7000-8000-0000000000g1"
    public static let forgejoAppId = "0199aa00-0000-7000-8000-0000000000g2"
    /// The registered Forgejo: on a private network, which registration allows.
    public static let registeredForgejo = "http://forge.internal:3000"

    public static let gitApps: [GitAppSummary] = [
        GitAppSummary(id: gitHubAppId, kind: .gitHub, clientId: "stub-github", createdAt: morning),
        GitAppSummary(id: forgejoAppId, kind: .forgejo, baseUrl: registeredForgejo, clientId: "stub-forgejo", createdAt: morning),
    ]

    public static let oAuthConnectionId = "0199aa00-0000-7000-8000-0000000000c1"
    public static let tokenConnectionId = "0199aa00-0000-7000-8000-0000000000c2"
    /// The GitHub account signed in through OAuth: a token for it is refused.
    public static let oAuthLogin = "stub-person"
    /// The Forgejo account connected by a token, which expires soon.
    public static let tokenLogin = "sand"
    public static let tokenTrouble = "The token expires on 2026-12-04 — paste a new one before then."

    public static let tangledConnectionId = "0199aa00-0000-7000-8000-0000000000c3"
    /// The Tangled account signed in with an app password, whose session could
    /// not be renewed: its row offers "sign in again".
    public static let tangledHandle = "sand.bsky.social"
    public static let tangledTrouble =
        "Sign-in expired and couldn't be renewed (Token has been revoked) — sign in again with an app password."

    public static let gitConnections: [GitConnectionSummary] = [
        GitConnectionSummary(
            id: oAuthConnectionId, kind: .gitHub, displayName: "\(oAuthLogin) · github.com", username: oAuthLogin,
            createdAt: morning, lastValidatedAt: morning, credential: .oAuth
        ),
        GitConnectionSummary(
            id: tokenConnectionId, kind: .forgejo, displayName: "\(tokenLogin) · forge.internal:3000",
            baseUrl: registeredForgejo, username: tokenLogin, createdAt: morning, lastValidatedAt: morning,
            trouble: tokenTrouble, credential: .token
        ),
        GitConnectionSummary(
            id: tangledConnectionId, kind: .tangled, displayName: "\(tangledHandle) · tangled.org",
            baseUrl: tangledInstance, username: tangledHandle, createdAt: morning, lastValidatedAt: morning,
            trouble: tangledTrouble, credential: .appPassword
        ),
    ]

    /// Whose account a token is, for the tokens the stub knows; any other is
    /// `defaultTokenLogin`'s. None of these is a real credential.
    public static let gitTokenLogins: [String: String] = [
        "ghp_stubperson": oAuthLogin,
        "forgejo_sand": tokenLogin,
    ]
    public static let defaultTokenLogin = "stub"

    /// `GitConnectionService.MaxTokenLength`.
    static let maxTokenLength = 4096

    /// Apply `POST /git/connections/token` to `connections`: what to answer, and
    /// the connections after it. `newId` names a connection it creates.
    public static func connectGitToken(
        _ request: ConnectGitTokenRequest, to connections: [GitConnectionSummary], apps: [GitAppSummary] = gitApps,
        now: String? = nil, newId: () -> String
    ) -> (result: ConnectGitTokenResult, connections: [GitConnectionSummary]) {
        func refused(_ error: String) -> (ConnectGitTokenResult, [GitConnectionSummary]) {
            (ConnectGitTokenResult(error: error), connections)
        }
        let now = now ?? later
        let token = request.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty { return refused("Paste a token.") }
        if token.utf16.count > maxTokenLength
            || token.unicodeScalars.contains(where: { !$0.isASCII || CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }) {
            return refused("That doesn't look like a token: it has spaces, control or non-ASCII characters in it, or is far too long.")
        }
        guard request.kind == .gitHub || request.kind == .forgejo || request.kind == .tangled else {
            return refused("That kind of git service can't be connected.")
        }
        if request.kind == .tangled {
            return refused("Tangled connects with an app password or by signing in, not with a token.")
        }

        var canonical: String?
        var host = "github.com"
        var publicOnly = false
        if request.kind == .forgejo {
            switch forgeOrigin(request.baseUrl) {
            case .failure(let why): return refused("The instance URL is invalid: \(why.message)")
            case .success(let origin):
                canonical = origin.canonical
                host = origin.host
                publicOnly = !apps.contains { $0.kind == .forgejo && (try? forgeOrigin($0.baseUrl).get())?.canonical == origin.canonical }
                // Link-local and the rest of the never-list are refused on
                // every path, registered origins included; private ones only
                // for an origin nobody registered.
                switch hostReach(origin.hostname) {
                case .reserved: return refused(reservedRefusal(origin.hostname))
                case .privateNetwork where publicOnly: return refused(privateRefusal(origin.hostname))
                default: break
                }
            }
        } else if let base = request.baseUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !base.isEmpty,
                  trimTrailingSlashes(base).lowercased() != "https://github.com" {
            return refused("A GitHub token is for github.com; leave the instance URL empty.")
        }

        if token.contains("dead") {
            return refused(request.kind == .gitHub
                ? "That token was rejected by GitHub. Check the token and try again."
                : "That token was rejected by the Forgejo instance. Check the token and try again.")
        }
        let login = gitTokenLogins[token] ?? defaultTokenLogin

        let same = connections.indices.filter {
            connections[$0].kind == request.kind && connections[$0].baseUrl == canonical && connections[$0].username == login
        }
        if same.contains(where: { connections[$0].credential == .oAuth }) {
            return refused("\(login) on \(host) is already connected through sign-in. Disconnect that connection first to use a token instead.")
        }
        var after = connections
        if let existing = same.first(where: { connections[$0].credential == .token }) {
            after[existing].trouble = nil
            after[existing].lastValidatedAt = now
            return (ConnectGitTokenResult(id: after[existing].id), after)
        }
        let id = newId()
        after.append(GitConnectionSummary(
            id: id, kind: request.kind, displayName: "\(login) · \(host)", baseUrl: canonical, username: login,
            createdAt: now, lastValidatedAt: now, credential: .token
        ))
        return (ConnectGitTokenResult(id: id), after)
    }

    struct ForgeOrigin: Equatable {
        /// `ForgeOrigin.CanonicalBaseUrl`: lower-cased scheme and host, the port
        /// only when it is not the scheme's, the base path without its slashes.
        var canonical: String
        /// The host as a connection's details say it: with a port that is not the default.
        var host: String
        var hostname: String
    }

    struct OriginRefusal: Error, Equatable {
        var message: String
    }

    /// A short port of `ForgeOrigin.TryParse`, with its sentences: enough to
    /// refuse what the server refuses on the stub's paths, not every corner.
    static func forgeOrigin(_ value: String?) -> Result<ForgeOrigin, OriginRefusal> {
        let shape = OriginRefusal(message: "The instance URL must be an absolute http(s) URL with a safe base path.")
        let raw = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty || raw.contains("\\") || raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            || raw.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == "." || $0 == ".." }) {
            return .failure(shape)
        }
        guard let parts = URLComponents(string: raw), let scheme = parts.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let name = parts.host, !name.isEmpty
        else { return .failure(shape) }
        if parts.user != nil || parts.password != nil || parts.query != nil || parts.fragment != nil {
            return .failure(OriginRefusal(message: "The instance URL must not contain credentials, a query, or a fragment."))
        }
        // Bare, as `Uri.IdnHost` (and so the server's refusal) has an IPv6
        // literal; URLComponents may keep its brackets.
        let hostname = name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let standard = scheme == "https" ? 443 : 80
        let port = parts.port.flatMap { $0 == standard ? nil : $0 }
        let bracketed = hostname.contains(":") ? "[\(hostname)]" : hostname
        let authority = port.map { "\(bracketed):\($0)" } ?? bracketed
        let path = parts.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return .success(ForgeOrigin(
            canonical: "\(scheme)://\(authority)" + (path.isEmpty ? "" : "/\(path)"),
            host: authority, hostname: hostname
        ))
    }

    /// `ForgejoClient.PrivateRefusal`: a user-typed instance whose address is private or internal.
    public static func privateRefusal(_ host: String) -> String {
        "\(host) is not on the public internet. A Forgejo instance on a private network has to be "
            + "registered by an administrator before a token can be used with it."
    }

    /// `ForgejoClient.ReservedRefusal`: an address nothing unlocks (link-local, unspecified, multicast).
    public static func reservedRefusal(_ host: String) -> String {
        "\(host) is a link-local or reserved address, which no Forgejo instance may use."
    }

    /// `ForgejoClient.RedirectRefusal`. The stub never answers with a redirect.
    public static let redirectRefusal =
        "The instance answered with a redirect, which is never followed. Enter the URL the instance itself answers at."

    /// Where a host is, as `EgressGuard` sorts addresses.
    public enum HostReach: Equatable, Sendable {
        case publicInternet
        /// Loopback, RFC 1918, CGNAT, unique- and site-local: allowed once an administrator registers the origin.
        case privateNetwork
        /// Link-local (the cloud metadata service), unspecified, multicast, broadcast: never allowed.
        case reserved
    }

    /// Where a host, as written, is: an address by its range (`EgressGuard.IsBlocked`
    /// and `Web.IsPrivate`), and a name that only resolves inside a network as
    /// private. The server decides from the address it connects to; the stub
    /// has no resolver, so this is its stand-in.
    public static func hostReach(_ host: String) -> HostReach {
        let name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if let v4 = ipv4(name) { return reach(v4) }
        if name.contains(":") {
            if name.hasPrefix("::ffff:"), let v4 = ipv4(String(name.dropFirst(7))) { return reach(v4) }
            if name == "::" || name == "fd00:ec2::254" || name.hasPrefix("ff")
                || ["fe8", "fe9", "fea", "feb"].contains(where: name.hasPrefix) {
                return .reserved
            }
            if name == "::1" || name.hasPrefix("fc") || name.hasPrefix("fd")
                || ["fec", "fed", "fee", "fef"].contains(where: name.hasPrefix) {
                return .privateNetwork
            }
            return .publicInternet
        }
        let trimmed = name.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if !trimmed.contains(".") { return .privateNetwork }
        let inside = ["localhost", "local", "internal", "lan", "home.arpa", "intranet", "corp"]
        return inside.contains { trimmed == $0 || trimmed.hasSuffix(".\($0)") } ? .privateNetwork : .publicInternet
    }

    private static func ipv4(_ text: String) -> [Int]? {
        let octets = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ $0.map { (0...255).contains($0) } ?? false }) else { return nil }
        return octets.map { $0! }
    }

    private static func reach(_ b: [Int]) -> HostReach {
        if b[0] == 0 || (b[0] == 169 && b[1] == 254) || b[0] >= 224 { return .reserved }
        if b[0] == 10 || b[0] == 127 || (b[0] == 100 && (64...127).contains(b[1])) || (b[0] == 172 && (16...31).contains(b[1]))
            || (b[0] == 192 && b[1] == 168) || (b[0] == 192 && b[1] == 0 && b[2] == 0) {
            return .privateNetwork
        }
        return .publicInternet
    }

    // MARK: Tangled

    public static let tangledInstance = "https://tangled.org"

    /// `GET /git/tangled`: an app password works; the browser sign-in needs a
    /// public https address, which the stub has not got.
    public static let tangledOptions = TangledSignInOptions(oAuth: false, instance: tangledInstance)

    /// Passwords the stub answers specially, as a PDS would; any other signs in
    /// (there is no shape to check: PDSes need not issue one). None of these is
    /// a real credential.
    public static let tangledMainPassword = "stub-account-password"
    public static let tangledRevokedPassword = "dead-dead-dead-dead"

    /// Apply `POST /git/connections/tangled`, with the server's sentences
    /// (`AtProtoSessions.SignInAsync`, `GitConnectionService.ConnectAtProtoAsync`).
    /// Stand-ins: a handle ending in `.invalid` does not resolve;
    /// `tangledMainPassword` is a session with the account password's scope
    /// (refused, as the server does after ending it); `tangledRevokedPassword`
    /// is the PDS's `AuthenticationRequired`. The same account (by handle, where
    /// the server compares DIDs) is signed in again in place.
    public static func connectTangled(
        _ request: ConnectTangledRequest, to connections: [GitConnectionSummary], now: String? = nil, newId: () -> String
    ) -> (result: ConnectGitTokenResult, connections: [GitConnectionSummary]) {
        func refused(_ error: String) -> (ConnectGitTokenResult, [GitConnectionSummary]) {
            (ConnectGitTokenResult(error: error), connections)
        }
        var identifier = request.handle.trimmingCharacters(in: .whitespacesAndNewlines)
        while identifier.hasPrefix("@") { identifier.removeFirst() }
        let password = request.appPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        if identifier.isEmpty { return refused("Type your handle.") }
        if let why = TangledSignInForm.passwordProblem(password) { return refused(why) }
        if identifier.lowercased().hasSuffix(".invalid") {
            return refused("Couldn't find that account: its identity did not resolve")
        }
        if password == tangledMainPassword { return refused(TangledSignInForm.notAnAppPassword) }
        if password == tangledRevokedPassword { return refused("The PDS refused that handle and app password.") }

        let handle = identifier.lowercased()
        var after = connections
        if let existing = after.firstIndex(where: { $0.kind == .tangled && $0.username.lowercased() == handle }) {
            after[existing].trouble = nil
            after[existing].credential = .appPassword
            after[existing].lastValidatedAt = now ?? later
            return (ConnectGitTokenResult(id: after[existing].id), after)
        }
        let id = newId()
        after.append(GitConnectionSummary(
            id: id, kind: .tangled, displayName: "\(handle) · tangled.org", baseUrl: tangledInstance, username: handle,
            createdAt: now ?? later, lastValidatedAt: now ?? later, credential: .appPassword
        ))
        return (ConnectGitTokenResult(id: id), after)
    }
}
