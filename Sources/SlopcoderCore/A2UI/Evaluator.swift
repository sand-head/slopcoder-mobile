// The data context (blueprint §F): evaluating a dynamic value — a literal, a
// `{"@path"}` binding, a `{"@call"}` function call, or an object or list of
// them — in one data scope, and recording what the evaluation read, so the
// thing that asked can be evaluated again exactly when that changes.
//
// Evaluation never throws. A failure is recorded as an error, reported to the
// surface by whoever asked, and the value that failed reads as nothing; a
// call waiting on the agent reads as pending.

import Foundation

/// What an evaluation produced.
public enum A2UIOutcome: Hashable, Sendable {
    /// A value, or nil for undefined.
    case value(JSONValue?)
    /// Waiting on an agent function call.
    case pending
    /// It failed; the error is in the evaluator's `errors`.
    case failed

    public var value: JSONValue? {
        if case .value(let value) = self { return value }
        return nil
    }
}

/// A data scope: where relative paths resolve, and the template indices
/// above it (innermost last), which `@index` reads.
public struct A2UIScope: Hashable, Sendable {
    public var path: String
    public var indices: [Int]

    public init(path: String = "/", indices: [Int] = []) {
        self.path = path
        self.indices = indices
    }

    public static let root = A2UIScope()

    public func item(_ path: String, index: Int) -> A2UIScope {
        A2UIScope(path: path, indices: indices + [index])
    }
}

/// Who is evaluating, which decides what may run and what may wait.
public enum A2UIEvaluationKind: Hashable, Sendable {
    /// A component property: reactive, may wait on the agent.
    case binding
    /// A check rule's condition: reactive, may wait.
    case check
    /// An action, run once with user activation unless told otherwise.
    case action
    /// The arguments of an agent's `callRendererFunction`: never routed.
    case agentCall
    /// A read with nothing to wait in: never routed.
    case oneShot

    var reactive: Bool { self == .binding || self == .check }
    var mayRoute: Bool { self == .binding || self == .check || self == .action }
}

/// Where calls the renderer cannot run go: the surface's agent function
/// caller (see `A2UISurfaceRuntime`).
protocol A2UIAgentCaller: AnyObject {
    /// The outcome of `callFunction` (`@call`, resolved `catalogId`, `args`).
    /// Reactive calls share and cache; imperative ones are sent each time,
    /// numbered by `ordinal` within one action step.
    func request(_ callFunction: JSONObject, key: String, imperative: A2UIImperativeCalls?, ordinal: Int, evaluator: A2UIEvaluator) -> A2UIOutcome
}

/// The calls one action step has made, so re-running the step after an
/// answer arrives reuses the answers rather than sending the calls again.
public final class A2UIImperativeCalls {
    var results: [Int: A2UIOutcome] = [:]
    var sent: [Int: String] = [:]
    /// What the step's local calls returned, by their order, so running the
    /// step again does not repeat their effects.
    var localResults: [Int: JSONValue] = [:]
    /// Called when one of the calls settles, to run the step again.
    var resume: (() -> Void)?
    /// The agent's error, once one of the calls failed.
    var failure: A2UIError?
    var cancelled = false
    init() {}
}

public final class A2UIEvaluator {
    let surface: A2UISurfaceModel?
    let dataModel: DataModel
    let kind: A2UIEvaluationKind
    let userActivated: Bool
    weak var agent: A2UIAgentCaller?
    var imperative: A2UIImperativeCalls?
    var now: @Sendable () -> Date = { Date() }
    var openURL: (@Sendable (URL) -> Bool)?
    /// Calls whose failure this subscriber already saw; they read as nothing
    /// and are not sent again.
    var rememberedFailures: Set<String> = []
    /// Catalogs to resolve against when there is no surface (an agent's call
    /// in the root context).
    var rootCatalogs: [String: A2UICatalog] = [:]
    /// Whether resolved arguments are checked against the declarations. A
    /// harness calling an implementation directly turns it off.
    var checksArguments = true

    public private(set) var errors: [A2UIError] = []
    /// The data pointers this evaluation read, and how: a structural read
    /// (a template's list) changes only when the list does, not its items.
    private(set) var reads: [A2UIPointer] = []
    private(set) var structuralReads: [A2UIPointer] = []
    private(set) var awaitedCalls: Set<String> = []
    private(set) var failedCalls: Set<String> = []
    private var depth = 0
    private var ordinal = 0
    private var localOrdinal = 0

    init(
        surface: A2UISurfaceModel?, dataModel: DataModel? = nil, kind: A2UIEvaluationKind, userActivated: Bool = false,
        agent: A2UIAgentCaller? = nil
    ) {
        self.surface = surface
        self.dataModel = dataModel ?? surface?.dataModel ?? DataModel()
        self.kind = kind
        self.userActivated = userActivated
        self.agent = agent
    }

    static let maxDepth = A2UILimits.maxDepth * 2

    func record(_ error: A2UIError) {
        var error = error
        if error.surfaceId == nil, error.functionCallId == nil { error.surfaceId = surface?.id }
        if error.kind == .catalog, error.code == nil { error.code = "CATALOG_ERROR" }
        if error.kind == .expression, error.code == nil { error.code = "EXPRESSION_ERROR" }
        errors.append(error)
    }

    func noteAwaited(_ key: String) { awaitedCalls.insert(key) }

    /// Takes over what another evaluation read and waited on.
    func absorb(_ other: A2UIEvaluator) {
        reads += other.reads
        structuralReads += other.structuralReads
        awaitedCalls.formUnion(other.awaitedCalls)
        failedCalls.formUnion(other.failedCalls)
    }
    func noteFailed(_ key: String) { failedCalls.insert(key) }

    /// Starts a fresh step: what was read and recorded so far is forgotten.
    func reset() {
        errors.removeAll()
        reads.removeAll()
        structuralReads.removeAll()
        awaitedCalls.removeAll()
        failedCalls.removeAll()
        ordinal = 0
        localOrdinal = 0
    }

    // MARK: values

    /// Evaluates a dynamic value in `scope`.
    public func evaluate(_ value: JSONValue, in scope: A2UIScope) -> A2UIOutcome {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.maxDepth else {
            record(A2UIError(.expression, "Max recursion depth exceeded while evaluating a value."))
            return .failed
        }
        switch value {
        case .object(let object):
            if let path = object["@path"] {
                guard object.count == 1, let text = path.string else {
                    record(A2UIError(.expression, "A data binding has only '@path', a string."))
                    return .failed
                }
                return read(text, in: scope)
            }
            if object["@call"] != nil { return call(object, in: scope) }
            var out = JSONObject()
            var pending = false
            for (key, child) in object.entries {
                if A2UIIdentifier.isReservedKey(key) {
                    record(A2UIError(.expression, "The key '\(key)' is a reserved directive; escape a literal key as '@\(key)'."))
                    return .failed
                }
                switch evaluate(child, in: scope) {
                case .value(let resolved): if let resolved { out[A2UIIdentifier.unescape(key)] = resolved }
                case .pending: pending = true
                case .failed: return .failed
                }
            }
            return pending ? .pending : .value(.object(out))
        case .array(let items):
            var out: [JSONValue] = []
            var pending = false
            for item in items {
                switch evaluate(item, in: scope) {
                case .value(let resolved): out.append(resolved ?? .null)
                case .pending: pending = true
                case .failed: return .failed
                }
            }
            return pending ? .pending : .value(.array(out))
        default:
            return .value(value)
        }
    }

    func pointer(_ path: String, in scope: A2UIScope) -> A2UIPointer? {
        let absolute = A2UIPath.resolve(path, in: scope.path)
        do {
            return try A2UIPointer.parse(absolute)
        } catch let error as A2UIError {
            record(A2UIError(error.kind == .data ? .data : .expression, error.message))
            return nil
        } catch {
            return nil
        }
    }

    /// The value at `path`, recording the read.
    public func read(_ path: String, in scope: A2UIScope) -> A2UIOutcome {
        guard let pointer = pointer(path, in: scope) else { return .failed }
        reads.append(pointer)
        return .value(dataModel.get(pointer))
    }

    /// The list a template iterates, recorded as a structural read.
    func readList(_ path: String, in scope: A2UIScope) -> (A2UIPointer, [JSONValue])? {
        guard let pointer = pointer(path, in: scope) else { return nil }
        structuralReads.append(pointer)
        return (pointer, dataModel.get(pointer)?.array ?? [])
    }

    // MARK: calls

    private func failing(_ message: String, code: String? = nil) -> A2UIOutcome {
        record(A2UIError(.expression, message, code: code))
        return .failed
    }

    func resolveCatalog(_ catalogId: String?, name: String) -> A2UICatalog? {
        if let surface {
            do {
                return try surface.resolveCatalog(catalogId, subject: "Function call '\(name)'")
            } catch let error as A2UIError {
                record(error)
                return nil
            } catch {
                return nil
            }
        }
        if let catalogId, let catalog = rootCatalogs[catalogId] { return catalog }
        record(A2UIError(
            .catalog,
            catalogId.map { "Catalog not found: \($0)." } ?? "Function call '\(name)' names no catalog and the root context has no default catalogId."
        ))
        return nil
    }

    func call(_ object: JSONObject, in scope: A2UIScope) -> A2UIOutcome {
        guard let name = object["@call"]?.string else { return failing("A function call's '@call' must be a string.") }
        for key in object.keys where key != "@call" && key != "args" && key != "catalogId" {
            return failing("A function call carries only '@call', 'catalogId' and 'args', not '\(key)'.")
        }
        let arguments = object["args"] ?? .object(JSONObject())
        guard case .object(let argumentObject) = arguments else {
            return failing("The arguments of '\(name)' must be an object.")
        }
        if name.hasPrefix("@") { return systemCall(name, arguments: argumentObject, in: scope) }
        if object["catalogId"] != nil, object["catalogId"]?.string == nil {
            return failing("The catalogId of a call to '\(name)' must be a string.")
        }
        guard let catalog = resolveCatalog(object["catalogId"]?.string, name: name) else { return .failed }
        return invoke(name, in: catalog, arguments: .wire(argumentObject), scope: scope, fromTemplate: false)
    }

    func systemCall(_ name: String, arguments: JSONObject, in scope: A2UIScope) -> A2UIOutcome {
        guard name == "@index" else { return failing("Unknown system function '\(name)'.") }
        var offset = 0.0
        if let raw = arguments["offset"] {
            switch evaluate(raw, in: scope) {
            case .value(let value):
                guard let number = value.flatMap(\.double) else { return failing("@index takes a numeric offset.") }
                offset = number
            case .pending: return .pending
            case .failed: return .failed
            }
        }
        guard let index = scope.indices.last else {
            return failing("@index function can only be evaluated inside a collection template iteration scope.")
        }
        return .value(.number(Double(index) + offset))
    }

    enum Arguments {
        case wire(JSONObject)
        case template([A2UIExpressionArgument])
    }

    /// Runs `name` from `catalog`: locally if the catalog implements it, else
    /// by sending it to the agent where waiting is possible.
    func invoke(_ name: String, in catalog: A2UICatalog, arguments: Arguments, scope: A2UIScope, fromTemplate: Bool) -> A2UIOutcome {
        let definition = catalog.functions[name]
        let implementation = catalog.implementations[name]
        let agentKind = kind == .agentCall
        if let definition {
            if !agentKind, definition.allowedCallers == .agentOnly {
                return failing("Function '\(name)' is agentOnly and cannot be called by renderer bindings or actions.")
            }
            if agentKind, definition.allowedCallers == .rendererOnly, implementation != nil {
                return failing(
                    "Function '\(name)' cannot be called by agent (allowedCallers is rendererOnly).", code: A2UIRpcCode.invalidFunctionCall
                )
            }
            if definition.requiresUserActivation, !userActivated {
                return failing(
                    "Function '\(name)' requires user activation and cannot run outside a user action.",
                    code: agentKind ? A2UIRpcCode.invalidFunctionCall : nil
                )
            }
        }
        guard let implementation else {
            return route(name, in: catalog, definition: definition, arguments: arguments, scope: scope, fromTemplate: fromTemplate)
        }

        if implementation.isTemplate {
            let raw: A2UIOutcome
            switch arguments {
            case .wire(let object): raw = object["value"].map { evaluate($0, in: scope) } ?? .value(nil)
            case .template(let list): raw = list.first { $0.name == "value" }.map { evaluate(expression: $0.value, in: scope, catalog: catalog) } ?? .value(nil)
            }
            switch raw {
            case .pending: return .pending
            case .failed: return .failed
            case .value(let value):
                guard case .string(let template)? = value else {
                    return .value(.string(A2UINumberText.interpolated(value)))
                }
                return interpolate(template, in: scope, catalog: catalog)
            }
        }

        var resolved: JSONObject
        switch resolveArguments(arguments, scope: scope, catalog: catalog) {
        case .value(let value): resolved = value?.object ?? JSONObject()
        case .pending: return .pending
        case .failed: return .failed
        }
        // An agent's argument that reads nothing is null, not absent: the
        // call it answers names every argument it sent.
        if kind == .agentCall, case .wire(let object) = arguments {
            for key in object.keys where resolved[A2UIIdentifier.unescape(key)] == nil { resolved[A2UIIdentifier.unescape(key)] = .null }
        }
        guard var checked = check(resolved, of: name, in: catalog) else { return .failed }
        checked = coerce(checked, function: definition)
        var context = A2UIFunctionContext(
            surfaceId: surface?.id, userActivated: userActivated, index: scope.indices.last, dataPath: scope.path,
            now: now, openURL: openURL
        )
        let localNumber = localOrdinal
        localOrdinal += 1
        let remembers = !kind.reactive ? imperative : nil
        if let cached = remembers?.localResults[localNumber] { return .value(cached) }
        do {
            let result = try implementation.body?(checked, &context) ?? .null
            remembers?.localResults[localNumber] = result
            for write in context.writes {
                do {
                    try dataModel.set(write.path, write.value)
                } catch let error as A2UIError {
                    record(error)
                }
            }
            return .value(result)
        } catch var error as A2UIError {
            // A function that ran and failed during an action is an execution
            // error; refusals before it runs stay expression errors.
            if kind == .action { error.code = A2UIRpcCode.executionError }
            record(error)
            return .failed
        } catch {
            record(A2UIError(.expression, "Function '\(name)' failed: \(error)", code: kind == .action ? A2UIRpcCode.executionError : nil))
            return .failed
        }
    }

    private func resolveArguments(_ arguments: Arguments, scope: A2UIScope, catalog: A2UICatalog) -> A2UIOutcome {
        switch arguments {
        case .wire(let object):
            return evaluate(.object(object), in: scope)
        case .template(let list):
            var out = JSONObject()
            for argument in list {
                switch evaluate(expression: argument.value, in: scope, catalog: catalog) {
                case .value(let value): out[argument.name] = value ?? .string("")
                case .pending: return .pending
                case .failed: return .failed
                }
            }
            return .value(.object(out))
        }
    }

    /// The arguments checked against the declared schema, defaults applied;
    /// nil, with an error recorded, when they do not fit.
    private func check(_ arguments: JSONObject, of name: String, in catalog: A2UICatalog) -> JSONObject? {
        guard checksArguments, catalog.functions[name]?.argumentsSchema != nil else { return arguments }
        let validator = A2UIArgumentValidators.validator(for: catalog)
        let violations = validator.violations(.object(arguments), function: name)
        if let first = violations.first {
            record(A2UIError(.expression, "Validation failed for function '\(name)': Invalid arguments: \(first.message)", code: kind == .agentCall ? A2UIRpcCode.invalidFunctionCall : nil))
            return nil
        }
        return validator.withDefaults(.object(arguments), function: name).object ?? arguments
    }

    /// `DynamicBoolean` arguments read as booleans, a `ValidationResult` by
    /// its validity, as the declaration types them.
    private func coerce(_ arguments: JSONObject, function definition: A2UIFunctionDefinition?) -> JSONObject {
        guard let properties = definition?.argumentsSchema?["properties"].object else { return arguments }
        var out = arguments
        for (key, schema) in properties.entries {
            guard let value = out[key] else { continue }
            if Self.isDynamicBoolean(schema) {
                out[key] = .bool(A2UICoercion.bool(value))
            } else if Self.isDynamicBoolean(schema["items"]), case .array(let items) = value {
                out[key] = .array(items.map { .bool(A2UICoercion.bool($0)) })
            }
        }
        return out
    }

    static func isDynamicBoolean(_ schema: JSONValue) -> Bool {
        schema["$ref"].string?.hasSuffix("/DynamicBoolean") ?? false
    }

    // MARK: routing

    private func route(
        _ name: String, in catalog: A2UICatalog, definition: A2UIFunctionDefinition?, arguments: Arguments, scope: A2UIScope, fromTemplate: Bool
    ) -> A2UIOutcome {
        guard !fromTemplate, kind.mayRoute, let agent else {
            if kind == .agentCall {
                return failing("Unrecognized function '\(name)': catalog '\(catalog.id)' does not implement it.", code: A2UIRpcCode.invalidFunctionCall)
            }
            return failing("Unrecognized function '\(name)': catalog '\(catalog.id)' does not implement it.")
        }
        let resolved: JSONObject
        switch resolveArguments(arguments, scope: scope, catalog: catalog) {
        case .value(let value): resolved = value?.object ?? JSONObject()
        case .pending: return .pending
        case .failed: return .failed
        }
        if let bad = Self.nonFaithful(.object(resolved)) {
            return failing("The arguments of '\(name)' have no JSON form (\(bad)), so the call is not sent.")
        }
        var argumentsToSend = resolved
        if definition != nil {
            guard let checked = check(resolved, of: name, in: catalog) else { return .failed }
            argumentsToSend = checked
        }
        var callFunction: JSONObject = ["@call": .string(name), "catalogId": .string(catalog.id)]
        callFunction["args"] = .object(argumentsToSend)
        let key = Self.canonicalKey(.object(callFunction))
        // A call that failed for this subscriber stays failed, without a new
        // error, until its arguments change; what encloses it fails too.
        if kind.reactive, rememberedFailures.contains(key) {
            failedCalls.insert(key)
            return .failed
        }
        let number = ordinal
        ordinal += 1
        return agent.request(callFunction, key: key, imperative: kind.reactive ? nil : imperative, ordinal: number, evaluator: self)
    }

    static func nonFaithful(_ value: JSONValue) -> String? {
        switch value {
        case .number(let number): return number.isFinite ? nil : JSONValue.format(number)
        case .array(let items): return items.lazy.compactMap(nonFaithful).first
        case .object(let object): return object.values.lazy.compactMap(nonFaithful).first
        default: return nil
        }
    }

    /// A call's identity: keys in canonical order, arrays in their order.
    static func canonicalKey(_ value: JSONValue) -> String {
        switch value {
        case .object(let object):
            return "{" + object.keys.sorted().map { JSONValue.string($0).serialized() + ":" + canonicalKey(object[$0]!) }.joined(separator: ",") + "}"
        case .array(let items):
            return "[" + items.map(canonicalKey).joined(separator: ",") + "]"
        default:
            return value.serialized()
        }
    }

    // MARK: templates

    func interpolate(_ template: String, in scope: A2UIScope, catalog: A2UICatalog) -> A2UIOutcome {
        let parts: [A2UITemplatePart]
        do {
            parts = try A2UITemplate.parse(template)
        } catch let error as A2UIError {
            record(error)
            return .failed
        } catch {
            return .failed
        }
        var out = ""
        for part in parts {
            switch part {
            case .text(let text):
                out += text
            case .expression(let expression):
                // A part that fails renders as nothing; the error is reported.
                if case .value(let value) = evaluate(expression: expression, in: scope, catalog: catalog) {
                    out += A2UINumberText.interpolated(value)
                }
            }
        }
        return .value(.string(out))
    }

    func evaluate(expression: A2UIExpression, in scope: A2UIScope, catalog: A2UICatalog) -> A2UIOutcome {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.maxDepth else { return failing("Max recursion depth exceeded in a template.") }
        switch expression {
        case .literal(let value):
            return .value(value.isNull ? nil : value)
        case .path(let path):
            return read(path, in: scope)
        case .call(let name, let arguments):
            if name.hasPrefix("@") {
                var object = JSONObject()
                for argument in arguments {
                    switch evaluate(expression: argument.value, in: scope, catalog: catalog) {
                    case .value(let value): object[argument.name] = value ?? .string("")
                    case .pending: return .pending
                    case .failed: return .failed
                    }
                }
                return systemCall(name, arguments: object, in: scope)
            }
            // A template call names no catalog: it runs in formatString's.
            return invoke(name, in: catalog, arguments: .template(arguments), scope: scope, fromTemplate: true)
        }
    }
}

/// Checks resolved function arguments against a catalog's declarations,
/// with the `Dynamic*` types read as "any value" since the values are
/// already resolved.
final class A2UIArgumentValidator {
    let validator: SchemaValidator

    init(catalog: A2UICatalog) {
        validator = SchemaValidator(registry: A2UISchemas.registry)
        validator.documentOverrides["catalog.json"] = catalog.document
        for name in ["DynamicString", "DynamicNumber", "DynamicBoolean", "DynamicStringList", "DynamicValue"] {
            for prefix in ["common_types.json#/$defs/", "https://a2ui.org/specification/v1_0/common_types.json#/$defs/"] {
                validator.refOverrides[prefix + name] = (A2UISchemas.stubsDocument, "/$defs/anyValue")
            }
        }
    }

    func violations(_ arguments: JSONValue, function name: String) -> [SchemaViolation] {
        validator.validate(arguments, document: "catalog.json", pointer: "/functions/\(A2UIPointer.escape(name))/properties/args")
    }

    func withDefaults(_ arguments: JSONValue, function name: String) -> JSONValue {
        guard let schema = validator.resolve(document: "catalog.json", fragment: "/functions/\(A2UIPointer.escape(name))/properties/args") else {
            return arguments
        }
        return validator.applyingDefaults(arguments, schema: schema.value, in: "catalog.json")
    }
}

enum A2UIArgumentValidators {
    /// A fresh validator: they are cheap, and one shared across threads
    /// would share its pattern cache.
    static func validator(for catalog: A2UICatalog) -> A2UIArgumentValidator {
        A2UIArgumentValidator(catalog: catalog)
    }
}
