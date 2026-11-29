// The processing layer (blueprint §B): the one entry point an agent's
// messages come in through.
//
// `process` accepts a message, a list of them or a `{messages: [...]}`
// wrapper, checks each envelope against the v1.0 schema, resolves every
// component and function call to its catalog, validates the update against a
// candidate graph when a validation config is set, and only then applies it.
// Every failure is an `A2UIError`, thrown and also sent to `onOutbound` as the
// renderer-to-agent `error` message the agent should get.

import Foundation

/// Bounds on what one agent may send, each a validation error when crossed.
///
/// The C# core's `A2uiLimits`, number for number and unit for unit: the
/// phone folds what the server validated, so a surface the server accepted
/// must never be too big here.
public struct A2UIProcessingLimits: Hashable, Sendable {
    /// UTF-16 units of a message handed over as text (`process(text:)`).
    public var maxMessageChars = 4 * 1024 * 1024
    /// Components one surface may hold.
    public var maxComponentsPerSurface = 10_000
    /// JSON nesting per message, the component graph's depth and call nesting.
    public var maxDepth = A2UILimits.maxDepth
    /// UTF-16 units of any one string in a message.
    public var maxStringLength = 1024 * 1024
    /// A surface's data model, as `DataModel.size` counts it (UTF-16 units of
    /// its compact JSON, about), a running total.
    public var maxDataModelChars = 8 * 1024 * 1024
    /// Surfaces alive at once.
    public var maxSurfaces = 10_000

    public init() {}
}

public struct A2UIProcessorOptions: Sendable {
    /// Nil skips the validation phase, as the blueprint's "no config" does.
    public var validation: A2UIValidationConfig?
    public var limits = A2UIProcessingLimits()

    public init(validation: A2UIValidationConfig? = nil, limits: A2UIProcessingLimits = A2UIProcessingLimits()) {
        self.validation = validation
        self.limits = limits
    }
}

public final class A2UIMessageProcessor {
    public let model = A2UISurfaceGroupModel()
    public private(set) var catalogs: [A2UICatalog] = []
    public var options: A2UIProcessorOptions

    /// Every message bound for the agent: `action`, `error`,
    /// `callAgentFunction` and `rendererFunctionResponse` envelopes. The
    /// transport sends them with `transportMetadata()` beside them.
    public let onOutbound = A2UIEventSource<JSONValue>()

    /// The renderer's side of the function calls between renderer and agent.
    public let rpc = A2UIRpcHandler()

    /// Read by actions for their timestamp, and by `formatDate` callers.
    public var now: @Sendable () -> Date = { Date() } {
        didSet { rpc.now = now }
    }
    /// Opens a URL for `openUrl`; nil refuses nothing and opens nothing.
    public var openURL: (@Sendable (URL) -> Bool)?

    private var validators: [String: A2UIPayloadValidator] = [:]
    private var activation = false
    private var runtimes: [String: A2UISurfaceRuntime] = [:]
    private var resolvers: [String: A2UINodeResolver] = [:]
    private var surfaceSubscriptions: [String: [A2UISubscription]] = [:]

    public static let actionKeys = [
        "createSurface", "updateComponents", "updateDataModel", "deleteSurface", "callRendererFunction", "agentFunctionResponse",
    ]
    /// Action keys of the versions this core does not process, so a message
    /// in one is told so rather than called empty.
    static let otherVersionKeys = ["beginRendering", "surfaceUpdate", "dataModelUpdate"]

    public init(catalogs: [A2UICatalog], options: A2UIProcessorOptions = A2UIProcessorOptions()) throws {
        self.options = options
        for catalog in catalogs { try addCatalog(catalog) }
        rpc.send = { [weak self] message in self?.onOutbound.emit(message) }
        rpc.reachable = { [weak self] in self?.onOutbound.hasListeners ?? false }
    }

    /// The surface's agent function caller.
    public func runtime(_ surfaceId: String) -> A2UISurfaceRuntime? { runtimes[surfaceId] }

    /// The live node tree of a surface, made on first use and kept until the
    /// surface is deleted.
    public func resolver(_ surfaceId: String) -> A2UINodeResolver? {
        if let resolver = resolvers[surfaceId] { return resolver }
        guard let surface = model.getSurface(surfaceId) else { return nil }
        let resolver = A2UINodeResolver(surface: surface, runtime: runtimes[surfaceId], now: now, openURL: openURL)
        resolvers[surfaceId] = resolver
        return resolver
    }

    /// The transport metadata to send beside any renderer-to-agent message:
    /// `a2uiRendererDataModel` when a surface asked for its data model.
    public func transportMetadata() -> JSONValue? {
        rendererDataModel().map { ["a2uiRendererDataModel": $0] }
    }

    /// Sends a renderer-initiated call to the agent (blueprint: mirrored from
    /// `rpc` for convenience).
    @discardableResult
    public func callAgentFunction(
        surfaceId: String, callFunction: JSONObject, functionCallId: String? = nil, timeout: TimeInterval? = nil,
        completion: @escaping (A2UIRpcHandler.Result) -> Void
    ) throws -> String {
        try rpc.callAgentFunction(surfaceId: surfaceId, callFunction: callFunction, functionCallId: functionCallId, timeout: timeout, completion: completion)
    }

    /// Disposes the RPC state and every surface.
    public func dispose(reason: String? = nil) {
        rpc.dispose(reason: reason)
        for id in model.order { tearDown(id) }
    }

    private func attach(_ surface: A2UISurfaceModel) {
        let runtime = A2UISurfaceRuntime(surface: surface, rpc: rpc)
        runtimes[surface.id] = runtime
        surfaceSubscriptions[surface.id] = [
            surface.onError.subscribe { [weak self] error in self?.onOutbound.emit(Self.errorMessage(error)) },
            surface.onAction.subscribe { [weak self] action in self?.onOutbound.emit(["version": "1.0", "action": action]) },
        ]
    }

    private func tearDown(_ id: String) {
        rpc.cancelSurfaceCalls(id)
        runtimes.removeValue(forKey: id)?.dispose()
        resolvers.removeValue(forKey: id)?.dispose()
        for subscription in surfaceSubscriptions.removeValue(forKey: id) ?? [] { subscription.unsubscribe() }
        model.deleteSurface(id)
    }

    /// Adds a catalog. Surfaces created afterwards may use it; earlier ones
    /// keep the catalogs they were created with.
    public func addCatalog(_ catalog: A2UICatalog) throws {
        guard !catalogs.contains(where: { $0.id == catalog.id }) else {
            throw A2UIError(.catalog, "The processor already holds a catalog with id '\(catalog.id)'.")
        }
        catalogs.append(catalog)
    }

    public func catalog(_ id: String) -> A2UICatalog? { catalogs.first { $0.id == id } }

    func validator(_ catalog: A2UICatalog) -> A2UIPayloadValidator {
        if let cached = validators[catalog.id] { return cached }
        let made = A2UIPayloadValidator(catalog: catalog)
        validators[catalog.id] = made
        return made
    }

    // MARK: entry points

    /// Parses and processes JSON text, after checking its size. Returns the
    /// refusals, as `process(_:)` does.
    @discardableResult
    public func process(text: String, validation: A2UIValidationConfig?? = nil, stopAtFirstError: Bool = false) -> [A2UIError] {
        guard text.utf16.count <= options.limits.maxMessageChars else {
            return [report(A2UIError(.validation, "The payload is longer than \(options.limits.maxMessageChars) characters.", surfaceId: ""))]
        }
        guard let payload = JSONValue.parse(text) else {
            return [report(A2UIError(.parse, "The payload is not valid JSON.", surfaceId: ""))]
        }
        return process(payload, validation: validation, stopAtFirstError: stopAtFirstError)
    }

    /// Processes a payload: one message, a list of them, or a `messages`
    /// wrapper. Each message is atomic — it applies whole or not at all — and
    /// a refused message is sent to the agent as an `error` and skipped, so
    /// the messages after it still apply and a client draws what is valid.
    /// Returns the refusals, in order; agent input never makes it throw.
    ///
    /// `validation`, when given, replaces the processor's own validation
    /// config for this call (`.some(nil)` turns it off). `stopAtFirstError`
    /// leaves the messages after a refusal unprocessed.
    @discardableResult
    public func process(
        _ payload: JSONValue, validation: A2UIValidationConfig?? = nil, userActivated: Bool = false, stopAtFirstError: Bool = false
    ) -> [A2UIError] {
        let config = validation ?? options.validation
        activation = userActivated
        defer { activation = false }
        var messages: [(JSONValue, String)] = []
        do {
            try unwrap(payload, depth: 0, prefix: "", into: &messages)
        } catch let error as A2UIError {
            return [error]
        } catch {
            return []
        }
        var refusals: [A2UIError] = []
        for (message, prefix) in messages {
            do {
                try handle(message, prefix: prefix, config: config)
            } catch let error as A2UIError {
                refusals.append(report(error))
                if stopAtFirstError { break }
            } catch {}
        }
        return refusals
    }

    /// `process(_:)` stopping at the first refused message, and throwing it.
    public func processThrowing(_ payload: JSONValue, validation: A2UIValidationConfig?? = nil, userActivated: Bool = false) throws {
        if let first = process(payload, validation: validation, userActivated: userActivated, stopAtFirstError: true).first { throw first }
    }

    /// `process(text:)` stopping at the first refused message, and throwing it.
    public func processThrowing(text: String, validation: A2UIValidationConfig?? = nil) throws {
        if let first = process(text: text, validation: validation, stopAtFirstError: true).first { throw first }
    }

    private func unwrap(_ payload: JSONValue, depth: Int, prefix: String, into messages: inout [(JSONValue, String)]) throws {
        guard depth <= options.limits.maxDepth else {
            throw report(A2UIError(.recursion, "Global recursion limit exceeded: message containers nest too deeply.", surfaceId: ""))
        }
        switch payload {
        case .null:
            return
        case .array(let items):
            for (index, item) in items.enumerated() {
                try unwrap(item, depth: depth + 1, prefix: "\(prefix)/\(index)", into: &messages)
            }
        case .object(let object) where object["messages"] != nil && !Self.actionKeys.contains(where: { object[$0] != nil }):
            guard let list = object["messages"]?.array else {
                throw report(A2UIError(.validation, "A message wrapper's 'messages' must be a list.", surfaceId: "", path: "/messages"))
            }
            var siblings = object
            siblings["messages"] = nil
            if A2UIDepth.exceeds(.object(siblings), limit: options.limits.maxDepth, start: depth) {
                throw report(A2UIError(.recursion, "Global recursion limit exceeded in the message wrapper.", surfaceId: ""))
            }
            for (index, item) in list.enumerated() {
                try unwrap(item, depth: depth + 2, prefix: "\(prefix)/messages/\(index)", into: &messages)
            }
        default:
            messages.append((payload, prefix.isEmpty ? "" : (prefix.hasPrefix("/messages") ? prefix : "/messages" + prefix)))
        }
    }

    // MARK: one message

    private func handle(_ message: JSONValue, prefix: String, config: A2UIValidationConfig?) throws {
        guard case .object(let envelope) = message else {
            throw A2UIError(.validation, "A message must be a JSON object.", surfaceId: "", path: "")
        }
        let present = Self.actionKeys.filter { envelope[$0] != nil }
        let functionCallId = envelope["callRendererFunction"]?["functionCallId"].string
            ?? envelope["agentFunctionResponse"]?["functionCallId"].string
        let surfaceId = present.count == 1 ? envelope[present[0]]?["surfaceId"].string : nil
        func fail(_ text: String, path: String, code: String = "missing_field") -> A2UIError {
            var error = A2UIError(
                .validation, text, surfaceId: functionCallId == nil ? (surfaceId ?? "") : nil, functionCallId: functionCallId,
                path: path, details: [A2UIErrorDetail(path: prefix + path, code: code, message: text)]
            )
            if functionCallId != nil { error.code = A2UIRpcCode.invalidFunctionCall }
            return error
        }

        guard let versionValue = envelope["version"] else {
            throw fail("Missing required version field: every v1.0 message carries \"version\": \"1.0\".", path: "/version")
        }
        guard let version = versionValue.string, A2UIVersion.isSupported(version) else {
            throw fail("Unsupported protocol version '\(versionValue.string ?? versionValue.serialized())': this renderer speaks 1.0.",
                       path: "/version", code: "invalid_value")
        }
        if present.count > 1 {
            throw fail("Message contains multiple conflicting update actions: \(present.joined(separator: ", ")).", path: "", code: "invalid_value")
        }
        guard let action = present.first else {
            if let other = Self.otherVersionKeys.first(where: { envelope[$0] != nil }) {
                throw fail("The action '\(other)' is not supported in protocol version 1.0; use one of \(Self.actionKeys.joined(separator: ", ")).",
                           path: "/" + other, code: "invalid_value")
            }
            throw fail("The message has no action: expected one of \(Self.actionKeys.joined(separator: ", ")).", path: "")
        }

        // The nesting limit, before anything else reads the message.
        if A2UIDepth.exceeds(message, limit: options.limits.maxDepth) {
            throw A2UIError(
                .recursion, "Global recursion limit exceeded: the message nests deeper than \(options.limits.maxDepth) levels.",
                surfaceId: functionCallId == nil ? (surfaceId ?? "") : nil, functionCallId: functionCallId
            )
        }
        if let long = longString(in: message) {
            throw A2UIError(
                .validation, "A string in the message is longer than \(options.limits.maxStringLength) characters.",
                surfaceId: functionCallId == nil ? (surfaceId ?? "") : nil, functionCallId: functionCallId, path: long
            )
        }

        var prepared = envelope
        // v1.0 removed `theme`. Relaxed validation drops it; anything else
        // lets the schema refuse it.
        if action == "createSurface", config?.allowUnknownElements == true, var body = envelope["createSurface"]?.object {
            body["theme"] = nil
            prepared["createSurface"] = .object(body)
        }
        let kind = action.prefix(1).uppercased() + action.dropFirst() + "Message"
        let violations = A2UISchemas.envelopeValidator().validate(.object(prepared), document: "agent_to_renderer.json", pointer: "/$defs/\(kind)")
        if let first = violations.first {
            let bodyPrefix = "/" + action
            var path = first.path
            if path.hasPrefix(bodyPrefix) { path = String(path.dropFirst(bodyPrefix.count)) }
            if path.isEmpty, first.code != "unknown_field" { path = "/" }
            var error = fail(first.message, path: path.isEmpty ? "/" : path, code: first.code)
            error.details = violations.map { A2UIErrorDetail(path: prefix + $0.path, code: $0.code, message: $0.message) }
            throw error
        }

        let body = prepared[action]!.objectValue
        switch action {
        case "createSurface": try createSurface(body, config: config)
        case "updateComponents": try updateComponents(body, config: config)
        case "updateDataModel": try updateDataModel(body)
        case "deleteSurface": try deleteSurface(body)
        case "callRendererFunction": handleCallRendererFunction(body)
        default: handleAgentFunctionResponse(body)
        }
    }

    private func longString(in message: JSONValue) -> String? {
        let limit = options.limits.maxStringLength
        var stack: [(JSONValue, String)] = [(message, "")]
        while let (value, path) = stack.popLast() {
            switch value {
            // UTF-16 units, as the C# core counts; UTF-8 bytes never undercount them.
            case .string(let text) where text.utf8.count > limit && text.utf16.count > limit: return path
            case .object(let object):
                for (key, child) in object.entries {
                    if key.utf8.count > limit, key.utf16.count > limit { return path }
                    stack.append((child, path + "/" + A2UIPointer.escape(key)))
                }
            case .array(let items):
                for (index, child) in items.enumerated() { stack.append((child, "\(path)/\(index)")) }
            default: break
            }
        }
        return nil
    }

    // MARK: createSurface

    private func createSurface(_ body: JSONObject, config: A2UIValidationConfig?) throws {
        let id = body["surfaceId"]?.string ?? ""
        if model.getSurface(id) != nil {
            throw A2UIError(.integrity, "Surface '\(id)' already exists; delete it before creating it again.", surfaceId: id)
        }
        guard model.order.count < options.limits.maxSurfaces else {
            throw A2UIError(.validation, "Too many surfaces: the limit is \(options.limits.maxSurfaces).", surfaceId: id, path: "/surfaceId")
        }
        var defaultCatalog: A2UICatalog?
        if let catalogId = body["catalogId"]?.string {
            guard let catalog = catalog(catalogId) else {
                throw A2UIError(.catalog, "Catalog '\(catalogId)' is not supported by this renderer.", surfaceId: id, path: "/catalogId")
            }
            guard catalog.isCompatible(with: A2UIVersion.v1) else {
                throw A2UIError(
                    .catalog,
                    "Catalog '\(catalogId)' targets protocol version \(catalog.protocolVersion ?? "0.9"), not 1.0.",
                    surfaceId: id
                )
            }
            defaultCatalog = catalog
        }
        var incompatible: [String: String] = [:]
        for catalog in catalogs where !catalog.isCompatible(with: A2UIVersion.v1) {
            incompatible[catalog.id] = catalog.protocolVersion ?? "v0.9"
        }
        let surface = A2UISurfaceModel(
            id: id, defaultCatalog: defaultCatalog, availableCatalogs: catalogs.filter { $0.isCompatible(with: A2UIVersion.v1) },
            incompatibleCatalogs: incompatible, sendDataModel: body["sendDataModel"]?.bool ?? false,
            metadata: body["metadata"]
        )
        // Validate before anything is created, so a bad first message leaves
        // no half-made surface behind.
        let components = body["components"]?.array ?? []
        let plan = try planComponents(components, on: surface, config: config)
        if let data = body["dataModel"] {
            try checkDataModelSize(data, surface: id)
        }
        // Attached first, so whoever hears of the surface finds its runtime.
        attach(surface)
        try model.addSurface(surface)
        surface.beginUpdate()
        defer { surface.endUpdate() }
        if case .object(let data) = body["dataModel"] {
            // One write per top-level key, merged into the root, so observers
            // see each key arrive rather than one root replacement.
            try surface.dataModel.batch {
                for (key, value) in data.entries {
                    try surface.dataModel.set(A2UIPointer([key]), value.isNull ? nil : value)
                }
            }
        }
        apply(plan, to: surface)
    }

    // MARK: updateComponents

    private func updateComponents(_ body: JSONObject, config: A2UIValidationConfig?) throws {
        let id = body["surfaceId"]?.string ?? ""
        guard let surface = model.getSurface(id) else {
            throw A2UIError(.integrity, "Surface not found for message: \(id)", surfaceId: id)
        }
        let plan = try planComponents(body["components"]?.array ?? [], on: surface, config: config)
        surface.beginUpdate()
        defer { surface.endUpdate() }
        apply(plan, to: surface)
    }

    /// One component of an update, resolved and checked.
    struct PlannedComponent {
        var index: Int
        var id: String
        var type: String
        var catalog: A2UICatalog
        var properties: JSONObject
        var envelope: JSONObject
        var references: [A2UIChildReference]
    }

    private func planComponents(_ items: [JSONValue], on surface: A2UISurfaceModel, config: A2UIValidationConfig?) throws -> [PlannedComponent] {
        let surfaceId = surface.id
        func located(_ error: A2UIError, _ index: Int) -> A2UIError {
            error.prefixingPath("/components/\(index)").with(surfaceId: surfaceId)
        }

        if config != nil {
            var seen = Set<String>()
            for (index, item) in items.enumerated() {
                let id = item["id"].stringValue
                if !seen.insert(id).inserted {
                    throw A2UIError(.integrity, "Duplicate component ID '\(id)' in one update.", surfaceId: surfaceId, path: "/components/\(index)/id")
                }
            }
        }

        var plan: [PlannedComponent] = []
        for (index, item) in items.enumerated() {
            let object = item.objectValue
            let id = object["id"]?.string ?? ""
            let type = object["component"]?.string ?? ""
            if config != nil, !A2UIIdentifier.isValid(id) {
                throw A2UIError(
                    .validation, "Component id '\(id)' must be a valid UAX #31 identifier.", surfaceId: surfaceId,
                    path: "/components/\(index)/id",
                    details: [A2UIErrorDetail(path: "/components/\(index)/id", code: "invalid_value", message: "Component id '\(id)' is not an identifier.")]
                )
            }
            // Which catalog: `@catalogId`, or a legacy bare `catalogId` the
            // default catalog's schema does not claim as a property.
            var named = object["@catalogId"]
            var routedByBare = false
            if named == nil, let bare = object["catalogId"] {
                let claims = surface.defaultCatalog.map { validator($0).claimedEnvelopeKeys(type).contains("catalogId") } ?? false
                if !claims {
                    named = bare
                    routedByBare = true
                }
            }
            if let named, named.string == nil {
                throw A2UIError(.validation, "@catalogId must be a string.", surfaceId: surfaceId, path: "/components/\(index)/@catalogId")
            }
            let catalog: A2UICatalog
            do {
                catalog = try surface.resolveCatalog(named?.string, subject: "Component '\(id)'")
            } catch let error as A2UIError {
                throw located(error, index)
            }
            let validator = self.validator(catalog)
            var claimed = validator.claimedEnvelopeKeys(type)
            if routedByBare {
                claimed.remove("catalogId")
            } else if object["@catalogId"] == nil, object["catalogId"] != nil {
                // The default catalog claimed it, so it stays a property.
                claimed.insert("catalogId")
            }
            let split: (envelope: JSONObject, properties: JSONObject)
            do {
                split = try A2UIEnvelope.split(object, claimed: claimed)
            } catch let error as A2UIError {
                throw located(error, index)
            }
            if let bad = A2UIEnvelope.badExtensionKey(split.envelope["@metadata"]) {
                throw located(A2UIError(
                    .validation, "Extension key '\(bad)' on component '\(id)' must be a valid UAX #31 identifier.",
                    path: "/@metadata/extensions/" + A2UIPointer.escape(bad)
                ), index)
            }
            var envelope = split.envelope
            envelope["@catalogId"] = nil

            if let config {
                let violations = validator.componentViolations(object, split: split, config: config)
                if !violations.isEmpty { throw located(A2UIPayloadValidator.error(violations, component: object), index) }
                try checkBindingPaths(.object(object), index: index, surfaceId: surfaceId)
            }
            try checkCalls(in: .object(split.properties), base: "/components/\(index)", component: catalog, surface: surface, config: config)
            for key in ["@accessibility", "@checks"] {
                if let value = envelope[key] {
                    try checkCalls(in: value, base: "/components/\(index)/\(key)", component: catalog, surface: surface, config: config)
                }
            }
            plan.append(PlannedComponent(
                index: index, id: id, type: type, catalog: catalog, properties: split.properties, envelope: envelope,
                references: validator.childReferences(object)
            ))
        }

        let newIds = plan.filter { surface.components.get($0.id) == nil }.count
        if surface.components.count + newIds > options.limits.maxComponentsPerSurface {
            throw A2UIError(
                .validation, "Too many components: surface '\(surfaceId)' may hold \(options.limits.maxComponentsPerSurface).",
                surfaceId: surfaceId, path: "/components"
            )
        }
        if let config, !plan.isEmpty {
            try A2UITopology(surface: surface, plan: plan, config: config, maxDepth: options.limits.maxDepth).validate()
        }
        return plan
    }

    private func checkBindingPaths(_ value: JSONValue, index: Int, surfaceId: String) throws {
        for (path, pointer) in A2UIDirectives.bindingPaths(in: value, path: "/components/\(index)") where !A2UIDirectives.isValidPathSyntax(pointer) {
            throw A2UIError(
                .validation, "Invalid path syntax: '\(pointer)' has a '~' that is not '~0' or '~1'.", surfaceId: surfaceId, path: path
            )
        }
        if case .object(let object) = value {
            for (key, child) in object.entries {
                if case .object(let template) = child, let path = template["path"]?.string, template["componentId"] != nil,
                   !A2UIDirectives.isValidPathSyntax(path) {
                    throw A2UIError(.validation, "Invalid path syntax: '\(path)'.", surfaceId: surfaceId, path: "/components/\(index)/\(key)/path")
                }
            }
        }
    }

    /// Every nested call resolves to a catalog — without a config too, since
    /// a call whose catalog cannot resolve could never run — and with one is
    /// checked against the catalog it resolves to.
    func checkCalls(in value: JSONValue, base: String, component: A2UICatalog, surface: A2UISurfaceModel, config: A2UIValidationConfig?) throws {
        for (path, call) in A2UIDirectives.calls(in: value, path: base) {
            let name = call["@call"]?.string ?? ""
            func invalid(_ text: String, at suffix: String = "") -> A2UIError {
                A2UIError(.validation, text, surfaceId: surface.id, path: path + suffix,
                          details: [A2UIErrorDetail(path: path + suffix, code: "invalid_value", message: text)])
            }
            if call["catalogId"] != nil, call["catalogId"]?.string == nil {
                throw invalid("A function call's catalogId must be a string.", at: "/catalogId")
            }
            if name.hasPrefix("@") {
                guard name == "@index" else { throw invalid("Unknown system function '\(name)'.", at: "/@call") }
                if call["catalogId"] != nil { throw invalid("The system function '@index' belongs to no catalog and takes no catalogId.") }
                continue
            }
            if config != nil {
                guard A2UIIdentifier.isValid(name) else { throw invalid("Function name '\(name)' must be a valid UAX #31 identifier.", at: "/@call") }
                for key in call["args"]?.object?.keys ?? [] where !A2UIIdentifier.isValid(key) {
                    throw invalid("Argument name '\(key)' of function '\(name)' must be a valid UAX #31 identifier.", at: "/args")
                }
            }
            let catalog: A2UICatalog
            do {
                catalog = try surface.resolveCatalog(call["catalogId"]?.string, subject: "Function call '\(name)'")
            } catch let error as A2UIError {
                var located = error
                located.path = path
                throw located.with(surfaceId: surface.id)
            }
            guard let config else { continue }
            let violations = validator(catalog).functionCallViolations(call, config: config, rendererCall: true)
            if let first = violations.first {
                throw A2UIError(
                    .validation, first.message, surfaceId: surface.id, path: path + first.path,
                    details: violations.map { A2UIErrorDetail(path: path + $0.path, code: $0.code, message: $0.message) }
                )
            }
        }
    }

    private func apply(_ plan: [PlannedComponent], to surface: A2UISurfaceModel) {
        for item in plan {
            if let existing = surface.components.get(item.id), existing.type == item.type, existing.catalogId == item.catalog.id {
                let old = existing.childReferences
                existing.update(properties: item.properties, envelope: item.envelope, childReferences: item.references)
                surface.components.updated(existing, oldReferences: old)
            } else {
                surface.components.replace(A2UIComponentModel(
                    id: item.id, type: item.type, catalogId: item.catalog.id, properties: item.properties,
                    envelope: item.envelope, childReferences: item.references
                ))
            }
        }
    }

    // MARK: updateDataModel, deleteSurface

    private func updateDataModel(_ body: JSONObject) throws {
        let id = body["surfaceId"]?.string ?? ""
        guard let surface = model.getSurface(id) else {
            throw A2UIError(.integrity, "Surface not found for message: \(id)", surfaceId: id)
        }
        let path = body["path"]?.string ?? "/"
        guard path.isEmpty || path.hasPrefix("/"), A2UIDirectives.isValidPathSyntax(path) else {
            throw A2UIError(
                .validation, "Invalid path syntax: the path '\(path)' is not a JSON Pointer.", surfaceId: id, path: "/path",
                details: [A2UIErrorDetail(path: "/path", code: "invalid_value", message: "Invalid path syntax.")]
            )
        }
        let value = body["value"] ?? .null
        do {
            let pointer = try A2UIPointer.parse(path)
            // The surface's running total, not the size of the whole model.
            let total = surface.dataModel.size(afterWriting: value, at: pointer)
            if total > options.limits.maxDataModelChars, total > surface.dataModel.size {
                throw A2UIError(
                    .validation, "The data model of surface '\(id)' would be about \(total) characters, over the limit of \(options.limits.maxDataModelChars).",
                    surfaceId: id, path: "/value"
                )
            }
            surface.beginUpdate()
            defer { surface.endUpdate() }
            try surface.dataModel.set(pointer, value.isNull ? nil : value, text: path)
        } catch let error as A2UIError {
            throw error.with(surfaceId: id)
        }
    }

    private func checkDataModelSize(_ value: JSONValue, surface: String) throws {
        let size = DataModel.approximateSize(value)
        if size > options.limits.maxDataModelChars {
            throw A2UIError(
                .validation, "The data model of surface '\(surface)' would be about \(size) characters, over the limit of \(options.limits.maxDataModelChars).",
                surfaceId: surface, path: "/value"
            )
        }
    }

    private func deleteSurface(_ body: JSONObject) throws {
        let id = body["surfaceId"]?.string ?? ""
        // Deleting a surface that is not there leaves things as they are.
        if model.getSurface(id) != nil { tearDown(id) }
    }

    // MARK: RPC

    /// An agent's `callRendererFunction`: answered with one
    /// `rendererFunctionResponse`, whatever happens.
    func handleCallRendererFunction(_ body: JSONObject) {
        let callId = body["functionCallId"]?.string ?? ""
        let response = rendererFunctionResponse(body)
        var message: JSONObject = ["functionCallId": .string(callId)]
        switch response {
        case .value(let value): message["value"] = value
        case .error(let code, let text): message["error"] = ["code": .string(code), "message": .string(text)]
        }
        onOutbound.emit(["version": "1.0", "rendererFunctionResponse": .object(message)])
    }

    func rendererFunctionResponse(_ body: JSONObject) -> A2UIRpcHandler.Result {
        let invalid = A2UIRpcCode.invalidFunctionCall
        let call = body["callFunction"]?.object ?? JSONObject()
        let name = call["@call"]?.string ?? ""
        let catalogId = call["catalogId"]?.string ?? ""
        var surface: A2UISurfaceModel?
        if let surfaceId = body["surfaceId"]?.string {
            guard let found = model.getSurface(surfaceId) else {
                return .error(code: invalid, message: "No active surface '\(surfaceId)' to evaluate the call in.")
            }
            surface = found
        }
        let compatible = catalogs.filter { $0.isCompatible(with: A2UIVersion.v1) }
        guard let catalog = surface?.availableCatalogs[catalogId] ?? compatible.first(where: { $0.id == catalogId }) else {
            if let other = catalogs.first(where: { $0.id == catalogId }) {
                return .error(
                    code: invalid,
                    message: "Catalog '\(catalogId)' protocol version \(other.protocolVersion ?? "v0.9") does not match message protocol version 1.0."
                )
            }
            return .error(code: invalid, message: "Catalog not found: \(catalogId).")
        }
        guard !name.hasPrefix("@") else {
            return .error(code: invalid, message: "The system function '\(name)' cannot be called by agent.")
        }
        guard let definition = catalog.functions[name], catalog.implements(name) else {
            return .error(code: invalid, message: "Function not found: \(name) is not registered in catalog '\(catalogId)'.")
        }
        if definition.allowedCallers == .rendererOnly {
            return .error(code: invalid, message: "Function '\(name)' cannot be called by agent (allowedCallers is rendererOnly).")
        }
        if definition.requiresUserActivation, !activation {
            return .error(code: invalid, message: "Function '\(name)' requires user activation, and the call has none.")
        }
        // Calls nested in the arguments are checked before anything runs.
        if A2UIDepth.exceeds(call["args"] ?? .null, limit: options.limits.maxDepth) {
            return .error(code: A2UIRpcCode.executionError, message: "The call's arguments nest deeper than \(options.limits.maxDepth) levels.")
        }
        // So are the calls inside a template a template function interpolates,
        // which resolve in that function's catalog: a boundary error there
        // wins over any other error the template would meet first.
        var boundary: [(String, A2UICatalog?)] = []
        func templateCalls(_ object: JSONObject, in owner: A2UICatalog?) {
            guard let owner, owner.implementations[object["@call"]?.string ?? ""]?.isTemplate == true,
                  case .string(let text)? = object["args"]?["value"], text.contains("${"),
                  let parts = try? A2UITemplate.parse(text) else { return }
            func visit(_ expression: A2UIExpression) {
                guard case .call(let name, let arguments) = expression else { return }
                if !name.hasPrefix("@") { boundary.append((name, owner)) }
                for argument in arguments { visit(argument.value) }
            }
            for case .expression(let expression) in parts { visit(expression) }
        }
        templateCalls(call, in: catalog)
        for (_, nested) in A2UIDirectives.calls(in: call["args"] ?? .null, path: "") {
            let nestedName = nested["@call"]?.string ?? ""
            if nestedName.hasPrefix("@") { continue }
            let nestedCatalog = nested["catalogId"]?.string.flatMap { id in surface?.availableCatalogs[id] ?? compatible.first { $0.id == id } }
                ?? surface?.defaultCatalog
            boundary.append((nestedName, nestedCatalog))
            templateCalls(nested, in: nestedCatalog)
        }
        for (nestedName, nestedCatalog) in boundary {
            guard let nestedDefinition = nestedCatalog?.functions[nestedName] else { continue }
            if nestedDefinition.allowedCallers == .rendererOnly {
                return .error(code: invalid, message: "Function '\(nestedName)' cannot be called by agent (allowedCallers is rendererOnly).")
            }
            if nestedDefinition.requiresUserActivation, !activation {
                return .error(code: invalid, message: "Function '\(nestedName)' requires user activation, and the call has none.")
            }
        }
        let evaluator = A2UIEvaluator(surface: surface, dataModel: surface == nil ? DataModel() : nil, kind: .agentCall, userActivated: activation)
        evaluator.now = now
        evaluator.openURL = openURL
        evaluator.rootCatalogs = Dictionary(compatible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let outcome = evaluator.invoke(
            name, in: catalog, arguments: .wire(call["args"]?.object ?? JSONObject()), scope: .root, fromTemplate: false
        )
        if let error = evaluator.errors.first {
            if error.code == invalid { return .error(code: invalid, message: error.message) }
            return .error(code: A2UIRpcCode.executionError, message: error.message)
        }
        switch outcome {
        case .value(let value): return .value(value ?? .null)
        case .pending: return .error(code: A2UIRpcCode.executionError, message: "An argument of the function call could not be resolved.")
        case .failed: return .error(code: A2UIRpcCode.executionError, message: "An argument of the function call could not be resolved.")
        }
    }

    func handleAgentFunctionResponse(_ body: JSONObject) {
        rpc.handleAgentFunctionResponse(body)
    }

    // MARK: errors

    /// Sends `error` to the agent as a renderer-to-agent `error` message, and
    /// gives it back to throw.
    @discardableResult
    func report(_ error: A2UIError) -> A2UIError {
        onOutbound.emit(Self.errorMessage(error))
        return error
    }

    /// The outbound `error` envelope for `error` (renderer_to_agent.json).
    public static func errorMessage(_ error: A2UIError) -> JSONValue {
        var body = JSONObject()
        let code = error.wireCode
        body["code"] = .string(code)
        if ["VALIDATION_FAILED", "UNALLOWED_PARENT", "UNALLOWED_CHILD"].contains(code) {
            body["surfaceId"] = .string(error.surfaceId ?? "")
            body["path"] = .string(error.path.map { $0.isEmpty ? "/" : $0 } ?? "/")
        } else if let functionCallId = error.functionCallId {
            body["functionCallId"] = .string(functionCallId)
        } else {
            body["surfaceId"] = .string(error.surfaceId ?? "")
            if let path = error.path, !path.isEmpty { body["path"] = .string(path) }
        }
        body["message"] = .string(error.message)
        return ["version": "1.0", "error": .object(body)]
    }

    // MARK: what the transport sends back

    /// `a2uiRendererCapabilities` for v1.0.
    public func rendererCapabilities(includeInlineCatalogs: Bool = false) -> JSONValue {
        let compatible = catalogs.filter { $0.isCompatible(with: A2UIVersion.v1) }
        var body: JSONObject = ["supportedCatalogIds": .array(compatible.map { .string($0.id) })]
        if includeInlineCatalogs {
            body["inlineCatalogs"] = .array(compatible.map(Self.inlineCatalog))
        }
        return ["1.0": .object(body)]
    }

    /// A catalog as an inline catalog document, with both unions that
    /// `catalog_definition.json` requires; an empty one is `{"not": {}}`.
    static func inlineCatalog(_ catalog: A2UICatalog) -> JSONValue {
        var document = catalog.document.objectValue
        var defs = document["$defs"]?.object ?? JSONObject()
        if defs["anyComponent"] == nil {
            defs["anyComponent"] = catalog.componentNames.isEmpty ? ["not": [:]] : [
                "oneOf": .array(catalog.componentNames.map { ["$ref": .string("#/components/" + $0)] }),
                "discriminator": ["propertyName": "component"],
            ]
        }
        if defs["anyFunction"] == nil {
            defs["anyFunction"] = catalog.functionNames.isEmpty ? ["not": [:]] : [
                "oneOf": .array(catalog.functionNames.map { ["$ref": .string("#/functions/" + $0)] }),
            ]
        }
        document["$defs"] = .object(defs)
        return .object(document)
    }

    /// `a2uiRendererDataModel`: the data model of every surface created with
    /// `sendDataModel`, or nil when there is none.
    public func rendererDataModel(version: String = A2UIVersion.v1) -> JSONValue? {
        // Every surface here is a v1.0 surface; a request for another version
        // finds none.
        guard A2UIVersion.isSupported(version) else { return nil }
        var surfaces = JSONObject()
        for surface in model.all where surface.sendDataModel {
            surfaces[surface.id] = surface.dataModel.root
        }
        guard !surfaces.isEmpty else { return nil }
        return ["version": "1.0", "surfaces": .object(surfaces)]
    }

    /// The messages that recreate surface `id` as it is now, applied to a
    /// processor that does not have it: one `createSurface` with its
    /// components and data model inline, and, only when the data model's root
    /// is not an object, an `updateDataModel` after it. Deterministic: keys
    /// and components keep the order they arrived in.
    public func snapshot(_ id: String) -> [JSONValue]? {
        guard let surface = model.getSurface(id) else { return nil }
        var body = JSONObject()
        body["surfaceId"] = .string(id)
        if let catalog = surface.defaultCatalog { body["catalogId"] = .string(catalog.id) }
        if surface.sendDataModel { body["sendDataModel"] = true }
        if let metadata = surface.metadata { body["metadata"] = metadata }
        let root = surface.dataModel.root
        if case .object(let data) = root, !data.isEmpty { body["dataModel"] = root }
        let components = surface.components.all.map { JSONValue.object($0.json(defaultCatalogId: surface.defaultCatalog?.id)) }
        if !components.isEmpty { body["components"] = .array(components) }
        var messages: [JSONValue] = [["version": "1.0", "createSurface": .object(body)]]
        if root.object == nil {
            messages.append(["version": "1.0", "updateDataModel": ["surfaceId": .string(id), "path": "/", "value": root]])
        }
        return messages
    }
}
