// The validation layer (blueprint §C): one component, or one function call,
// against one catalog (`A2UIPayloadValidator`), and the graph checks over a
// surface's merged candidate graph (`A2UITopology`).

import Foundation

/// Which structural checks to relax. Leaving the processor without a config
/// skips the validation phase entirely; catalog resolution, envelope checks
/// and the depth limit still apply.
public struct A2UIValidationConfig: Hashable, Sendable {
    public var allowOrphanComponents = false
    public var allowDanglingReferences = false
    public var allowMissingRoot = false
    public var allowUnknownElements = false

    public init(
        allowOrphanComponents: Bool = false, allowDanglingReferences: Bool = false,
        allowMissingRoot: Bool = false, allowUnknownElements: Bool = false
    ) {
        self.allowOrphanComponents = allowOrphanComponents
        self.allowDanglingReferences = allowDanglingReferences
        self.allowMissingRoot = allowMissingRoot
        self.allowUnknownElements = allowUnknownElements
    }

    public static let strict = A2UIValidationConfig()
    public static let relaxed = A2UIValidationConfig(
        allowOrphanComponents: true, allowDanglingReferences: true, allowMissingRoot: true, allowUnknownElements: true
    )

    /// Every check that needs the whole graph is relaxed, so an update can be
    /// checked against what it changes.
    var isIncremental: Bool { allowOrphanComponents && allowDanglingReferences && allowMissingRoot }
}

/// A component id one component names in a structural field.
public struct A2UIChildReference: Hashable, Sendable {
    /// How a person names the field: `children[1]`, `tabs[0].child`.
    public var field: String
    /// JSON Pointer within the component object: `/children/1`.
    public var pointer: String
    public var id: String
    /// A list template's component, instantiated once per data item.
    public var template: Bool
    /// The template's data path, for a template reference.
    public var templatePath: String?
}

/// The component envelope keys (protocol §"The component object").
enum A2UIEnvelope {
    static let keys = ["catalogId", "accessibility", "metadata", "checks"]

    /// Splits a v1.0 component into its envelope (`@catalogId`, ...) and its
    /// properties. A legacy bare `catalogId`, `accessibility`, `metadata` or
    /// `checks` is the envelope key unless the schema claims it; carrying a
    /// bare key the schema does not claim beside its `@` form is an error.
    static func split(_ component: JSONObject, claimed: Set<String>) throws -> (envelope: JSONObject, properties: JSONObject) {
        var envelope = JSONObject()
        var properties = JSONObject()
        for (key, value) in component.entries {
            if key == "id" || key == "component" { continue }
            if key.hasPrefix("@"), !key.hasPrefix("@@"), keys.contains(String(key.dropFirst())) {
                envelope[key] = value
            } else if keys.contains(key), !claimed.contains(key) {
                if component["@" + key] != nil {
                    throw A2UIError(.validation, "Component carries both '@\(key)' and the legacy '\(key)'; use '@\(key)' only.", path: "/" + key)
                }
                envelope["@" + key] = value
            } else {
                properties[key] = value
            }
        }
        return (envelope, properties)
    }

    /// The standard mixin's shape for an envelope key declared inline.
    static func isStandardShape(_ key: String, _ declaration: JSONValue) -> Bool {
        switch key {
        case "catalogId":
            return declaration["type"] == "string"
        case "metadata":
            return declaration["properties"].object.map { $0.keys == ["extensions"] } ?? false
        case "accessibility":
            return declaration["$ref"].string?.hasSuffix("/AccessibilityAttributes") ?? false
        case "checks":
            return declaration["items"]["$ref"].string?.hasSuffix("/CheckRule") ?? false
        default:
            return false
        }
    }

    /// The extension keys of a metadata envelope that are not identifiers.
    static func badExtensionKey(_ metadata: JSONValue?) -> String? {
        metadata?["extensions"].object?.keys.first { !A2UIIdentifier.isValid($0) }
    }
}

public final class A2UIPayloadValidator {
    public let catalog: A2UICatalog
    /// `catalog.json` is this catalog; nested calls are checked as envelopes.
    private let componentSchemas: SchemaValidator
    private var declaredCache: [String: Set<String>] = [:]
    private var claimedCache: [String: Set<String>] = [:]

    public init(catalog: A2UICatalog) {
        self.catalog = catalog
        componentSchemas = SchemaValidator(registry: A2UISchemas.registry)
        componentSchemas.documentOverrides["catalog.json"] = catalog.document
        componentSchemas.refOverrides[A2UISchemas.anyFunctionRef] = (A2UISchemas.stubsDocument, "/$defs/anyFunction")
    }

    func declaredProperties(_ type: String) -> Set<String> {
        if let cached = declaredCache[type] { return cached }
        guard let definition = catalog.components[type] else { return [] }
        var names = Set<String>()
        collectDeclared(definition.schema, document: "catalog.json", into: &names, depth: 0)
        declaredCache[type] = names
        return names
    }

    private func collectDeclared(_ schema: JSONValue, document: String, into names: inout Set<String>, depth: Int) {
        guard depth < 16 else { return }
        names.formUnion(schema["properties"].object?.keys ?? [])
        for part in schema["allOf"].arrayValue { collectDeclared(part, document: document, into: &names, depth: depth + 1) }
        if let ref = schema["$ref"].string, let target = resolveRef(ref, from: document) {
            collectDeclared(target.value, document: target.document, into: &names, depth: depth + 1)
        }
    }

    func resolveRef(_ ref: String, from document: String) -> (document: String, value: JSONValue)? {
        let parts = ref.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        var target = parts[0].isEmpty ? document : parts[0]
        if target.hasSuffix("common_types.json") { target = "common_types.json" }
        return componentSchemas.resolve(document: target, fragment: parts.count > 1 ? parts[1] : "")
    }

    /// Checks one component's envelope and properties against this catalog.
    /// Paths in the error are relative to the component object.
    ///
    /// The component is taken to be in the surface default catalog, so a
    /// nested call that names no catalog, or names this one, is checked in
    /// full; a call into another catalog is checked only for what can be
    /// judged without it: its function and argument names.
    public func validateComponent(_ component: JSONObject, config: A2UIValidationConfig = .strict) throws {
        let violations = componentViolations(component, config: config)
        if !violations.isEmpty { throw Self.error(violations, component: component) }
        for (path, call) in A2UIDirectives.calls(in: .object(component), path: "") {
            let name = call["@call"]?.string ?? ""
            let callViolations: [SchemaViolation]
            if name.hasPrefix("@") {
                callViolations = name == "@index" && call["catalogId"] == nil
                    ? [] : [SchemaViolation(path: "/@call", code: "invalid_value", message: "Unknown or misused system function '\(name)'.")]
            } else if !A2UIIdentifier.isValid(name) {
                callViolations = [SchemaViolation(path: "/@call", code: "invalid_value", message: "Function name '\(name)' must be a valid UAX #31 identifier.")]
            } else if let bad = call["args"]?.object?.keys.first(where: { !A2UIIdentifier.isValid($0) }) {
                callViolations = [SchemaViolation(path: "/args", code: "invalid_value", message: "Argument name '\(bad)' of '\(name)' must be a valid UAX #31 identifier.")]
            } else if call["catalogId"] == nil || call["catalogId"]?.string == catalog.id {
                callViolations = functionCallViolations(call, config: config, rendererCall: true)
            } else {
                callViolations = []
            }
            if let first = callViolations.first {
                throw A2UIError(
                    .validation, first.message, path: path + first.path,
                    details: callViolations.map { A2UIErrorDetail(path: path + $0.path, code: $0.code, message: $0.message) }
                )
            }
        }
    }

    /// The legacy bare envelope keys this component's schema claims as its
    /// own properties. A key counts as claimed when the schema declares it
    /// anywhere, combiner branches included — unless the declaration sits
    /// beside a declared `id` and has the standard mixin's shape, in which
    /// case it is the inlined `ComponentCommon` and the key is the envelope.
    func claimedEnvelopeKeys(_ type: String) -> Set<String> {
        if let cached = claimedCache[type] { return cached }
        guard let definition = catalog.components[type] else { return [] }
        var claimed = Set<String>()
        collectClaims(definition.schema, document: "catalog.json", into: &claimed, depth: 0)
        claimedCache[type] = claimed
        return claimed
    }

    private func collectClaims(_ schema: JSONValue, document: String, into claimed: inout Set<String>, depth: Int) {
        guard depth < 16, document != "common_types.json" else { return }
        if let properties = schema["properties"].object {
            let besideId = properties["id"] != nil
            for key in A2UIEnvelope.keys {
                guard let declaration = properties[key] else { continue }
                if besideId, A2UIEnvelope.isStandardShape(key, declaration) { continue }
                claimed.insert(key)
            }
        }
        for combiner in ["allOf", "anyOf", "oneOf"] {
            for part in schema[combiner].arrayValue { collectClaims(part, document: document, into: &claimed, depth: depth + 1) }
        }
        for branch in ["if", "then", "else"] where schema.has(branch) {
            collectClaims(schema[branch], document: document, into: &claimed, depth: depth + 1)
        }
        if let ref = schema["$ref"].string, let target = resolveRef(ref, from: document) {
            collectClaims(target.value, document: target.document, into: &claimed, depth: depth + 1)
        }
    }

    /// Every name the schema mentions as a property or a requirement.
    private func mentions(_ type: String, _ name: String) -> Bool {
        guard let schema = catalog.components[type]?.schema else { return false }
        if declaredProperties(type).contains(name) { return true }
        var stack = [schema]
        while let current = stack.popLast() {
            if current["required"].arrayValue.contains(.string(name)) { return true }
            stack.append(contentsOf: current["allOf"].arrayValue)
        }
        return false
    }

    /// Checks one component, its envelope split from its properties the way
    /// `split` says (or, when nil, the way this catalog's schema does).
    func componentViolations(
        _ component: JSONObject, split given: (envelope: JSONObject, properties: JSONObject)? = nil, config: A2UIValidationConfig
    ) -> [SchemaViolation] {
        let type = component["component"]?.string ?? ""
        let id = component["id"]?.string ?? ""
        guard A2UIIdentifier.isValid(type) else {
            return [SchemaViolation(path: "/component", code: "invalid_value", message: "Component type '\(type)' must be a valid UAX #31 identifier.")]
        }
        if type == "Surface" {
            return [SchemaViolation(path: "/component", code: "invalid_value", message: "'Surface' is the reserved surface container; it cannot be sent as a component.")]
        }
        guard catalog.components[type] != nil else {
            if config.allowUnknownElements { return [] }
            return [SchemaViolation(
                path: "/component", code: "invalid_value",
                message: "Unknown component type '\(type)' for component '\(id)': catalog '\(catalog.id)' does not define it."
            )]
        }
        let split: (envelope: JSONObject, properties: JSONObject)
        if let given {
            split = given
        } else {
            do {
                split = try A2UIEnvelope.split(component, claimed: claimedEnvelopeKeys(type))
            } catch let error as A2UIError {
                return [SchemaViolation(path: error.path ?? "", code: "invalid_value", message: error.message)]
            } catch {
                return []
            }
        }
        // The envelope against ComponentCommon...
        var common = JSONObject()
        common["id"] = component["id"]
        for key in ["@catalogId", "@accessibility", "@metadata"] { common[key] = split.envelope[key] }
        var violations = componentSchemas.validate(.object(common), document: "common_types.json", pointer: "/$defs/ComponentCommon")
        // ...and the properties against the catalog's component, closed with
        // `unevaluatedProperties` as the envelope schema closes it. The
        // discriminator goes in only where the schema speaks of it, so a
        // closed schema that declares just its own properties still holds.
        var body = split.properties
        if let checks = split.envelope["@checks"] { body["@checks"] = checks }
        if mentions(type, "component") { body["component"] = .string(type) }
        // A schema that inlines ComponentCommon sees the envelope it declares.
        let declared = declaredProperties(type)
        if declared.contains("id") { body["id"] = component["id"] }
        for key in ["@catalogId", "@accessibility", "@metadata"] where declared.contains(key) { body[key] = split.envelope[key] }
        let schema: JSONValue = [
            "allOf": [
                ["$ref": .string("catalog.json#/components/" + A2UIPointer.escape(type))],
                ["properties": ["component": ["type": "string"]]],
            ],
            "unevaluatedProperties": false,
        ]
        // A reserved key is reported on its own, before the schema, as the C#
        // core does: it names the key rather than the schema branch it breaks.
        var reserved = A2UIDirectives.reservedKeyViolations(.object(split.properties), path: "")
        for key in ["@accessibility", "@checks"] {
            if let value = split.envelope[key] {
                reserved += A2UIDirectives.reservedKeyViolations(value, path: "/" + key)
            }
        }
        if !reserved.isEmpty { return reserved }
        violations += componentSchemas.validate(.object(body), schema: schema, in: "catalog.json")
        return violations
    }

    static func error(_ violations: [SchemaViolation], component: JSONObject) -> A2UIError {
        let type = component["component"]?.string ?? ""
        let id = component["id"]?.string ?? ""
        let details = violations.map { A2UIErrorDetail(path: $0.path, code: $0.code, message: $0.message) }
        if violations.count == 1 {
            return A2UIError(.validation, violations[0].message, path: violations[0].path, details: details)
        }
        let summary = violations.prefix(4).map(\.message).joined(separator: " ")
        return A2UIError(.validation, "Component '\(id)' (\(type)) is invalid: \(summary)", path: "", details: details)
    }

    // MARK: function calls

    /// Checks one function call — `@call`, `catalogId` and `args` — against
    /// this catalog's declaration of it. Nested calls are checked only as
    /// envelopes; each is checked against its own catalog separately.
    public func validateFunctionCall(_ call: JSONObject, config: A2UIValidationConfig = .strict, rendererCall: Bool = true) throws {
        let violations = functionCallViolations(call, config: config, rendererCall: rendererCall)
        if let first = violations.first {
            throw A2UIError(
                .validation, first.message, path: first.path,
                details: violations.map { A2UIErrorDetail(path: $0.path, code: $0.code, message: $0.message) }
            )
        }
    }

    func functionCallViolations(_ call: JSONObject, config: A2UIValidationConfig, rendererCall: Bool) -> [SchemaViolation] {
        let name = call["@call"]?.string ?? ""
        guard let definition = catalog.functions[name] else {
            if config.allowUnknownElements { return [] }
            return [SchemaViolation(path: "", code: "invalid_value", message: "Unrecognized function '\(name)': catalog '\(catalog.id)' does not define it.")]
        }
        if rendererCall, definition.allowedCallers == .agentOnly {
            return [SchemaViolation(
                path: "", code: "invalid_value",
                message: "Function '\(name)' is agentOnly: only an agent can call it, so it cannot be bound or run by the renderer."
            )]
        }
        let schema: JSONValue = [
            "allOf": [
                ["$ref": "common_types.json#/$defs/FunctionCommon"],
                ["$ref": .string("catalog.json#/functions/" + A2UIPointer.escape(name))],
            ],
            "unevaluatedProperties": false,
        ]
        return componentSchemas.validate(.object(call), schema: schema, in: "catalog.json")
    }

    /// `args` with the declared schema's defaults applied.
    func applyingDefaults(_ arguments: JSONValue, function name: String) -> JSONValue {
        guard let schema = catalog.functions[name]?.argumentsSchema else { return arguments }
        return componentSchemas.applyingDefaults(arguments, schema: schema, in: "catalog.json")
    }

    // MARK: child references

    /// The component ids a component names, found from its schema: every
    /// `ComponentId`, `Child` or `ChildList` the schema declares, whatever the
    /// property is called. A string the schema does not declare as one is
    /// text, even when it happens to match an id.
    public func childReferences(_ component: JSONObject) -> [A2UIChildReference] {
        guard let type = component["component"]?.string, let definition = catalog.components[type] else { return [] }
        var found: [A2UIChildReference] = []
        var seen = Set<String>()
        walk(definition.schema, document: "catalog.json", .object(component), field: "", pointer: "", into: &found, seen: &seen, depth: 0)
        return found
    }

    private static let terminals: Set<String> = ["ComponentId", "Child", "ChildList"]

    private func walk(
        _ schema: JSONValue, document: String, _ instance: JSONValue, field: String, pointer: String,
        into found: inout [A2UIChildReference], seen: inout Set<String>, depth: Int
    ) {
        guard depth < 32, case .object(let keywords) = schema else { return }
        if let ref = keywords["$ref"]?.string {
            let name = ref.split(separator: "/").last.map(String.init) ?? ""
            let isCommon = ref.contains("common_types.json") || document == "common_types.json"
                || (ref.hasPrefix("#/$defs/") && !(componentSchemas.documentOverrides[document] ?? .null)["$defs"].has(name))
            if isCommon, Self.terminals.contains(name) {
                record(name, instance, field: field, pointer: pointer, into: &found, seen: &seen)
                return
            }
            if let target = resolveRef(ref, from: document) {
                walk(target.value, document: target.document, instance, field: field, pointer: pointer, into: &found, seen: &seen, depth: depth + 1)
            }
        }
        for key in ["allOf", "anyOf", "oneOf"] {
            for part in keywords[key]?.array ?? [] {
                walk(part, document: document, instance, field: field, pointer: pointer, into: &found, seen: &seen, depth: depth + 1)
            }
        }
        if case .object(let object) = instance, let properties = keywords["properties"]?.object {
            for (key, subschema) in properties.entries {
                guard let value = object[key] else { continue }
                let childField = field.isEmpty ? key : "\(field).\(key)"
                walk(subschema, document: document, value, field: childField, pointer: pointer + "/" + A2UIPointer.escape(key),
                     into: &found, seen: &seen, depth: depth + 1)
            }
        }
        if case .array(let array) = instance, let items = keywords["items"] {
            for (index, item) in array.enumerated() {
                walk(items, document: document, item, field: "\(field)[\(index)]", pointer: "\(pointer)/\(index)",
                     into: &found, seen: &seen, depth: depth + 1)
            }
        }
    }

    private func record(
        _ kind: String, _ instance: JSONValue, field: String, pointer: String,
        into found: inout [A2UIChildReference], seen: inout Set<String>
    ) {
        func add(_ reference: A2UIChildReference) {
            if seen.insert(reference.pointer).inserted { found.append(reference) }
        }
        switch instance {
        case .string(let id):
            add(A2UIChildReference(field: field, pointer: pointer, id: id, template: false))
        case .array(let items) where kind == "ChildList":
            for (index, item) in items.enumerated() {
                if let id = item.string {
                    add(A2UIChildReference(field: "\(field)[\(index)]", pointer: "\(pointer)/\(index)", id: id, template: false))
                }
            }
        case .object(let object) where kind == "ChildList":
            if let id = object["componentId"]?.string {
                add(A2UIChildReference(
                    field: "\(field).componentId", pointer: "\(pointer)/componentId", id: id, template: true,
                    templatePath: object["path"]?.string
                ))
            }
        default:
            break
        }
    }
}

/// The `@`-directive rules for dynamic values.
enum A2UIDirectives {
    /// Unknown single-`@` keys (`^@([^@]|$)`) anywhere below `value`. `@path`
    /// and `@call` are the directives a dynamic object may carry.
    static func reservedKeyViolations(_ value: JSONValue, path: String) -> [SchemaViolation] {
        var violations: [SchemaViolation] = []
        var stack: [(JSONValue, String)] = [(value, path)]
        while let (current, at) = stack.popLast() {
            switch current {
            case .object(let object):
                for (key, child) in object.entries {
                    let childPath = at + "/" + A2UIPointer.escape(key)
                    if A2UIIdentifier.isReservedKey(key), key != "@path", key != "@call" {
                        violations.append(SchemaViolation(
                            path: childPath, code: "INVALID_RESERVED_KEY",
                            message: "The key '\(key)' is reserved: a single '@' starts a protocol directive. Escape a literal key as '@\(key)'."
                        ))
                    }
                    stack.append((child, childPath))
                }
            case .array(let items):
                for (index, item) in items.enumerated() { stack.append((item, "\(at)/\(index)")) }
            default:
                break
            }
        }
        return violations
    }

    /// Every function call below `value`, outermost first, with its path.
    static func calls(in value: JSONValue, path: String) -> [(path: String, call: JSONObject)] {
        var found: [(String, JSONObject)] = []
        var stack: [(JSONValue, String)] = [(value, path)]
        while let (current, at) = stack.popLast() {
            switch current {
            case .object(let object):
                if object["@call"]?.string != nil { found.append((at, object)) }
                for (key, child) in object.entries.reversed() { stack.append((child, at + "/" + A2UIPointer.escape(key))) }
            case .array(let items):
                for (index, item) in items.enumerated().reversed() { stack.append((item, "\(at)/\(index)")) }
            default:
                break
            }
        }
        return found
    }

    /// Every data binding path below `value` (`@path`), with where it is.
    static func bindingPaths(in value: JSONValue, path: String) -> [(path: String, pointer: String)] {
        var found: [(String, String)] = []
        var stack: [(JSONValue, String)] = [(value, path)]
        while let (current, at) = stack.popLast() {
            switch current {
            case .object(let object):
                if let binding = object["@path"]?.string { found.append((at + "/@path", binding)) }
                for (key, child) in object.entries { stack.append((child, at + "/" + A2UIPointer.escape(key))) }
            case .array(let items):
                for (index, item) in items.enumerated() { stack.append((item, "\(at)/\(index)")) }
            default:
                break
            }
        }
        return found
    }

    /// Whether `text` is a pointer as bindings write it: absolute or relative,
    /// with only `~0` and `~1` escapes.
    static func isValidPathSyntax(_ text: String) -> Bool {
        var scalars = text.unicodeScalars.makeIterator()
        while let scalar = scalars.next() {
            if scalar == "~" {
                guard let next = scalars.next(), next == "0" || next == "1" else { return false }
            }
        }
        return true
    }
}

/// The JSON nesting limit: a message is depth 0, and every value inside it,
/// scalars included, one more than its container.
enum A2UIDepth {
    static func exceeds(_ value: JSONValue, limit: Int, start: Int = 0) -> Bool {
        var stack: [(JSONValue, Int)] = [(value, start)]
        while let (current, depth) = stack.popLast() {
            if depth > limit { return true }
            switch current {
            case .object(let object): for child in object.values { stack.append((child, depth + 1)) }
            case .array(let items): for child in items { stack.append((child, depth + 1)) }
            default: break
            }
        }
        return false
    }
}
