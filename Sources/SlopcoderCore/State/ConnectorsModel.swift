// The Connectors page's data and work (docs/connectors-page.md): the list
// and directory (`ConnectorsModel`), one connector (`ConnectorDetailModel`)
// and a session's switches (`SessionConnectorsModel`). Words and rules are
// `ConnectorWords`; sign-in is `ConnectorOAuthFlow`.
//
// An older server answers 404 on `connectors` and `connectors/directory`:
// `ConnectorsModel.support` becomes `.legacy`, and the screens fall back to
// the old Connections, MCP servers and Channels pages.

import Foundation
import Observation

/// Whether this server has the Connectors page.
public enum ConnectorSupport: Equatable, Sendable {
    /// Not asked yet, or the asking failed: show what was shown before.
    case unknown
    case connectors
    /// `connectors` answered 404: an older server.
    case legacy
}

@MainActor
@Observable
public final class ConnectorsModel {
    public private(set) var support: ConnectorSupport = .unknown
    public private(set) var connectors: [ConnectorSummary] = []
    public private(set) var directory: [ConnectorDirectoryEntry] = []
    public private(set) var loaded = false
    public private(set) var loading = false
    /// Why the last read or write failed.
    public private(set) var error: String?
    /// What the last write did, said once.
    public var notice: String?

    @ObservationIgnored private let seam: @MainActor () -> Seam?
    @ObservationIgnored private let feedback: Feedback

    public init(seam: @escaping @MainActor () -> Seam?, feedback: Feedback = .silent) {
        self.seam = seam
        self.feedback = feedback
    }

    public var attention: [ConnectorAttentionRow] { ConnectorWords.needsAttention(connectors) }
    public var groups: [ConnectorDirectoryGroup] { ConnectorWords.directoryGroups(directory) }

    /// Reads the list and the directory. A 404 on the list is an older server.
    public func load() async {
        guard let seam = seam() else { return }
        loading = true
        defer { loading = false }
        do {
            async let list = seam.connectorList()
            async let entries = seam.connectorDirectory()
            let (read, catalog) = try await (list, entries)
            guard let read else {
                support = .legacy
                loaded = true
                return
            }
            support = .connectors
            connectors = read
            directory = catalog ?? []
            error = nil
        } catch {
            self.error = "Couldn't load connectors. Pull to try again."
        }
        loaded = true
    }

    public func connector(_ id: String) -> ConnectorSummary? { connectors.first { $0.id == id } }

    /// "Available to sessions": the connector's `enabled`.
    public func setEnabled(_ id: String, _ on: Bool) async {
        guard let seam = seam(), let index = connectors.firstIndex(where: { $0.id == id }) else { return }
        let was = connectors[index].enabled
        connectors[index].enabled = on
        feedback.select()
        do {
            if let why = try await seam.patchConnector(id, PatchConnectorRequest(enabled: on)) {
                restore(id) { $0.enabled = was }
                fail(why)
                return
            }
            await load()
        } catch {
            restore(id) { $0.enabled = was }
            fail(connectorProblem(error, "Couldn't reach the server. Nothing changed."))
        }
    }

    public func disconnect(_ id: String) async -> Bool {
        guard let seam = seam() else { return false }
        do {
            _ = try await seam.deleteConnector(id)
            connectors.removeAll { $0.id == id }
            feedback.confirm()
            await load()
            return true
        } catch {
            fail(connectorProblem(error, "Couldn't reach the server. Nothing was disconnected."))
            return false
        }
    }

    /// Adds one with the form's fields. `signInRequired` (an MCP server that
    /// wants OAuth) comes back for the caller to start the browser sign-in.
    public func create(_ request: CreateConnectorRequest) async -> CreateConnectorResult {
        guard let seam = seam() else { return CreateConnectorResult(error: "You're signed out.") }
        do {
            let result = try await seam.createConnector(request)
            if let why = result.error, !why.isEmpty {
                feedback.error()
                return result
            }
            if !result.signInRequired {
                feedback.success()
                notice = "Connected."
                await load()
            }
            return result
        } catch {
            feedback.error()
            return CreateConnectorResult(error: connectorProblem(error, "Couldn't reach the server. Nothing was added."))
        }
    }

    /// After a sign-in finished: read the list again and say so.
    /// Adds a published connector: the admin's URL and secrets, so only its id.
    /// `signInRequired` in the answer means start the sign-in with the same `publishedId`.
    public func connectPublished(_ entry: ConnectorDirectoryEntry) async -> CreateConnectorResult {
        await create(CreateConnectorRequest(definitionKey: "mcp", publishedId: entry.publishedId))
    }

    public func signedIn(_ accountName: String?) async {
        notice = accountName.map { "Connected \($0)." } ?? "Connected."
        await load()
    }

    private func restore(_ id: String, _ change: (inout ConnectorSummary) -> Void) {
        guard let index = connectors.firstIndex(where: { $0.id == id }) else { return }
        change(&connectors[index])
    }

    private func fail(_ why: String) {
        feedback.error()
        error = why
    }

    // MARK: sign-in targets

    /// The `oauth/start` body for adding from a directory entry. `channel` and
    /// `appChallenge` are the flow's to fill.
    public nonisolated static func target(
        _ entry: ConnectorDirectoryEntry, instance: String? = nil, mcpUrl: String? = nil, handle: String? = nil,
        allowPrivateNetwork: Bool = false
    ) -> StartConnectorOAuthRequest {
        let typed = instance?.jsTrim ?? ""
        let base = typed.isEmpty ? entry.signIn.defaultInstance : typed
        let registration = entry.signIn.instances.first { sameInstance($0.baseUrl, base) }?.clientRegistrationId
        return StartConnectorOAuthRequest(
            definitionKey: entry.key, channel: .app, clientRegistrationId: registration,
            instance: entry.family == .mcp ? nil : (typed.isEmpty ? nil : typed),
            mcpUrl: entry.family == .mcp && entry.publishedId == nil ? mcpUrl?.jsTrim : nil,
            handle: handle?.jsTrim.isEmpty == false ? handle?.jsTrim : nil,
            publishedId: entry.publishedId,
            allowPrivateNetwork: allowPrivateNetwork
        )
    }

    /// The body for reconnecting an existing connector.
    public nonisolated static func reconnectTarget(_ connector: ConnectorSummary) -> StartConnectorOAuthRequest {
        StartConnectorOAuthRequest(definitionKey: connector.definitionKey, channel: .app, connectorId: connector.id)
    }

    nonisolated static func sameInstance(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        return trimTrailingSlashes(a.jsTrim).lowercased() == trimTrailingSlashes(b.jsTrim).lowercased()
    }
}

// MARK: - one connector

@MainActor
@Observable
public final class ConnectorDetailModel {
    public let connectorId: String
    public private(set) var detail: ConnectorDetail?
    public private(set) var loaded = false
    /// Gone, or not the caller's.
    public private(set) var gone = false
    public private(set) var busy = false
    public private(set) var error: String?
    public var notice: String?
    /// The last test's answer, shown in place of the health line until reload.
    public private(set) var tested: ConnectorTestResult?

    @ObservationIgnored private let seam: @MainActor () -> Seam?
    @ObservationIgnored private let feedback: Feedback

    public init(connectorId: String, seam: @escaping @MainActor () -> Seam?, feedback: Feedback = .silent) {
        self.connectorId = connectorId
        self.seam = seam
        self.feedback = feedback
    }

    public var summary: ConnectorSummary? { detail?.connector }
    public var tools: [ConnectorTool] { ConnectorWords.orderedTools(detail?.tools ?? []) }
    public var health: ConnectorHealth? { tested?.health ?? detail?.connector.health }

    public func load() async {
        guard let seam = seam() else { return }
        do {
            if let read = try await seam.connector(connectorId) {
                detail = read
                gone = false
                error = nil
            } else {
                gone = true
            }
        } catch {
            self.error = "Couldn't load this connector."
        }
        loaded = true
    }

    /// Runs one write, then reads the connector again. True when it landed.
    @discardableResult
    private func write(_ note: String? = nil, _ body: (Seam) async throws -> String?) async -> Bool {
        guard let seam = seam(), !busy else { return false }
        busy = true
        defer { busy = false }
        do {
            if let why = try await body(seam), !why.isEmpty {
                feedback.error()
                error = why
                return false
            }
        } catch {
            feedback.error()
            self.error = connectorProblem(error, "Couldn't reach the server. Nothing changed.")
            return false
        }
        error = nil
        notice = note
        feedback.confirm()
        await load()
        return true
    }

    public func rename(_ name: String) async -> Bool {
        let trimmed = name.jsTrim
        guard !trimmed.isEmpty else {
            error = "Give it a name."
            return false
        }
        return await write("Renamed.") { try await $0.updateConnector(self.connectorId, UpdateConnectorRequest(displayName: trimmed)) }
    }

    /// Replaces the secret (token, app password, channel secret, MCP secrets).
    public func update(_ request: UpdateConnectorRequest) async -> Bool {
        await write("Saved.") { try await $0.updateConnector(self.connectorId, request) }
    }

    public func setEnabled(_ on: Bool) async {
        await write { try await $0.patchConnector(self.connectorId, PatchConnectorRequest(enabled: on)) }
    }

    public func setOnByDefault(_ on: Bool) async {
        await write { try await $0.patchConnector(self.connectorId, PatchConnectorRequest(onByDefault: on)) }
    }

    public func setShowSurfaces(_ on: Bool) async {
        await write { try await $0.patchConnector(self.connectorId, PatchConnectorRequest(showSurfaces: on)) }
    }

    public func setPermission(_ tool: ConnectorTool, _ permission: ConnectorToolPermission) async {
        guard ConnectorWords.canSetPermission(tool), permission.isKnown, permission != tool.permission else { return }
        await write { try await $0.updateConnectorTool(self.connectorId, tool: tool.name, UpdateConnectorToolRequest(permission: permission)) }
    }

    /// Read, write, or `server` to drop the owner's word.
    public func setKind(_ tool: ConnectorTool, _ kind: ConnectorToolKind) async {
        guard ConnectorWords.canSetKind(tool), kind.isKnown else { return }
        await write { try await $0.updateConnectorTool(self.connectorId, tool: tool.name, UpdateConnectorToolRequest(kind: kind)) }
    }

    /// The `reviewTools` action: the new tools seen, nothing about them changed.
    public func markToolsReviewed() async {
        guard detail?.tools.contains(where: \.new) == true else { return }
        await write("Marked as reviewed.") { try await $0.markConnectorToolsReviewed(self.connectorId) }
    }

    /// The admin's suggestion, applied as the person's own choice.
    public func applySuggestedPreset() async {
        guard let preset = detail?.suggestedPreset, preset.isKnown else { return }
        await applyPreset(preset)
    }

    /// Dropped without applying it: no tool changes.
    public func dismissSuggestedPreset() async {
        guard detail?.suggestedPreset != nil else { return }
        await write("Suggestion dismissed.") { try await $0.patchConnector(self.connectorId, PatchConnectorRequest(dismissSuggestedPreset: true)) }
    }

    public func applyPreset(_ preset: ConnectorToolPreset) async {
        await write("\(ConnectorWords.presetTitle(preset)) applied.") { try await $0.applyConnectorPreset(self.connectorId, preset) }
    }

    public func pair(_ code: String) async -> Bool {
        let trimmed = code.jsTrim
        guard !trimmed.isEmpty else { return false }
        return await write("Paired.") { try await $0.pairConnector(self.connectorId, code: trimmed) }
    }

    public func unpair(_ peerId: String) async {
        await write("Unpaired.") { try await $0.unpairConnector(self.connectorId, peerId: peerId) }
    }

    public func test() async {
        guard let seam = seam(), !busy else { return }
        busy = true
        defer { busy = false }
        do {
            guard let result = try await seam.testConnector(connectorId) else {
                gone = true
                return
            }
            tested = result
            error = nil
            ConnectorWords.tone(result.health.severity) == .error ? feedback.error() : feedback.success()
        } catch {
            feedback.error()
            self.error = connectorProblem(error, "Couldn't reach the server to test it.")
        }
    }

    public func disconnect() async -> Bool {
        guard let seam = seam() else { return false }
        do {
            _ = try await seam.deleteConnector(connectorId)
            feedback.confirm()
            gone = true
            return true
        } catch {
            feedback.error()
            self.error = connectorProblem(error, "Couldn't reach the server. Nothing was disconnected.")
            return false
        }
    }
}

// MARK: - a session's switches

@MainActor
@Observable
public final class SessionConnectorsModel {
    public let sessionId: String
    /// Nil until read, and nil for good from a server without the switches (404).
    public private(set) var state: SessionConnectors?
    public private(set) var loaded = false
    /// The tools of each connector whose list was opened.
    public private(set) var tools: [String: [ConnectorTool]] = [:]
    public private(set) var busy = false
    public private(set) var error: String?
    public private(set) var refreshing = false

    @ObservationIgnored private let seam: @MainActor () -> Seam?
    @ObservationIgnored private let feedback: Feedback

    public init(sessionId: String, seam: @escaping @MainActor () -> Seam?, feedback: Feedback = .silent) {
        self.sessionId = sessionId
        self.seam = seam
        self.feedback = feedback
    }

    /// Rows with a switch: a connector whose `sessionSwitch` this build knows to be `tools`.
    public var rows: [SessionConnector] { state?.connectors.filter { $0.sessionSwitch.offersSwitch } ?? [] }
    /// Rows with no switch here (`none`, or a value this build doesn't know): shown,
    /// read-only. A sub-session's are all of these: the state of the session that
    /// started it, changed there.
    public var fixedRows: [SessionConnector] { state?.connectors.filter { !$0.sessionSwitch.offersSwitch } ?? [] }
    /// Every row is fixed: nothing here can be switched (a sub-session).
    public var readOnly: Bool { rows.isEmpty && !fixedRows.isEmpty }
    public var warning: String? { state.flatMap(ConnectorWords.toolsWarning) }
    public var needsRefresh: Bool { state.map(ConnectorWords.needsRefresh) ?? false }
    /// Whether to draw the section at all.
    public var shown: Bool { state != nil }

    public func load() async {
        guard let seam = seam() else { return }
        state = (try? await seam.sessionConnectors(sessionId)) ?? state
        loaded = true
    }

    /// The connector's tools, for its expandable list (MCP only).
    public func loadTools(_ connectorId: String) async {
        guard tools[connectorId] == nil, let seam = seam() else { return }
        if let detail = try? await seam.connector(connectorId) {
            tools[connectorId] = detail.tools.filter { !$0.removed }
        }
    }

    public func row(_ connectorId: String) -> SessionConnector? { state?.connectors.first { $0.connectorId == connectorId } }

    public func setOn(_ connectorId: String, _ on: Bool) async {
        await change(connectorId, UpdateSessionConnectorRequest(on: on)) { $0.on = on }
    }

    public func setTool(_ connectorId: String, tool: String, on: Bool) async {
        guard let row = row(connectorId) else { return }
        var off = row.toolsOff.filter { $0 != tool }
        if !on { off.append(tool) }
        await change(connectorId, UpdateSessionConnectorRequest(toolsOff: off)) { $0.toolsOff = off }
    }

    /// Every tool of the connector back on (`toolsOff: []`).
    public func allToolsOn(_ connectorId: String) async {
        await change(connectorId, UpdateSessionConnectorRequest(toolsOff: [])) { $0.toolsOff = [] }
    }

    private func change(_ connectorId: String, _ body: UpdateSessionConnectorRequest, _ local: (inout SessionConnector) -> Void) async {
        guard let seam = seam(), let index = state?.connectors.firstIndex(where: { $0.connectorId == connectorId }) else { return }
        let before = state
        local(&state!.connectors[index])
        feedback.select()
        busy = true
        defer { busy = false }
        do {
            if let why = try await seam.updateSessionConnector(sessionId, connector: connectorId, body), !why.isEmpty {
                state = before
                feedback.error()
                error = why
                return
            }
            error = nil
            await load()
        } catch {
            state = before
            feedback.error()
            self.error = connectorProblem(error, "Couldn't reach the server. Nothing changed.")
        }
    }

    /// Refresh tools: `/refresh`, which re-pins the tool list (and re-caches the conversation).
    public func refreshTools() async {
        guard let seam = seam(), !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            _ = try await seam.runSlashCommand(sessionId, input: "/refresh")
            feedback.confirm()
            await load()
        } catch {
            feedback.error()
            self.error = "Couldn't reach the server to refresh tools."
        }
    }
}

/// What a failed connector write says: the server's own sentence when the
/// refusal came as an error status with one (a sub-session's switch, say), else ours.
func connectorProblem(_ error: Error, _ fallback: String) -> String {
    if let seam = error as? SeamError, seam.fromServer, !seam.message.isEmpty { return seam.message }
    return fallback
}
