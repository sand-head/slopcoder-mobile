// The rpc_functions suite: callRendererFunction answered with a
// rendererFunctionResponse, callAgentFunction correlated, timed out,
// cancelled and disposed, and agent-function routing seen from a bound
// component or an action. Catalogs and mock functions are built as upstream's
// Python harness builds them.

import Foundation
import Testing
@testable import SlopcoderCore

@Suite struct A2UIRpcConformanceTests {
    @Test func rpcFunctions() throws {
        let run = SuiteRun("rpc_functions")
        for testCase in try A2UIFixtures.suite("rpc_functions") {
            let name = testCase["name"].stringValue
            let rpc: RpcCase
            do {
                rpc = try RpcCase(testCase)
            } catch let error as A2UIError where error.kind == .catalog && error.message.contains("requiresUserActivation") {
                run.skip(name, "declares a function with requiresUserActivation and allowedCallers other than rendererOnly, which the catalog schema forbids; the catalog does not load")
                continue
            }
            run.run(testCase) { try rpc.run() }
        }
        run.finish()
    }
}

/// A mutable clock for timeouts.
final class A2UITestClock: Sendable {
    let time = Locked(Date(timeIntervalSince1970: 1_780_000_000))
    var now: @Sendable () -> Date { { [time] in time.withLock { $0 } } }
    func advance(_ seconds: TimeInterval) { time.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

private final class RpcCase {
    let testCase: JSONValue
    let args: JSONValue
    let expect: JSONValue
    let processor: A2UIMessageProcessor
    let clock = A2UITestClock()
    var outbound: [JSONValue] = []
    var listener: A2UISubscription?

    static let basicId = "basic"

    static func mock(_ name: String) -> A2UIFunctionImplementation {
        if name == "renderTemplate" { return .template }
        return A2UIFunctionImplementation { arguments, _ in
            switch name {
            case "playMedia": return ["playing": true, "timestamp": 0]
            case "openExternalUrl": return ["opened": true]
            case "syncState": return .null
            case "failingFunction": throw A2UIError(.rpc, "An error occurred during function execution.")
            case "calculateTax": return .number((arguments["amount"]?.double ?? 0) * 0.1)
            case "echoArgs": return .object(arguments)
            case "tagValue": return .string("tagged:" + A2UINumberText.interpolated(arguments["value"]))
            case "secretRendererOnly": return "SECRET"
            case "agentSecret": return "AGENT_OK"
            default: return .null
            }
        }
    }

    /// A function-only catalog; `basic` also carries the basic catalog's functions.
    static func catalog(_ id: String, version: String, functions: JSONObject, implementations: [String: A2UIFunctionImplementation]) throws -> A2UICatalog {
        var docs = JSONObject()
        var impls = implementations
        if id == basicId {
            for (name, doc) in A2UISchemas.basicCatalogDocument["functions"].objectValue.entries { docs[name] = doc }
            for (name, impl) in A2UIBasicCatalog.implementations where impls[name] == nil { impls[name] = impl }
        }
        for (name, doc) in functions.entries { docs[name] = doc }
        let document: JSONValue = ["catalogId": .string(id), "protocolVersion": .string(version), "functions": .object(docs)]
        return try A2UICatalog.fromJSON(document).adding(impls)
    }

    init(_ testCase: JSONValue) throws {
        self.testCase = testCase
        args = testCase["args"]
        expect = testCase["expect"]
        let message = args["message"]
        let outboundCall = args["outboundCall"]
        var catalogId = args["catalogId"].string
        if catalogId == nil, let call = message["callRendererFunction"]["callFunction"].object {
            let expected = expect["response"]["rendererFunctionResponse"]["error"]["message"].string ?? ""
            if !expected.contains("Catalog not found") { catalogId = call["catalogId"]?.string }
        }
        if catalogId == nil { catalogId = outboundCall["callFunction"]["catalogId"].string }
        let primary = catalogId ?? Self.basicId
        let version = args["catalogVersion"].string ?? testCase["catalog"]["protocolVersion"].string ?? "1.0"

        var byCatalog: [String: JSONObject] = [:]
        for (name, meta) in args["functionMetadata"].objectValue.entries {
            var doc: JSONObject = [
                "allowedCallers": meta["allowedCallers"].isNull ? "rendererOrAgent" : meta["allowedCallers"],
                "returnType": meta["returnType"].isNull ? "any" : meta["returnType"],
            ]
            if meta["requiresUserActivation"] == true { doc["requiresUserActivation"] = true }
            if let schema = meta["schema"].object ?? meta["parameters"].object { doc["properties"] = ["args": .object(schema)] }
            byCatalog[meta["catalogId"].string ?? primary, default: [:]][name] = .object(doc)
        }
        var ids = [primary] + byCatalog.keys.filter { $0 != primary }.sorted()
        if !ids.contains(Self.basicId) { ids.append(Self.basicId) }
        var catalogs: [A2UICatalog] = []
        for id in ids {
            let functions = byCatalog[id] ?? [:]
            var impls: [String: A2UIFunctionImplementation] = [:]
            for name in functions.keys { impls[name] = Self.mock(name) }
            catalogs.append(try Self.catalog(id, version: version, functions: functions, implementations: impls))
        }
        processor = try A2UIMessageProcessor(catalogs: catalogs)
        processor.now = clock.now
        if args["outboundListener"] != false {
            listener = processor.onOutbound.subscribe { [unowned self] in outbound.append($0) }
        }
        if let surfaceId = args["surfaceId"].string {
            var body: JSONObject = ["surfaceId": .string(surfaceId), "catalogId": .string(primary)]
            if case .object = args["dataModel"] { body["dataModel"] = args["dataModel"] }
            // A surface of a v0.9 catalog cannot be created at 1.0; those cases do not set one up.
            try processor.processThrowing(["version": "1.0", "createSurface": .object(body)], validation: .some(nil))
        }
    }

    func run() throws -> [String] {
        var problems = A2UIHarness.assertKnownKeys(testCase, ["action", "catalog", "protocolVersion", "args", "expect", "expectError"], "case")
        problems += A2UIHarness.assertKnownKeys(args, [
            "afterCall", "catalogId", "catalogVersion", "dataModel", "functionMetadata", "inboundResponse", "lateInboundResponse", "message",
            "outboundCall", "outboundListener", "secondOutboundCall", "surfaceId", "uiActionFallbackScenario", "uiBindingScenario",
            "userActivationPresent",
        ], "args")
        var handled = false
        if args.has("message") {
            problems += inbound()
            handled = true
        }
        let expectedError = testCase.has("expectError") ? testCase["expectError"] : expect["error"]
        if args.has("outboundCall") {
            problems += expectedError.isNull ? outboundSuccess() : outboundError(expectedError)
            handled = true
        }
        if args.has("uiBindingScenario") {
            problems += try uiBinding(args["uiBindingScenario"])
            handled = true
        }
        if args.has("uiActionFallbackScenario") {
            problems += try uiAction(args["uiActionFallbackScenario"])
            handled = true
        }
        if !handled { problems.append("no scenario matched") }
        listener?.unsubscribe()
        return problems
    }

    // MARK: inbound

    func inbound() -> [String] {
        var problems: [String] = []
        let expectedError = testCase.has("expectError") ? testCase["expectError"] : expect["error"]
        let activated = args["userActivationPresent"] == true
        do {
            try processor.processThrowing(args["message"], userActivated: activated)
            if !expectedError.isNull { return ["expected an error, none was raised"] }
        } catch {
            if expectedError.isNull { return ["unexpected error \(error)"] }
            let outboundErrors = outbound.filter { $0.has("error") }
            var expected = expectedError
            if expected["code"].isNull, testCase.has("expectError") == false, case .object(var object) = expected {
                object["code"] = nil
                expected = .object(object)
            }
            return A2UIHarness.errorProblems(error, outbound: outboundErrors, expected: expected)
        }
        let responses = outbound.filter { $0.has("rendererFunctionResponse") }
        let want = expect["response"]
        if want.isNull {
            if !responses.isEmpty { problems.append("responded \(responses) where it should ignore the message") }
            if outbound.contains(where: { $0.has("error") }) { problems.append("reported an error for an ignored message") }
            if processor.rpc.pendingCount != 0 { problems.append("left pending calls") }
            return problems
        }
        guard responses.count == 1, let actual = responses.first else { return ["\(responses.count) responses; outbound \(outbound)"] }
        if actual["version"] != want["version"] { problems.append("version \(actual["version"])") }
        let have = actual["rendererFunctionResponse"], wanted = want["rendererFunctionResponse"]
        if have["functionCallId"] != wanted["functionCallId"] { problems.append("functionCallId \(have["functionCallId"])") }
        if wanted.has("value"), have["value"] != wanted["value"] { problems.append("value \(have["value"].serialized()), expected \(wanted["value"].serialized())") }
        if wanted.has("error") {
            if have["error"]["code"] != wanted["error"]["code"] { problems.append("error \(have["error"].serialized()), expected \(wanted["error"].serialized())") }
            if let text = wanted["error"]["message"].string, !(have["error"]["message"].string ?? "").contains(text) {
                problems.append("error message '\(have["error"]["message"].stringValue)' lacks '\(text)'")
            }
        }
        return problems
    }

    // MARK: outbound

    func start(_ spec: JSONValue, completion: @escaping (A2UIRpcHandler.Result) -> Void) throws -> String {
        var call = spec["callFunction"].objectValue
        if call["catalogId"] == nil { call["catalogId"] = .string(A2UISchemas.basicCatalogId) }
        return try processor.callAgentFunction(
            surfaceId: spec["surfaceId"].stringValue, callFunction: call, functionCallId: spec["functionCallId"].string,
            timeout: spec["timeoutMs"].double.map { $0 / 1000 }, completion: completion
        )
    }

    func outboundSuccess() -> [String] {
        var result: A2UIRpcHandler.Result?
        do {
            let id = try start(args["outboundCall"]) { result = $0 }
            if let want = expect["correlatedCallId"].string, id != want { return ["call id \(id), expected \(want)"] }
            try processor.processThrowing(args["inboundResponse"])
        } catch {
            return ["threw \(error)"]
        }
        guard case .value(let value)? = result else { return ["settled as \(String(describing: result))"] }
        return value == expect["result"] ? [] : ["result \(value.serialized())"]
    }

    func code(_ error: Error) -> String { (error as? A2UIError)?.code ?? "\(error)" }

    func lateResponseIgnored() -> [String] {
        guard args.has("lateInboundResponse") else { return [] }
        let before = outbound.count
        do { try processor.processThrowing(args["lateInboundResponse"]) } catch { return ["the late response threw \(error)"] }
        guard expect["lateResponseIgnored"] == true else { return [] }
        var problems: [String] = []
        if outbound.count != before { problems.append("the late response sent \(outbound[before...])") }
        if processor.rpc.pendingCount != 0 { problems.append("pending calls remain") }
        return problems
    }

    func outboundError(_ expected: JSONValue) -> [String] {
        let call = args["outboundCall"]
        var settled: A2UIRpcHandler.Result?
        func settledCode() -> String? {
            if case .error(let code, _)? = settled { return code }
            return nil
        }
        do {
            if args["outboundListener"] == false {
                do {
                    _ = try start(call) { _ in }
                    return ["the call was made without a listener"]
                } catch {
                    return code(error) == (expected["code"].string ?? "NO_LISTENER") ? [] : ["code \(code(error))"]
                }
            }
            if args.has("secondOutboundCall") {
                _ = try start(call) { settled = $0 }
                do {
                    _ = try start(args["secondOutboundCall"]) { _ in }
                    return ["the duplicate call was made"]
                } catch {
                    return code(error) == (expected["code"].string ?? "DUPLICATE") ? [] : ["code \(code(error))"]
                }
            }
            if args.has("inboundResponse") {
                _ = try start(call) { settled = $0 }
                try processor.processThrowing(args["inboundResponse"])
                var problems: [String] = []
                if let want = expected["code"].string, settledCode() != want { problems.append("settled \(String(describing: settled))") }
                if let text = expected["message"].string, case .error(_, let message)? = settled, !message.contains(text) {
                    problems.append("message \(message)")
                }
                return problems
            }
            switch args["afterCall"].string {
            case "cancel":
                _ = try start(call) { settled = $0 }
                processor.rpc.cancelSurfaceCalls(call["surfaceId"].stringValue)
                return settledCode() == (expected["code"].string ?? "CANCELLED") ? [] : ["settled \(String(describing: settled))"]
            case "dispose":
                _ = try start(call) { settled = $0 }
                processor.rpc.dispose()
                var problems: [String] = []
                let inFlight = expect["inFlightError"]["code"].string ?? "CANCELLED"
                if settledCode() != inFlight { problems.append("in-flight call settled \(String(describing: settled))") }
                do {
                    _ = try start(call) { _ in }
                    problems.append("a call was made after dispose")
                } catch {
                    if code(error) != (expected["code"].string ?? "DISPOSED") { problems.append("code \(code(error))") }
                }
                return problems + lateResponseIgnored()
            default:
                break
            }
            if call.has("timeoutMs") {
                _ = try start(call) { settled = $0 }
                clock.advance((call["timeoutMs"].double ?? 0) / 1000 + 1)
                processor.rpc.expire(now: clock.now())
                var problems: [String] = []
                if settledCode() != (expected["code"].string ?? "TIMEOUT") { problems.append("settled \(String(describing: settled))") }
                return problems + lateResponseIgnored()
            }
        } catch {
            return ["threw \(error)"]
        }
        return ["unhandled outbound error scenario"]
    }

    // MARK: UI scenarios

    /// The scenario's catalog: the basic components under its id, and the
    /// local functions it declares, each writing its `setData` effect.
    func scenarioCatalog(_ scenario: JSONValue, components: Bool) throws -> A2UICatalog {
        var document = A2UISchemas.basicCatalogDocument.objectValue
        document["catalogId"] = scenario["catalogId"]
        if !components { document["components"] = [:] }
        var defs = document["$defs"]?.object ?? JSONObject()
        defs["anyFunction"] = nil
        if !components { defs["anyComponent"] = nil }
        document["$defs"] = .object(defs)
        var functions = JSONObject()
        var impls: [String: A2UIFunctionImplementation] = [:]
        for (name, spec) in scenario["localFunctions"].objectValue.entries {
            functions[name] = ["returnType": spec["returnType"].isNull ? "any" : spec["returnType"]]
            let effect = spec["effect"]["setData"]
            impls[name] = A2UIFunctionImplementation { _, context in
                if let path = effect["path"].string { context.write(path, effect["value"]) }
                return .null
            }
        }
        document["functions"] = .object(functions)
        return try A2UICatalog.fromJSON(.object(document)).adding(impls)
    }

    func sentCall(_ expected: JSONValue) -> (String?, [String]) {
        let calls = outbound.filter { $0.has("callAgentFunction") }
        guard calls.count == 1, let call = calls.first else { return (nil, ["\(calls.count) callAgentFunction messages: \(calls)"]) }
        var problems: [String] = []
        if call["version"] != expected["version"] { problems.append("version \(call["version"])") }
        let body = call["callAgentFunction"], want = expected["callAgentFunction"]
        if body["surfaceId"] != want["surfaceId"] { problems.append("surfaceId \(body["surfaceId"])") }
        if body["callFunction"] != want["callFunction"] { problems.append("callFunction \(body["callFunction"].serialized())") }
        guard let id = body["functionCallId"].string, !id.isEmpty else { return (nil, problems + ["no functionCallId"]) }
        return (id, problems)
    }

    func respond(_ scenario: JSONValue, _ id: String) throws {
        var response: JSONObject = ["functionCallId": .string(id)]
        if scenario.has("inboundResponseError") { response["error"] = scenario["inboundResponseError"] } else { response["value"] = scenario["inboundResponseValue"] }
        try processor.processThrowing(["version": "1.0", "agentFunctionResponse": .object(response)])
    }

    func surfaceErrorProblems(_ errors: [A2UIError], _ id: String) -> [String] {
        let want = expect["surfaceError"]
        guard !want.isNull else { return [] }
        guard let first = errors.first else { return ["no surface error"] }
        var problems: [String] = []
        if let code = want["code"].string, first.code != code { problems.append("surface error code \(first.code ?? first.wireCode)") }
        if let callId = want["functionCallId"].string, first.functionCallId != (callId == "$outboundCallId" ? id : callId) {
            problems.append("surface error functionCallId \(first.functionCallId ?? "nil")")
        }
        return problems
    }

    func uiBinding(_ scenario: JSONValue) throws -> [String] {
        var problems = A2UIHarness.assertKnownKeys(scenario, [
            "catalogId", "component", "components", "inboundResponseError", "inboundResponseValue", "localFunctions", "observe", "surfaceId",
        ], "uiBindingScenario")
        try processor.addCatalog(try scenarioCatalog(scenario, components: true))
        try processor.processThrowing(["version": "1.0", "createSurface": ["surfaceId": scenario["surfaceId"], "catalogId": scenario["catalogId"]]])
        let surface = try #require(processor.model.getSurface(scenario["surfaceId"].stringValue))
        var errors: [A2UIError] = []
        let subscription = surface.onError.subscribe { errors.append($0) }
        defer { subscription.unsubscribe() }
        let resolver = try #require(processor.resolver(surface.id))
        // `checks` is the case's spelling of the 1.0 envelope key `@checks`.
        let components = (scenario["components"].array ?? [scenario["component"]]).map { component -> JSONValue in
            guard case .object(var object) = component, let checks = object["checks"] else { return component }
            object["checks"] = nil
            object["@checks"] = checks
            return .object(object)
        }
        try processor.processThrowing(["version": "1.0", "updateComponents": ["surfaceId": .string(surface.id), "components": .array(components)]], validation: .some(nil))
        let observedId = scenario["observe"]["componentId"].string ?? "root"
        let property = scenario["observe"]["property"].string ?? "text"
        func observed() -> A2UINode? { resolver.snapshot().ordered.first { $0.componentId == observedId } }
        func value(_ node: A2UINode?, _ name: String) -> JSONValue {
            switch node?.prop(name) {
            case .binding(let binding)?: return binding.value ?? .null
            case .literal(let literal)?: return literal
            default: return .null
            }
        }
        guard observed() != nil else { return problems + ["no node for \(observedId)"] }
        if expect.has("initialValue"), value(observed(), property) != expect["initialValue"] {
            problems.append("initial value \(value(observed(), property).serialized())")
        }
        let (id, callProblems) = sentCall(expect["outboundCall"])
        problems += callProblems
        guard let id else { return problems }
        try respond(scenario, id)
        if expect.has("resolvedValue"), value(observed(), property) != expect["resolvedValue"] {
            problems.append("resolved value \(value(observed(), property).serialized())")
        }
        for (siblingId, props) in expect["siblings"].objectValue.entries {
            let sibling = resolver.snapshot().ordered.first { $0.componentId == siblingId }
            for (name, want) in props.objectValue.entries where value(sibling, name) != want {
                problems.append("\(siblingId).\(name) is \(value(sibling, name).serialized())")
            }
        }
        if case .object(let want) = expect["validationResult"] {
            let validation = observed()?.validation
            if let valid = want["valid"]?.bool, (validation?.isValid ?? true) != valid { problems.append("isValid \(validation?.isValid ?? true)") }
            if let message = want["message"]?.string {
                let first = validation?.results.first?["message"].string ?? validation?.errors.first
                if first != message { problems.append("first message \(first ?? "nil")") }
            }
            if let severity = want["severity"]?.string, validation?.results.first?["severity"].string != severity {
                problems.append("severity \(validation?.results.first?["severity"].string ?? "nil")")
            }
        }
        return problems + surfaceErrorProblems(errors, id)
    }

    func uiAction(_ scenario: JSONValue) throws -> [String] {
        var problems = A2UIHarness.assertKnownKeys(scenario, [
            "actionPayload", "catalogId", "inboundResponseError", "inboundResponseValue", "localFunctions", "surfaceId",
        ], "uiActionFallbackScenario")
        try processor.addCatalog(try scenarioCatalog(scenario, components: false))
        try processor.processThrowing(["version": "1.0", "createSurface": ["surfaceId": scenario["surfaceId"], "catalogId": scenario["catalogId"]]])
        let surface = try #require(processor.model.getSurface(scenario["surfaceId"].stringValue))
        var errors: [A2UIError] = []
        let subscription = surface.onError.subscribe { errors.append($0) }
        defer { subscription.unsubscribe() }
        let run = A2UIActions.run(
            scenario["actionPayload"], on: surface, runtime: processor.runtime(surface.id), sourceComponentId: "", now: clock.now
        )
        let (id, callProblems) = sentCall(expect["outboundCall"])
        problems += callProblems
        guard let id else { return problems }
        try respond(scenario, id)
        if expect.has("result") {
            if run.state != .finished(nil) { problems.append("the action ended \(run.state)") }
            if (run.result ?? .null) != expect["result"] { problems.append("result \((run.result ?? .null).serialized())") }
        }
        if expect.has("dataModel"), surface.dataModel.root != expect["dataModel"] {
            problems.append("data model \(surface.dataModel.root.serialized())")
        }
        return problems + surfaceErrorProblems(errors, id)
    }
}
