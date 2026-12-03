// The Connectors routes (`IConnectorsApi`, docs/connectors-page.md "Routes").
//
// A server from before the page answers 404 on every `connectors/*` route.
// The two list reads return nil for that, and that nil is how the app tells
// an older server: `ConnectorsModel` falls back to the old Connections, MCP
// servers and Channels screens, whose routes (`git/connections*`,
// `git/kinds`, `git/tangled`, `channels*`, `mcp*`) stay on the server for two
// app releases after the page ships.

import Foundation

extension Seam {
    static let connectorGone = "That connector is gone."
    static let noConnectors = "This server can't add connectors here. Update slopcoder to use the Connectors page."

    private static func connectorPath(_ id: String) -> String {
        "api/seam/connectors/\(encodeURIComponent(id))"
    }

    /// Entry by entry, so one this build can't read costs only itself.
    private func list<T: Decodable>(_ type: T.Type, _ path: String) async throws -> [T]? {
        let (status, value) = try await request([JSONValue].self, "GET", path)
        if status == 404 { return nil }
        return (value ?? []).compactMap { entry in
            guard case .object = entry else { return nil }
            return entry.decoded(T.self)
        }
    }

    /// What can be added here, or nil from a server without the page (404).
    public func connectorDirectory() async throws -> [ConnectorDirectoryEntry]? {
        try await list(ConnectorDirectoryEntry.self, "api/seam/connectors/directory")
    }

    /// The caller's connectors, or nil from a server without the page (404).
    public func connectorList() async throws -> [ConnectorSummary]? {
        try await list(ConnectorSummary.self, "api/seam/connectors")
    }

    /// One connector, or nil when it is gone or not the caller's.
    public func connector(_ id: String) async throws -> ConnectorDetail? {
        try await get(ConnectorDetail.self, Self.connectorPath(id))
    }

    public func createConnector(_ body: CreateConnectorRequest) async throws -> CreateConnectorResult {
        let (status, value) = try await request(CreateConnectorResult.self, "POST", "api/seam/connectors", body: encode(body))
        if status == 404 { return CreateConnectorResult(error: Seam.noConnectors) }
        return value ?? CreateConnectorResult(error: Seam.unanswered)
    }

    private func write<B: Encodable>(_ method: String, _ path: String, _ body: B, gone: String = Seam.connectorGone) async throws -> String? {
        let (status, value) = try await request(ConnectorWriteResult.self, method, path, body: encode(body))
        if status == 404 { return gone }
        return value?.error
    }

    /// Nil when it worked, else the sentence to show.
    public func updateConnector(_ id: String, _ body: UpdateConnectorRequest) async throws -> String? {
        try await write("PUT", Self.connectorPath(id), body)
    }

    public func patchConnector(_ id: String, _ body: PatchConnectorRequest) async throws -> String? {
        try await write("PATCH", Self.connectorPath(id), body)
    }

    /// True when it was deleted; false when it was already gone.
    public func deleteConnector(_ id: String) async throws -> Bool {
        try await requestRaw("DELETE", Self.connectorPath(id)).status != 404
    }

    /// Its health now (or, within five minutes of the last test, the last answer); nil when gone.
    public func testConnector(_ id: String) async throws -> ConnectorTestResult? {
        try await send(ConnectorTestResult.self, "POST", "\(Self.connectorPath(id))/test", [String: String]())
    }

    public func updateConnectorTool(_ id: String, tool: String, _ body: UpdateConnectorToolRequest) async throws -> String? {
        try await write("PATCH", "\(Self.connectorPath(id))/tools/\(encodeURIComponent(tool))", body)
    }

    /// Clears every "new" badge on the connector (`tools/reviewed`, no body); changes no permission.
    public func markConnectorToolsReviewed(_ id: String) async throws -> String? {
        let (status, value) = try await request(ConnectorWriteResult.self, "POST", "\(Self.connectorPath(id))/tools/reviewed")
        if status == 404 { return Seam.connectorGone }
        return value?.error
    }

    public func applyConnectorPreset(_ id: String, _ preset: ConnectorToolPreset) async throws -> String? {
        try await write("POST", "\(Self.connectorPath(id))/tools/preset", ApplyConnectorPresetRequest(preset: preset))
    }

    public func pairConnector(_ id: String, code: String) async throws -> String? {
        try await write("POST", "\(Self.connectorPath(id))/pair", ["code": code])
    }

    public func unpairConnector(_ id: String, peerId: String) async throws -> String? {
        try await write("POST", "\(Self.connectorPath(id))/unpair", ["peerId": peerId])
    }

    // MARK: sign-in

    /// Starts a browser sign-in. Nil from a server without the route (404):
    /// the caller shows the old "open the web page" hint instead.
    public func startConnectorOAuth(_ body: StartConnectorOAuthRequest) async throws -> StartConnectorOAuthResult? {
        let (status, value) = try await request(
            StartConnectorOAuthResult.self, "POST", "api/seam/connectors/oauth/start", body: encode(body)
        )
        if status == 404 { return nil }
        return value ?? StartConnectorOAuthResult(message: Seam.unanswered)
    }

    /// Finishes an app flow with the verifier, which is only ever in this body.
    public func completeConnectorOAuth(_ body: CompleteConnectorOAuthRequest) async throws -> CompleteConnectorOAuthResult {
        let (status, value) = try await request(
            CompleteConnectorOAuthResult.self, "POST", "api/seam/connectors/oauth/complete", body: encode(body)
        )
        if status == 404 { return CompleteConnectorOAuthResult(error: .unknownFlow) }
        return value ?? CompleteConnectorOAuthResult(message: Seam.unanswered)
    }

    /// Where a flow stands; nil when there is no such flow (or it isn't the caller's).
    public func connectorOAuthStatus(_ flowId: String) async throws -> ConnectorOAuthStatus? {
        try await get(ConnectorOAuthStatus.self, "api/seam/connectors/oauth/\(encodeURIComponent(flowId))")
    }

    // MARK: sessions and routines

    /// A session's connector switches, or nil from a server without them (404),
    /// which is also what a session that isn't the caller's answers.
    public func sessionConnectors(_ sessionId: String) async throws -> SessionConnectors? {
        try await get(SessionConnectors.self, "api/seam/sessions/\(encodeURIComponent(sessionId))/connectors")
    }

    public func updateSessionConnector(
        _ sessionId: String, connector: String, _ body: UpdateSessionConnectorRequest
    ) async throws -> String? {
        try await write(
            "PATCH", "api/seam/sessions/\(encodeURIComponent(sessionId))/connectors/\(encodeURIComponent(connector))", body,
            gone: "That session or connector is gone."
        )
    }

    /// The saved routine's grants as the pre-run check sees them; nil when not
    /// the caller's or from a server without grants.
    public func routineConnectorCheck(_ automationId: String) async throws -> RoutineConnectorCheck? {
        try await get(RoutineConnectorCheck.self, "api/seam/automations/\(encodeURIComponent(automationId))/connector-check")
    }

    /// A draft's grants, checked before saving; nil from a server without grants (404).
    public func checkConnectorGrants(_ grants: [RoutineConnectorGrant]) async throws -> RoutineConnectorCheck? {
        try await send(
            RoutineConnectorCheck.self, "POST", "api/seam/automations/connector-check", RoutineConnectorCheckRequest(grants: grants)
        )
    }
}
