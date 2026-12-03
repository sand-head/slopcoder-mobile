// What the Connectors page says, and what it lets a person do, decided here
// where it is tested (docs/connectors-page.md in the slopcoder repo). The
// screens draw; these rules choose.
//
// The unknown-value rule lives here too: whatever this build doesn't know is
// shown as the server's message, skipped, or made read-only — never read as
// something looser than it is.

import Foundation

/// How loudly a line is drawn.
public enum ConnectorTone: Hashable, Sendable {
    case ok, quiet, warn, error
}

/// One "Needs attention" row: the item and whose it is.
public struct ConnectorAttentionRow: Hashable, Sendable, Identifiable {
    public var connector: ConnectorSummary
    public var item: ConnectorAttention
    public var index: Int
    public var id: String { "\(connector.id)#\(index)" }

    /// The button, if this build knows it.
    public var action: ConnectorAction? { ConnectorWords.action(item) }
}

/// A directory section: built-ins, the admin's published connectors, the custom entry.
public struct ConnectorDirectoryGroup: Hashable, Sendable {
    public var title: String
    public var entries: [ConnectorDirectoryEntry]
}

public enum ConnectorWords {
    // MARK: severity and health

    public static func tone(_ severity: ConnectorSeverity) -> ConnectorTone {
        switch severity.shown {
        case .info: return .quiet
        case .error: return .error
        default: return .warn
        }
    }

    /// The health line's tone: an ok or listening connector at info is ok;
    /// anything else at info (unchecked, stdio, off) is quiet.
    public static func healthTone(_ health: ConnectorHealth) -> ConnectorTone {
        let base = tone(health.severity)
        if base == .quiet, health.state == .ok || health.state == .listening { return .ok }
        return base
    }

    /// The Kubai icon for a health line (names checked by `KubaiIconTests`).
    public static func healthIcon(_ health: ConnectorHealth) -> String {
        switch healthTone(health) {
        case .ok: return "circle-check"
        case .quiet: return health.state == .off ? "stop" : "info"
        case .warn: return "triangle-alert"
        case .error: return "circle-x"
        }
    }

    /// The health line: always the server's message, which comes with every state.
    public static func healthLine(_ health: ConnectorHealth) -> String {
        let message = health.message.jsTrim
        if !message.isEmpty { return message }
        // An older or broken answer with no message: the state, in words.
        switch health.state {
        case .ok: return "Working"
        case .unchecked: return "Not used yet"
        case .stdio: return "Runs inside each session's sandbox"
        case .listening: return "Listening"
        case .needsSignIn: return "Sign-in expired — reconnect to keep using it."
        case .noRenewal: return "Can't renew its sign-in."
        case .error: return "Last attempt failed."
        case .off: return "Off — no session or routine can use it."
        default: return "Unknown state (\(health.state.rawValue))"
        }
    }

    // MARK: attention

    /// What "Needs attention" lists: every item that is not `info`, errors
    /// first, then in the server's order. An info item is a quiet note on its
    /// connector instead (`notes`).
    public static func needsAttention(_ connectors: [ConnectorSummary]) -> [ConnectorAttentionRow] {
        var rows: [ConnectorAttentionRow] = []
        for connector in connectors {
            for (index, item) in connector.attention.enumerated() where item.severity.shown != .info {
                rows.append(ConnectorAttentionRow(connector: connector, item: item, index: index))
            }
        }
        let errors = rows.filter { $0.item.severity.shown == .error }
        return errors + rows.filter { $0.item.severity.shown != .error }
    }

    /// A connector's info items: facts worth knowing, with no action.
    /// `besides`: kinds the page already says in its own way (the suggestion block).
    public static func notes(_ connector: ConnectorSummary, besides: Set<ConnectorAttentionKind> = []) -> [String] {
        connector.attention.filter { $0.severity.shown == .info && !besides.contains($0.kind) }.map(\.message).filter { !$0.jsTrim.isEmpty }
    }

    /// The button an item offers: none for an info item (info is not trouble),
    /// none for an action this build doesn't know.
    public static func action(_ item: ConnectorAttention) -> ConnectorAction? {
        guard item.severity.shown != .info, let action = item.action, action.isKnown else { return nil }
        if action == .openRoutine, item.routineId?.isEmpty != false { return nil }
        return action
    }

    public static func actionTitle(_ action: ConnectorAction) -> String {
        switch action {
        case .reconnect: return "Reconnect"
        case .reviewTools: return "Review tools"
        case .replaceToken: return "Replace token"
        case .openRoutine: return "Open routine"
        case .pair: return "Pair"
        case .test: return "Test"
        case .applyPreset: return "Apply"
        default: return action.rawValue
        }
    }

    /// The admin's suggestion on a connector's page. Never applied unasked.
    public static func suggestionLine(_ preset: ConnectorToolPreset) -> String {
        "Your admin suggests: \(presetTitle(preset)). Nothing is applied until you choose to."
    }

    // MARK: rows and chips

    /// Whether the family is one this build has controls for; otherwise a
    /// generic row from the name and health message.
    public static func knowsFamily(_ connector: ConnectorSummary) -> Bool { connector.family.isKnown }

    /// The row's second line: whose account and where.
    public static func subtitle(_ connector: ConnectorSummary) -> String {
        var parts: [String] = []
        if let account = connector.accountName?.jsTrim, !account.isEmpty { parts.append(account) }
        if knowsFamily(connector), let kind = familyKindLabel(connector), kind != connector.displayName { parts.append(kind) }
        return parts.joined(separator: " · ")
    }

    /// "GitHub", "Telegram", "MCP": from the old kind where there is one.
    public static func familyKindLabel(_ connector: ConnectorSummary) -> String? {
        switch connector.family {
        case .git: return gitKind(connector).flatMap { $0.label }
        case .channel: return channelKind(connector).map { SettingsLogic.channelLabel($0) }
        case .mcp: return connector.publishedId != nil ? "Published MCP" : "MCP"
        default: return nil
        }
    }

    /// The old wire kinds, only where the family says which enum `legacyKind` is.
    public static func gitKind(_ connector: ConnectorSummary) -> GitServiceKind? {
        guard connector.family == .git, let kind = connector.legacyKind else { return nil }
        return GitServiceKind(rawValue: kind)
    }

    public static func channelKind(_ connector: ConnectorSummary) -> ChannelKind? {
        guard connector.family == .channel, let kind = connector.legacyKind else { return nil }
        return ChannelKind(rawValue: kind)
    }

    /// The chips to draw: capabilities this build knows, in the server's
    /// order. An unavailable one is muted and never a link.
    public static func chips(_ connector: ConnectorSummary) -> [ConnectorCapabilityState] {
        connector.capabilities.filter { $0.key.isKnown }
    }

    public static func chipText(_ chip: ConnectorCapabilityState) -> String {
        let summary = chip.summary.jsTrim
        if !summary.isEmpty { return summary }
        switch chip.key {
        case .content: return "Content"
        case .tools: return chip.count.map { "Tools · \($0)" } ?? "Tools"
        case .workspaceSources: return "Repositories"
        case .messaging: return "Messaging"
        case .events: return "Events"
        case .guidance: return "Prompts"
        default: return chip.key.rawValue
        }
    }

    // MARK: tools

    /// Whether a tool row can't be changed here: a word this build doesn't
    /// know in its kind, source, permission, behaviour or scope (shown as
    /// "Other"), or a tool the server no longer lists.
    public static func isReadOnly(_ tool: ConnectorTool) -> Bool {
        tool.removed || !tool.kind.isKnown || tool.kind == .server || !tool.kindSource.isKnown
            || !tool.permission.isKnown || !tool.behaviour.isKnown || !tool.permissionScope.isKnown
    }

    /// Kind can be set only on a connector's own tools; a built-in's kind is slopcoder's.
    public static func canSetKind(_ tool: ConnectorTool) -> Bool {
        !isReadOnly(tool) && tool.kindSource != .builtin && tool.permissionScope == .connector
    }

    public static func canSetPermission(_ tool: ConnectorTool) -> Bool { !isReadOnly(tool) }

    /// "Reads (server says)", "Reads (you confirmed)", "Changes things (you set)"; "Other" for a word this build doesn't know.
    public static func kindLabel(_ tool: ConnectorTool) -> String {
        guard tool.kindSource.isKnown else { return "Other" }
        let base: String
        switch tool.kind {
        case .read: base = "Reads"
        case .write: base = "Changes things"
        default: return "Other"
        }
        switch tool.kindSource {
        case .server: return "\(base) (server says)"
        case .owner: return tool.kind == .read ? "\(base) (you confirmed)" : "\(base) (you set)"
        default: return "\(base) (built in)"
        }
    }

    public static func permissionLabel(_ permission: ConnectorToolPermission) -> String {
        switch permission {
        case .automatic: return "Automatic"
        case .allow: return "Always allow"
        case .ask: return "Ask every time"
        case .never: return "Never"
        default: return "Other"
        }
    }

    /// The line under the permission, from the server's precomputed behaviour.
    public static func behaviourLine(_ behaviour: ConnectorToolBehaviour) -> String {
        switch behaviour {
        case .asksInDangerous: return "asks in Dangerous mode"
        case .screened: return "screened, not asked"
        case .unscreened: return "not asked, not screened"
        case .runsUnasked: return "runs without asking or screening"
        case .asksEveryTime: return "a person decides, every time"
        case .never: return "never runs"
        default: return "Other"
        }
    }

    public static func permissionTone(_ tool: ConnectorTool) -> ConnectorTone {
        switch tool.permission {
        case .never: return .error
        case .allow: return .warn
        case .ask: return .ok
        default: return .quiet
        }
    }

    /// Beside a built-in tool's permission: it is one rule for the name, everywhere.
    public static func globalNote(_ tool: ConnectorTool) -> String? {
        tool.permissionScope == .global
            ? "One rule for \(tool.name) across every connector; its kind is slopcoder's own." : nil
    }

    /// The kinds a person may choose for a tool: read, write, and back to the
    /// server's word once the owner has set one.
    public static func kindChoices(_ tool: ConnectorTool) -> [(kind: ConnectorToolKind, label: String)] {
        guard canSetKind(tool) else { return [] }
        var choices: [(ConnectorToolKind, String)] = [
            (.read, "Reads — I confirm it only reads"),
            (.write, "Changes things"),
        ]
        if tool.kindSource == .owner { choices.append((.server, "What the server says")) }
        return choices
    }

    public static let permissions: [ConnectorToolPermission] = [.automatic, .allow, .ask, .never]

    /// "new since 2 Dec".
    public static func newBadge(_ tool: ConnectorTool, in context: TimeContext = .current) -> String? {
        guard tool.new else { return nil }
        guard let date = WireDate.parse(tool.firstSeenAt) else { return "new" }
        return "new since \(context.format(date, template: "dMMM"))"
    }

    public static func presetTitle(_ preset: ConnectorToolPreset) -> String {
        switch preset {
        case .askBeforeChanges: return "Ask before changes"
        case .allowReadsAskChanges: return "Allow reads, ask before changes"
        case .readOnly: return "Read only"
        case .reset: return "Reset to automatic"
        default: return preset.rawValue
        }
    }

    public static func presetDetail(_ preset: ConnectorToolPreset) -> String {
        switch preset {
        case .askBeforeChanges: return "Reads stay automatic; every change asks."
        case .allowReadsAskChanges: return "The server's reads become reads you confirmed, allowed; changes ask."
        case .readOnly: return "Changes never run; reads stay automatic."
        case .reset: return "Every tool back to automatic and the server's kind."
        default: return ""
        }
    }

    public static let presets: [ConnectorToolPreset] = [.askBeforeChanges, .allowReadsAskChanges, .readOnly, .reset]

    /// Tools in the order the page lists them: the live ones, then the removed.
    /// Listed tools by name, then removed ones by name.
    public static func orderedTools(_ tools: [ConnectorTool]) -> [ConnectorTool] {
        let byName = tools.sorted { $0.name < $1.name }
        return byName.filter { !$0.removed } + byName.filter(\.removed)
    }

    /// A server-supplied title, as a secondary line under the real name: one line,
    /// at most 120 characters, and nil when it adds nothing to the name. The name is
    /// always the headline; a hostile server chooses the title.
    public static func secondaryTitle(_ title: String?, name: String) -> String? {
        guard let title else { return nil }
        let line = title.split(whereSeparator: \.isNewline).joined(separator: " ")
            .unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format }
        var text = String(String.UnicodeScalarView(line)).jsTrim
        if text.count > 120 { text = String(text.prefix(119)) + "…" }
        let bare = { (s: String) in s.lowercased().filter { $0.isLetter || $0.isNumber } }
        return text.isEmpty || bare(text) == bare(name) ? nil : text
    }

    // MARK: the directory

    /// The built-ins' fixed order.
    public static let builtinOrder = ["github", "forgejo", "tangled", "gitlab", "azure-devops", "git", "telegram", "ntfy", "fluxer", "email"]

    public static let directoryFooter = "Coming later: Google Docs, wikis, mentioning content with @, starting routines from events."

    /// Built-ins in the fixed order (then any other the server adds, as it
    /// sent them), the admin's published connectors, then the custom one.
    public static func directoryGroups(_ entries: [ConnectorDirectoryEntry]) -> [ConnectorDirectoryGroup] {
        let published = entries.filter { $0.publishedId != nil }
        let custom = entries.filter { $0.publishedId == nil && $0.family == .mcp }
        let builtins = entries.filter { $0.publishedId == nil && $0.family != .mcp }
        let ordered = builtinOrder.compactMap { key in builtins.first { $0.key == key } }
            + builtins.filter { !builtinOrder.contains($0.key) }
        return [
            ConnectorDirectoryGroup(title: "Built in", entries: ordered),
            ConnectorDirectoryGroup(title: "Published by your admin", entries: published),
            ConnectorDirectoryGroup(title: "Custom", entries: custom),
        ].filter { !$0.entries.isEmpty }
    }

    /// The sign-in methods to list: ones this build knows, in the server's order.
    public static func methods(_ entry: ConnectorDirectoryEntry) -> [ConnectorSignInMethod] {
        entry.signIn.methods.filter { $0.method.isKnown }
    }

    public static func methodTitle(_ method: ConnectorSignInMethodKind, entry: ConnectorDirectoryEntry) -> String {
        switch method {
        case .oAuth: return entry.family == .mcp ? "Sign in" : "Sign in with \(entry.label)"
        case .atprotoOAuth: return "Sign in through your account's server"
        case .token: return entry.key == "git" ? "Password or token" : "Paste a token"
        case .appPassword: return "App password"
        case .channelForm: return "Set up"
        case .mcpUrl: return "By URL"
        case .stdio: return "Advanced: run a command in the session sandbox"
        default: return method.rawValue
        }
    }

    /// A published connector's way in, from how its server answered the last probe
    /// (docs/connectors-page.md, C): `oauth` alone asks for sign-in; `mcpUrl` alone
    /// needs none; both means it didn't answer, so Connect, then sign in if asked.
    /// Nil when it isn't published or offers neither.
    public static func publishedConnect(_ entry: ConnectorDirectoryEntry) -> PublishedConnect? {
        guard entry.publishedId != nil else { return nil }
        let usable = Set(entry.signIn.methods.filter { $0.available }.map(\.method))
        switch (usable.contains(.mcpUrl), usable.contains(.oAuth)) {
        case (true, true): return .connectThenSignIn
        case (true, false): return .connect
        case (false, true): return .signIn
        default: return nil
        }
    }

    public static func publishedTitle(_ way: PublishedConnect) -> String { way == .signIn ? "Sign in" : "Connect" }

    /// Why a method can't be used: the server's sentence.
    public static func unavailable(_ method: ConnectorSignInMethod) -> String? {
        guard !method.available else { return nil }
        let why = method.unavailable?.jsTrim ?? ""
        return why.isEmpty ? "Not available on this server." : why
    }

    /// The token form's descriptor, built from a directory entry so the
    /// existing descriptor-driven form (`GitTokenForm`) serves the page.
    public static func gitKind(_ entry: ConnectorDirectoryEntry) -> GitKindSignIn? {
        guard entry.family == .git, let raw = entry.legacyKind else { return nil }
        let methods: [GitSignInMethod] = entry.signIn.methods.compactMap {
            switch $0.method {
            case .token: return .token
            case .oAuth: return .oAuth
            case .appPassword: return .appPassword
            case .atprotoOAuth: return .atprotoOAuth
            default: return nil
            }
        }
        let instance: GitKindInstance = switch entry.signIn.instance {
        case .fixed: .fixed
        case .optional: .optional
        case .required: .required
        default: GitKindInstance(rawValue: entry.signIn.instance.rawValue)
        }
        let username: GitKindUsername = switch entry.signIn.username {
        case .optional: .optional
        case .required: .required
        case .none: .none
        default: GitKindUsername(rawValue: entry.signIn.username.rawValue)
        }
        return GitKindSignIn(
            kind: GitServiceKind(rawValue: raw), label: entry.label, instance: instance,
            defaultInstance: entry.signIn.defaultInstance, methods: methods, tokenHint: entry.signIn.tokenHint,
            username: username
        )
    }

    // MARK: sign-in

    /// A short headline for a sign-in that didn't finish.
    public static func oAuthTitle(_ error: ConnectorOAuthError?) -> String {
        switch error {
        case .denied?: return "Sign-in declined"
        case .expired?, .ticketUsed?: return "Sign-in timed out"
        case .network?: return "Couldn't reach the service"
        case .wrongUser?, .verifierMismatch?, .accountMismatch?: return "Wrong account"
        case .alreadyCompleted?: return "Already connected"
        default: return "Sign-in didn't finish"
        }
    }

    /// Each fixed code, for a person. The server's own message, when it sent
    /// one, is more specific and is shown instead (`oAuthMessage`).
    public static func oAuthWords(_ error: ConnectorOAuthError) -> String {
        switch error {
        case .unsupported: return "This server doesn't offer signing in to that in a browser. Use another way to connect it."
        case .noClient: return "Your admin hasn't set up a sign-in app for that instance yet. Paste a token instead, or ask them to."
        case .invalidTarget: return "That address isn't one this server will sign in to. Check it and try again."
        case .signInNotRequired: return "That server doesn't ask for sign-in. Add it directly instead."
        case .denied: return "The sign-in was declined, so nothing was connected."
        case .providerError: return "The service refused the sign-in. Try again in a moment."
        case .network: return "The service couldn't be reached. Check the address and try again."
        case .expired: return "The sign-in took too long. Start again."
        case .ticketUsed: return "That sign-in link was already used. Start again."
        case .stateMismatch: return "The sign-in came back without the browser that started it. Start again."
        case .wrongUser: return "This sign-in belongs to another slopcoder user."
        case .verifierMismatch: return "This sign-in was started somewhere else, so it can't be finished here."
        case .alreadyCompleted: return "This sign-in was already finished."
        case .unknownFlow: return "There is no such sign-in. Start again."
        case .accountMismatch: return "You signed in to a different account than this connector's. Sign in to the same account, or add the other one as a new connector."
        default: return "The sign-in didn't finish (\(error.rawValue))."
        }
    }

    /// What to show: the server's message when there is one, else this build's
    /// words for a code it knows, else a generic line naming the code.
    public static func oAuthMessage(_ error: ConnectorOAuthError?, _ message: String?) -> String {
        if let message = message?.jsTrim, !message.isEmpty { return message }
        guard let error, !error.rawValue.isEmpty else { return "The sign-in didn't finish." }
        return oAuthWords(error)
    }

    /// What the web fallback says when this server has no app sign-in (an
    /// older server): open the page on a computer.
    public static func webFallback(server: String?) -> String {
        let page = server.map { "\(trimTrailingSlashes($0))/settings/connectors" } ?? "slopcoder's settings"
        return "This server can't hand a sign-in to the app. Open \(page) on a computer and connect it there; it shows up here once it is linked."
    }

    // MARK: sessions

    public static let pendingNote = "Added — the agent can use it after Refresh tools (re-caches the conversation)."

    /// The web's `SessionConnectorsPanel` words: chat connectors are off in a legacy session too.
    public static let legacyNote = "This session started before connectors could be chosen per session, so every one is on except chat connectors, which stay off until you turn them on or mention one. Turning one off keeps the rest on."

    /// Above the threshold: many tools make every request larger.
    public static func toolsWarning(_ connectors: SessionConnectors) -> String? {
        guard connectors.toolsOn > connectors.toolsWarnAbove else { return nil }
        return "\(connectors.toolsOn) connector tools are on. Every request carries their definitions, so each one is larger; turn off what this session doesn't need."
    }

    /// Whether anything in the session waits on Refresh tools.
    public static func needsRefresh(_ connectors: SessionConnectors) -> Bool {
        connectors.connectors.contains { $0.on && !$0.toolsPending.isEmpty }
    }

    // MARK: routines

    public static func decisionLabel(_ decision: RoutineToolDecision?) -> String {
        decision == .allow ? "Allowed" : "Not allowed"
    }

    /// "Decide 2 tools in Linear before saving."
    public static func unresolvedLine(_ item: RoutineConnectorCheckItem) -> String? {
        guard !item.unresolved.isEmpty else { return nil }
        let n = item.unresolved.count
        return "Decide \(n) tool\(n == 1 ? "" : "s") in \(item.displayName) before saving."
    }

    /// Why saving is refused: any connector with unresolved tools, in the
    /// server's words (`problem`) where it sent them, else this build's.
    /// A problem without unresolved tools (needs reconnecting) doesn't block
    /// saving; it is shown on the grant and checked before each run.
    public static func saveBlock(_ check: RoutineConnectorCheck?) -> String? {
        guard let check else { return nil }
        let lines = check.connectors.filter { !$0.unresolved.isEmpty }.compactMap { item -> String? in
            let problem = item.problem?.jsTrim ?? ""
            return problem.isEmpty ? unresolvedLine(item) : problem
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    public static let reviewBadge = "Review"

    public static let agentGrantNote = "Written by the agent: its reads are allowed and everything else is not. Check it before relying on it."

    // MARK: surfaces

    /// The attribution line above a connector's surface.
    /// Any `origin` object counts: a missing name reads "a connector", a missing tool is left out.
    /// The characters a connector surface's id (after `mcp:<ns>:`) and a tool name
    /// may hold, `[A-Za-z0-9-_./]`, at most 64. The app reads nothing else out of a
    /// surface id; it goes into paths percent-encoded.
    static func isNameCharacter(_ scalar: Unicode.Scalar) -> Bool {
        scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "-_./".unicodeScalars.contains(scalar))
    }

    /// A tool name as the attribution may show it: only name characters, at most 64.
    public static func sanitizedName(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter(isNameCharacter)).prefix(64))
    }

    // MARK: chat connectors (phase 7)

    /// Fluxer and Telegram: they lend built-in tools, so they have a session switch and grants.
    public static func isChat(_ definitionKey: String) -> Bool { definitionKey == "fluxer" || definitionKey == "telegram" }

    /// The built-in tools a chat connector lends, in this order: the contract's
    /// `ContentToolNames.ChatTools`, which `content/session.json` carries as `chatTools`
    /// and a test holds this to. The connector's detail lists no tool rows for them,
    /// so they are named here.
    public static func chatSessionTools(_ definitionKey: String) -> [String] {
        switch definitionKey {
        case "fluxer":
            return [ContentToolNames.listContent, ContentToolNames.searchContent, ContentToolNames.readContent, ContentToolNames.sendMessage]
        case "telegram":
            return [ContentToolNames.sendMessage]
        default:
            return []
        }
    }

    /// What a routine grant on a chat connector decides: `send_message` only.
    /// Reading its content needs only the grant (decision 4).
    public static func chatGrantTools(_ definitionKey: String) -> [String] {
        isChat(definitionKey) ? [ContentToolNames.sendMessage] : []
    }

    /// The line under a chat grant's head.
    public static func chatGrantNote(_ definitionKey: String) -> String? {
        guard isChat(definitionKey) else { return nil }
        return definitionKey == "fluxer"
            ? "With this grant its runs can read the channels the bot can read; sending is decided below."
            : "Telegram keeps no history to read; this grant decides only whether its runs may send."
    }

    public static let agentSendNote = "the agent can't allow itself to send; choose Allowed to let its runs post"

    /// A grant tool row's note: the agent wrote this grant and `send_message` isn't allowed.
    public static func grantToolNote(_ grant: RoutineConnectorGrant?, tool: String) -> String? {
        guard let grant, grant.grantedBy == .agent, tool == ContentToolNames.sendMessage,
              let decision = grant.tools[tool], decision != .allow else { return nil }
        return agentSendNote
    }

    /// The expander's word: "tools", and how many are off.
    public static func toolsButton(_ row: SessionConnector) -> String {
        row.toolsOff.isEmpty ? "tools" : "tools · \(row.toolsOff.count) off"
    }

    /// The git definitions (`ConnectorDefinitions`: GitHub, Forgejo, Tangled, GitLab,
    /// Azure DevOps, plain git), and an old `git:` key.
    public static func isGitDefinition(_ key: String) -> Bool {
        ["github", "forgejo", "tangled", "gitlab", "azure-devops", "git"].contains(key) || key.hasPrefix("git:")
    }

    /// Under a session's switch for a git connector: off means no credentials for
    /// the shell as well as no tools (docs/connectors-page.md, "Git credentials").
    /// For a chat connector: off, what the agent can't do and how a mention turns
    /// it on; on with its one tool off (Telegram), that the tool is off.
    public static func sessionSwitchDetail(_ row: SessionConnector) -> String? {
        let chatTools = chatSessionTools(row.definitionKey)
        if !chatTools.isEmpty {
            if !row.on {
                return "Off: the agent can't \(chatTools.count > 1 ? "read or post through it" : "post through it") in this session. Mentioning it in a message turns it on."
            }
            if chatTools.count == 1, row.toolsOff.contains(chatTools[0]) { return "\(chatTools[0]) is off in this session." }
            return nil
        }
        guard isGitDefinition(row.definitionKey) else { return nil }
        return row.on
            ? "Its tools, and git credentials for the shell (clone, fetch, push)."
            : "Off: no tools, and no git credentials for the shell — git in the sandbox can't reach \(row.displayName)."
    }

    /// Above a session's connectors when none can be switched there.
    public static let readOnlySessionNote = "These are the connectors of the session that started this one; change them in that session."

    /// A read-only session row: on or off, as the server says.
    public static func fixedRowLine(_ row: SessionConnector) -> String { row.on ? "On" : "Off" }

    public static func attribution(_ origin: SurfaceOrigin) -> String {
        let tool = origin.tool.jsTrim
        return "From \(attributedName(origin))\(tool.isEmpty ? "" : " · \(tool)") — not the agent"
    }

    /// Its accessible name.
    public static func attributionLabel(_ origin: SurfaceOrigin) -> String {
        let name = origin.connector.jsTrim
        let tool = origin.tool.jsTrim
        return "Shown by \(name.isEmpty ? "a connector" : "connector \(name)")\(tool.isEmpty ? "" : ", tool \(tool)"), not by the agent"
    }

    /// The connector named in the line, or "a connector".
    public static func attributedName(_ origin: SurfaceOrigin) -> String {
        let name = origin.connector.jsTrim
        return name.isEmpty ? "a connector" : name
    }

    // MARK: slash commands

    /// "from Docs", beside a command an MCP connector ships.
    public static func slashSource(_ command: SlashCommandInfo) -> String? {
        guard let name = command.source?.connectorName.jsTrim, !name.isEmpty else { return nil }
        return "from \(name)"
    }

    /// "page, audience?" for a prompt's arguments.
    public static func slashArguments(_ command: SlashCommandInfo) -> String? {
        guard let arguments = command.arguments, !arguments.isEmpty else { return nil }
        return arguments.map { $0.required ? $0.name : "\($0.name)?" }.joined(separator: " ")
    }
}

/// The third party behind a surface: an MCP connector's tool. Persisted on the
/// events, so the wording does not depend on the connector still existing.
public enum PublishedConnect: Sendable, Equatable {
    case signIn, connect, connectThenSignIn
}

public struct SurfaceOrigin: Codable, Hashable, Sendable {
    public var connectorId: String
    /// The connector's display name when the surface arrived.
    public var connector: String
    /// The tool's own name on that server.
    public var tool: String

    public init(connectorId: String = "", connector: String = "", tool: String = "") {
        self.connectorId = connectorId
        self.connector = connector
        self.tool = tool
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        connectorId = c.lenient(.connectorId) ?? ""
        connector = c.lenient(.connector) ?? ""
        tool = c.lenient(.tool) ?? ""
    }

    /// From a `SurfaceMessages` (or `SurfaceActionReceived`) payload's `origin`. Any
    /// object counts, its tool cut to what a tool name may hold. Anything else is no
    /// origin, as the server reads it: rows from the removed first MCP-surface build
    /// carry a string there and fold as ordinary surfaces.
    public static func of(_ payload: JSONValue) -> SurfaceOrigin? {
        let origin = payload["origin"]
        if origin.object != nil, var decoded = origin.decoded(SurfaceOrigin.self) {
            decoded.tool = ConnectorWords.sanitizedName(decoded.tool)
            return decoded
        }
        return nil
    }
}

// MARK: - a connector surface's markdown

/// A connector surface's text: no images, and links only to absolute http,
/// https or mailto addresses. Applied to the parsed text the view is about to
/// draw, so it holds whatever assembled the string (a literal, a binding, a
/// `formatString` building `![](…)` from typed values): an image is never
/// fetched, a relative link never reaches the app's own router. What isn't
/// allowed is drawn as the text it was.
public enum ConnectorMarkdown {
    public static func restrict(_ blocks: [MarkdownBlock]) -> [MarkdownBlock] {
        blocks.map { block in
            switch block {
            case .paragraph(let inlines): return .paragraph(restrict(inlines))
            case .heading(let level, let inlines): return .heading(level: level, restrict(inlines))
            case .quote(let inner): return .quote(restrict(inner))
            case .list(let ordered, let start, let items):
                return .list(ordered: ordered, start: start, items: items.map { MarkdownListItem(checked: $0.checked, blocks: restrict($0.blocks)) })
            case .table(let header, let alignments, let rows):
                return .table(header: header.map(restrict), alignments: alignments, rows: rows.map { $0.map(restrict) })
            case .code, .rule: return block
            }
        }
    }

    public static func restrict(_ inlines: [MarkdownInline]) -> [MarkdownInline] {
        inlines.map { inline in
            switch inline {
            case .image(let alt, let source):
                return .text("![\(alt)](\(source))")
            case .link(let href, let children):
                guard allowed(href) else { return .text("[\(Markdown.plainText(children))](\(href))") }
                return .link(href: href, children: restrict(children))
            case .strong(let children): return .strong(restrict(children))
            case .emphasis(let children): return .emphasis(restrict(children))
            case .strike(let children): return .strike(restrict(children))
            case .text, .code, .lineBreak: return inline
            }
        }
    }

    public static func parse(_ text: String) -> [MarkdownBlock] { restrict(Markdown.parse(text)) }

    /// One run (a caption, a button's label): every paragraph's inlines, restricted.
    public static func inlines(_ text: String) -> [MarkdownInline] { restrict(Markdown.parseInline(text)) }

    public static func allowed(_ href: String) -> Bool {
        guard let url = URL(string: href.trimmingCharacters(in: .whitespaces)) else { return false }
        return SurfaceLinks.isAllowedFromConnector(url)
    }
}
