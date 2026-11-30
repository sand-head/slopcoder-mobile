// The catalog layer (blueprint §A): components and functions, read from a
// v1.0 catalog document.
//
// A catalog is a value. It keeps the document it was read from, so `toJSON`
// gives that document back unchanged, and it may carry function
// implementations beside the declarations; a declaration without one is
// schema-only, and a renderer routes calls to it to the agent.

import Foundation

public enum A2UIAllowedCallers: String, Hashable, Sendable {
    case rendererOnly, agentOnly, rendererOrAgent
}

public struct A2UIComponentDefinition: Hashable, Sendable {
    public var name: String
    /// The component's JSON Schema, as the catalog wrote it.
    public var schema: JSONValue
    public var allowedParents: [String]?
    public var allowedChildren: [String]?
    /// `ComponentDefinition.metadata` (`{extensions}`), when the catalog has one.
    public var metadata: JSONValue?
}

public struct A2UIFunctionDefinition: Hashable, Sendable {
    public var name: String
    public var schema: JSONValue
    /// `string`, `number`, `boolean`, `array`, `object`, `validationResult`,
    /// `any` or `void`.
    public var returnType: String
    public var allowedCallers: A2UIAllowedCallers
    public var requiresUserActivation: Bool
    public var description: String?

    /// The JSON Schema of `args`, when the function declares one.
    public var argumentsSchema: JSONValue? {
        let args = schema["properties"]["args"]
        return args.isNull ? nil : args
    }
}

/// What a function does on the renderer. `arguments` are already resolved
/// to plain values, coerced where the declaration says `DynamicBoolean`, and
/// checked against the declared schema with its defaults applied.
public struct A2UIFunctionImplementation: Sendable {
    public typealias Body = @Sendable (_ arguments: JSONObject, _ context: inout A2UIFunctionContext) throws -> JSONValue

    let body: Body?
    /// `formatString`'s kind: the evaluator interpolates `args.value` in the
    /// call's own data context, resolving template calls in the call's catalog.
    let isTemplate: Bool

    public init(_ body: @escaping Body) {
        self.body = body
        isTemplate = false
    }

    private init(template: Void) {
        body = nil
        isTemplate = true
    }

    /// The template interpolation `formatString` performs.
    public static let template = A2UIFunctionImplementation(template: ())
}

/// What an implementation may ask of where it runs, and the writes it asks
/// for: an effect function sets data through `write`, and the evaluator
/// applies the writes once it returns.
public struct A2UIFunctionContext: Sendable {
    public var surfaceId: String?
    public var userActivated: Bool
    /// The 0-based index of the innermost list template item, if any.
    public var index: Int?
    /// The data scope, as an absolute pointer.
    public var dataPath: String
    public var now: @Sendable () -> Date
    public var openURL: (@Sendable (URL) -> Bool)?
    public private(set) var writes: [(path: String, value: JSONValue?)] = []

    public init(
        surfaceId: String? = nil, userActivated: Bool = false, index: Int? = nil, dataPath: String = "/",
        now: @escaping @Sendable () -> Date = { Date() }, openURL: (@Sendable (URL) -> Bool)? = nil
    ) {
        self.surfaceId = surfaceId
        self.userActivated = userActivated
        self.index = index
        self.dataPath = dataPath
        self.now = now
        self.openURL = openURL
    }

    /// Asks for `value` (nil deletes) at `path`, relative to the data scope.
    public mutating func write(_ path: String, _ value: JSONValue?) {
        writes.append((A2UIPath.resolve(path, in: dataPath), value))
    }
}

public struct A2UICatalog: Sendable {
    public let id: String
    /// As the document declares it; nil for an unversioned (pre-1.0) document.
    public let protocolVersion: String?
    public let components: [String: A2UIComponentDefinition]
    public let componentNames: [String]
    public let functions: [String: A2UIFunctionDefinition]
    public let functionNames: [String]
    public let instructions: String?
    /// The document, with `catalogId` and `protocolVersion` as loaded.
    public let document: JSONValue
    public var implementations: [String: A2UIFunctionImplementation]

    /// Whether this catalog can serve a surface of `surfaceVersion`.
    public func isCompatible(with surfaceVersion: String) -> Bool {
        A2UIVersion.isCatalogCompatible(protocolVersion, surface: surfaceVersion)
    }

    public func toJSON() -> JSONValue { document }

    public func implements(_ function: String) -> Bool { implementations[function] != nil }

    public func adding(_ implementations: [String: A2UIFunctionImplementation]) -> A2UICatalog {
        var copy = self
        copy.implementations.merge(implementations) { _, new in new }
        return copy
    }

    /// The same catalog under another id: for a stand-in, or for a renderer
    /// that names the bundled catalog differently.
    public func renamed(_ newId: String) -> A2UICatalog {
        var document = self.document.objectValue
        document["catalogId"] = .string(newId)
        guard var copy = try? A2UICatalog.build(.object(document), id: newId, protocolVersion: protocolVersion, strict: false) else {
            return self
        }
        copy.implementations = implementations
        return copy
    }

    // MARK: loading

    /// Reads a catalog document. `catalogId` and `protocolVersion` override
    /// what the document says. Throws `.catalog` for a document that is not a
    /// catalog, or a v1.0 one that breaks the catalog rules.
    public static func fromJSON(_ json: JSONValue, catalogId: String? = nil, protocolVersion: String? = nil) throws -> A2UICatalog {
        guard case .object(var object) = json else {
            throw A2UIError(.catalog, "A catalog document must be a JSON object.")
        }
        guard let id = catalogId ?? object["catalogId"]?.string, !id.isEmpty else {
            throw A2UIError(.catalog, "catalog_id must be provided or exist in catalog schema.")
        }
        if catalogId != nil { object["catalogId"] = .string(id) }
        let version = protocolVersion ?? object["protocolVersion"]?.string
        return try build(.object(object), id: id, protocolVersion: version ?? "v0.9", strict: true)
    }

    public static func fromJSON(_ text: String, catalogId: String? = nil, protocolVersion: String? = nil) throws -> A2UICatalog {
        guard let json = JSONValue.parse(text) else { throw A2UIError(.catalog, "The catalog document is not valid JSON.") }
        return try fromJSON(json, catalogId: catalogId, protocolVersion: protocolVersion)
    }

    static func build(_ json: JSONValue, id: String, protocolVersion: String?, strict: Bool) throws -> A2UICatalog {
        let object = json.objectValue
        let v1 = A2UIVersion.isCatalogCompatible(protocolVersion, surface: A2UIVersion.v1)

        let componentDocs = object["components"]?.object ?? JSONObject()
        let functionDocs = object["functions"]?.object ?? JSONObject()
        let listedComponents = unionMembers(object["$defs"]?["anyComponent"], prefix: "#/components/")
        let listedFunctions = unionMembers(object["$defs"]?["anyFunction"], prefix: "#/functions/")

        if strict, v1 {
            try checkReferences(json)
            for (name, schema) in componentDocs.entries {
                guard name != "Surface" else {
                    throw A2UIError(.catalog, "A catalog cannot define a component named 'Surface'; the name is reserved.")
                }
                guard A2UIIdentifier.isValid(name) else {
                    throw A2UIError(.catalog, "Invalid UAX #31 component identifier '\(name)'.")
                }
                for property in declaredPropertyNames(schema) where !A2UIIdentifier.isValid(property) {
                    throw A2UIError(.catalog, "Invalid UAX #31 property identifier '\(property)' in component '\(name)'.")
                }
                if let extensions = schema["metadata"]["extensions"].object {
                    for key in extensions.keys where !A2UIIdentifier.isValid(key) {
                        throw A2UIError(.validation, "Extension key '\(key)' on component '\(name)' must be a valid UAX #31 identifier.")
                    }
                }
            }
            for (name, schema) in functionDocs.entries {
                guard !name.hasPrefix("@") else {
                    throw A2UIError(.catalog, "Function name '\(name)' is reserved: '@' names are protocol system functions.")
                }
                guard A2UIIdentifier.isValid(name) else {
                    throw A2UIError(.catalog, "Invalid UAX #31 function identifier '\(name)'.")
                }
                let arguments = (schema["properties"]["args"]["properties"].object?.keys ?? [])
                    + (schema["parameters"].object?.keys ?? [])
                for argument in arguments where !A2UIIdentifier.isValid(argument) {
                    throw A2UIError(.catalog, "Invalid UAX #31 argument identifier '\(argument)' in function '\(name)'.")
                }
                let callers = schema["allowedCallers"].string ?? "rendererOnly"
                guard A2UIAllowedCallers(rawValue: callers) != nil else {
                    throw A2UIError(.catalog, "Function '\(name)' has an unknown allowedCallers value '\(callers)'.")
                }
                if schema["requiresUserActivation"] == .bool(true), callers != "rendererOnly" {
                    throw A2UIError(
                        .catalog,
                        "Function '\(name)' sets requiresUserActivation, so its allowedCallers must be rendererOnly, not \(callers)."
                    )
                }
            }
        }

        var components: [String: A2UIComponentDefinition] = [:]
        var componentNames: [String] = []
        for (name, schema) in componentDocs.entries where listedComponents?.contains(name) ?? true {
            components[name] = A2UIComponentDefinition(
                name: name, schema: schema,
                allowedParents: schema["allowedParents"].array?.compactMap(\.string),
                allowedChildren: schema["allowedChildren"].array?.compactMap(\.string),
                metadata: schema.has("metadata") ? schema["metadata"] : nil
            )
            componentNames.append(name)
        }
        var functions: [String: A2UIFunctionDefinition] = [:]
        var functionNames: [String] = []
        for (name, schema) in functionDocs.entries where listedFunctions?.contains(name) ?? true {
            functions[name] = A2UIFunctionDefinition(
                name: name, schema: schema,
                returnType: schema["returnType"].string ?? "any",
                allowedCallers: A2UIAllowedCallers(rawValue: schema["allowedCallers"].string ?? "") ?? .rendererOnly,
                requiresUserActivation: schema["requiresUserActivation"] == .bool(true),
                description: schema["description"].string
            )
            functionNames.append(name)
        }
        return A2UICatalog(
            id: id, protocolVersion: protocolVersion, components: components, componentNames: componentNames,
            functions: functions, functionNames: functionNames, instructions: object["instructions"]?.string,
            document: json, implementations: [:]
        )
    }

    /// The entries a `$defs` union lists, or nil when there is no union (all
    /// entries count). `{"not": {}}` is an empty union.
    private static func unionMembers(_ union: JSONValue?, prefix: String) -> Set<String>? {
        guard let union, !union.isNull else { return nil }
        let members = union["oneOf"].array ?? union["anyOf"].array
        guard let members else { return union["not"].object != nil ? [] : nil }
        return Set(members.compactMap { member -> String? in
            guard let ref = member["$ref"].string, ref.hasPrefix(prefix) else { return nil }
            return String(ref.dropFirst(prefix.count))
        })
    }

    /// The property names a component schema declares, through `allOf`.
    static func declaredPropertyNames(_ schema: JSONValue) -> [String] {
        var names = schema["properties"].object?.keys ?? []
        for part in schema["allOf"].arrayValue { names += declaredPropertyNames(part) }
        return names
    }

    /// External references are limited to `common_types.json` (relative, or
    /// by its absolute `$id`), and are never fetched.
    private static func checkReferences(_ json: JSONValue) throws {
        var stack: [JSONValue] = [json]
        while let value = stack.popLast() {
            switch value {
            case .object(let object):
                if let ref = object["$ref"]?.string, !isAllowedReference(ref) {
                    throw A2UIError(.catalog, "Unsupported external $ref '\(ref)': a catalog may reference only itself and common_types.json.")
                }
                stack.append(contentsOf: object.values)
            case .array(let array):
                stack.append(contentsOf: array)
            default:
                break
            }
        }
    }

    private static func isAllowedReference(_ ref: String) -> Bool {
        if ref.hasPrefix("#") { return true }
        for base in ["common_types.json#/$defs/", "https://a2ui.org/specification/v1_0/common_types.json#/$defs/"] where ref.hasPrefix(base) {
            let name = String(ref.dropFirst(base.count))
            return A2UISchemas.commonTypes["$defs"].has(name)
        }
        return false
    }
}

/// Protocol version strings and their compatibility, by SemVer major and
/// minor: `1.0`, `v1.0` and `1.0.3` agree; `0.9` and `1.0` do not.
public enum A2UIVersion {
    public static let v1 = "1.0"

    static func parts(_ version: String) -> (Int, Int)? {
        var text = version
        if text.hasPrefix("v") { text.removeFirst() }
        let numbers = text.split(separator: ".").map { Int($0) }
        guard numbers.count >= 2, let major = numbers[0], let minor = numbers[1] else { return nil }
        return (major, minor)
    }

    public static func isCatalogCompatible(_ catalogVersion: String?, surface: String) -> Bool {
        guard let surfaceParts = parts(surface) else { return false }
        guard let catalogVersion, let catalogParts = parts(catalogVersion) else {
            // An unversioned catalog is pre-1.0 and fails closed for 1.0.
            return surfaceParts.0 < 1
        }
        return catalogParts == surfaceParts
    }

    public static func isSupported(_ version: String) -> Bool {
        parts(version).map { $0 == (1, 0) } ?? false
    }
}

extension A2UICatalog {
    /// The catalog document with every `common_types.json` definition it
    /// uses copied into its own `$defs` and every reference rewritten to a
    /// local one, so the document validates on its own: what an agent or a
    /// tool with no registry needs. The catalog placeholder `catalog.json`
    /// inside the common types becomes this document.
    public func selfContainedSchema() -> JSONValue {
        var document = self.document.objectValue
        var defs = document["$defs"]?.object ?? JSONObject()
        if defs["anyComponent"] == nil {
            defs["anyComponent"] = componentNames.isEmpty ? ["not": [:]] : [
                "oneOf": .array(componentNames.map { ["$ref": .string("#/components/" + $0)] }),
                "discriminator": ["propertyName": "component"],
            ]
        }
        if defs["anyFunction"] == nil {
            defs["anyFunction"] = functionNames.isEmpty ? ["not": [:]] : ["oneOf": .array(functionNames.map { ["$ref": .string("#/functions/" + $0)] })]
        }
        let common = A2UISchemas.commonTypes["$defs"].objectValue
        var pending: [String] = []
        var copied = Set<String>()

        func localise(_ value: JSONValue, fromCommon: Bool) -> JSONValue {
            switch value {
            case .object(let object):
                var out = JSONObject()
                for (key, child) in object.entries {
                    if key == "$ref", let ref = child.string {
                        out[key] = .string(rewrite(ref, fromCommon: fromCommon))
                    } else {
                        out[key] = localise(child, fromCommon: fromCommon)
                    }
                }
                return .object(out)
            case .array(let items):
                return .array(items.map { localise($0, fromCommon: fromCommon) })
            default:
                return value
            }
        }

        func rewrite(_ ref: String, fromCommon: Bool) -> String {
            for base in ["common_types.json#/$defs/", "https://a2ui.org/specification/v1_0/common_types.json#/$defs/"] where ref.hasPrefix(base) {
                let name = String(ref.dropFirst(base.count))
                if !copied.contains(name) { pending.append(name) }
                return "#/$defs/" + name
            }
            if ref.hasPrefix("catalog.json#") { return String(ref.dropFirst("catalog.json".count)) }
            if fromCommon, ref.hasPrefix("#/$defs/") {
                let name = String(ref.dropFirst("#/$defs/".count).prefix { $0 != "/" })
                if !copied.contains(name) { pending.append(name) }
            }
            if !fromCommon, ref.hasPrefix("#/$defs/") {
                // A catalog's `#/$defs/ChildList` that it does not define names
                // the common type.
                let name = String(ref.dropFirst("#/$defs/".count).prefix { $0 != "/" })
                if defs[name] == nil, common[name] != nil, !copied.contains(name) { pending.append(name) }
            }
            return ref
        }

        for key in ["components", "functions"] {
            if let value = document[key] { document[key] = localise(value, fromCommon: false) }
        }
        defs = localise(.object(defs), fromCommon: false).objectValue
        while let name = pending.popLast() {
            guard !copied.contains(name) else { continue }
            copied.insert(name)
            if let definition = common[name], defs[name] == nil {
                defs[name] = localise(definition, fromCommon: true)
            }
        }
        document["$defs"] = .object(defs)
        return .object(document)
    }
}
