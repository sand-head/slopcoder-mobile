// Actions (protocol §"Defining actions", blueprint §D.3 "Event actions"):
// running a component's `action` when the user acts.
//
// An `event` resolves its `context` entries one at a time, in order, then its
// `userMessage`, and the surface emits one `action`; an entry that waits on the
// agent is waited for before the next is evaluated, and the first failure
// stops the action. A `functionCall` runs the function, here or on the
// agent, and emits nothing.

import Foundation

public final class A2UIActionRun {
    public enum State: Hashable, Sendable {
        case running
        /// Waiting on the agent.
        case waiting
        /// Done: the `action` body it dispatched, or nil for a function call.
        case finished(JSONValue?)
        case failed(A2UIError)
        /// The surface went away while it waited.
        case cancelled
    }

    public private(set) var state: State = .running
    /// What a `functionCall` action's function returned, once it has.
    public private(set) var result: JSONValue?
    public let onFinished = A2UIEventSource<State>()

    let surface: A2UISurfaceModel
    let runtime: A2UISurfaceRuntime?
    let sourceComponentId: String
    let scope: A2UIScope
    let userActivated: Bool
    let metadata: JSONValue?
    var now: @Sendable () -> Date = { Date() }
    var openURL: (@Sendable (URL) -> Bool)?

    private enum Step {
        case context(String, JSONValue)
        case userMessage(JSONValue)
        case call(JSONValue)
    }

    private var steps: [Step] = []
    private var stepIndex = 0
    private var calls = A2UIImperativeCalls()
    private var name = ""
    private var context = JSONObject()
    private var userMessage: String?
    private var isEvent = false

    init(surface: A2UISurfaceModel, runtime: A2UISurfaceRuntime?, sourceComponentId: String, scope: A2UIScope, userActivated: Bool, metadata: JSONValue?) {
        self.surface = surface
        self.runtime = runtime
        self.sourceComponentId = sourceComponentId
        self.scope = scope
        self.userActivated = userActivated
        self.metadata = metadata
    }

    private func fail(_ error: A2UIError) {
        calls.resume = nil
        var error = error
        if error.surfaceId == nil, error.functionCallId == nil { error.surfaceId = surface.id }
        state = .failed(error)
        surface.onError.emit(error)
        onFinished.emit(state)
    }

    func start(_ payload: JSONValue) {
        if let extensions = metadata?["extensions"].object, let bad = extensions.keys.first(where: { !A2UIIdentifier.isValid($0) }) {
            fail(A2UIError(.validation, "Action metadata extension key '\(bad)' must be a valid UAX #31 identifier."))
            return
        }
        var event = payload["event"]
        if event.isNull, payload.has("name"), !payload.has("functionCall") { event = payload } // the v0.9 shorthand
        if case .object(let body) = event {
            isEvent = true
            guard let name = body["name"]?.string, !name.isEmpty else {
                fail(A2UIError(.validation, "An event action needs a name.", code: "INVALID_ACTION"))
                return
            }
            self.name = name
            for (key, value) in body["context"]?.object?.entries ?? [] { steps.append(.context(key, value)) }
            if let message = body["userMessage"] { steps.append(.userMessage(message)) }
        } else if case .object = payload["functionCall"] {
            steps.append(.call(payload["functionCall"]))
        } else {
            fail(A2UIError(.validation, "An action is an event or a functionCall.", code: "INVALID_ACTION"))
            return
        }
        advance()
    }

    private func advance() {
        while stepIndex < steps.count {
            if surface.isDisposed {
                calls.resume = nil
                state = .cancelled
                onFinished.emit(state)
                return
            }
            let evaluator = A2UIEvaluator(
                surface: surface, kind: .action, userActivated: userActivated, agent: (runtime?.canReachAgent ?? false) ? runtime : nil
            )
            evaluator.now = now
            evaluator.openURL = openURL
            evaluator.imperative = calls
            let step = steps[stepIndex]
            let value: JSONValue
            switch step {
            case .context(_, let raw), .userMessage(let raw), .call(let raw): value = raw
            }
            let outcome = evaluator.evaluate(value, in: scope)
            if calls.cancelled {
                calls.resume = nil
                state = .cancelled
                onFinished.emit(state)
                return
            }
            if let failure = calls.failure {
                fail(failure)
                return
            }
            if var error = evaluator.errors.first {
                if case .context(let key, _) = step, error.kind == .expression, error.message.contains("reserved directive") {
                    error.message = "Action event context entry '\(key)' is invalid: \(error.message)"
                } else if case .userMessage = step, error.kind == .expression, error.message.contains("reserved directive") {
                    error.message = "Action event userMessage is invalid: \(error.message)"
                }
                fail(error)
                return
            }
            switch outcome {
            case .pending:
                state = .waiting
                // The waiting run keeps itself alive through its calls until
                // they settle; nothing else need hold it.
                calls.resume = { self.advance() }
                return
            case .failed:
                fail(A2UIError(.expression, "The action could not be resolved."))
                return
            case .value(let resolved):
                switch step {
                case .context(let key, _):
                    if let resolved { context[A2UIIdentifier.unescape(key)] = resolved }
                case .userMessage:
                    switch resolved {
                    case nil, .null?: userMessage = nil
                    case .string(let text)?: userMessage = text
                    default:
                        fail(A2UIError(.validation, "An action's userMessage must resolve to a string.", code: "INVALID_ACTION"))
                        return
                    }
                case .call:
                    result = resolved ?? .null
                }
            }
            stepIndex += 1
            calls.resume = nil
            calls = A2UIImperativeCalls()
        }
        if !isEvent {
            state = .finished(nil)
            onFinished.emit(state)
            return
        }
        var body: JSONObject = [
            "name": .string(name), "surfaceId": .string(surface.id), "sourceComponentId": .string(sourceComponentId),
            "timestamp": .string(A2UIActionRun.timestamp(now())), "context": .object(context),
        ]
        if let userMessage, !userMessage.isEmpty { body["userMessage"] = .string(userMessage) }
        if let metadata, metadata.object != nil { body["metadata"] = metadata }
        state = .finished(.object(body))
        surface.onAction.emit(.object(body))
        onFinished.emit(state)
    }

    /// ISO 8601 in UTC with milliseconds, as JavaScript's `toISOString`.
    public static func timestamp(_ date: Date) -> String {
        A2UIDateTime.fromEpoch((date.timeIntervalSince1970 * 1000).rounded(.down)).format("ISO")
    }
}

extension A2UINodeResolver {
    /// Runs the action at `property` of a node, now, in the node's scope.
    @discardableResult
    public func invoke(_ id: A2UINodeID, _ property: [String], metadata: JSONValue? = nil, userActivated: Bool = true) -> A2UIActionRun? {
        guard let node = node(id), let model = node.model else { return nil }
        var payload: JSONValue = .object(model.properties)
        for segment in property { payload = payload.array != nil ? payload[Int(segment) ?? -1] : payload[segment] }
        let run = A2UIActionRun(
            surface: surface, runtime: routes ? runtime : nil, sourceComponentId: node.componentId, scope: node.scope,
            userActivated: userActivated, metadata: metadata
        )
        run.now = now
        run.openURL = openURL
        run.start(payload)
        flush()
        return run
    }
}

public enum A2UIActions {
    /// Runs an action payload on a surface outside any node tree.
    @discardableResult
    public static func run(
        _ payload: JSONValue, on surface: A2UISurfaceModel, runtime: A2UISurfaceRuntime? = nil, sourceComponentId: String,
        scope: A2UIScope = .root, userActivated: Bool = true, metadata: JSONValue? = nil,
        now: @escaping @Sendable () -> Date = { Date() }, openURL: (@Sendable (URL) -> Bool)? = nil
    ) -> A2UIActionRun {
        let run = A2UIActionRun(
            surface: surface, runtime: runtime, sourceComponentId: sourceComponentId, scope: scope, userActivated: userActivated, metadata: metadata
        )
        run.now = now
        run.openURL = openURL
        run.start(payload)
        return run
    }
}
