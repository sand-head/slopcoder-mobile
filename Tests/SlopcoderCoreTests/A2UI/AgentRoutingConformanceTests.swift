// The agent_function_routing suite: fallback routing of calls the renderer
// cannot run to the agent with `callAgentFunction`.
//
// An evaluated binding or check is a probe component on surface `main`,
// resolved as its own tree; after every step each tree is re-resolved and
// its value read. Actions and events run through `A2UIActions`. Sharing,
// caching and failure memory live with the surface's agent caller, keyed by
// (surface, catalog, function, resolved arguments).

import Foundation
import Testing
@testable import SlopcoderCore

@Suite struct A2UIAgentRoutingConformanceTests {
    @Test func agentFunctionRouting() throws {
        // Both twins of the "cancelled call is sent again" rule run: this
        // core re-sends on the next re-resolution, whatever triggers it.
        let run = SuiteRun("agent_function_routing")
        for testCase in try A2UIFixtures.suite("agent_function_routing") {
            if let version = testCase["protocolVersion"].string, !A2UIHarness.isV1(version) {
                run.skip(testCase["name"].stringValue, "protocol version other than 1.0 is out of scope")
                continue
            }
            run.run(testCase) { try RoutingCase(testCase).run() }
        }
        run.finish()
    }
}

private final class RoutingCase {
    let testCase: JSONValue
    let processor: A2UIMessageProcessor
    var surface: A2UISurfaceModel?
    var outbound: [JSONValue] = []
    var sentCalls: [String] = []
    var errors: [A2UIError] = []
    var actions: [JSONValue] = []
    var subscriptions: [A2UISubscription] = []
    /// Each evaluated binding or check: its tree, and whether it is a check.
    var probes: [(resolver: A2UINodeResolver, check: Bool)] = []
    var problems: [String] = []

    static let probeCatalogId = "harness/probe"

    static func probeCatalog() throws -> A2UICatalog {
        try A2UICatalog.fromJSON([
            "catalogId": .string(probeCatalogId), "protocolVersion": "1.0",
            "components": ["Probe": [
                "type": "object",
                "properties": ["component": ["const": "Probe"], "value": ["$ref": "common_types.json#/$defs/DynamicValue"]],
            ]],
        ])
    }

    init(_ testCase: JSONValue) throws {
        self.testCase = testCase
        let basicFunctions = A2UISchemas.basicCatalogDocument["functions"].objectValue
        var catalogs = [try Self.probeCatalog()]
        for spec in testCase["catalogs"].arrayValue {
            var functions = JSONObject()
            var implementations: [String: A2UIFunctionImplementation] = [:]
            for name in spec["localFunctions"].arrayValue.compactMap(\.string) {
                functions[name] = basicFunctions[name] ?? [:]
                implementations[name] = A2UIBasicCatalog.implementations[name]
            }
            for (name, declaration) in spec["agentFunctions"].objectValue.entries {
                var doc: JSONObject = [
                    "type": "object",
                    "properties": ["@call": ["const": .string(name)], "args": declaration["args"].isNull ? ["type": "object"] : declaration["args"]],
                    "required": ["@call"],
                    "returnType": declaration["returnType"].isNull ? "any" : declaration["returnType"],
                ]
                if let callers = declaration["allowedCallers"].string { doc["allowedCallers"] = .string(callers) }
                if declaration["requiresUserActivation"] == true { doc["requiresUserActivation"] = true }
                functions[name] = .object(doc)
            }
            let document: JSONValue = [
                "catalogId": spec["catalogId"], "protocolVersion": .string(testCase["protocolVersion"].string ?? "1.0"), "functions": .object(functions),
            ]
            catalogs.append(try A2UICatalog.fromJSON(document).adding(implementations))
        }
        processor = try A2UIMessageProcessor(catalogs: catalogs)
        processor.now = { Date(timeIntervalSince1970: 1_780_000_000) }
        if testCase["surface"]["outboundListener"] != false {
            subscriptions.append(processor.onOutbound.subscribe { [unowned self] message in
                outbound.append(message)
                if let id = message["callAgentFunction"]["functionCallId"].string { sentCalls.append(id) }
            })
        }
        var body: JSONObject = ["surfaceId": "main"]
        if let catalogId = testCase["surface"]["catalogId"].string { body["catalogId"] = .string(catalogId) }
        if case .object = testCase["dataModel"] { body["dataModel"] = testCase["dataModel"] }
        try processor.processThrowing(["version": "1.0", "createSurface": .object(body)])
        let surface = try #require(processor.model.getSurface("main"))
        self.surface = surface
        subscriptions.append(surface.onError.subscribe { [unowned self] in errors.append($0) })
        subscriptions.append(surface.onAction.subscribe { [unowned self] in actions.append($0) })
    }

    func run() throws -> [String] {
        problems += A2UIHarness.assertKnownKeys(testCase, ["action", "protocolVersion", "catalogs", "surface", "dataModel", "steps"], "case")
        for (index, step) in testCase["steps"].arrayValue.enumerated() {
            problems += A2UIHarness.assertKnownKeys(step, [
                "evaluate", "as", "respond", "updateData", "cancelSurfaceCalls", "deleteSurface",
                "expectOutbound", "outboundInAnyOrder", "expectErrors", "expectValues", "expectActions",
            ], "step")
            outbound.removeAll()
            errors.removeAll()
            actions.removeAll()
            do {
                try apply(step)
            } catch {
                problems.append("step \(index) threw \(error)")
            }
            check(step, "step \(index)")
        }
        for probe in probes { probe.resolver.dispose() }
        for subscription in subscriptions { subscription.unsubscribe() }
        return problems
    }

    func apply(_ step: JSONValue) throws {
        if step.has("evaluate") {
            guard let surface else { return }
            let value = Self.decoded(step["evaluate"])
            switch step["as"].string ?? "binding" {
            case "binding", "check":
                let check = step["as"] == "check"
                let id = "probe\(probes.count)"
                var properties: JSONObject = [:]
                var envelope: JSONObject = [:]
                if check {
                    envelope["@checks"] = [["condition": value, "message": "Check failed"]]
                } else {
                    properties["value"] = value
                }
                surface.beginUpdate()
                try surface.components.addComponent(A2UIComponentModel(
                    id: id, type: "Probe", catalogId: Self.probeCatalogId, properties: properties, envelope: envelope, childReferences: []
                ))
                surface.endUpdate()
                let resolver = A2UINodeResolver(surface: surface, runtime: processor.runtime("main"), rootId: id, now: processor.now)
                probes.append((resolver, check))
            case "action":
                A2UIActions.run(["functionCall": value], on: surface, runtime: processor.runtime("main"), sourceComponentId: "probe", now: processor.now)
            case "event":
                A2UIActions.run(["event": value], on: surface, runtime: processor.runtime("main"), sourceComponentId: "probe", now: processor.now)
            default:
                problems.append("unknown evaluate kind \(step["as"])")
            }
        } else if step.has("respond") {
            let respond = step["respond"]
            let index = Int(respond["call"].double ?? -1)
            guard sentCalls.indices.contains(index) else {
                problems.append("no call \(index) to answer")
                return
            }
            var body: JSONObject = ["functionCallId": .string(sentCalls[index])]
            if respond.has("error") { body["error"] = respond["error"] } else { body["value"] = respond["value"] }
            try processor.processThrowing(["version": "1.0", "agentFunctionResponse": .object(body)])
        } else if step.has("updateData") {
            let value = step["updateData"]["value"]
            try surface?.dataModel.set(step["updateData"]["path"].stringValue, value.isNull ? nil : value)
        } else if step.has("cancelSurfaceCalls") {
            processor.rpc.cancelSurfaceCalls("main")
        } else if step.has("deleteSurface") {
            try processor.processThrowing(["version": "1.0", "deleteSurface": ["surfaceId": "main"]])
            for probe in probes { probe.resolver.dispose() }
            surface = nil
        }
    }

    /// The fixtures write a non-finite number as `{"$nonFiniteNumber": "NaN"}`.
    static func decoded(_ value: JSONValue) -> JSONValue {
        switch value {
        case .object(let object):
            if object.count == 1, let marker = object["$nonFiniteNumber"]?.string {
                switch marker {
                case "NaN": return .number(.nan)
                case "-Infinity": return .number(-.infinity)
                default: return .number(.infinity)
                }
            }
            return .object(JSONObject(object.entries.map { ($0.key, decoded($0.value)) }))
        case .array(let items): return .array(items.map(decoded))
        default: return value
        }
    }

    /// The probe's current value: a binding's value, or whether a check passes.
    func value(_ probe: (resolver: A2UINodeResolver, check: Bool)) -> JSONValue {
        probe.resolver.flush()
        guard let node = probe.resolver.snapshot().rootNode else { return .null }
        if probe.check { return .bool(node.validation?.isValid ?? true) }
        if case .binding(let binding)? = node.prop("value") { return binding.value ?? .null }
        return .null
    }

    func check(_ step: JSONValue, _ label: String) {
        func fail(_ text: String) { problems.append("\(label): \(text)") }
        let calls = outbound.filter { $0.has("callAgentFunction") }
        for call in calls where call["callAgentFunction"]["surfaceId"] != "main" { fail("a call names surface \(call["callAgentFunction"]["surfaceId"])") }
        let sent = calls.map { $0["callAgentFunction"]["callFunction"] }
        let want = step["expectOutbound"].arrayValue
        let matches = step["outboundInAnyOrder"] == true
            ? sent.count == want.count && want.allSatisfy { item in sent.filter { $0 == item }.count == want.filter { $0 == item }.count }
            : sent == want
        if !matches { fail("sent \(JSONValue.array(sent).serialized()), expected \(JSONValue.array(want).serialized())") }

        let wantErrors = step["expectErrors"].arrayValue
        if errors.count != wantErrors.count {
            fail("reported \(errors.map { "\($0.code ?? $0.wireCode): \($0.message)" }), expected \(JSONValue.array(wantErrors).serialized())")
        } else {
            for (error, expected) in zip(errors, wantErrors) {
                if let code = expected["code"].string, (error.code ?? error.wireCode) != code { fail("error \(error.code ?? error.wireCode), expected \(code)") }
                if let text = expected["message"].string, !error.message.contains(text) { fail("error message '\(error.message)' lacks '\(text)'") }
            }
        }

        if step.has("expectValues") {
            let have = probes.map(value)
            if have != step["expectValues"].arrayValue {
                fail("values \(JSONValue.array(have).serialized()), expected \(step["expectValues"].serialized())")
            }
        }

        let wantActions = step["expectActions"].arrayValue
        let haveActions: [JSONValue] = actions.map { action in
            var object: JSONObject = ["name": action["name"], "context": action["context"]]
            if action.has("userMessage") { object["userMessage"] = action["userMessage"] }
            return .object(object)
        }
        if haveActions != wantActions { fail("dispatched \(JSONValue.array(haveActions).serialized()), expected \(JSONValue.array(wantActions).serialized())") }
    }
}
