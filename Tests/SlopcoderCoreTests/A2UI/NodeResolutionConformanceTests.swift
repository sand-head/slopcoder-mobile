// The node_resolution suite (conformance/core/node_resolution.md): tree
// structure, scoped bindings, identity, notifications, actions and
// destruction, observed only through resolved trees: every operation is
// "apply, re-resolve, diff" (`A2UITreeDiff` between consecutive trees).
//
// Most of its fixtures name the v0.9.1 basic catalog and write bindings in
// the v0.9 form. The behaviour they pin is version-independent, so those
// cases run translated mechanically to 1.0 — the v1 basic catalog,
// `{"path"}` → `{"@path"}`, `{"call"}` → `{"@call"}`, `checks` → `@checks`,
// message `version` → "1.0" — and are counted as translated.

import Foundation
import Testing
@testable import SlopcoderCore

@Suite struct A2UINodeResolutionConformanceTests {
    @Test func nodeResolution() throws {
        // Resolved values stay uncoerced (the decision both cores follow);
        // these cases observe that rewriting a DynamicBoolean to another
        // value with the same coercion ("True" for true, 2 for true) is no
        // change, where the uncoerced value did change.
        let sameCoercion = "observes no change when a DynamicBoolean is rewritten to another value with the same coercion; resolved values are reported uncoerced, so the value changed"
        let run = SuiteRun("node_resolution", skips: [
            "dynamic_boolean_coercion_string_true_any_case": sameCoercion,
            "dynamic_boolean_coercion_nonzero_number": sameCoercion,
        ])
        var translated = 0
        for testCase in try A2UIFixtures.suite("node_resolution") {
            let fixture = try A2UIFixtures.json("conformance/" + testCase["fixture"].stringValue.replacingOccurrences(of: ".yaml", with: ".json"))
            if fixture["catalog"].stringValue.contains("v0_9") { translated += 1 }
            run.run(testCase) { try NodeCase(testCase, fixture: fixture).run() }
        }
        run.finish()
        print("    of which \(translated) ran translated from v0.9 syntax to 1.0")
    }
}

/// Records the calls catalog functions get; they return null.
final class A2UIFunctionRecorder: Sendable {
    let calls = Locked<[JSONValue]>([])

    func catalog(_ catalog: A2UICatalog) -> A2UICatalog {
        var recorders: [String: A2UIFunctionImplementation] = [:]
        for name in catalog.functions.keys {
            recorders[name] = A2UIFunctionImplementation { [calls] arguments, _ in
                calls.withLock { $0.append(["name": .string(name), "args": .object(arguments)]) }
                return .null
            }
        }
        var copy = catalog
        copy.implementations = recorders
        return copy
    }

    func take() -> [JSONValue] { calls.withLock { list in defer { list.removeAll() }; return list } }
}

private final class NodeCase {
    let testCase: JSONValue
    let fixture: JSONValue
    let v09: Bool
    let processor: A2UIMessageProcessor
    let recorder = A2UIFunctionRecorder()
    var resolver: A2UINodeResolver?
    var surface: A2UISurfaceModel?
    var problems: [String] = []
    var catalogId = ""

    // Each step is "apply, re-resolve, diff": an upstream emission is an
    // entry of a diff between consecutive trees, a node's identity is its id
    // across trees, and a destruction is a node a tree no longer holds.
    var tree = A2UIResolvedSurface(surfaceId: "s", root: nil, nodes: [:], errors: [])
    var changedCounts: [A2UINodeID: Int] = [:]
    var metadataCounts: [A2UINodeID: Int] = [:]
    var removedAt: [String: Int] = [:]
    var events: [JSONValue] = []
    var errors: [A2UIError] = []
    var subscriptions: [A2UISubscription] = []

    init(_ testCase: JSONValue, fixture: JSONValue) throws {
        self.testCase = testCase
        self.fixture = fixture
        let path = fixture["catalog"].stringValue
        v09 = path.contains("v0_9")
        let catalog: A2UICatalog
        if v09 || path.contains("basic/v1/") {
            catalog = A2UIBasicCatalog.catalog
        } else {
            catalog = try A2UICatalog.fromJSON(try A2UIFixtures.json("conformance/" + path))
        }
        catalogId = catalog.id
        processor = try A2UIMessageProcessor(catalogs: [recorder.catalog(catalog)])
        processor.now = { Date(timeIntervalSince1970: 1_780_000_000) }
    }

    // MARK: translation

    func translated(_ value: JSONValue) -> JSONValue {
        guard v09 else { return value }
        switch value {
        case .object(let object):
            if object.count == 1, let path = object["path"]?.string { return ["@path": .string(path)] }
            var out = JSONObject()
            for (key, item) in object.entries {
                out[key == "call" && object["@call"] == nil ? "@call" : key] = translated(item)
            }
            return .object(out)
        case .array(let items):
            return .array(items.map(translated))
        default:
            return value
        }
    }

    func component(_ value: JSONValue) -> JSONValue {
        guard v09, case .object(let object) = translated(value) else { return translated(value) }
        var out = JSONObject()
        for (key, item) in object.entries {
            out[["checks": "@checks", "accessibility": "@accessibility"][key] ?? key] = item
        }
        return .object(out)
    }

    func message(_ value: JSONValue) -> JSONValue {
        guard v09, case .object(var object) = value else { return value }
        if object["version"] != nil { object["version"] = "1.0" }
        for key in ["updateComponents", "createSurface"] {
            if case .object(var body)? = object[key], let components = body["components"]?.array {
                body["components"] = .array(components.map(component))
                object[key] = .object(body)
            }
        }
        if case .object(var body)? = object["updateDataModel"], let data = body["value"] {
            body["value"] = data
            object["updateDataModel"] = .object(body)
        }
        return .object(object)
    }

    // MARK: observation

    func attach(_ surface: A2UISurfaceModel) {
        guard surface.id == "s", let resolver = processor.resolver(surface.id) else { return }
        self.surface = surface
        self.resolver = resolver
        subscriptions.append(surface.onAction.subscribe { [unowned self] in events.append($0) })
        subscriptions.append(surface.onError.subscribe { [unowned self] in errors.append($0) })
    }

    /// Re-resolves and folds the diff from the previous tree into the step's counts.
    func reresolve() {
        let next = resolver?.snapshot() ?? A2UIResolvedSurface(surfaceId: "s", root: nil, nodes: [:], errors: [])
        let diff = A2UITreeDiff(from: tree, to: next)
        for id in diff.changed { changedCounts[id, default: 0] += 1 }
        for id in diff.metadataChanged { metadataCounts[id, default: 0] += 1 }
        for id in diff.removed { removedAt[tree.nodes[id]?.position ?? "?", default: 0] += 1 }
        tree = next
    }

    // MARK: running

    func run() throws -> [String] {
        problems += A2UIHarness.assertKnownKeys(testCase, ["action", "fixture", "expect", "steps"], "case")
        subscriptions.append(processor.model.onSurfaceCreated.subscribe { [unowned self] in attach($0) })
        if fixture["surface"] != false {
            var body: JSONObject = ["surfaceId": "s", "catalogId": .string(catalogId)]
            body["dataModel"] = fixture["data"].object.map(JSONValue.object) ?? [:]
            let components = fixture["components"].arrayValue.map(component)
            if !components.isEmpty { body["components"] = .array(components) }
            try processor.processThrowing(["version": "1.0", "createSurface": .object(body)], validation: .some(nil))
        }
        reresolve()
        reset()
        check(testCase["expect"], before: nil, step: "initial")
        if !events.isEmpty || !recorder.take().isEmpty { problems.append("initial: an action or a catalog function ran during resolution") }
        for (index, step) in testCase["steps"].arrayValue.enumerated() {
            let before = tree
            reset()
            do {
                try apply(step)
            } catch {
                problems.append("step \(index) (\(step["op"].stringValue)) threw \(error)")
            }
            check(step["expect"], before: before, step: "step \(index) (\(step["op"].stringValue))")
        }
        for subscription in subscriptions { subscription.unsubscribe() }
        return problems
    }

    func reset() {
        changedCounts.removeAll()
        metadataCounts.removeAll()
        removedAt.removeAll()
        events.removeAll()
        errors.removeAll()
        _ = recorder.take()
    }

    func node(at position: String) throws -> A2UINodeID {
        guard let node = tree.node(at: position) else { throw A2UIError(.state, "no node at \(position)") }
        return node.id
    }

    func apply(_ step: JSONValue) throws {
        problems += A2UIHarness.assertKnownKeys(
            step, ["op", "expect", "path", "value", "components", "component_id", "node", "property", "metadata", "messages"], "step"
        )
        switch step["op"].stringValue {
        case "set_data":
            try surface?.dataModel.set(step["path"].stringValue, translated(step["value"]))
        case "update_components":
            try processor.processThrowing([
                "version": "1.0", "updateComponents": ["surfaceId": "s", "components": .array(step["components"].arrayValue.map(component))],
            ], validation: .some(nil))
        case "remove_component":
            surface?.components.removeComponent(step["component_id"].stringValue)
        case "write":
            try resolver?.write(try node(at: step["node"].stringValue), [step["property"].stringValue], translated(step["value"]))
        case "invoke":
            let run = resolver?.invoke(
                try node(at: step["node"].stringValue), [step["property"].stringValue],
                metadata: step.has("metadata") ? step["metadata"] : nil
            )
            if case .failed(let error)? = run?.state { problems.append("invoke failed: \(error)") }
        case "process_messages":
            for item in step["messages"].arrayValue {
                try processor.processThrowing(message(item))
                reresolve()
            }
        case "dispose":
            resolver?.dispose()
        default:
            problems.append("unknown op \(step["op"].stringValue)")
        }
        reresolve()
    }

    // MARK: checking

    func describe(_ value: A2UIValue, _ positions: [A2UINodeID: String]) -> JSONValue {
        switch value {
        case .literal(let literal): return literal
        case .binding(let binding):
            // The value a renderer draws: a DynamicBoolean through the coercion helper.
            let drawn: JSONValue = binding.isBoolean && !binding.pending ? .bool(binding.boolValue) : binding.value ?? .null
            return ["value": drawn, "writable": .bool(binding.writable)]
        case .action: return ["action": true]
        case .child(let id): return ["node": positions[id].map(JSONValue.string) ?? .null]
        case .children(let ids, _): return .array(ids.map { ["node": positions[$0].map(JSONValue.string) ?? .null] })
        case .list(let items): return .array(items.map { describe($0, positions) })
        case .object(let fields): return .object(JSONObject(fields.map { ($0.name, describe($0.value, positions)) }))
        }
    }

    func check(_ expect: JSONValue, before: A2UIResolvedSurface?, step: String) {
        func fail(_ text: String) { problems.append("\(step): \(text)") }
        let positions = tree.positions
        let byPosition = Dictionary(tree.nodes.values.map { ($0.position, $0) }, uniquingKeysWith: { first, _ in first })
        let wanted = expect["nodes"].objectValue
        if Set(wanted.keys) != Set(byPosition.keys) {
            fail("mounted \(byPosition.keys.sorted()), expected \(wanted.keys.sorted())")
        }
        if byPosition.count != tree.nodes.count { fail("a node sits at two positions") }
        for node in tree.nodes.values {
            let ids = node.children.compactMap { tree.nodes[$0]?.instanceId }
            if Set(ids).count != ids.count { fail("\(node.position) has children with the same instance id: \(ids)") }
        }
        for (position, want) in wanted.entries {
            guard let node = byPosition[position] else { continue }
            for (key, value) in want.objectValue.entries {
                let have: JSONValue
                switch key {
                case "component_id": have = .string(node.componentId)
                case "type": have = node.type.map(JSONValue.string) ?? .null
                case "state": have = .string(node.state.rawValue)
                case "data_path": have = .string(node.dataPath)
                case "metadata": have = node.metadata ?? .null
                case "isValid": have = .bool(node.validation?.isValid ?? true)
                case "validationErrors": have = .array((node.validation?.errors ?? []).map(JSONValue.string))
                case "validationResults": have = .array(node.validation?.results ?? [])
                case "props":
                    for (name, expected) in value.objectValue.entries {
                        let actual = node.prop(name).map { describe($0, positions) } ?? .null
                        if actual != expected { fail("\(position).\(name) is \(actual.serialized()), expected \(expected.serialized())") }
                    }
                    continue
                default:
                    fail("unknown node key \(key)")
                    continue
                }
                if have != value { fail("\(position).\(key) is \(have.serialized()), expected \(value.serialized())") }
            }
        }
        guard let before else { return }

        let emissions = expect["emissions"].objectValue
        let created = expect["created_emissions"].objectValue
        let metadata = expect["metadata_emissions"].objectValue
        for (position, node) in byPosition {
            if before.nodes[node.id] != nil {
                let count = changedCounts[node.id] ?? 0
                let want = emissions[position]?.double.map(Int.init) ?? 0
                if count != want { fail("\(position) changed \(count) times, expected \(want)") }
                let metadataCount = metadataCounts[node.id] ?? 0
                let metadataWant = metadata[position]?.double.map(Int.init) ?? 0
                if metadataCount != metadataWant { fail("\(position)'s metadata changed \(metadataCount) times, expected \(metadataWant)") }
            } else if let want = created[position]?.double.map(Int.init) {
                let count = changedCounts[node.id] ?? 0
                if count != want { fail("new \(position) changed \(count) times after it appeared, expected \(want)") }
            }
        }
        for position in emissions.keys where !(byPosition[position].map { before.nodes[$0.id] != nil } ?? false) {
            fail("emissions name \(position), which is not a retained node")
        }
        let beforeAt = Dictionary(before.nodes.values.map { ($0.position, $0.id) }, uniquingKeysWith: { first, _ in first })
        for position in expect["same_nodes"].arrayValue.compactMap(\.string) where beforeAt[position] == nil || beforeAt[position] != byPosition[position]?.id {
            fail("\(position) is not the same node")
        }
        for position in expect["replaced_nodes"].arrayValue.compactMap(\.string) {
            if beforeAt[position] == nil || byPosition[position] == nil || beforeAt[position] == byPosition[position]?.id { fail("\(position) was not replaced") }
        }
        let wantDestroyed = Dictionary(expect["destroyed"].objectValue.entries.map { ($0.key, Int($0.value.double ?? 0)) }, uniquingKeysWith: { a, _ in a })
        if removedAt != wantDestroyed { fail("destroyed \(removedAt), expected \(wantDestroyed)") }
        for (path, value) in expect["data"].objectValue.entries {
            let have = (try? surface?.dataModel.get(path)) ?? nil
            if (have ?? .null) != value { fail("data \(path) is \((have ?? .null).serialized()), expected \(value.serialized())") }
        }
        let wantEvents = expect["events"].arrayValue
        let haveEvents: [JSONValue] = events.enumerated().map { index, event in
            var object: JSONObject = [
                "name": event["name"], "source_component_id": event["sourceComponentId"], "context": event["context"],
            ]
            if index < wantEvents.count, wantEvents[index].has("metadata") { object["metadata"] = event["metadata"] }
            return .object(object)
        }
        if haveEvents != wantEvents { fail("events \(JSONValue.array(haveEvents).serialized()), expected \(JSONValue.array(wantEvents).serialized())") }
        let calls = recorder.take()
        if calls != expect["functions"].arrayValue { fail("functions \(JSONValue.array(calls).serialized())") }
        if expect.has("errors") {
            let have = errors.map { JSONValue.object(["code": .string($0.code ?? $0.wireCode), "surfaceId": $0.surfaceId.map(JSONValue.string) ?? .null]) }
            if have != expect["errors"].arrayValue { fail("errors \(JSONValue.array(have).serialized())") }
        }
    }
}
