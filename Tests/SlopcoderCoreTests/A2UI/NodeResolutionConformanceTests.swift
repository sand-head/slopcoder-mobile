// The node_resolution suite (conformance/core/node_resolution.md): the live
// node tree's structure, scoped bindings, identity, notifications, actions
// and destruction, observed through `A2UINodeResolver`.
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
        let run = SuiteRun("node_resolution")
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

    // Observation, keyed by the live node object.
    var observed: [ObjectIdentifier: A2UIComponentNode] = [:]
    var propsEmissions: [ObjectIdentifier: Int] = [:]
    var lastEmitted: [ObjectIdentifier: [A2UIField]] = [:]
    var metadataEmissions: [ObjectIdentifier: Int] = [:]
    var destroyed: [ObjectIdentifier: Int] = [:]
    var lastPosition: [ObjectIdentifier: String] = [:]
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
        subscriptions.append(resolver.onChange.subscribe { [unowned self] _ in observeAll() })
        observeAll()
    }

    func observeAll() {
        guard let resolver else { return }
        for node in resolver.allNodes where observed[ObjectIdentifier(node)] == nil {
            let key = ObjectIdentifier(node)
            observed[key] = node
            subscriptions.append(node.onProps.subscribe { [unowned self] props in
                propsEmissions[key, default: 0] += 1
                lastEmitted[key] = props
            })
            subscriptions.append(node.onMetadata.subscribe { [unowned self] _ in metadataEmissions[key, default: 0] += 1 })
            subscriptions.append(node.onDestroyed.subscribe { [unowned self] in destroyed[key, default: 0] += 1 })
        }
        for (key, position) in positions() { lastPosition[key] = position }
    }

    /// Mounted positions and their live nodes.
    func mounted() -> [String: A2UIComponentNode] {
        guard let resolver else { return [:] }
        var out: [String: A2UIComponentNode] = [:]
        for node in resolver.snapshot().nodes.values {
            if let live = resolver.node(node.id) { out[node.position] = live }
        }
        return out
    }

    func positions() -> [ObjectIdentifier: String] {
        Dictionary(mounted().map { (ObjectIdentifier($0.value), $0.key) }, uniquingKeysWith: { first, _ in first })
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
            try processor.process(["version": "1.0", "createSurface": .object(body)], validation: .some(nil))
        }
        var before = mounted()
        reset()
        check(testCase["expect"], before: nil, step: "initial")
        if !events.isEmpty || !recorder.take().isEmpty { problems.append("initial: an action or a catalog function ran during resolution") }
        for (index, step) in testCase["steps"].arrayValue.enumerated() {
            before = mounted()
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
        propsEmissions.removeAll()
        lastEmitted.removeAll()
        metadataEmissions.removeAll()
        destroyed.removeAll()
        events.removeAll()
        errors.removeAll()
        _ = recorder.take()
    }

    func node(at position: String) throws -> A2UINodeID {
        guard let node = mounted()[position] else { throw A2UIError(.state, "no node at \(position)") }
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
            try processor.process([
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
            for item in step["messages"].arrayValue { try processor.process(message(item)) }
        case "dispose":
            resolver?.dispose()
        default:
            problems.append("unknown op \(step["op"].stringValue)")
        }
        observeAll()
    }

    // MARK: checking

    func describe(_ value: A2UIValue, _ positions: [A2UINodeID: String]) -> JSONValue {
        switch value {
        case .literal(let literal): return literal
        case .binding(let binding): return ["value": binding.value ?? .null, "writable": .bool(binding.writable)]
        case .action: return ["action": true]
        case .child(let id): return ["node": positions[id].map(JSONValue.string) ?? .null]
        case .children(let ids, _): return .array(ids.map { ["node": positions[$0].map(JSONValue.string) ?? .null] })
        case .list(let items): return .array(items.map { describe($0, positions) })
        case .object(let fields): return .object(JSONObject(fields.map { ($0.name, describe($0.value, positions)) }))
        }
    }

    func check(_ expect: JSONValue, before: [String: A2UIComponentNode]?, step: String) {
        func fail(_ text: String) { problems.append("\(step): \(text)") }
        let after = mounted()
        let tree = resolver?.snapshot()
        let positions = Dictionary((tree?.nodes.values.map { ($0.id, $0.position) }) ?? [], uniquingKeysWith: { first, _ in first })
        let wanted = expect["nodes"].objectValue
        if Set(wanted.keys) != Set(after.keys) {
            fail("mounted \(after.keys.sorted()), expected \(wanted.keys.sorted())")
        }
        if Set(after.values.map(ObjectIdentifier.init)).count != after.count { fail("two positions share a node object") }
        for node in tree?.nodes.values ?? [:].values {
            let ids = node.children.compactMap { tree?.nodes[$0]?.instanceId }
            if Set(ids).count != ids.count { fail("\(node.position) has children with the same instance id: \(ids)") }
        }
        for (position, want) in wanted.entries {
            guard let live = after[position], let node = tree?.nodes[live.id] else { continue }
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

        let beforeIds = Set(before.values.map(ObjectIdentifier.init))
        let emissions = expect["emissions"].objectValue
        let created = expect["created_emissions"].objectValue
        let metadata = expect["metadata_emissions"].objectValue
        for (position, live) in after {
            let key = ObjectIdentifier(live)
            if beforeIds.contains(key) {
                let count = propsEmissions[key] ?? 0
                let want = emissions[position]?.double.map(Int.init) ?? 0
                if count != want { fail("\(position) emitted props \(count) times, expected \(want)") }
                if count > 0, lastEmitted[key] != live.props { fail("\(position)'s last emission is not its final props") }
                let metadataCount = metadataEmissions[key] ?? 0
                let metadataWant = metadata[position]?.double.map(Int.init) ?? 0
                if metadataCount != metadataWant { fail("\(position) emitted metadata \(metadataCount) times, expected \(metadataWant)") }
            } else if let want = created[position]?.double.map(Int.init) {
                let count = propsEmissions[key] ?? 0
                if count != want { fail("new \(position) emitted props \(count) times after creation, expected \(want)") }
            }
        }
        for position in emissions.keys where !(after[position].map { beforeIds.contains(ObjectIdentifier($0)) } ?? false) {
            fail("emissions name \(position), which is not a retained node")
        }
        for position in expect["same_nodes"].arrayValue.compactMap(\.string) where before[position] == nil || before[position] !== after[position] {
            fail("\(position) is not the same node object")
        }
        for position in expect["replaced_nodes"].arrayValue.compactMap(\.string) {
            if before[position] == nil || after[position] == nil || before[position] === after[position] { fail("\(position) was not replaced") }
        }
        var destroyedAt: [String: Int] = [:]
        for (key, count) in destroyed {
            destroyedAt[lastPosition[key] ?? "?", default: 0] += count
            if observed[key]?.disposed == false { fail("a destroyed node is not disposed") }
        }
        let wantDestroyed = Dictionary(expect["destroyed"].objectValue.entries.map { ($0.key, Int($0.value.double ?? 0)) }, uniquingKeysWith: { a, _ in a })
        if destroyedAt != wantDestroyed { fail("destroyed \(destroyedAt), expected \(wantDestroyed)") }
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
