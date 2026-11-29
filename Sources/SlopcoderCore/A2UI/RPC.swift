// The RPC layer (blueprint §D): the renderer's side of `callRendererFunction`
// and `callAgentFunction`, and each surface's agent function caller, which
// sends the calls the renderer cannot run (protocol §"Function Location
// Resolution & Fallback Routing").
//
// Nothing here waits. A call to the agent is a pending entry with a
// completion; an `agentFunctionResponse` settles it, and so do a timeout on
// the injected clock (`expire(now:)`), a surface's deletion and disposal.

import Foundation

public final class A2UIRpcHandler {
    public enum Result: Hashable, Sendable {
        case value(JSONValue)
        case error(code: String, message: String)
    }

    private struct Pending {
        var surfaceId: String
        var deadline: Date?
        var completion: (Result) -> Void
    }

    private var pending: [String: Pending] = [:]
    private var order: [String] = []
    private var counter = 0
    public private(set) var disposed = false

    /// Where outbound messages go; nil when there is no way to reach the agent.
    var send: ((JSONValue) -> Void)?
    public var now: @Sendable () -> Date = { Date() }
    public var defaultTimeout: TimeInterval = 30

    public var pendingCount: Int { pending.count }

    /// Whether anyone is listening for what `send` sends.
    var reachable: () -> Bool = { true }

    public var canReachAgent: Bool { send != nil && !disposed && reachable() }

    func newCallId() -> String {
        counter += 1
        return "a2ui-call-\(counter)"
    }

    /// Sends `callFunction` to the agent and calls `completion` once, when it
    /// is answered, times out, or is cancelled. Throws an RPC error when the
    /// call cannot be made.
    @discardableResult
    public func callAgentFunction(
        surfaceId: String, callFunction: JSONObject, functionCallId: String? = nil, timeout: TimeInterval? = nil,
        completion: @escaping (Result) -> Void
    ) throws -> String {
        guard !disposed else { throw A2UIError(.rpc, "The RPC handler is disposed.", code: A2UIRpcCode.disposed, surfaceId: surfaceId) }
        guard let send, reachable() else {
            throw A2UIError(.rpc, "There is no outbound listener to send the call to the agent.", code: A2UIRpcCode.noListener, surfaceId: surfaceId)
        }
        let id = functionCallId ?? newCallId()
        guard pending[id] == nil else {
            throw A2UIError(.rpc, "A call with functionCallId '\(id)' is already pending.", code: A2UIRpcCode.duplicate, functionCallId: id)
        }
        let limit = timeout ?? defaultTimeout
        pending[id] = Pending(surfaceId: surfaceId, deadline: limit > 0 ? now().addingTimeInterval(limit) : nil, completion: completion)
        order.append(id)
        send(["version": "1.0", "callAgentFunction": [
            "surfaceId": .string(surfaceId), "functionCallId": .string(id), "callFunction": .object(callFunction),
        ]])
        return id
    }

    private func settle(_ id: String, _ result: Result) {
        guard let entry = pending.removeValue(forKey: id) else { return }
        order.removeAll { $0 == id }
        entry.completion(result)
    }

    /// Settles the call an `agentFunctionResponse` answers. An answer to no
    /// pending call — unknown, late or repeated — is ignored; returns whether
    /// it settled one.
    @discardableResult
    public func handleAgentFunctionResponse(_ body: JSONObject) -> Bool {
        guard let id = body["functionCallId"]?.string, pending[id] != nil else { return false }
        if let error = body["error"]?.object {
            settle(id, .error(code: error["code"]?.string ?? A2UIRpcCode.executionError, message: error["message"]?.string ?? ""))
        } else {
            settle(id, .value(body["value"] ?? .null))
        }
        return true
    }

    /// Fails the surface's pending calls with `CANCELLED`.
    public func cancelSurfaceCalls(_ surfaceId: String) {
        for id in order where pending[id]?.surfaceId == surfaceId {
            settle(id, .error(code: A2UIRpcCode.cancelled, message: "The call was cancelled."))
        }
    }

    /// Times out every call whose deadline has passed at `now`.
    public func expire(now: Date) {
        for id in order {
            guard let deadline = pending[id]?.deadline, deadline <= now else { continue }
            settle(id, .error(code: A2UIRpcCode.timeout, message: "The agent did not answer in time."))
        }
    }

    /// Cancels every pending call; later calls fail with `DISPOSED`.
    public func dispose(reason: String? = nil) {
        guard !disposed else { return }
        disposed = true
        for id in order {
            settle(id, .error(code: A2UIRpcCode.cancelled, message: reason ?? "The RPC handler was disposed."))
        }
        send = nil
    }
}

/// A surface's agent function caller: shares and caches reactive calls,
/// sends imperative ones fresh, and tells its subscribers when a call
/// settles (blueprint §D.3 "Sharing and caching").
public final class A2UISurfaceRuntime: A2UIAgentCaller {
    public let surface: A2UISurfaceModel
    let rpc: A2UIRpcHandler
    /// Settled answers kept for reactive calls.
    public var cacheLimit = 256

    private enum Shared {
        case inFlight(String)
        case settled(JSONValue)
    }

    private var shared: [String: Shared] = [:]
    private var settledOrder: [String] = []
    private var disposed = false

    /// A reactive call settled: its key, and the error if it failed. A
    /// cancellation is not told.
    public let onSettled = A2UIEventSource<(key: String, error: A2UIError?)>()

    init(surface: A2UISurfaceModel, rpc: A2UIRpcHandler) {
        self.surface = surface
        self.rpc = rpc
    }

    var canReachAgent: Bool { !disposed && rpc.canReachAgent }

    func request(_ callFunction: JSONObject, key: String, imperative: A2UIImperativeCalls?, ordinal: Int, evaluator: A2UIEvaluator) -> A2UIOutcome {
        guard !disposed else { return .pending }
        if let imperative {
            if let result = imperative.results[ordinal] { return result }
            if imperative.sent[ordinal] != nil { return .pending }
            do {
                let id = try rpc.callAgentFunction(surfaceId: surface.id, callFunction: callFunction) { [weak self, weak imperative] result in
                    guard let self, let imperative else { return }
                    switch result {
                    case .value(let value):
                        imperative.results[ordinal] = .value(value)
                    case .error(let code, let message):
                        if code == A2UIRpcCode.cancelled {
                            imperative.cancelled = true
                        } else {
                            imperative.results[ordinal] = .failed
                            imperative.failure = A2UIError(
                                .expression, message.isEmpty ? "The agent function failed." : message, code: "EXPRESSION_ERROR",
                                functionCallId: imperative.sent[ordinal]
                            )
                        }
                    }
                    if !self.disposed || imperative.cancelled { imperative.resume?() }
                }
                imperative.sent[ordinal] = id
            } catch let error as A2UIError {
                evaluator.record(error)
                return .failed
            } catch {
                return .failed
            }
            return .pending
        }

        evaluator.noteAwaited(key)
        switch shared[key] {
        case .settled(let value)?:
            settledOrder.removeAll { $0 == key }
            settledOrder.append(key)
            return .value(value)
        case .inFlight?:
            return .pending
        case nil:
            break
        }
        do {
            var id = ""
            id = try rpc.callAgentFunction(surfaceId: surface.id, callFunction: callFunction) { [weak self] result in
                guard let self, !self.disposed else { return }
                guard case .inFlight(let current)? = self.shared[key], current == id else { return }
                switch result {
                case .value(let value):
                    self.shared[key] = .settled(value)
                    self.settledOrder.append(key)
                    while self.settledOrder.count > self.cacheLimit {
                        self.shared[self.settledOrder.removeFirst()] = nil
                    }
                    self.onSettled.emit((key, nil))
                case .error(let code, let message):
                    self.shared[key] = nil
                    guard code != A2UIRpcCode.cancelled else { return }
                    let error = A2UIError(
                        .expression, message.isEmpty ? "The agent function failed (\(code))." : message, code: "EXPRESSION_ERROR",
                        functionCallId: id
                    )
                    self.surface.onError.emit(error)
                    self.onSettled.emit((key, error))
                }
            }
            shared[key] = .inFlight(id)
        } catch let error as A2UIError {
            evaluator.record(error)
            return .failed
        } catch {
            return .failed
        }
        return .pending
    }

    /// The settled answer for exactly this call, if the surface holds one.
    public func cachedAnswer(_ key: String) -> JSONValue? {
        if case .settled(let value)? = shared[key] { return value }
        return nil
    }

    /// Forgets the shared calls and the cache; their answers, if they come,
    /// are not kept.
    func dispose() {
        disposed = true
        shared.removeAll()
        settledOrder.removeAll()
        onSettled.removeAll()
    }

    /// Calls that were cancelled while the surface lives are forgotten, so
    /// the next evaluation sends them again.
    func forgetInFlight() {
        shared = shared.filter { if case .settled = $0.value { return true } else { return false } }
    }
}

