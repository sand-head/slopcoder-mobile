// The graph checks over a surface's candidate graph: the components already
// there with the update merged over them (blueprint §C "Graph Validation Runs
// Before Mutation"). Composition constraints, then root presence, dangling
// references, cycles and depth, then reachability.
//
// When the config allows orphans, dangling references and a missing root,
// nothing needs the whole graph, so an update is checked against what it
// changes: the edges into and out of the components it carries, and the
// paths through them. A surface that arrives one component per message then
// costs time in proportion to its size, not its square.

import Foundation

struct A2UITopology {
    struct Node {
        var id: String
        var type: String
        var catalog: A2UICatalog
        var references: [A2UIChildReference]
        /// Where it sits in the update, when the update carries it.
        var index: Int?
    }

    let surface: A2UISurfaceModel
    let config: A2UIValidationConfig
    let maxDepth: Int
    private var batch: [String: Node] = [:]
    private var batchOrder: [String] = []
    /// Parents the update itself adds: child id → parent ids.
    private var batchParents: [String: [String]] = [:]

    init(surface: A2UISurfaceModel, plan: [A2UIMessageProcessor.PlannedComponent], config: A2UIValidationConfig, maxDepth: Int) {
        self.surface = surface
        self.config = config
        self.maxDepth = maxDepth
        for item in plan {
            if batch[item.id] == nil { batchOrder.append(item.id) }
            batch[item.id] = Node(id: item.id, type: item.type, catalog: item.catalog, references: item.references, index: item.index)
        }
        for id in batchOrder {
            for reference in batch[id]!.references { batchParents[reference.id, default: []].append(id) }
        }
    }

    private var surfaceId: String { surface.id }

    func node(_ id: String) -> Node? {
        if let node = batch[id] { return node }
        guard let model = surface.components.get(id), let catalog = surface.availableCatalogs[model.catalogId] else { return nil }
        return Node(id: id, type: model.type, catalog: catalog, references: model.childReferences, index: nil)
    }

    /// The candidate graph's parents of `id`.
    func parents(_ id: String) -> [String] {
        var found = batchParents[id] ?? []
        for parent in surface.components.parentIds(id) where batch[parent] == nil && !found.contains(parent) {
            found.append(parent)
        }
        return found
    }

    /// The candidate graph's component ids, in surface order.
    private func allIds() -> [String] {
        surface.components.order + batchOrder.filter { surface.components.get($0) == nil }
    }

    func validate() throws {
        if config.isIncremental {
            try checkComposition(edgesOf: batchOrder)
            for id in batchOrder { try checkPaths(through: id) }
            return
        }
        let ids = allIds()
        try checkComposition(edgesOf: ids, full: true)
        let root = surface.rootId
        if !config.allowMissingRoot, node(root) == nil {
            throw A2UIError(.integrity, "Missing root component: no component on surface '\(surfaceId)' has id '\(root)'.", surfaceId: surfaceId)
        }
        if !config.allowDanglingReferences {
            for id in ids {
                guard let parent = node(id) else { continue }
                for reference in parent.references where node(reference.id) == nil {
                    throw A2UIError(
                        .integrity,
                        "Dangling reference: component '\(id)' references non-existent component '\(reference.id)' in field '\(reference.field)'.",
                        surfaceId: surfaceId
                    )
                }
            }
        }
        var heights: [String: Int] = [:]
        var reachable = Set<String>()
        if node(root) != nil {
            var stack: [String] = []
            var onStack = Set<String>()
            var edges: [Bool] = []
            _ = try height(root, path: &stack, edges: &edges, onStack: &onStack, heights: &heights, reachable: &reachable, depth: 0)
        }
        // Components the root does not reach still may not loop.
        for id in ids where !reachable.contains(id) {
            var stack: [String] = []
            var onStack = Set<String>()
            var unused = Set<String>()
            var edges: [Bool] = []
            _ = try height(id, path: &stack, edges: &edges, onStack: &onStack, heights: &heights, reachable: &unused, depth: 0)
        }
        if !config.allowOrphanComponents, node(root) != nil {
            for id in ids where !reachable.contains(id) {
                throw A2UIError(.integrity, "Component '\(id)' is not reachable from '\(root)'.", surfaceId: surfaceId)
            }
        }
    }

    /// The longest path below `id`, finding cycles and the depth limit on the
    /// way. Recursion stops at the depth limit, so it never runs deep.
    private func height(
        _ id: String, path: inout [String], edges: inout [Bool], onStack: inout Set<String>, heights: inout [String: Int],
        reachable: inout Set<String>, depth: Int
    ) throws -> Int {
        if let known = heights[id] {
            if depth + known > maxDepth { throw depthError(id) }
            return known
        }
        guard depth <= maxDepth else { throw depthError(id) }
        reachable.insert(id)
        guard let current = node(id) else { return -1 }
        path.append(id)
        onStack.insert(id)
        var best = 0
        for reference in current.references {
            // A loop that passes through a list template moves to another data
            // scope each time round (a comment tree), so it is not a cycle;
            // the depth limit bounds hostile data.
            if reference.id == id, reference.template { continue }
            if onStack.contains(reference.id) {
                let start = path.firstIndex(of: reference.id) ?? 0
                if reference.template || edges[min(start, edges.count)...].contains(true) { continue }
            }
            if reference.id == id {
                throw A2UIError(
                    .recursion, "Self-reference detected: component '\(id)' references itself in field '\(reference.field)'.",
                    surfaceId: surfaceId
                )
            }
            if onStack.contains(reference.id) {
                let start = path.firstIndex(of: reference.id) ?? 0
                let loop = (path[start...] + [reference.id]).map { "'\($0)'" }.joined(separator: " -> ")
                throw A2UIError(
                    .recursion, "Circular reference detected: Circular component reference \(loop).", surfaceId: surfaceId
                )
            }
            edges.append(reference.template)
            let below = try height(reference.id, path: &path, edges: &edges, onStack: &onStack, heights: &heights, reachable: &reachable, depth: depth + 1)
            edges.removeLast()
            best = max(best, below + 1)
        }
        path.removeLast()
        onStack.remove(id)
        heights[id] = best
        return best
    }

    private func markReachable(_ id: String, _ reachable: inout Set<String>) {
        var stack = [id]
        while let next = stack.popLast() {
            for reference in node(next)?.references ?? [] where reachable.insert(reference.id).inserted {
                stack.append(reference.id)
            }
        }
    }

    private func depthError(_ id: String) -> A2UIError {
        A2UIError(
            .recursion, "Global recursion limit exceeded: the component tree is deeper than \(maxDepth) levels at '\(id)'.",
            surfaceId: surfaceId
        )
    }

    /// Cycles and depth through one changed component, without walking the
    /// whole graph: the longest chain of parents above it plus the longest
    /// path below it.
    private func checkPaths(through id: String) throws {
        var heights: [String: Int] = [:]
        var path: [String] = []
        var onStack = Set<String>()
        var reachable = Set<String>()
        var edges: [Bool] = []
        let below = try height(id, path: &path, edges: &edges, onStack: &onStack, heights: &heights, reachable: &reachable, depth: 0)
        var above: [String: Int] = [:]
        let up = depthAbove(id, memo: &above, visiting: [])
        if up + max(below, 0) > maxDepth { throw depthError(id) }
    }

    private func depthAbove(_ id: String, memo: inout [String: Int], visiting: Set<String>) -> Int {
        if let known = memo[id] { return known }
        if visiting.count > maxDepth { return visiting.count }
        var best = 0
        var next = visiting
        next.insert(id)
        for parent in parents(id) where !next.contains(parent) {
            best = max(best, depthAbove(parent, memo: &memo, visiting: next) + 1)
            if best > maxDepth { break }
        }
        memo[id] = best
        return best
    }

    // MARK: composition

    /// `allowedParents` and `allowedChildren` on the edges into and out of
    /// `ids`. The root's parent is `Surface`; nothing else is checked against
    /// `Surface`, so a component nothing references is not.
    private func checkComposition(edgesOf ids: [String], full: Bool = false) throws {
        var checked = Set<String>()
        func check(parent: Node, reference: A2UIChildReference) throws {
            guard checked.insert(parent.id + "\u{0}" + reference.pointer).inserted, let child = node(reference.id) else { return }
            try checkEdge(parentId: parent.id, parentType: parent.type, parentIndex: parent.index,
                          parentDefinition: parent.catalog.components[parent.type], reference: reference, child: child)
        }
        for id in ids {
            guard let current = node(id) else { continue }
            if id == surface.rootId { try checkRoot(current) }
            for reference in current.references { try check(parent: current, reference: reference) }
            if !full {
                for parentId in parents(id) {
                    guard let parent = node(parentId) else { continue }
                    for reference in parent.references where reference.id == id { try check(parent: parent, reference: reference) }
                }
            }
        }
    }

    private func checkRoot(_ root: Node) throws {
        guard let allowed = root.catalog.components[root.type]?.allowedParents, !allowed.contains("Surface") else { return }
        throw parentError(child: root, parentId: "Surface", parentType: "Surface", allowed: allowed)
    }

    private func checkEdge(
        parentId: String, parentType: String, parentIndex: Int?, parentDefinition: A2UIComponentDefinition?,
        reference: A2UIChildReference, child: Node
    ) throws {
        if let allowed = child.catalog.components[child.type]?.allowedParents, !allowed.contains(parentType) {
            throw parentError(child: child, parentId: parentId, parentType: parentType, allowed: allowed, fallbackIndex: parentIndex)
        }
        if let allowed = parentDefinition?.allowedChildren, !allowed.contains(child.type) {
            let path = parentIndex.map { "/components/\($0)\(reference.pointer)" } ?? ""
            let message = "Container '\(parentId)' (\(parentType)) cannot contain child '\(child.id)' (\(child.type)). Allowed children: \(Self.list(allowed))."
            throw A2UIError(
                .validation, message, code: "UNALLOWED_CHILD", surfaceId: surfaceId, path: path,
                details: [A2UIErrorDetail(path: path, code: "UNALLOWED_CHILD", message: message, surfaceId: surfaceId)]
            )
        }
    }

    private func parentError(child: Node, parentId: String, parentType: String, allowed: [String], fallbackIndex: Int? = nil) -> A2UIError {
        let path = (child.index ?? fallbackIndex).map { "/components/\($0)" } ?? ""
        let message = "Component '\(child.id)' (\(child.type)) cannot be placed under parent '\(parentId)' (\(parentType)). Allowed parents: \(Self.list(allowed))."
        return A2UIError(
            .validation, message, code: "UNALLOWED_PARENT", surfaceId: surfaceId, path: path,
            details: [A2UIErrorDetail(path: path, code: "UNALLOWED_PARENT", message: message, surfaceId: surfaceId)]
        )
    }

    /// `['Text', 'Button']`, as the suites spell a list of names.
    private static func list(_ names: [String]) -> String {
        "[" + names.map { "'\($0)'" }.joined(separator: ", ") + "]"
    }
}
