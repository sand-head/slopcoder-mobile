// The renderer half of upstream's e2e scenarios (conformance/e2e/): each
// turn's `a2ui` messages go through the processor, the resolved tree is
// walked into the view tree an adapter would mount, then the turn's UI
// operations run (a write through a bound `value`, a press of an `action`)
// and the outbound envelopes and data models are compared.
//
// The view tree follows upstream's adapter harness: a node's children are
// its `child`, the active (first) tab's child for Tabs, the trigger for a
// closed Modal, else its `children`.

import Foundation
import Testing
@testable import SlopcoderCore

@Suite struct A2UIE2ERendererConformanceTests {
    static let scenarios = ["login_form_action", "missing_surface_error", "newsletter_signup", "restaurant_list_booking"]

    @Test func e2eRendererHalf() throws {
        let run = SuiteRun("e2e renderer half")
        for file in Self.scenarios {
            for scenario in try A2UIFixtures.json("conformance/e2e/\(file).json").arrayValue {
                run.run(scenario) { try Self.scenario(scenario) }
            }
        }
        run.finish()
    }

    static func catalogs(_ scenario: JSONValue) throws -> [A2UICatalog] {
        try scenario["catalogPaths"].arrayValue.compactMap(\.string).map { path in
            path.contains("basic/v1/") ? A2UIBasicCatalog.catalog : try A2UICatalog.fromJSON(try A2UIFixtures.json(path))
        }
    }

    static func scenario(_ scenario: JSONValue) throws -> [String] {
        var problems = A2UIHarness.assertKnownKeys(
            scenario, ["action", "protocolVersion", "catalogPaths", "formats", "source", "turns"], "scenario"
        )
        let processor = try A2UIMessageProcessor(catalogs: try catalogs(scenario))
        processor.now = { Date(timeIntervalSince1970: 1_780_000_000) }
        var outbound: [JSONValue] = []
        let subscription = processor.onOutbound.subscribe { outbound.append($0) }
        defer { subscription.unsubscribe() }
        for (index, turn) in scenario["turns"].arrayValue.enumerated() {
            func fail(_ text: String) { problems.append("turn \(index): \(text)") }
            problems += A2UIHarness.assertKnownKeys(turn, [
                "userText", "modelChunks", "expectWire", "expectViewTree", "expectErrors", "uiOps", "expectDataModel", "expectOutbound",
            ], "turn")
            outbound.removeAll()
            var errors: [A2UIError] = []
            for part in turn["expectWire"].arrayValue {
                for message in part["a2ui"].arrayValue {
                    do { try processor.processThrowing(message) } catch let error as A2UIError { errors.append(error) }
                }
            }
            for (surfaceId, want) in turn["expectViewTree"].objectValue.entries {
                let tree = processor.resolver(surfaceId)?.snapshot()
                if want.isNull {
                    if processor.model.getSurface(surfaceId) != nil { fail("surface \(surfaceId) exists") }
                    continue
                }
                guard let tree, let root = tree.rootNode else {
                    fail("no tree for \(surfaceId)")
                    continue
                }
                problems += compare(viewNode(root, tree), want, "turn \(index) \(surfaceId)")
            }
            if turn.has("expectErrors"), errors.count != turn["expectErrors"].arrayValue.count {
                // Errors the turn's own messages raised; an outbound `error` is checked with the envelopes.
                if !turn["expectOutbound"].arrayValue.contains(where: { $0.has("error") }) {
                    fail("errors \(errors), expected \(turn["expectErrors"].serialized())")
                }
            }
            for op in turn["uiOps"].arrayValue {
                problems += A2UIHarness.assertKnownKeys(op, ["op", "surfaceId", "targetNode", "inputValue"], "uiOp")
                guard let resolver = processor.resolver(op["surfaceId"].stringValue),
                      let node = resolver.snapshot().ordered.first(where: { $0.componentId == op["targetNode"].stringValue })
                else {
                    fail("no node \(op["targetNode"]) on \(op["surfaceId"])")
                    continue
                }
                switch op["op"].stringValue {
                case "user_input":
                    do { try resolver.write(node.id, ["value"], op["inputValue"]) } catch { fail("input threw \(error)") }
                case "user_gesture":
                    guard let run = resolver.invoke(node.id, ["action"]) else {
                        fail("\(node.componentId) has no action")
                        continue
                    }
                    if case .failed(let error) = run.state { fail("the action failed: \(error)") }
                default:
                    fail("unknown op \(op["op"])")
                }
            }
            for (surfaceId, want) in turn["expectDataModel"].objectValue.entries {
                let have = processor.model.getSurface(surfaceId)?.dataModel.root ?? .null
                if have != want { fail("data model of \(surfaceId) is \(have.serialized()), expected \(want.serialized())") }
            }
            if turn.has("expectOutbound") {
                let want = turn["expectOutbound"].arrayValue
                if outbound.count != want.count || !zip(outbound, want).allSatisfy({ matches($0, $1) }) {
                    fail("outbound \(JSONValue.array(outbound).serialized()), expected \(JSONValue.array(want).serialized())")
                }
            }
        }
        return problems
    }

    /// Equality, where `{"$match": "any"}` matches anything present.
    static func matches(_ have: JSONValue, _ want: JSONValue) -> Bool {
        if case .object(let pattern) = want, pattern.count == 1, pattern["$match"] == "any" { return true }
        switch (have, want) {
        case (.object(let a), .object(let b)):
            return Set(a.keys) == Set(b.keys) && b.entries.allSatisfy { key, value in a[key].map { matches($0, value) } ?? false }
        case (.array(let a), .array(let b)):
            return a.count == b.count && zip(a, b).allSatisfy { matches($0, $1) }
        default:
            return have == want
        }
    }

    // MARK: view tree

    struct ViewNode {
        var node: A2UINode
        var children: [ViewNode]
    }

    static func viewNode(_ node: A2UINode, _ tree: A2UIResolvedSurface) -> ViewNode {
        func nodes(_ value: A2UIValue?) -> [A2UINode] {
            switch value {
            case .child(let id)?: return tree.nodes[id].map { [$0] } ?? []
            case .children(let ids, _)?: return ids.compactMap { tree.nodes[$0] }
            default: return []
            }
        }
        var children: [A2UINode] = []
        if node.state == .resolved {
            if node.prop("child") != nil {
                children = nodes(node.prop("child"))
            } else if node.type == "Tabs" {
                if case .list(let tabs)? = node.prop("tabs"), case .object(let first)? = tabs.first {
                    children = nodes(first.first { $0.name == "child" }?.value)
                }
            } else if node.type == "Modal" {
                children = nodes(node.prop("trigger"))
            } else {
                children = nodes(node.prop("children"))
            }
        }
        return ViewNode(node: node, children: children.map { viewNode($0, tree) })
    }

    static func scalar(_ node: A2UINode, _ name: String) -> JSONValue? {
        switch node.prop(name) {
        case .binding(let binding)?: return binding.value ?? .null
        case .literal(let literal)?: return literal
        default: return nil
        }
    }

    static func compare(_ view: ViewNode, _ want: JSONValue, _ at: String) -> [String] {
        var problems: [String] = []
        let node = view.node
        for (key, value) in want.objectValue.entries {
            let have: JSONValue?
            switch key {
            case "id": have = .string(node.componentId)
            case "type": have = node.type.map(JSONValue.string)
            case "state": have = .string(node.state.rawValue)
            case "occupiesLayout": have = .bool(node.state == .resolved)
            case "isValid": have = .bool(node.validation?.isValid ?? true)
            case "validationErrors": have = .array((node.validation?.errors ?? []).map(JSONValue.string))
            case "validationResults": have = .array(node.validation?.results ?? [])
            case "children": continue
            default: have = scalar(node, key)
            }
            if have != value { problems.append("\(at): \(key) is \(have?.serialized() ?? "absent"), expected \(value.serialized())") }
        }
        if let children = want["children"].array {
            if children.count != view.children.count {
                problems.append("\(at): \(view.children.count) children, expected \(children.count)")
            } else {
                for (index, (child, expected)) in zip(view.children, children).enumerated() {
                    problems += compare(child, expected, "\(at)/\(index)")
                }
            }
        }
        return problems
    }
}
