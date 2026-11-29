// What a resolved tree looks like to things that are not a native renderer:
// the stable JSON description of a tree, plain text, a component's visible
// label, and one-shot resolution of a self-contained surface (a tool card).
//
// The formats are the C# core's (`SlopCoder.A2UI/Presentation/Presentation.cs`
// in the slopcoder repo), pinned by the shared fixtures under
// `Tests/SlopcoderCoreTests/Fixtures/a2ui-slopcoder/`, which are copied from
// that repo byte for byte. Change them there first.

import Foundation

// MARK: - Tree description

/// A resolved tree as stable JSON.
public enum A2UITreeDescription {
    public static func describe(_ surface: A2UIResolvedSurface) -> JSONValue {
        var object: JSONObject = ["surfaceId": .string(surface.surfaceId)]
        object["root"] = surface.rootNode.map { describe($0, in: surface) } ?? .null
        if !surface.errors.isEmpty { object["errors"] = A2UIErrorList.describe(surface.errors) }
        return .object(object)
    }

    public static func describe(_ node: A2UINode, in surface: A2UIResolvedSurface) -> JSONValue {
        var object: JSONObject = ["position": .string(node.position), "id": .string(node.componentId)]
        if node.instanceId != node.componentId { object["instance"] = .string(node.instanceId) }
        if let type = node.type { object["type"] = .string(type) }
        if node.state != .resolved { object["state"] = .string(node.state.rawValue) }
        if node.dataPath != "/" { object["dataPath"] = .string(node.dataPath) }
        if !node.props.isEmpty {
            var props = JSONObject()
            for field in node.props { props[field.name] = describe(field.value, in: surface) }
            object["props"] = .object(props)
        }
        if let accessibility = node.accessibility { object["accessibility"] = accessibility }
        if let metadata = node.metadata { object["metadata"] = metadata }
        if let validation = node.validation, !validation.checks.isEmpty {
            object["checks"] = .array(validation.checks)
            object["valid"] = .bool(validation.isValid)
        }
        if node.isPending { object["pending"] = true }
        return .object(object)
    }

    private static func describe(_ value: A2UIValue, in surface: A2UIResolvedSurface) -> JSONValue {
        func node(_ id: A2UINodeID) -> JSONValue { surface.nodes[id].map { describe($0, in: surface) } ?? .null }
        switch value {
        case .child(let id):
            return ["child": node(id)]
        case .children(let ids, let template):
            var object = JSONObject()
            if let template { object["template"] = .string(template) }
            object["children"] = .array(ids.map(node))
            return .object(object)
        case .action(let action):
            return ["action": action.definition]
        case .binding(let binding):
            var object: JSONObject = ["value": binding.value ?? .null]
            if let path = binding.path { object["binding"] = .string(path) }
            if binding.pending { object["pending"] = true }
            if let code = binding.errorCode { object["error"] = .string(code) }
            return .object(object)
        case .literal(let literal):
            return ["value": literal]
        case .list, .object:
            var object: JSONObject = ["value": A2UIValue.flattened(value, positions: surface.positions)]
            let nested = A2UINodeResolver.childPositions([A2UIField("", value)]).map(\.0)
            if !nested.isEmpty { object["nodes"] = .array(nested.map(node)) }
            if A2UINode.pending(value) { object["pending"] = true }
            return .object(object)
        }
    }
}

/// Errors as the shared fixtures pin them: code, surfaceId and path only.
public enum A2UIErrorList {
    public static func describe(_ error: A2UIError) -> JSONValue {
        var object: JSONObject = ["code": .string(error.code ?? error.wireCode)]
        if let surfaceId = error.surfaceId { object["surfaceId"] = .string(surfaceId) }
        if let path = error.path { object["path"] = .string(path) }
        return .object(object)
    }

    public static func describe(_ errors: [A2UIError]) -> JSONValue { .array(errors.map(describe)) }
}

extension A2UIResolvedSurface {
    /// Every mounted node's position, by id.
    public var positions: [A2UINodeID: String] { nodes.mapValues(\.position) }
}

extension A2UINode {
    static func pending(_ value: A2UIValue) -> Bool {
        switch value {
        case .binding(let binding): return binding.pending
        case .list(let items): return items.contains(where: pending)
        case .object(let fields): return fields.contains { pending($0.value) }
        default: return false
        }
    }
}

// MARK: - Plain text

/// A resolved surface, or a subtree, as plain text: for a terminal, a chat
/// channel, search, and the label of a pressed component.
public enum A2UIPlainText {
    public static func describe(_ surface: A2UIResolvedSurface) -> String {
        surface.rootNode.map { describe($0, in: surface) } ?? ""
    }

    public static func describe(_ node: A2UINode, in surface: A2UIResolvedSurface) -> String {
        var lines: [String] = []
        block(node, surface, &lines, indent: 0)
        return lines.map(trimmingEnd).joined(separator: "\n")
    }

    /// Nodes flattened to one line: block breaks become single spaces.
    public static func inline(_ nodes: [A2UINode], in surface: A2UIResolvedSurface) -> String {
        var lines: [String] = []
        for node in nodes { block(node, surface, &lines, indent: 0) }
        return lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The text a person saw on a component: its children as one line (a
    /// Button's label), else its accessibility label, else its own text.
    /// The first instance is taken, depth first; a component defined but not
    /// mounted is resolved on its own at the root scope. Nil when the surface
    /// does not define it.
    public static func visibleLabel(_ componentId: String, in resolver: A2UINodeResolver) -> String? {
        let tree = resolver.snapshot()
        if let node = tree.ordered.first(where: { $0.componentId == componentId || $0.instanceId == componentId }) {
            return visibleLabel(node, in: tree)
        }
        guard resolver.surface.components.get(componentId) != nil else { return nil }
        let detached = A2UINodeResolver(surface: resolver.surface, routes: false, rootId: componentId)
        defer { detached.dispose() }
        let alone = detached.snapshot()
        return alone.rootNode.map { visibleLabel($0, in: alone) }
    }

    public static func visibleLabel(_ node: A2UINode, in surface: A2UIResolvedSurface) -> String {
        let children = node.children.compactMap { surface.nodes[$0] }
        if !children.isEmpty { return inline(children, in: surface) }
        if let label = node.accessibility?["label"].string, !label.isEmpty { return label }
        return inline([node], in: surface)
    }

    // MARK: rules

    private static func trimmingEnd(_ text: String) -> String {
        var scalars = Substring(text)
        while let last = scalars.last, last.isWhitespace { scalars.removeLast() }
        return String(scalars)
    }

    /// A property's value, or nil for a child, child list or action.
    private static func value(_ node: A2UINode, _ name: String, _ surface: A2UIResolvedSurface) -> JSONValue? {
        switch node.prop(name) {
        case nil, .child?, .children?, .action?: return nil
        case let value?: return A2UIValue.flattened(value, positions: surface.positions)
        }
    }

    private static func text(_ node: A2UINode, _ name: String, _ surface: A2UIResolvedSurface) -> String {
        A2UINumberText.interpolated(value(node, name, surface))
    }

    private static func block(_ node: A2UINode, _ surface: A2UIResolvedSurface, _ lines: inout [String], indent: Int) {
        if A2UICoercion.bool(node.accessibility?["hidden"]) { return }
        let pad = String(repeating: " ", count: indent * 2)
        func line(_ text: String) {
            for part in text.split(separator: "\n", omittingEmptySubsequences: false) { lines.append(pad + part) }
        }
        if node.state == .pending {
            line("…")
            return
        }
        if node.state == .cyclic { return }
        let children = node.children.compactMap { surface.nodes[$0] }
        func labelled(_ label: String, _ value: String) -> String {
            label.isEmpty ? value : value.isEmpty ? label + ":" : "\(label): \(value)"
        }
        func optional(_ candidates: String...) -> String {
            candidates.first { !$0.isEmpty }.map { ": " + $0 } ?? ""
        }
        switch node.type {
        case "Text":
            let value = text(node, "text", surface)
            if !value.isEmpty { line(value) }
        case "Image":
            line("[image\(optional(text(node, "description", surface), text(node, "url", surface)))]")
        case "Icon":
            let name: String
            if case .object(let object)? = value(node, "name", surface) {
                name = A2UINumberText.interpolated(object["path"])
            } else {
                name = text(node, "name", surface)
            }
            line("[icon: \(name)]")
        case "Video":
            line("[video\(optional(text(node, "url", surface)))]")
        case "AudioPlayer":
            line("[audio\(optional(text(node, "description", surface), text(node, "url", surface)))]")
        case "Divider":
            line("---")
        case "Row":
            let row = inline(children, in: surface)
            if !row.isEmpty { line(row) }
        case "Button":
            line("[\(inline(children, in: surface))]")
        case "CheckBox":
            line(trimmingEnd("[\(A2UICoercion.bool(value(node, "value", surface)) ? "x" : " ")] \(text(node, "label", surface))"))
        case "TextField", "DateTimeInput", "Slider":
            line(labelled(text(node, "label", surface), text(node, "value", surface)))
        case "ChoicePicker":
            let selected = value(node, "value", surface)?.array ?? []
            let options = value(node, "options", surface)?.array ?? []
            let names = selected.map { item -> String in
                let text = A2UINumberText.interpolated(item)
                if let option = options.first(where: { $0.object != nil && A2UINumberText.interpolated($0["value"]) == text }) {
                    return A2UINumberText.interpolated(option["label"])
                }
                return text
            }
            line(labelled(text(node, "label", surface), names.joined(separator: ", ")))
        case "Tabs":
            for tab in value(node, "tabs", surface)?.array ?? [] {
                line(A2UINumberText.interpolated(tab["title"]) + ":")
                if let position = tab["child"]["@node"].string, let child = children.first(where: { $0.position == position }) {
                    block(child, surface, &lines, indent: indent + 1)
                }
            }
        case "Modal":
            for child in children.prefix(1) { block(child, surface, &lines, indent: indent) }
        case "Column", "List", "Card":
            for child in children { block(child, surface, &lines, indent: indent) }
        default:
            // A component without a rule: its scalar values on one line, then its children.
            var scalars: [String] = []
            for field in node.props {
                let scalar: JSONValue?
                switch field.value {
                case .literal(let literal): scalar = literal
                case .binding(let binding): scalar = binding.value
                default: scalar = nil
                }
                switch scalar {
                case .string?, .number?, .bool?:
                    let text = A2UINumberText.interpolated(scalar)
                    if !text.isEmpty { scalars.append(text) }
                default: break
                }
            }
            if !scalars.isEmpty { line(scalars.joined(separator: " · ")) }
            for child in children { block(child, surface, &lines, indent: indent) }
        }
    }
}

// MARK: - One-shot resolution

/// What one-shot resolution came to: the tree, and what was refused.
public struct A2UIOneShotResult: Hashable, Sendable {
    public var surfaceId: String?
    public var tree: A2UIResolvedSurface?
    /// The errors processing reported, one per refused message, then the
    /// ones resolution reported.
    public var errors: [A2UIError]
}

/// Resolves a self-contained surface — normally one `createSurface`, as a
/// tool card is — without a long-lived processor. Nothing is routed to the
/// agent: a call the renderer cannot run fails rather than waits.
public enum A2UIOneShot {
    /// `validation` defaults to relaxed, so a card can be drawn while incomplete.
    public static func resolve(
        _ messages: JSONValue, catalogs: [A2UICatalog], validation: A2UIValidationConfig? = .relaxed,
        limits: A2UIProcessingLimits = A2UIProcessingLimits(), now: @escaping @Sendable () -> Date = { Date() }
    ) -> A2UIOneShotResult {
        let processor: A2UIMessageProcessor
        do {
            processor = try A2UIMessageProcessor(catalogs: catalogs, options: A2UIProcessorOptions(validation: validation, limits: limits))
        } catch let error as A2UIError {
            return A2UIOneShotResult(surfaceId: nil, tree: nil, errors: [error])
        } catch {
            return A2UIOneShotResult(surfaceId: nil, tree: nil, errors: [])
        }
        processor.now = now
        var errors: [A2UIError] = []
        for message in messages.array ?? [messages] {
            do {
                try processor.process(message)
            } catch let error as A2UIError {
                errors.append(error)
            } catch {}
        }
        guard let surface = processor.model.all.first else { return A2UIOneShotResult(surfaceId: nil, tree: nil, errors: errors) }
        let resolver = A2UINodeResolver(surface: surface, routes: false, now: now)
        defer { resolver.dispose() }
        let tree = resolver.snapshot()
        return A2UIOneShotResult(surfaceId: surface.id, tree: tree, errors: errors + tree.errors)
    }

    /// One-shot results kept by the messages' content, so an unchanged card
    /// returns an equal tree without resolving again. Least recently used
    /// entries go first. Owned by one isolation domain, as the models are.
    public final class Cache {
        private let catalogs: [A2UICatalog]
        private let capacity: Int
        private let validation: A2UIValidationConfig?
        private var entries: [String: (result: A2UIOneShotResult, used: Int)] = [:]
        private var clock = 0

        public init(catalogs: [A2UICatalog], capacity: Int = 512, validation: A2UIValidationConfig? = .relaxed) {
            self.catalogs = catalogs
            self.capacity = max(1, capacity)
            self.validation = validation
        }

        public func resolve(_ messages: JSONValue) -> A2UIOneShotResult {
            let key = messages.canonicalText
            clock += 1
            if let hit = entries[key] {
                entries[key] = (hit.result, clock)
                return hit.result
            }
            let result = A2UIOneShot.resolve(messages, catalogs: catalogs, validation: validation)
            entries[key] = (result, clock)
            if entries.count > capacity, let oldest = entries.min(by: { $0.value.used < $1.value.used })?.key {
                entries[oldest] = nil
            }
            return result
        }
    }
}

extension JSONValue {
    /// Compact JSON with object keys sorted: equal values, equal text.
    var canonicalText: String {
        switch self {
        case .object(let object):
            let keys = object.keys.sorted()
            return "{" + keys.map { JSONValue.string($0).serialized() + ":" + (object[$0] ?? .null).canonicalText }.joined(separator: ",") + "}"
        case .array(let items):
            return "[" + items.map(\.canonicalText).joined(separator: ",") + "]"
        default:
            return serialized()
        }
    }
}
