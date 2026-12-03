// The composer's content routes (`IContentApi`, docs/content.md "Server
// interfaces"): suggest for the `@` menu, resolve for a chip's details.
//
// A server from before phase 7 answers 404 on both. For suggest that means no
// content rows and no error (`nil`); the composer stops asking for that
// session. For resolve it is `.gone`.

import Foundation

extension Seam {
    static let contentRefused = "This server couldn't look that mention up."

    private static func contentPath(_ sessionId: String, _ route: String) -> String {
        "api/seam/sessions/\(encodeURIComponent(sessionId))/content/\(route)"
    }

    /// Suggestions for what follows `@` (empty: connectors only). Nil from a
    /// server without the route, or for a session that isn't the caller's (404).
    public func contentSuggestions(
        _ sessionId: String, query: String, limit: Int = ContentLimits.maxSuggestions
    ) async throws -> ContentSuggestions? {
        let path = "\(Self.contentPath(sessionId, "suggest"))?q=\(encodeURIComponent(query))&limit=\(limit)"
        let (status, value) = try await request(ContentSuggestions.self, "GET", path)
        if status == 404 { return nil }
        return value ?? ContentSuggestions()
    }

    /// One ref as the session sees it now.
    public func resolveContent(_ sessionId: String, ref: String) async throws -> ContentResolution {
        let (status, data) = try await requestRaw(
            "POST", Self.contentPath(sessionId, "resolve"), body: encode(ResolveContentRequest(ref: ref)), answering: [400]
        )
        if status == 404 { return .gone }
        if status == 400 {
            // The server's own sentence when it sends one, as given.
            let sentence = data.flatMap { JSONValue.parse(String(decoding: $0, as: UTF8.self)) }?["error"].string
            return .refused(sentence.map { ContentWords.plain($0, cap: 300) }.flatMap { $0.isEmpty ? nil : $0 } ?? Self.contentRefused)
        }
        guard let data, let view = try? Wire.decode(ContentItemView.self, from: data) else { return .refused(Seam.unanswered) }
        return .item(view)
    }
}
