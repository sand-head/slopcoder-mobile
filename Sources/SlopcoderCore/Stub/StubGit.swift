// The stub's git accounts: two registered apps, an account signed in through
// OAuth and one connected by a token that is about to expire, so the
// Connections page shows both kinds of row — and "replace token" — in stub mode.
// Rows carry their forge's capabilities, and `/git/kinds` describes the four
// kinds the stub has (`gitKinds`, the server's `SignInForm`s).
//
// GitLab takes a token too, with `GitLabForge`'s rules and sentences: empty is
// gitlab.com, https only, not its API address (`/api`, `/api/v4`), a private
// instance only once registered, a link-local or reserved one never;
// `gitLabCloneOnlyToken` stands in for a token whose scopes can't reach the API.
//
// Azure DevOps (kind 4) takes one too, with `AzureDevOpsForge.CanonicalOrganization`'s
// forms and sentences; a token with "dead" in it is refused by the organization,
// and `azureAnonymousToken` is answered as the anonymous user.
//
// So does a plain git host (kind 5), with `PlainGitScope.Parse`'s and
// `PlainGitForge`'s sentences: an https repository URL or prefix, a username,
// a secret kept as typed; a private host only when its origin is registered
// (`registeredPlainGit`, a trust registration with no client id). A secret
// with "dead" in it is refused as the host would; the account is the username.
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

    public static let plainGitAppId = "0199aa00-0000-7000-8000-0000000000g3"
    /// The registered plain git host: a trust registration (no client id, no
    /// sign-in), so a token for it may reach the private network.
    public static let registeredPlainGit = "https://git.internal"

    public static let gitApps: [GitAppSummary] = [
        GitAppSummary(id: gitHubAppId, kind: .gitHub, clientId: "stub-github", createdAt: morning),
        GitAppSummary(id: forgejoAppId, kind: .forgejo, baseUrl: registeredForgejo, clientId: "stub-forgejo", createdAt: morning),
        GitAppSummary(id: plainGitAppId, kind: .git, baseUrl: registeredPlainGit, clientId: "", createdAt: morning),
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
            createdAt: morning, lastValidatedAt: morning, credential: .oAuth, capabilities: GitCapabilities.byKind[.gitHub]
        ),
        GitConnectionSummary(
            id: tokenConnectionId, kind: .forgejo, displayName: "\(tokenLogin) · forge.internal:3000",
            baseUrl: registeredForgejo, username: tokenLogin, createdAt: morning, lastValidatedAt: morning,
            trouble: tokenTrouble, credential: .token, capabilities: GitCapabilities.byKind[.forgejo]
        ),
        GitConnectionSummary(
            id: tangledConnectionId, kind: .tangled, displayName: "\(tangledHandle) · tangled.org",
            baseUrl: tangledInstance, username: tangledHandle, createdAt: morning, lastValidatedAt: morning,
            trouble: tangledTrouble, credential: .appPassword, capabilities: GitCapabilities.byKind[.tangled]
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
        // A plain git host's secret may be a password: kept as typed, spaces
        // and all; only control characters are refused.
        let plain = request.kind == .git
        let token = plain ? request.token : request.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return refused(plain ? "Paste the password or token." : "Paste a token.")
        }
        if plain {
            if token.utf16.count > maxTokenLength || token.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                return refused("That password has control characters in it, or is far too long.")
            }
        } else if token.utf16.count > maxTokenLength
            || token.unicodeScalars.contains(where: { !$0.isASCII || CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }) {
            return refused("That doesn't look like a token: it has spaces, control or non-ASCII characters in it, or is far too long.")
        }
        // The kinds the stub's forges are (`gitKinds`); any other, as on a server without that forge.
        guard gitKinds.contains(where: { $0.kind == request.kind }) else {
            return refused("That kind of git service can't be connected.")
        }
        if request.kind == .tangled {
            return refused("Tangled connects with an app password or by signing in, not with a token.")
        }

        var canonical: String?
        var host = "github.com"
        var publicOnly = false
        var plainLogin: String?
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
        } else if request.kind == .gitLab {
            // `GitLabForge.CanonicalInstance`: empty is gitlab.com; https only.
            let typed = request.baseUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            switch forgeOrigin(typed.isEmpty ? gitLabInstance : typed) {
            case .failure(let why): return refused("The instance URL is invalid: \(why.message)")
            case .success(let origin):
                guard origin.canonical.hasPrefix("https://") else { return refused(gitLabHttpsOnly) }
                if gitLabNamesApi(origin.canonical) { return refused(gitLabApiUrlRefusal) }
                canonical = origin.canonical
                host = origin.host
                publicOnly = !apps.contains { $0.kind == .gitLab && (try? forgeOrigin($0.baseUrl ?? gitLabInstance).get())?.canonical == origin.canonical }
                switch hostReach(origin.hostname) {
                case .reserved: return refused(gitLabReservedRefusal(origin.hostname))
                case .privateNetwork where publicOnly: return refused(gitLabPrivateRefusal(origin.hostname))
                default: break
                }
            }
        } else if request.kind == .azureDevOps {
            // `AzureDevOpsForge.CanonicalOrganization`: one organization on dev.azure.com, always the public internet.
            switch azureOrganization(request.baseUrl) {
            case .failure(let why): return refused(why.message)
            case .success(let url): canonical = url
            }
            let org = String(canonical!.dropFirst("https://dev.azure.com/".count))
            host = "dev.azure.com/\(org)"
            // `ValidateTokenAsync`'s answers, by stand-in token.
            if token.contains("dead") {
                return refused("The organization \(org) refused that token. Check that it was created in \(org) (or for all organizations), "
                    + "is not expired or revoked, and try again.")
            }
            if token == azureAnonymousToken {
                return refused("The organization \(org) answered as if no token had been given: it does not accept this one.")
            }
        } else if plain {
            // `PlainGitScope.Parse`, then `PlainGitForge.ValidateTokenAsync`'s
            // username checks, then its probe: where the host is, and whether it takes the secret.
            let scope: PlainGitScope
            switch plainGitScope(request.baseUrl) {
            case .failure(let why): return refused(why.message)
            case .success(let parsed): scope = parsed
            }
            canonical = scope.canonical
            host = scope.shown
            let username = request.username?.trimmingCharacters(in: .whitespaces) ?? ""
            if username.isEmpty { return refused("Enter the username that goes with the secret.") }
            if username.utf16.count > 256 || username.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0) || $0 == ":" || ($0 != " " && CharacterSet.whitespacesAndNewlines.contains($0))
            }) {
                return refused("That username can't be sent over git's https: it has a colon or control characters in it.")
            }
            // Trusted by its origin: a registration names no path.
            publicOnly = !apps.contains { $0.kind == .git && $0.baseUrl?.lowercased() == scope.origin.lowercased() }
            switch hostReach(scope.hostname) {
            case .reserved: return refused("'\(scope.hostname)' resolves only to reserved addresses, which a git host may never use.")
            case .privateNetwork where publicOnly:
                return refused("'\(scope.hostname)' resolves to a private, internal or link-local address. Only a host an administrator "
                    + "registered may be on a private network.")
            default: break
            }
            if token.contains("dead") { return refused("\(scope.credentialHost) refused that username and secret. Check both and try again.") }
            plainLogin = username
        } else if let base = request.baseUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !base.isEmpty,
                  trimTrailingSlashes(base).lowercased() != "https://github.com" {
            return refused("A GitHub token is for github.com; leave the instance URL empty.")
        }

        if token.contains("dead") {
            switch request.kind {
            case .gitHub: return refused("That token was rejected by GitHub. Check the token and try again.")
            case .gitLab: return refused("That token was rejected by GitLab. Check the token and try again.")
            default: return refused("That token was rejected by the Forgejo instance. Check the token and try again.")
            }
        }
        // The stand-in for a GitLab token whose scopes can't reach the API (`GitLabForge.ReachesApi`).
        if request.kind == .gitLab, token == gitLabCloneOnlyToken {
            return refused("This token can't reach GitLab's API: it has neither the api nor the read_api scope (it has: read_repository). "
                + "Create one with the api scope.")
        }
        let login = plainLogin ?? gitTokenLogins[token] ?? defaultTokenLogin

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
            createdAt: now, lastValidatedAt: now, credential: .token,
            capabilities: gitKinds.first { $0.kind == request.kind }?.capabilities ?? GitCapabilities.byKind[request.kind]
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

    // MARK: GitLab

    /// `GitLabForge.DefaultInstance`: what an empty (or omitted) instance URL means.
    public static let gitLabInstance = "https://gitlab.com"
    /// A token standing in for one with only `read_repository`, which the server refuses.
    public static let gitLabCloneOnlyToken = "glpat-clone"
    /// `GitLabForge.HttpsOnly`.
    public static let gitLabHttpsOnly = "GitLab is connected over https only; enter the instance's https:// URL."

    /// `GitLabForge.ApiUrlRefusal`: an instance URL that names GitLab's API.
    public static let gitLabApiUrlRefusal =
        "That is GitLab's API address. Enter the instance's own address without /api or /api/v4 "
        + "(such as https://gitlab.example.com, or https://example.com/gitlab for an instance under a path)."

    /// `GitLabForge.NamesApi`: a path segment `api` (any case) that is last or
    /// followed by `v` and digits (`/api`, `/api/v4`, `/gitlab/api/v4/projects`).
    static func gitLabNamesApi(_ canonical: String) -> Bool {
        let path = URLComponents(string: canonical)?.percentEncodedPath ?? ""
        let segments = path.split(separator: "/").map(String.init)
        for (i, segment) in segments.enumerated() where segment.lowercased() == "api" {
            if i == segments.count - 1 { return true }
            let next = segments[i + 1]
            if next.count > 1, next.first == "v" || next.first == "V",
               next.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }) {
                return true
            }
        }
        return false
    }

    /// `GitLabForge.PrivateRefusal`.
    public static func gitLabPrivateRefusal(_ host: String) -> String {
        "\(host) is not on the public internet. A GitLab instance on a private network has to be "
            + "registered by an administrator before a token can be used with it."
    }

    /// `GitLabForge.ReservedRefusal`.
    public static func gitLabReservedRefusal(_ host: String) -> String {
        "\(host) is a link-local or reserved address, which no GitLab instance may use."
    }

    /// `GET /git/kinds` as the server writes it for the stub's forges: each
    /// forge's `SignInForm` and capabilities (GitHub, Forgejo, Tangled, GitLab, Azure DevOps, plain git).
    public static let gitKinds: [GitKindSignIn] = [
        GitKindSignIn(
            kind: .gitHub, label: "GitHub", instance: .fixed, defaultInstance: "https://github.com", methods: [.token, .oAuth],
            tokenHint: "A classic token needs the repo scope (and workflow, to push changes to workflow files).",
            capabilities: GitCapabilities.byKind[.gitHub] ?? []
        ),
        GitKindSignIn(
            kind: .forgejo, label: "Forgejo", instance: .required, methods: [.token, .oAuth],
            tokenHint: "A token with read:user, and read and write on repository and issue for what you'll do.",
            capabilities: GitCapabilities.byKind[.forgejo] ?? []
        ),
        GitKindSignIn(
            kind: .tangled, label: "Tangled", instance: .fixed, defaultInstance: tangledInstance, methods: [.appPassword],
            capabilities: GitCapabilities.byKind[.tangled] ?? []
        ),
        GitKindSignIn(
            kind: .gitLab, label: "GitLab", instance: .optional, defaultInstance: gitLabInstance, methods: [.token, .oAuth],
            tokenHint: "A personal, project or group access token with the api scope (read_api can only read); "
                + "a fine-grained token needs the permissions you will use.",
            capabilities: GitCapabilities.byKind[.gitLab] ?? []
        ),
        GitKindSignIn(
            kind: .azureDevOps, label: "Azure DevOps", instance: .required, methods: [.token, .oAuth], tokenHint: azureTokenHint,
            capabilities: GitCapabilities.byKind[.azureDevOps] ?? []
        ),
        GitKindSignIn(
            kind: .git, label: "Git", instance: .required, methods: [.token], tokenHint: plainGitTokenHint,
            capabilities: [], username: .required
        ),
    ]

    // MARK: Azure DevOps

    /// A token standing in for one the organization answers as the anonymous
    /// user (a public organization does that for a token it doesn't take).
    public static let azureAnonymousToken = "ado-anonymous"

    /// `AzureDevOpsForge.HttpsOnly`.
    public static let azureHttpsOnly = "Azure DevOps is connected over https; enter the organization's https:// URL."
    /// `AzureDevOpsForge.NoOrganization`.
    public static let azureNoOrganization = "Enter the organization's URL, such as https://dev.azure.com/your-organization."

    /// `AzureDevOpsForge.ServerRefusal`.
    public static func azureServerRefusal(_ host: String) -> String {
        "\(host) is not Azure DevOps Services. Azure DevOps Server (on your own servers) is not supported yet; "
            + "only organizations on dev.azure.com (or their older visualstudio.com addresses) are."
    }

    /// `AzureDevOpsForge.OrgName`: 1 to 50 ASCII letters, digits and hyphens, not starting or ending with one.
    static func azureOrgName(_ name: String) -> Bool {
        (1...50).contains(name.count) && name.first != "-" && name.last != "-"
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    /// `AzureDevOpsForge.CanonicalOrganization`, with its sentences: `https://dev.azure.com/{org}`
    /// lowercased, from `https://dev.azure.com/{org}[/…]`, `https://{org}@dev.azure.com/{org}…`
    /// or the legacy `https://{org}.visualstudio.com[/…]`.
    static func azureOrganization(_ value: String?) -> Result<String, OriginRefusal> {
        func no(_ message: String) -> Result<String, OriginRefusal> { .failure(OriginRefusal(message: message)) }
        let text = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || text.utf16.count > 2048 || text.contains("\\")
            || text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return no(azureNoOrganization)
        }
        guard let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(),
              let name = parts.host, !name.isEmpty
        else { return no(azureNoOrganization) }
        if scheme == "http" { return no(azureHttpsOnly) }
        if scheme != "https" { return no(azureNoOrganization) }
        let host = name.lowercased()
        if let port = parts.port, port != 443 { return no(azureServerRefusal("\(host):\(port)")) }
        let org: String
        if host == "dev.azure.com" {
            let first = parts.percentEncodedPath.split(separator: "/").first.map(String.init) ?? ""
            org = first.removingPercentEncoding ?? first
            // A user in the URL is the organization's own name (as in a clone URL), or nothing.
            if let user = parts.user, (user.removingPercentEncoding ?? user).lowercased() != org.lowercased() {
                return no("Leave the user name out of the organization's URL.")
            }
        } else if host.hasSuffix(".visualstudio.com"), host.filter({ $0 == "." }).count == 2 {
            org = String(host.prefix { $0 != "." })
            if org.hasPrefix("vs-ssh") || parts.user != nil { return no(azureNoOrganization) }
        } else {
            return no(azureServerRefusal(host))
        }
        guard azureOrgName(org) else { return no(azureNoOrganization) }
        return .success("https://dev.azure.com/\(org.lowercased())")
    }

    /// `AzureDevOpsForge.SignInForm`'s hint.
    public static let azureTokenHint =
        "A personal access token created in this organization (not \"All accessible organizations\"), with Code (read and write) "
        + "and Build (read and execute); Code (status) to write commit statuses."

    // MARK: plain git

    /// `PlainGitScope`: what a plain git connection covers.
    struct PlainGitScope: Equatable {
        /// `https://host[:port]`, the port only when not 443.
        var origin: String
        /// Lower-cased, bare.
        var hostname: String
        /// The host with a port that is not 443 (`CredentialHost`).
        var credentialHost: String
        /// The path without its slashes; empty for a whole host.
        var path: String
        /// A prefix (ending in /, or no path): every repository under it.
        var isPrefix: Bool

        var canonical: String { origin + "/" + path + (isPrefix && !path.isEmpty ? "/" : "") }
        /// How the connection is named: what it covers, without the scheme or a trailing slash.
        var shown: String { trimTrailingSlashes(String(canonical.dropFirst("https://".count))) }
    }

    /// `PlainGitScope.OwnForgeHosts`: hosts with their own kind.
    static let ownForgeHosts = ["github.com", "gitlab.com", "dev.azure.com", "ssh.dev.azure.com", "tangled.org", "tangled.sh"]

    /// `PlainGitScope.Parse`, with its sentences, in its order.
    static func plainGitScope(_ text: String?) -> Result<PlainGitScope, OriginRefusal> {
        func no(_ message: String) -> Result<PlainGitScope, OriginRefusal> { .failure(OriginRefusal(message: message)) }
        let value = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return no("Enter the repository's https URL, or a prefix ending in /.") }
        if value.utf16.count > 512 { return no("That URL is far too long.") }
        if value.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) })
            || value.contains("\\") || value.contains("%") {
            return no("The URL may not contain spaces, control characters, backslashes or %-escapes.")
        }
        guard value.lowercased().hasPrefix("https://") else {
            return no("Only an https URL can carry a credential: http would send it in the clear.")
        }
        let rest = value.dropFirst("https://".count)
        let slash = rest.firstIndex(of: "/")
        let authority = slash.map { String(rest[..<$0]) } ?? String(rest)
        let rawPath = slash.map { String(rest[rest.index(after: $0)...]) } ?? ""
        if authority.contains("@") { return no("Leave the username out of the URL; it has its own field.") }
        if rawPath.contains("?") || rawPath.contains("#") || authority.contains("?") || authority.contains("#") {
            return no("The URL may not have a query or a fragment.")
        }
        let isPrefix = rawPath.isEmpty || rawPath.hasSuffix("/")
        let trimmed = trimTrailingSlashes(rawPath)
        if rawPath.hasSuffix("//") { return no("The path has an empty segment.") }
        let segments = trimmed.isEmpty ? [] : trimmed.split(separator: "/", omittingEmptySubsequences: false)
        if segments.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) {
            return no("The path may not have empty, . or .. segments.")
        }
        guard let parts = URLComponents(string: "https://" + authority), let name = parts.host, !name.isEmpty,
              parts.path.isEmpty, parts.user == nil
        else { return no("That isn't a valid https URL.") }
        let hostname = name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if ownForgeHosts.contains(hostname) || hostname.hasSuffix(".visualstudio.com") {
            return no("\(hostname) has its own kind of connection; connect it as that, not as a plain git host.")
        }
        let bracketed = hostname.contains(":") ? "[\(hostname)]" : hostname
        let hostPort = parts.port.flatMap { $0 == 443 ? nil : $0 }.map { "\(bracketed):\($0)" } ?? bracketed
        return .success(PlainGitScope(
            origin: "https://\(hostPort)", hostname: hostname, credentialHost: hostPort, path: trimmed, isPrefix: isPrefix
        ))
    }

    /// `PlainGitForge.SignInForm`'s hint.
    public static let plainGitTokenHint =
        "The password or access token your git host accepts over https, with the username it goes with. "
        + "It is used only for the repository, or the repositories under the prefix, you enter here."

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
