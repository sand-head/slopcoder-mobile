// A session's A2UI surfaces (docs/a2ui.md in the slopcoder repo): one
// processor per surface, fed the session's `SurfaceMessages` in scrollback
// order, holding what the person has typed, and building the press the
// server will check.
//
// Where the state lives. The transcript fold is a value that refolds from
// scratch when an earlier page arrives; a processor is a class for one
// isolation domain. So the fold makes only a placeholder item per surface
// (its id and revision), and this book — owned by the session's store, on the
// main actor — owns the processors and is never refolded. Each surface
// remembers the last scrollback ordinal it applied, so feeding it the same
// events again, or a window that now reaches further back, changes nothing,
// and what was typed survives every refold. The store copies the resolved
// tree (a `Hashable, Sendable` value) into the item each time it publishes.

import Foundation

@MainActor
public final class SurfaceBook {
    /// The catalogs surfaces are drawn with.
    public let catalogs: [A2UICatalog]
    /// Bumped whenever anything a surface item shows changes.
    public private(set) var version = 0
    /// Opens a URL an `openUrl` action names, once the scheme is allowed.
    public var openURL: (@MainActor (URL) -> Void)?
    /// Opens a link on a connector's surface: http(s) only, shown with its
    /// host before the system browser opens it.
    public var openConnectorURL: (@MainActor (URL, SurfaceOrigin) -> Void)?
    /// The clock actions are stamped with.
    public var now: @Sendable () -> Date = { Date() }

    private final class Entry {
        var processor: A2UIMessageProcessor
        var revision = 0
        /// The last scrollback ordinal folded in; earlier ones are already part of it.
        var lastOrdinal = Int.min
        var status: SurfaceItem.Status = .ready
        /// Events that arrived while the surface's base was being fetched.
        var queued: [(ordinal: Int, revision: Int, messages: JSONValue)] = []
        /// The fetch may be tried again (it failed for want of a network).
        var retry = false
        var press = SurfacePress()
        var outbound: [JSONValue] = []
        /// The connector and tool that wrote it; nil for the agent's own.
        var origin: SurfaceOrigin?

        init(processor: A2UIMessageProcessor, origin: SurfaceOrigin?) {
            self.processor = processor
            self.origin = origin
        }
    }

    private var entries: [String: Entry] = [:]
    /// Problems the processors met, as renderer-to-agent `error` messages,
    /// waiting to be reported (see `takeErrors`).
    private var reports = SurfaceErrorReports()
    /// The ordinals already looked at: a contiguous range, grown at both ends.
    private var scanned: Range<Int>?

    public init(catalogs: [A2UICatalog] = A2UITranscriptCatalog.withBasic) {
        // One catalog per id, so a processor can always be made from them.
        var seen = Set<String>()
        self.catalogs = catalogs.filter { seen.insert($0.id).inserted }
    }

    /// A surface that began before the loaded window: its state is to be
    /// fetched as it stood before `before`, then the window replayed on top.
    public struct Fetch: Hashable, Sendable {
        public var surfaceId: String
        public var before: Int
    }

    // MARK: folding

    /// Folds in the `SurfaceMessages` among `events` (the whole window, in
    /// order) not looked at before. Returns the surfaces whose base must be
    /// fetched; hand each answer to `applyBase`.
    @discardableResult
    public func ingest(_ events: [AgentEventEnvelope]) -> [Fetch] {
        guard let first = events.first?.ordinal, let last = events.last?.ordinal else { return [] }
        var fetches: [Fetch] = []
        for envelope in events where envelope.kind == "SurfaceMessages" {
            if let scanned, scanned.contains(envelope.ordinal) { continue }
            if let fetch = fold(envelope, windowStart: first) { fetches.append(fetch) }
        }
        let lower = min(scanned?.lowerBound ?? first, first)
        let upper = max(scanned?.upperBound ?? last + 1, last + 1)
        scanned = lower..<upper
        for (surfaceId, entry) in entries where entry.retry && entry.status == .loading {
            entry.retry = false
            fetches.append(Fetch(surfaceId: surfaceId, before: entry.lastOrdinal == Int.min ? first : entry.lastOrdinal + 1))
        }
        return fetches
    }

    /// A connector's surface gets the basic catalog only: none of the
    /// transcript's own components (docs/connectors-page.md, "Surfaces from MCP").
    func catalogs(for origin: SurfaceOrigin?) -> [A2UICatalog] {
        origin == nil ? catalogs : catalogs.filter { $0.id == A2UIBasicCatalog.catalog.id }
    }

    private func makeProcessor(origin: SurfaceOrigin?) -> A2UIMessageProcessor? {
        // The server validated these strictly; the client applies them as they are.
        // Cannot throw: the catalogs' ids are distinct.
        guard let processor = try? A2UIMessageProcessor(catalogs: catalogs(for: origin)) else { return nil }
        processor.now = now
        // What the renderer hits — a failed expression, an integrity problem —
        // is the agent's to hear about, once per (surface, code, path).
        // Nothing is routed to the agent from here (the server answers every
        // agent function UNKNOWN_FUNCTION): such a call fails rather than waits.
        processor.rpc.reachable = { false }
        processor.onOutbound.subscribe { [weak self] message in
            if message.has("error") { self?.reports.add(message) }
        }
        if let origin {
            processor.openURL = { [weak self] url in
                guard SurfaceLinks.isAllowedFromConnector(url) else { return false }
                Task { @MainActor in self?.openConnectorURL?(url, origin) }
                return true
            }
            return processor
        }
        processor.openURL = { [weak self] url in
            guard SurfaceLinks.isAllowed(url) else { return false }
            Task { @MainActor in self?.openURL?(url) }
            return true
        }
        return processor
    }

    private func fold(_ envelope: AgentEventEnvelope, windowStart: Int) -> Fetch? {
        guard let payload = JSONValue.parse(envelope.payloadJson) else { return nil }
        let surfaceId = payload["surfaceId"].stringValue
        guard !surfaceId.isEmpty else { return nil }
        let revision = payload["revision"].int ?? 0
        let messages = JSONValue.parse(payload["messagesJson"].stringValue) ?? []

        if let entry = entries[surfaceId] {
            if envelope.ordinal <= entry.lastOrdinal { return nil }
            if entry.status == .loading {
                if !entry.queued.contains(where: { $0.ordinal == envelope.ordinal }) {
                    entry.queued.append((envelope.ordinal, revision, messages))
                    entry.queued.sort { $0.ordinal < $1.ordinal }
                }
                return nil
            }
            apply(entry, ordinal: envelope.ordinal, revision: revision, messages: messages)
            return nil
        }
        let origin = SurfaceOrigin.of(payload)
        guard let processor = makeProcessor(origin: origin) else { return nil }
        let entry = Entry(processor: processor, origin: origin)
        entries[surfaceId] = entry
        let creates = messages.arrayValue.contains { $0.has("createSurface") }
        if creates {
            apply(entry, ordinal: envelope.ordinal, revision: revision, messages: messages)
            return nil
        }
        // An update to a surface made before the window: fetch it as it stood
        // when the window begins, and hold this event until then.
        entry.status = .loading
        entry.lastOrdinal = windowStart - 1
        entry.queued = [(envelope.ordinal, revision, messages)]
        version += 1
        return Fetch(surfaceId: surfaceId, before: windowStart)
    }

    private func apply(_ entry: Entry, ordinal: Int, revision: Int, messages: JSONValue) {
        entry.processor.process(messages)
        entry.revision = revision
        entry.lastOrdinal = ordinal
        entry.status = revision == -1 ? .unavailable : .ready
        version += 1
    }

    /// The surface as the server says it stood before `before`, then what the
    /// window has for it. A nil snapshot (a server without the route, a session
    /// that is gone) leaves nothing to draw; `offline` lets it be fetched again.
    public func applyBase(_ fetch: Fetch, snapshot: SurfaceSnapshot?, offline: Bool = false) {
        guard let entry = entries[fetch.surfaceId], entry.status == .loading else { return }
        guard let snapshot else {
            if offline {
                entry.retry = true
            } else {
                entry.status = .unavailable
                entry.queued.removeAll()
                version += 1
            }
            return
        }
        // A base for an earlier start than asked for would replay too much; one
        // for a later start cannot be: both are refused as nothing.
        entry.lastOrdinal = fetch.before - 1
        if snapshot.exists {
            entry.processor.process(JSONValue.parse(snapshot.messagesJson) ?? [])
            entry.revision = snapshot.revision
        }
        entry.status = snapshot.exists ? .ready : .unavailable
        let queued = entry.queued
        entry.queued.removeAll()
        for event in queued where event.ordinal > entry.lastOrdinal {
            apply(entry, ordinal: event.ordinal, revision: event.revision, messages: event.messages)
        }
        version += 1
    }

    // MARK: what is drawn

    /// The surface as its item shows it.
    public func item(_ surfaceId: String, folded: SurfaceItem) -> SurfaceItem {
        guard let entry = entries[surfaceId] else { return folded }
        var item = folded
        item.origin = entry.origin ?? folded.origin
        item.revision = entry.revision
        item.status = entry.status
        item.press = entry.press
        if entry.status == .ready, let resolver = entry.processor.resolver(surfaceId) {
            item.tree = resolver.snapshot()
        } else {
            item.tree = nil
        }
        return item
    }

    public func revision(_ surfaceId: String) -> Int? { entries[surfaceId]?.revision }

    /// The surface's live tree, for writing and pressing.
    func resolver(_ surfaceId: String) -> A2UINodeResolver? {
        guard let entry = entries[surfaceId], entry.status == .ready else { return nil }
        return entry.processor.resolver(surfaceId)
    }

    /// The data model as it now stands, local input included.
    public func dataModel(_ surfaceId: String) -> JSONValue? {
        guard let entry = entries[surfaceId], entry.status == .ready else { return nil }
        return entry.processor.model.getSurface(surfaceId)?.dataModel.root
    }

    // MARK: what the person does

    /// Writes an input's value through its binding: the only local change a
    /// surface's data model ever gets, so the server can reproduce a press.
    @discardableResult
    public func write(_ surfaceId: String, node: A2UINodeID, _ value: JSONValue) -> A2UIChangeSet? {
        guard let resolver = resolver(surfaceId) else { return nil }
        guard let changes = try? resolver.write(node, ["value"], value) else { return nil }
        if !changes.isEmpty { version += 1 }
        return changes
    }

    /// What a press sends: the `action` envelope the dispatcher builds, the data
    /// model and the revision drawn.
    public struct Press: Hashable, Sendable {
        public var surfaceId: String
        public var request: SurfaceMessageRequest
    }

    /// Runs the action at `property` of a node. Nil when nothing is to be sent:
    /// a `functionCall` action (an `openUrl`) ran here, or the action failed,
    /// in which case the reason is the surface's notice.
    public func press(_ surfaceId: String, node: A2UINodeID, property: [String] = ["action"]) -> Press? {
        guard let entry = entries[surfaceId], entry.status == .ready, let resolver = resolver(surfaceId) else { return nil }
        var sent: [JSONValue] = []
        let subscription = entry.processor.onOutbound.subscribe { sent.append($0) }
        defer { subscription.unsubscribe() }
        guard let run = resolver.invoke(node, property, userActivated: true) else { return nil }
        if case .failed(let error) = run.state {
            entry.press = SurfacePress(notice: "This could not be sent: \(error.message)", failed: true)
            version += 1
            return nil
        }
        guard let action = sent.first(where: { $0.has("action") }),
              let model = entry.processor.model.getSurface(surfaceId)?.dataModel.root
        else { return nil }
        return Press(surfaceId: surfaceId, request: SurfaceMessageRequest(
            messageJson: action.serialized(), dataModelJson: model.serialized(), revision: entry.revision
        ))
    }

    /// Says where a surface's press stands.
    public func setPress(_ surfaceId: String, _ press: SurfacePress) {
        guard let entry = entries[surfaceId], entry.press != press else { return }
        entry.press = press
        version += 1
    }

    public func pressState(_ surfaceId: String) -> SurfacePress { entries[surfaceId]?.press ?? SurfacePress() }

    /// The error reports waiting to be sent, as `messageJson` texts, emptied.
    public func takeErrors() -> [String] { reports.take() }
    public var hasErrors: Bool { reports.hasPending }
}

/// Renderer errors on their way to the server: each (surface, code, path)
/// once, as the server de-duplicates them, and no more than a few per
/// surface and per session, so a broken surface cannot flood anything.
public struct SurfaceErrorReports: Sendable {
    public static let perSurface = 8
    public static let perSession = 32

    private var seen = Set<String>()
    private var bySurface: [String: Int] = [:]
    private var total = 0
    private var pending: [String] = []

    public init() {}

    public var hasPending: Bool { !pending.isEmpty }

    public mutating func add(_ message: JSONValue) {
        let error = message["error"]
        let surfaceId = error["surfaceId"].stringValue
        guard !surfaceId.isEmpty else { return }
        let key = [surfaceId, error["code"].stringValue, error["path"].stringValue].joined(separator: "\u{1}")
        guard total < Self.perSession, bySurface[surfaceId, default: 0] < Self.perSurface, seen.insert(key).inserted else { return }
        bySurface[surfaceId, default: 0] += 1
        total += 1
        pending.append(message.serialized())
    }

    public mutating func take() -> [String] {
        defer { pending.removeAll() }
        return pending
    }
}

/// A press the server held (`queued`) until the running turn ends. The server
/// says nothing more about it (docs/a2ui.md, "Lifetime"): it was delivered if
/// and only if a `SurfaceActionReceived` for it — same surface, component and
/// context, neither steered nor answering a wait — appears after it; if the
/// session goes idle with no such event, it was not.
public struct QueuedPress: Hashable, Sendable {
    public var surfaceId: String
    public var componentId: String
    public var context: JSONValue
    /// The scrollback's next ordinal when the press was answered: the event, if any, comes at or after it.
    public var from: Int

    public init(surfaceId: String, componentId: String, context: JSONValue, from: Int) {
        self.surfaceId = surfaceId
        self.componentId = componentId
        self.context = context
        self.from = from
    }

    /// Each held press, in the order pressed, matched to its own event; two
    /// held in one turn start two turns, matched by what they carry, not by timing.
    public static func settle(_ queued: [QueuedPress], items: [Item], running: Bool) -> (delivered: [QueuedPress], undelivered: [QueuedPress], waiting: [QueuedPress]) {
        var used = Set<Int>()
        var delivered: [QueuedPress] = [], undelivered: [QueuedPress] = [], waiting: [QueuedPress] = []
        for press in queued {
            let match = items.firstIndex { item in
                guard !used.contains(item.ordinal), item.ordinal >= press.from, case .surfaceAction(let action) = item.body else { return false }
                return !action.steered && !action.answeredWait && action.surfaceId == press.surfaceId
                    && action.sourceComponentId == press.componentId && (action.context ?? [:]) == press.context
            }
            if let match {
                used.insert(items[match].ordinal)
                delivered.append(press)
            } else if running {
                waiting.append(press)
            } else {
                undelivered.append(press)
            }
        }
        return (delivered, undelivered, waiting)
    }
}

/// The links a surface may open: the server's markdown allow-list
/// (`SafeLinks.IsAllowed`) without relative links, which mean nothing here.
public enum SurfaceLinks {
    /// A connector's link: an absolute http(s) URL with a host, or mailto; nothing else.
    public static func isAllowedFromConnector(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "http", "https": return url.host?.isEmpty == false
        case "mailto": return !url.absoluteString.dropFirst("mailto:".count).isEmpty
        default: return false
        }
    }

    /// Where a connector's link goes, shown before it opens: the host, or a mail address.
    public static func host(_ url: URL) -> String {
        if url.scheme?.lowercased() == "mailto" {
            return String(url.absoluteString.dropFirst("mailto:".count).prefix { $0 != "?" }).removingPercentEncoding ?? url.absoluteString
        }
        return url.host?.lowercased() ?? url.absoluteString
    }

    public static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        switch scheme {
        case "http", "https": return url.host?.isEmpty == false
        case "mailto": return true
        default: return false
        }
    }
}

/// A press's answer, in words a person understands.
public enum SurfacePressWords {
    public static func notice(_ result: SurfaceMessageResult) -> SurfacePress {
        if result.accepted {
            switch result.delivery {
            case "answered-wait": return SurfacePress(notice: "Sent. The agent was waiting for this.")
            case "steered": return SurfacePress(notice: "Sent to the turn that is running.")
            case "queued": return SurfacePress(notice: "Queued: it goes to the agent when the current turn ends.")
            case "started": return SurfacePress(notice: "Sent. The agent is on it.")
            default: return SurfacePress(notice: "Sent.")
            }
        }
        switch result.code {
        case "STALE_SURFACE":
            return SurfacePress(notice: "This changed since you saw it. Look it over and press again.", failed: true)
        case "SURFACE_CLOSED":
            return SurfacePress(notice: "This can no longer be used: it was removed, or the session is archived.", failed: true)
        case "BUSY":
            return SurfacePress(notice: "The session is between turns. Press again in a moment.", failed: true)
        case "NOT_STARTED":
            return SurfacePress(
                notice: "Not sent: the session could not start a turn for it (often no usable model or connection). The transcript says why; fix that and press again.",
                failed: true
            )
        default:
            let why = result.error.flatMap { $0.isEmpty ? nil : $0 } ?? result.code ?? "no reason given"
            return SurfacePress(notice: "The server did not take this press: \(why)", failed: true)
        }
    }

    public static let offline = SurfacePress(notice: "Not sent: the server could not be reached. Press again when you are back online.", failed: true)
    public static let unsupported = SurfacePress(notice: "Not sent: this server does not take presses.", failed: true)
    public static let notDelivered = SurfacePress(notice: "Not delivered: the session stopped before it reached the agent. Press again.", failed: true)
    public static let delivered = SurfacePress(notice: "Delivered: it started the next turn.")
}
