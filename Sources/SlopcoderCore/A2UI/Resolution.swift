// The resolution layer (blueprint §F and the node resolution feature
// blueprint): a surface's flat component map and data model, resolved into a
// tree of nodes with ready-to-use values.
//
// Two forms. `A2UINodeResolver` keeps a live tree for one surface: one node
// object per position, kept across updates, re-resolved only when what it
// read changes, and telling its listeners — so a write from a text field
// costs the nodes that read the written path and no others. `A2UIResolvedSurface`
// is a value: the tree at one moment, `Hashable` and `Sendable`, which a
// SwiftUI row can compare to skip a redraw.
//
// Properties are classified by the component's schema, never by name: a
// `Dynamic*` property is a binding, an `Action` an action, a `ComponentId` or
// `ChildList` a child reference, anything else its literal value.

import Foundation

public struct A2UINodeID: Hashable, Sendable, Comparable, CustomStringConvertible {
    public let raw: Int
    public static func < (a: A2UINodeID, b: A2UINodeID) -> Bool { a.raw < b.raw }
    public var description: String { "n\(raw)" }
}

/// A dynamic property's current value.
public struct A2UIBindingValue: Hashable, Sendable {
    /// Nil while undefined, or pending.
    public var value: JSONValue?
    /// The absolute pointer a write lands at; nil when the payload bound no path.
    public var path: String?
    /// Waiting on an agent function.
    public var pending: Bool
    /// The error code when evaluating it failed.
    public var errorCode: String?
    /// What the catalog declares the property to be. `value` is left as it
    /// resolved; a renderer draws it through the accessor for the kind.
    public var kind: A2UIValueKind

    public var writable: Bool { path != nil }
    public var isBoolean: Bool { kind == .boolean }

    /// A `DynamicBoolean` as drawn: `A2UICoercion.bool`.
    public var boolValue: Bool { A2UICoercion.bool(value) }
    /// A `DynamicString` as drawn: null is "", numbers in ECMAScript spelling,
    /// objects as compact JSON (as `formatString` interpolates).
    public var textValue: String { A2UINumberText.interpolated(value) }
    /// A `DynamicNumber` as drawn: numeric strings parsed, anything else 0.
    public var numberValue: Double { A2UICoercion.number(value, strict: false) ?? 0 }
    /// A `DynamicStringList` as drawn: each item as text; a lone value is a list of one.
    public var stringListValue: [String] {
        switch value {
        case nil, .null?: return []
        case .array(let items)?: return items.map { A2UINumberText.interpolated($0) }
        case let other?: return [A2UINumberText.interpolated(other)]
        }
    }

    public init(value: JSONValue?, path: String? = nil, pending: Bool = false, errorCode: String? = nil, kind: A2UIValueKind = .any) {
        self.value = value
        self.path = path
        self.pending = pending
        self.errorCode = errorCode
        self.kind = kind
    }
}

/// What a catalog declares a dynamic property to be.
public enum A2UIValueKind: String, Hashable, Sendable {
    case string, number, boolean, stringList, any
}

/// An action property: invoking it resolves the payload then, in the node's scope.
public struct A2UIActionValue: Hashable, Sendable {
    public var componentId: String
    /// Where the action sits among the component's properties.
    public var property: [String]
    /// The action as written, unevaluated.
    public var definition: JSONValue
}

public indirect enum A2UIValue: Hashable, Sendable {
    case literal(JSONValue)
    case binding(A2UIBindingValue)
    case action(A2UIActionValue)
    case child(A2UINodeID)
    /// A `ChildList`; `template` is the absolute data path a template expands over.
    case children([A2UINodeID], template: String?)
    case list([A2UIValue])
    case object([A2UIField])
}

public struct A2UIField: Hashable, Sendable {
    public var name: String
    public var value: A2UIValue

    public init(_ name: String, _ value: A2UIValue) {
        self.name = name
        self.value = value
    }
}

public enum A2UINodeState: String, Hashable, Sendable {
    case resolved
    case pending
    case unknownType = "unknown-type"
    case cyclic
}

/// What a component's checks came to.
public struct A2UIValidationState: Hashable, Sendable {
    public var isValid: Bool
    /// Messages of the failed `error` results, in rule order.
    public var errors: [String]
    /// Every failed result, in rule order.
    public var results: [JSONValue]
    /// The first failed result, or `{"valid": true}`.
    public var first: JSONValue
    /// One result per rule, in rule order: `{"valid": true}` for a passing
    /// rule, `{"valid": true, "pending": true}` for one waiting on the agent.
    public var checks: [JSONValue]
    /// Whether a rule waits on the agent.
    public var pending: Bool
}

/// One node at one moment.
public struct A2UINode: Hashable, Sendable {
    public var id: A2UINodeID
    /// Names the component at this data scope; distinct among siblings.
    public var instanceId: String
    public var componentId: String
    /// The component type; nil for a pending node, whose definition has not arrived.
    public var type: String?
    public var state: A2UINodeState
    public var dataPath: String
    public var catalogId: String?
    /// Where the node sits: `root`, `root/child`, `root/children/0`,
    /// `root/tabs/1/child` — the property path from its parent.
    public var position: String
    public var props: [A2UIField]
    /// The component's `@metadata` envelope.
    public var metadata: JSONValue?
    /// The resolved `@accessibility`, `hidden` coerced to a boolean.
    public var accessibility: JSONValue?
    public var validation: A2UIValidationState?
    /// Child nodes in the order the props name them.
    public var children: [A2UINodeID]

    public func prop(_ name: String) -> A2UIValue? { props.first { $0.name == name }?.value }

    /// Whether a property or a check waits on the agent.
    public var isPending: Bool {
        props.contains { Self.pending($0.value) } || validation?.pending == true
    }
}

/// A resolved surface as a value: every mounted node, by id.
public struct A2UIResolvedSurface: Hashable, Sendable {
    public var surfaceId: String
    public var root: A2UINodeID?
    public var nodes: [A2UINodeID: A2UINode]
    /// What resolution reported, in order.
    public var errors: [A2UIError]

    public func node(_ id: A2UINodeID) -> A2UINode? { nodes[id] }
    public var rootNode: A2UINode? { root.flatMap { nodes[$0] } }

    /// Every mounted node, depth first, children in property order.
    public var ordered: [A2UINode] { root.map(subtree) ?? [] }

    public func node(at position: String) -> A2UINode? { nodes.values.first { $0.position == position } }

    /// The nodes below `id`, depth first, `id` included.
    public func subtree(_ id: A2UINodeID) -> [A2UINode] {
        guard let node = nodes[id] else { return [] }
        return [node] + node.children.flatMap(subtree)
    }
}

/// What a write or an update changed.
public struct A2UIChangeSet: Hashable, Sendable {
    /// Retained nodes whose props changed.
    public var updated: [A2UINodeID] = []
    public var created: [A2UINodeID] = []
    public var destroyed: [A2UINodeID] = []
    public var rootChanged = false

    public var isEmpty: Bool { updated.isEmpty && created.isEmpty && destroyed.isEmpty && !rootChanged }
}

/// What a property's schema makes it.
indirect enum A2UIPropertyShape: Hashable, Sendable {
    case dynamic(A2UIValueKind)
    case action, child, childList, checks, literal

    var isDynamic: Bool { if case .dynamic = self { return true } else { return false } }
    case list(A2UIPropertyShape)
    case object([String: A2UIPropertyShape])
}

/// Reads shapes off a catalog's component schemas.
final class A2UIShapes {
    private let validator: A2UIPayloadValidator
    private var cache: [String: [String: A2UIPropertyShape]] = [:]

    init(catalog: A2UICatalog) {
        validator = A2UIPayloadValidator(catalog: catalog)
    }

    static let dynamicKinds: [String: A2UIValueKind] = [
        "DynamicString": .string, "DynamicNumber": .number, "DynamicBoolean": .boolean, "DynamicStringList": .stringList,
        "DynamicValue": .any, "DataBinding": .any, "FunctionCall": .any,
    ]

    func shapes(_ type: String) -> [String: A2UIPropertyShape] {
        if let cached = cache[type] { return cached }
        var result: [String: A2UIPropertyShape] = [:]
        if let schema = validator.catalog.components[type]?.schema {
            collect(schema, document: "catalog.json", into: &result, depth: 0)
        }
        cache[type] = result
        return result
    }

    private func collect(_ schema: JSONValue, document: String, into result: inout [String: A2UIPropertyShape], depth: Int) {
        guard depth < 16 else { return }
        for (key, subschema) in schema["properties"].objectValue.entries where result[key] == nil || result[key] == .literal {
            result[key] = shape(subschema, document: document, depth: depth + 1)
        }
        for part in schema["allOf"].arrayValue { collect(part, document: document, into: &result, depth: depth + 1) }
        if let ref = schema["$ref"].string, let target = validator.resolveRef(ref, from: document) {
            collect(target.value, document: target.document, into: &result, depth: depth + 1)
        }
    }

    func shape(_ schema: JSONValue, document: String, depth: Int) -> A2UIPropertyShape {
        guard depth < 24 else { return .literal }
        if let ref = schema["$ref"].string {
            let name = ref.split(separator: "/").last.map(String.init) ?? ""
            let common = ref.contains("common_types.json") || document == "common_types.json"
                || (ref.hasPrefix("#/$defs/") && !validator.catalog.document["$defs"].has(name))
            if common {
                if let kind = Self.dynamicKinds[name] { return .dynamic(kind) }
                switch name {
                case "Action": return .action
                case "ComponentId", "Child": return .child
                case "ChildList": return .childList
                case "CheckRule": return .literal
                case "AccessibilityAttributes":
                    return .object(["label": .dynamic(.string), "description": .dynamic(.string), "hidden": .dynamic(.boolean)])
                default: break
                }
            }
            if let target = validator.resolveRef(ref, from: document) {
                return shape(target.value, document: target.document, depth: depth + 1)
            }
            return .literal
        }
        for combiner in ["oneOf", "anyOf"] {
            let branches = schema[combiner].arrayValue.map { shape($0, document: document, depth: depth + 1) }
            if let typed = branches.first(where: { $0.isDynamic && $0 != .dynamic(.any) }) { return typed }
            if branches.contains(.dynamic(.any)) {
                // An inline union of a primitive and a binding or call takes
                // the primitive's kind (a boolean one is a DynamicBoolean).
                let types = schema[combiner].arrayValue.compactMap { $0["type"].string }
                for (type, kind) in [("boolean", A2UIValueKind.boolean), ("number", .number), ("integer", .number), ("string", .string)]
                where types.contains(type) {
                    return .dynamic(kind)
                }
                return .dynamic(.any)
            }
            if let first = branches.first(where: { $0 != .literal }) { return first }
        }
        if let items = schema["items"].object.map(JSONValue.object) {
            let inner = shape(items, document: document, depth: depth + 1)
            return inner == .literal ? .literal : .list(inner)
        }
        var fields: [String: A2UIPropertyShape] = [:]
        collect(schema, document: document, into: &fields, depth: depth + 1)
        if fields.values.contains(where: { $0 != .literal }) { return .object(fields) }
        return .literal
    }
}

/// A live node: one position in the tree. Internal: the incremental
/// engine behind `A2UINodeResolver.snapshot()`, never the renderer's API.
final class A2UIComponentNode {
    let id: A2UINodeID
    let instanceId: String
    let componentId: String
    let type: String?
    let state: A2UINodeState
    let scope: A2UIScope
    let catalogId: String?
    private(set) var props: [A2UIField] = []
    private(set) var metadata: JSONValue?
    private(set) var accessibility: JSONValue?
    private(set) var validation: A2UIValidationState?
    private(set) var disposed = false
    private(set) var children: [A2UIComponentNode] = []
    /// Kept as the parent resolves: `root`, `root/child`, `root/tabs/1/child`.
    var position = ""

    let onProps = A2UIEventSource<[A2UIField]>()
    let onMetadata = A2UIEventSource<JSONValue?>()
    let onDestroyed = A2UIEventSource<Void>()

    /// What resolving this node read.
    var reads: [A2UIPointer] = []
    var structuralReads: [A2UIPointer] = []
    var awaitedCalls: Set<String> = []
    var rememberedFailures: Set<String> = []
    /// The component ids this node asked for as children.
    var requestedIds: Set<String> = []
    /// The component model it was built from, so a replaced model is seen.
    weak var model: A2UIComponentModel?
    let ancestry: [String]

    init(id: A2UINodeID, instanceId: String, componentId: String, type: String?, state: A2UINodeState, scope: A2UIScope,
         catalogId: String?, model: A2UIComponentModel?, ancestry: [String]) {
        self.id = id
        self.instanceId = instanceId
        self.componentId = componentId
        self.type = type
        self.state = state
        self.scope = scope
        self.catalogId = catalogId
        self.model = model
        self.ancestry = ancestry
    }

    var dataPath: String { scope.path }
    var isPlaceholder: Bool { state != .resolved }

    /// The node as a value; `position` is filled in by the resolver's snapshot.
    var snapshot: A2UINode {
        A2UINode(
            id: id, instanceId: instanceId, componentId: componentId, type: type, state: state, dataPath: scope.path,
            catalogId: catalogId, position: position, props: props, metadata: metadata, accessibility: accessibility, validation: validation,
            children: children.map(\.id)
        )
    }

    /// Sets new props; whether they differ from the old ones.
    @discardableResult
    func assign(props newProps: [A2UIField], accessibility newAccessibility: JSONValue? = nil, validation newValidation: A2UIValidationState?, children newChildren: [A2UIComponentNode], metadata newMetadata: JSONValue?, notify: Bool) -> (props: Bool, metadata: Bool) {
        let propsChanged = newProps != props || newValidation != validation || newAccessibility != accessibility
        let metadataChanged = newMetadata != metadata
        props = newProps
        accessibility = newAccessibility
        validation = newValidation
        children = newChildren
        metadata = newMetadata
        if notify, propsChanged { onProps.emit(newProps) }
        if notify, metadataChanged { onMetadata.emit(newMetadata) }
        return (propsChanged, metadataChanged)
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        for child in children { child.dispose() }
        onDestroyed.emit(())
        onProps.removeAll()
        onMetadata.removeAll()
        onDestroyed.removeAll()
    }

    func touched(by write: A2UIPointer) -> Bool {
        for read in reads where read.hasPrefix(write) || write.hasPrefix(read) { return true }
        for read in structuralReads {
            if read.hasPrefix(write) { return true }
            if write.segments.count == read.segments.count + 1, write.hasPrefix(read) { return true }
        }
        return false
    }
}

public final class A2UINodeResolver {
    public let surface: A2UISurfaceModel
    let runtime: A2UISurfaceRuntime?
    /// The component the tree hangs from: the surface's `root`, or another
    /// one resolved on its own.
    let rootId: String
    var now: @Sendable () -> Date = { Date() }
    var openURL: (@Sendable (URL) -> Bool)?
    /// Whether calls the renderer cannot run go to the agent. Off for a
    /// one-shot resolution, which has nothing to wait in.
    var routes = true
    var kind: A2UIEvaluationKind = .binding

    private(set) var root: A2UIComponentNode?
    let onRoot = A2UIEventSource<A2UIComponentNode?>()
    /// After each refresh that changed something: what it changed. A renderer
    /// re-reads the nodes in `updated` and `created`; the rest are as they were.
    let onChange = A2UIEventSource<A2UIChangeSet>()
    /// What the last refresh changed.
    public private(set) var lastChanges = A2UIChangeSet()
    /// Counts the refreshes that changed the tree. A renderer re-takes
    /// `snapshot()` after processing input, writing or invoking when this
    /// moved, and draws by comparing trees.
    public private(set) var version = 0
    /// Every error resolution reported, in order.
    public private(set) var errors: [A2UIError] = []

    private var nodes: [A2UINodeID: A2UIComponentNode] = [:]
    private var shapes: [String: A2UIShapes] = [:]
    private var dirty = Set<A2UINodeID>()
    private var structureDirty = false
    private var subscriptions: [A2UISubscription] = []
    private var disposed = false
    private var changes = A2UIChangeSet()
    private var accumulated = A2UIChangeSet()
    private static let counter = Locked(0)

    public convenience init(
        surface: A2UISurfaceModel, runtime: A2UISurfaceRuntime? = nil, routes: Bool = true,
        now: @escaping @Sendable () -> Date = { Date() }, openURL: (@Sendable (URL) -> Bool)? = nil
    ) {
        self.init(surface: surface, runtime: runtime, routes: routes, rootId: surface.rootId, now: now, openURL: openURL)
    }

    init(
        surface: A2UISurfaceModel, runtime: A2UISurfaceRuntime? = nil, routes: Bool = true, rootId: String,
        now: @escaping @Sendable () -> Date = { Date() }, openURL: (@Sendable (URL) -> Bool)? = nil
    ) {
        self.surface = surface
        self.rootId = rootId
        self.runtime = runtime
        self.routes = routes
        self.now = now
        self.openURL = openURL
        subscriptions.append(surface.dataModel.onWrite.subscribe { [weak self] pointer in self?.dataWritten(pointer) })
        subscriptions.append(surface.components.onChanged.subscribe { [weak self] id in self?.componentChanged(id) })
        subscriptions.append(surface.onUpdateEnd.subscribe { [weak self] in self?.flush() })
        if let runtime {
            subscriptions.append(runtime.onSettled.subscribe { [weak self] settled in self?.callSettled(settled.key, settled.error) })
        }
        structureDirty = true
        flush()
        lastChanges = A2UIChangeSet()
    }

    func node(_ id: A2UINodeID) -> A2UIComponentNode? { nodes[id] }

    var allNodes: [A2UIComponentNode] { nodes.values.sorted { $0.id < $1.id } }

    /// The tree as a value.
    public func snapshot() -> A2UIResolvedSurface {
        var values: [A2UINodeID: A2UINode] = [:]
        if let root {
            var stack = [root]
            while let node = stack.popLast() {
                guard values[node.id] == nil else { continue }
                values[node.id] = node.snapshot
                stack.append(contentsOf: node.children)
            }
        }
        return A2UIResolvedSurface(surfaceId: surface.id, root: root?.id, nodes: values, errors: errors)
    }

    /// The root node's id, or nil before the root is defined.
    public var rootID: A2UINodeID? { root?.id }

    /// One mounted node as a value, without taking the whole tree: what a
    /// renderer re-reads for each id a change set names.
    public func snapshot(of id: A2UINodeID) -> A2UINode? { nodes[id]?.snapshot }

    /// What changed since the last call, across every refresh in between
    /// (one `process` call can refresh once per message). A node created
    /// and destroyed in between is in neither list.
    public func takeChanges() -> A2UIChangeSet {
        defer { accumulated = A2UIChangeSet() }
        return accumulated
    }

    private func accumulate(_ step: A2UIChangeSet) {
        let destroyed = Set(step.destroyed)
        let unseen = destroyed.intersection(accumulated.created)
        accumulated.created = accumulated.created.filter { !destroyed.contains($0) } + step.created
        accumulated.updated = accumulated.updated.filter { !destroyed.contains($0) }
        let known = Set(accumulated.updated).union(accumulated.created)
        accumulated.updated += step.updated.filter { !known.contains($0) }
        accumulated.destroyed += step.destroyed.filter { !unseen.contains($0) }
        accumulated.rootChanged = accumulated.rootChanged || step.rootChanged
    }

    /// Sets a node's position, and its descendants' where that moves them.
    private func place(_ node: A2UIComponentNode, at position: String) {
        guard node.position != position else { return }
        node.position = position
        placeChildren(of: node)
    }

    private func placeChildren(of node: A2UIComponentNode) {
        let byId = Dictionary(node.children.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (id, path) in Self.childPositions(node.props) {
            if let child = byId[id] { place(child, at: node.position + "/" + path) }
        }
    }

    /// Each child a node's props name, with its property path.
    static func childPositions(_ fields: [A2UIField]) -> [(A2UINodeID, String)] {
        var out: [(A2UINodeID, String)] = []
        func visit(_ value: A2UIValue, _ path: String) {
            switch value {
            case .child(let id): out.append((id, path))
            case .children(let ids, _): for (index, id) in ids.enumerated() { out.append((id, path + "/" + String(index))) }
            case .list(let items): for (index, item) in items.enumerated() { visit(item, path + "/" + String(index)) }
            case .object(let inner): for field in inner { visit(field.value, path + "/" + field.name) }
            case .literal, .binding, .action: break
            }
        }
        for field in fields { visit(field.value, field.name) }
        return out
    }

    public func dispose() {
        guard !disposed else { return }
        disposed = true
        for subscription in subscriptions { subscription.unsubscribe() }
        subscriptions.removeAll()
        root?.dispose()
        root = nil
        nodes.removeAll()
    }

    // MARK: events

    private func dataWritten(_ pointer: A2UIPointer) {
        for node in nodes.values where node.touched(by: pointer) { dirty.insert(node.id) }
        flushIfIdle()
    }

    private func componentChanged(_ id: String) {
        if id == rootId { structureDirty = true }
        for node in nodes.values where node.componentId == id || node.requestedIds.contains(id) { dirty.insert(node.id) }
        flushIfIdle()
    }

    private func callSettled(_ key: String, _ error: A2UIError?) {
        for node in nodes.values where node.awaitedCalls.contains(key) {
            if error != nil { node.rememberedFailures.insert(key) }
            dirty.insert(node.id)
        }
        flushIfIdle()
    }

    private func flushIfIdle() {
        if surface.updateDepth == 0 { flush() }
    }

    // MARK: resolving

    private func shapes(for catalogId: String) -> A2UIShapes? {
        if let cached = shapes[catalogId] { return cached }
        guard let catalog = surface.availableCatalogs[catalogId] else { return nil }
        let made = A2UIShapes(catalog: catalog)
        shapes[catalogId] = made
        return made
    }

    private func nextId() -> A2UINodeID {
        A2UINodeID(raw: Self.counter.withLock { value in
            value += 1
            return value
        })
    }

    /// Re-resolves what changed, top down, keeping every node whose position
    /// and component are unchanged.
    public func flush() {
        guard !disposed, structureDirty || !dirty.isEmpty else { return }
        changes = A2UIChangeSet()
        let rootModel = surface.components.get(rootId)
        if structureDirty || root.map({ $0.model !== rootModel || dirty.contains($0.id) }) ?? (rootModel != nil) {
            structureDirty = false
            let old = root
            if let old, old.model === rootModel, old.state == .resolved {
                refresh(old)
            } else {
                old.map(retire)
                root = rootModel == nil ? nil : build(componentId: rootId, scope: .root, ancestry: [], instanceId: rootId)
                if let root { place(root, at: rootId == surface.rootId ? "root" : rootId) }
                if old !== root {
                    changes.rootChanged = true
                    onRoot.emit(root)
                }
            }
        }
        if let root { walk(root) }
        dirty.removeAll()
        lastChanges = changes
        if !changes.isEmpty {
            accumulate(changes)
            version += 1
            onChange.emit(changes)
        }
    }

    private func walk(_ node: A2UIComponentNode) {
        if dirty.contains(node.id) {
            dirty.remove(node.id)
            refresh(node)
        }
        for child in node.children { walk(child) }
    }

    private func retire(_ node: A2UIComponentNode) {
        func remove(_ node: A2UIComponentNode) {
            nodes[node.id] = nil
            changes.destroyed.append(node.id)
            for child in node.children { remove(child) }
        }
        remove(node)
        node.dispose()
    }

    private func report(_ error: A2UIError) {
        var error = error
        if error.surfaceId == nil, error.functionCallId == nil { error.surfaceId = surface.id }
        errors.append(error)
        // The surface's onError carries every one; the tree keeps the latest.
        if errors.count > 256 { errors.removeFirst(errors.count - 256) }
        surface.onError.emit(error)
    }

    func build(componentId: String, scope: A2UIScope, ancestry: [String], instanceId: String) -> A2UIComponentNode {
        let key = componentId + "\u{0}" + scope.path
        let model = surface.components.get(componentId)
        let state: A2UINodeState
        let type = model?.type
        if ancestry.contains(key) || ancestry.count > A2UILimits.maxResolvedDepth {
            state = .cyclic
            report(A2UIError(.validation, "Component '\(componentId)' repeats an ancestor at '\(scope.path)'.", code: "CYCLIC_REFERENCE"))
        } else if let model {
            if surface.availableCatalogs[model.catalogId]?.components[model.type] == nil {
                state = .unknownType
                report(A2UIError(
                    .validation, "Component '\(componentId)' has type '\(model.type)', which its catalog does not define.",
                    code: "UNKNOWN_COMPONENT_TYPE"
                ))
            } else {
                state = .resolved
            }
        } else {
            state = .pending
        }
        let node = A2UIComponentNode(
            id: nextId(), instanceId: instanceId, componentId: componentId, type: type, state: state, scope: scope,
            catalogId: model?.catalogId, model: state == .cyclic ? nil : model, ancestry: ancestry + [key]
        )
        nodes[node.id] = node
        changes.created.append(node.id)
        resolve(node, notify: false)
        return node
    }

    private func refresh(_ node: A2UIComponentNode) {
        let (propsChanged, _) = resolve(node, notify: true)
        if propsChanged, !changes.created.contains(node.id) { changes.updated.append(node.id) }
    }

    /// One child a node's props ask for.
    private struct Request {
        var componentId: String
        var scope: A2UIScope
        var instanceId: String
    }

    @discardableResult
    private func resolve(_ node: A2UIComponentNode, notify: Bool) -> (Bool, Bool) {
        guard node.state != .pending, node.state != .cyclic, let model = node.model else {
            node.requestedIds = [node.componentId]
            return node.assign(props: [], validation: nil, children: [], metadata: nil, notify: notify)
        }
        let evaluator = makeEvaluator(kind: kind)
        evaluator.rememberedFailures = node.rememberedFailures
        var requests: [Request] = []
        var seen: [String: Int] = [:]
        func request(_ id: String, _ scope: A2UIScope) -> Int {
            // The component id plus `_i` per enclosing template item, as the
            // C# core names instances; a repeat among siblings gets `#n`.
            var instance = scope.indices.isEmpty ? id : id + "_" + scope.indices.map(String.init).joined(separator: "_")
            if let count = seen[instance] {
                seen[instance] = count + 1
                instance += "#\(count + 1)"
            } else {
                seen[instance] = 0
            }
            requests.append(Request(componentId: id, scope: scope, instanceId: instance))
            return requests.count - 1
        }

        var fields: [A2UIField] = []
        var validation: A2UIValidationState?
        var accessibility: JSONValue?
        if node.state == .resolved, let shapes = shapes(for: model.catalogId) {
            let declared = shapes.shapes(model.type)
            for (key, value) in model.properties.entries {
                fields.append(A2UIField(key, resolveValue(value, shape: declared[key] ?? .literal, node: node, path: [key], evaluator: evaluator, request: request)))
            }
            if let raw = model.accessibility {
                let resolved = resolveValue(
                    raw, shape: .object(["label": .dynamic(.string), "description": .dynamic(.string), "hidden": .dynamic(.boolean)]),
                    node: node, path: ["@accessibility"], evaluator: evaluator, request: { _, _ in 0 }
                )
                accessibility = A2UIValue.flattened(resolved, positions: [:])
                if case .object(var object)? = accessibility, let hidden = object["hidden"] {
                    object["hidden"] = .bool(A2UICoercion.bool(hidden))
                    accessibility = .object(object)
                }
            }
            if !model.checks.isEmpty {
                validation = checks(model.checks, node: node, evaluator: evaluator)
            }
        } else {
            for (key, value) in model.properties.entries { fields.append(A2UIField(key, .literal(A2UILiteral.displayed(value)))) }
        }

        // Children: keep each node whose position and component still stand.
        var oldByInstance: [String: A2UIComponentNode] = [:]
        for child in node.children { oldByInstance[child.instanceId] = child }
        var newChildren: [A2UIComponentNode] = []
        var ids: [A2UINodeID] = []
        for item in requests {
            let current = surface.components.get(item.componentId)
            let old = oldByInstance.removeValue(forKey: item.instanceId)
            if let old, old.componentId == item.componentId, old.scope == item.scope,
               old.model === current, !(old.state == .pending && current != nil), !(old.state != .pending && current == nil),
               old.state != .cyclic {
                newChildren.append(old)
                ids.append(old.id)
            } else {
                // A node that cannot stay is retired, not dropped.
                if let old { retire(old) }
                let child = build(componentId: item.componentId, scope: item.scope, ancestry: node.ancestry, instanceId: item.instanceId)
                newChildren.append(child)
                ids.append(child.id)
            }
        }
        for leftover in oldByInstance.values { retire(leftover) }
        fields = fields.map { A2UIField($0.name, substitute($0.value, ids)) }

        node.reads = evaluator.reads
        node.structuralReads = evaluator.structuralReads
        node.awaitedCalls = evaluator.awaitedCalls
        node.rememberedFailures.formUnion(evaluator.failedCalls)
        node.requestedIds = Set(requests.map(\.componentId))
        for error in evaluator.errors { report(error) }
        let assigned = node.assign(
            props: fields, accessibility: accessibility, validation: validation, children: newChildren, metadata: model.metadata, notify: notify
        )
        if !node.position.isEmpty { placeChildren(of: node) }
        return assigned
    }

    func makeEvaluator(kind: A2UIEvaluationKind, userActivated: Bool = false) -> A2UIEvaluator {
        let evaluator = A2UIEvaluator(
            surface: surface, kind: kind, userActivated: userActivated, agent: routes && (runtime?.canReachAgent ?? false) ? runtime : nil
        )
        evaluator.now = now
        evaluator.openURL = openURL
        return evaluator
    }

    /// Child placeholders are written as request indices, then swapped for
    /// the node ids once the children exist.
    private func substitute(_ value: A2UIValue, _ ids: [A2UINodeID]) -> A2UIValue {
        switch value {
        case .child(let index): return .child(ids[index.raw])
        case .children(let indices, let template): return .children(indices.map { ids[$0.raw] }, template: template)
        case .list(let items): return .list(items.map { substitute($0, ids) })
        case .object(let fields): return .object(fields.map { A2UIField($0.name, substitute($0.value, ids)) })
        default: return value
        }
    }

    private func resolveValue(
        _ value: JSONValue, shape: A2UIPropertyShape, node: A2UIComponentNode, path: [String], evaluator: A2UIEvaluator,
        request: (String, A2UIScope) -> Int
    ) -> A2UIValue {
        switch shape {
        case .dynamic(let kind):
            let before = evaluator.errors.count
            let outcome = evaluator.evaluate(value, in: node.scope)
            var bound: String?
            if case .object(let object) = value, object.count == 1, let path = object["@path"]?.string {
                bound = A2UIPath.resolve(path, in: node.scope.path)
            }
            var code: String?
            if outcome == .failed { code = evaluator.errors.count > before ? evaluator.errors[before].wireCode : "EXPRESSION_ERROR" }
            // Values arrive uncoerced, except a DynamicBoolean, which arrives
            // a boolean (as node_resolution and the C# core have it).
            var resolved = outcome.value
            if kind == .boolean, case .value = outcome { resolved = .bool(A2UICoercion.bool(resolved)) }
            return .binding(A2UIBindingValue(
                value: resolved, path: bound, pending: outcome == .pending, errorCode: code, kind: kind
            ))
        case .action:
            return .action(A2UIActionValue(componentId: node.componentId, property: path, definition: value))
        case .child:
            guard let id = value.string else { return .literal(value) }
            return .child(A2UINodeID(raw: request(id, node.scope)))
        case .childList:
            switch value {
            case .array(let items):
                return .children(items.compactMap(\.string).map { A2UINodeID(raw: request($0, node.scope)) }, template: nil)
            case .object(let template):
                guard let componentId = template["componentId"]?.string, let listPath = template["path"]?.string else { return .children([], template: nil) }
                guard let (pointer, items) = evaluator.readList(listPath, in: node.scope) else {
                    return .children([], template: A2UIPath.resolve(listPath, in: node.scope.path))
                }
                return .children(items.indices.map { index in
                    A2UINodeID(raw: request(componentId, node.scope.item(pointer.appending(String(index)).description, index: index)))
                }, template: pointer.description)
            default:
                return .literal(value)
            }
        case .list(let item):
            guard case .array(let items) = value else { return resolveValue(value, shape: .literal, node: node, path: path, evaluator: evaluator, request: request) }
            return .list(items.enumerated().map { index, element in
                resolveValue(element, shape: item, node: node, path: path + [String(index)], evaluator: evaluator, request: request)
            })
        case .object(let fields):
            guard case .object(let object) = value else { return .literal(A2UILiteral.displayed(value)) }
            return .object(object.entries.map { key, element in
                A2UIField(A2UIIdentifier.unescape(key), resolveValue(element, shape: fields[key] ?? .literal, node: node, path: path + [key], evaluator: evaluator, request: request))
            })
        case .literal, .checks:
            return .literal(A2UILiteral.displayed(value))
        }
    }

    // MARK: checks

    private func checks(_ rules: [JSONValue], node: A2UIComponentNode, evaluator parent: A2UIEvaluator) -> A2UIValidationState {
        // Each rule's result, and whether it is an object a condition returned.
        var all: [(result: JSONValue, isObject: Bool)] = []
        var pending = false
        for rule in rules {
            let checker = makeEvaluator(kind: .check)
            checker.rememberedFailures = node.rememberedFailures
            let ruleMessage = rule["message"].string
            let outcome = checker.evaluate(rule["condition"], in: node.scope)
            for error in checker.errors { parent.record(error) }
            parent.absorb(checker)
            // An evaluated condition's rule message overrides the function's
            // own; a bound one's data keeps its message, the rule's a fallback.
            let bound = rule["condition"].has("@path")
            func text(own: String?) -> String {
                let ownText = own.flatMap { $0.isEmpty ? nil : $0 }
                if bound { return ownText ?? ruleMessage ?? "Validation failed" }
                return ruleMessage ?? ownText ?? "Validation failed"
            }
            switch outcome {
            case .pending:
                pending = true
                all.append((["valid": true, "pending": true], false))
            case .failed:
                all.append((["valid": false, "message": .string(text(own: checker.errors.first?.message)), "severity": "error"], false))
            case .value(let value):
                if A2UICoercion.isValidationResult(value), case .object(var object)? = value {
                    if object["valid"] == true {
                        all.append((.object(object), true))
                        continue
                    }
                    let isObject = object["severity"] != nil || object["code"] != nil
                    object["message"] = .string(text(own: object["message"]?.string))
                    if object["severity"] == nil { object["severity"] = "error" }
                    all.append((.object(object), isObject))
                } else if A2UICoercion.bool(value) {
                    all.append((["valid": true], false))
                } else {
                    all.append((["valid": false, "message": .string(text(own: nil)), "severity": "error"], false))
                }
            }
        }
        let failed = all.filter { $0.result["valid"] == false }
        let errors = failed.filter { ($0.result["severity"].string ?? "error") == "error" }
        var first: JSONValue = ["valid": true]
        if let (result, isObject) = failed.first {
            var object = result.objectValue
            if !isObject { object["severity"] = nil }
            first = .object(object)
        }
        return A2UIValidationState(
            isValid: errors.isEmpty, errors: errors.compactMap { $0.result["message"].string }, results: failed.map(\.result), first: first,
            checks: all.map(\.result), pending: pending
        )
    }

    // MARK: writing and acting

    /// Writes through the binding at `property` of `node`, and re-resolves
    /// what read it. Returns what changed.
    @discardableResult
    public func write(_ id: A2UINodeID, _ property: [String], _ value: JSONValue?) throws -> A2UIChangeSet {
        guard let node = nodes[id] else { throw A2UIError(.state, "No node \(id) on surface '\(surface.id)'.") }
        guard case .binding(let binding)? = lookup(node.props, property), let path = binding.path else {
            throw A2UIError(.state, "Property \(property.joined(separator: "/")) of '\(node.componentId)' is not a writable binding.")
        }
        try surface.dataModel.set(path, value)
        flush()
        return lastChanges
    }

    func lookup(_ fields: [A2UIField], _ path: [String]) -> A2UIValue? {
        guard let first = path.first, let value = fields.first(where: { $0.name == first })?.value else { return nil }
        var current = value
        for segment in path.dropFirst() {
            switch current {
            case .object(let inner):
                guard let next = inner.first(where: { $0.name == segment })?.value else { return nil }
                current = next
            case .list(let items):
                guard let index = Int(segment), items.indices.contains(index) else { return nil }
                current = items[index]
            default:
                return nil
            }
        }
        return current
    }
}

/// The literal a payload value evaluates to: `@@key` reads `@key`.
enum A2UILiteral {
    static func displayed(_ value: JSONValue) -> JSONValue {
        switch value {
        case .object(let object):
            return .object(JSONObject(object.entries.map { (A2UIIdentifier.unescape($0.key), displayed($0.value)) }))
        case .array(let items):
            return .array(items.map(displayed))
        default:
            return value
        }
    }
}

extension A2UIValue {
    /// The value as JSON: a binding as its value (null while undefined), an
    /// action as its definition, a child as `{"@node": position}` when its
    /// position is known.
    public static func flattened(_ value: A2UIValue, positions: [A2UINodeID: String]) -> JSONValue {
        switch value {
        case .literal(let literal): return literal
        case .binding(let binding): return binding.value ?? .null
        case .action(let action): return action.definition
        case .child(let id): return ["@node": positions[id].map(JSONValue.string) ?? .null]
        case .children(let ids, _): return .array(ids.map { ["@node": positions[$0].map(JSONValue.string) ?? .null] })
        case .list(let items): return .array(items.map { flattened($0, positions: positions) })
        case .object(let fields): return .object(JSONObject(fields.map { ($0.name, flattened($0.value, positions: positions)) }))
        }
    }
}

/// What differs between two trees of one surface. A node that kept its id
/// is the same instance; the core reuses ids for every node whose position
/// and component stood, so an unchanged node is an equal value in both.
public struct A2UITreeDiff: Hashable, Sendable {
    /// In both trees, with different props, check results, accessibility or children.
    public var changed: [A2UINodeID] = []
    /// In both trees, with different `@metadata`.
    public var metadataChanged: [A2UINodeID] = []
    public var added: [A2UINodeID] = []
    public var removed: [A2UINodeID] = []

    public var isEmpty: Bool { changed.isEmpty && metadataChanged.isEmpty && added.isEmpty && removed.isEmpty }

    public init(from old: A2UIResolvedSurface, to new: A2UIResolvedSurface) {
        for (id, node) in new.nodes.sorted(by: { $0.key < $1.key }) {
            guard let before = old.nodes[id] else {
                added.append(id)
                continue
            }
            if before.props != node.props || before.validation != node.validation || before.accessibility != node.accessibility
                || before.children != node.children {
                changed.append(id)
            }
            if before.metadata != node.metadata { metadataChanged.append(id) }
        }
        removed = old.nodes.keys.filter { new.nodes[$0] == nil }.sorted()
    }
}
