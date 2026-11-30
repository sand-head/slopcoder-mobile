// A JSON Schema 2020-12 evaluator, for the subset the A2UI v1.0 schemas and
// catalogs use.
//
// Supported: boolean schemas, `$ref` (local pointers, other documents by name
// or `$id`, all resolved in memory — never fetched), `type`, `enum`, `const`,
// `properties`, `patternProperties`, `additionalProperties`, `propertyNames`,
// `required`, `minProperties`/`maxProperties`, `dependentRequired`,
// `dependentSchemas`, `items`, `prefixItems`, `contains` with
// `minContains`/`maxContains`, `minItems`/`maxItems`, `uniqueItems`,
// `minLength`/`maxLength` (in code points), `pattern` (ECMAScript, see
// `Regex.swift`), `minimum`/`maximum` and their exclusive forms,
// `multipleOf`, `allOf`/`anyOf`/`oneOf`/`not`, `if`/`then`/`else`, and
// `unevaluatedProperties`/`unevaluatedItems` with the annotation tracking
// they need. `format` is an annotation, as 2020-12's default vocabulary has
// it. Keywords it does not know — A2UI's `allowedParents`, `returnType`,
// `discriminator` — are ignored, as the spec says unknown keywords are.
//
// The JSON Schema metaschema is never loaded: a `$ref` to it accepts any
// object or boolean, which is all a schema-valued field needs here.

import Foundation

/// One way an instance failed a schema.
public struct SchemaViolation: Hashable, Sendable {
    /// JSON Pointer into the instance.
    public var path: String
    /// `missing_field`, `type_mismatch`, `unknown_field`, `invalid_value`,
    /// `pattern_mismatch`.
    public var code: String
    public var message: String
}

/// Schema documents by name and `$id`.
public struct SchemaRegistry: Sendable {
    private var documents: [String: JSONValue] = [:]

    public init() {}

    public mutating func add(_ document: JSONValue, named name: String) {
        documents[name] = document
        if let id = document["$id"].string { documents[Self.strip(id)] = document }
    }

    public func document(_ name: String) -> JSONValue? {
        if let found = documents[Self.strip(name)] { return found }
        // A relative reference such as `common_types.json` names the document
        // that lives beside the referring one: look it up by file name.
        if let last = name.split(separator: "/").last, let found = documents[String(last)] { return found }
        return nil
    }

    private static func strip(_ uri: String) -> String {
        var text = uri
        if let hash = text.firstIndex(of: "#") { text = String(text[..<hash]) }
        return text
    }
}

public final class SchemaValidator {
    public static let metaschemaURI = "https://json-schema.org/draft/2020-12/schema"

    let registry: SchemaRegistry
    /// Exact `$ref` strings replaced with another target: how one envelope
    /// schema checks components against whichever catalog applies.
    var refOverrides: [String: (document: String, pointer: String)] = [:]
    /// Documents swapped in by name for this validator only.
    var documentOverrides: [String: JSONValue] = [:]

    private var regexCache: [String: A2UIRegex?] = [:]

    public init(registry: SchemaRegistry) {
        self.registry = registry
    }

    /// Every violation of the schema at `pointer` in document `document`.
    public func validate(_ instance: JSONValue, document: String, pointer: String = "") -> [SchemaViolation] {
        guard let schema = resolve(document: document, fragment: pointer) else {
            return [SchemaViolation(path: "", code: "invalid_value", message: "Schema '\(document)#\(pointer)' cannot be resolved.")]
        }
        return evaluate(schema.value, in: schema.document, instance, path: [], depth: 0).errors
    }

    /// Every violation of an inline schema whose relative references resolve
    /// against `document`.
    public func validate(_ instance: JSONValue, schema: JSONValue, in document: String) -> [SchemaViolation] {
        evaluate(schema, in: document, instance, path: [], depth: 0).errors
    }

    // MARK: resolution

    private func lookup(_ name: String) -> JSONValue? {
        documentOverrides[name] ?? registry.document(name)
    }

    func resolve(document: String, fragment: String) -> (document: String, value: JSONValue)? {
        if document == Self.metaschemaURI {
            return (document, ["type": ["object", "boolean"]])
        }
        guard let root = lookup(document) else { return nil }
        // A catalog's `#/$defs/ChildList` (and the like) names a common type
        // when the catalog defines no such leaf of its own.
        if document != "common_types.json", fragment.hasPrefix("/$defs/") {
            let name = String(fragment.dropFirst("/$defs/".count).prefix { $0 != "/" })
            if !root["$defs"].has(name), A2UISchemas.commonTypes["$defs"].has(name) {
                return resolve(document: "common_types.json", fragment: fragment)
            }
        }
        var value = root
        let decoded = fragment.removingPercentEncoding ?? fragment
        for raw in decoded.split(separator: "/", omittingEmptySubsequences: true) {
            let token = raw.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
            switch value {
            case .object(let object):
                guard let next = object[token] else { return nil }
                value = next
            case .array(let array):
                guard let index = Int(token), array.indices.contains(index) else { return nil }
                value = array[index]
            default:
                return nil
            }
        }
        return (document, value)
    }

    private func resolveRef(_ ref: String, from document: String) -> (document: String, value: JSONValue)? {
        if let override = refOverrides[ref] { return resolve(document: override.document, fragment: override.pointer) }
        let parts = ref.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let target = parts[0].isEmpty ? document : parts[0]
        let fragment = parts.count > 1 ? parts[1] : ""
        if target == Self.metaschemaURI || target.hasPrefix("https://json-schema.org/") {
            return (Self.metaschemaURI, ["type": ["object", "boolean"]])
        }
        return resolve(document: target, fragment: fragment)
    }

    // MARK: evaluation

    struct Outcome {
        var errors: [SchemaViolation] = []
        var properties: Set<String> = []
        /// Items evaluated from the front; `Int.max` for all.
        var items = 0
        var valid: Bool { errors.isEmpty }

        mutating func merge(annotations other: Outcome) {
            properties.formUnion(other.properties)
            items = max(items, other.items)
        }
    }

    private func pointer(_ path: [String]) -> String {
        path.isEmpty ? "" : path.map { "/" + A2UIPointer.escape($0) }.joined()
    }

    private func violation(_ path: [String], _ code: String, _ message: String) -> SchemaViolation {
        SchemaViolation(path: pointer(path), code: code, message: message)
    }

    private func name(_ path: [String]) -> String {
        guard let last = path.last else { return "The value" }
        return Int(last) != nil ? "Item \(last) at '\(pointer(path))'" : "Property '\(last)' at '\(pointer(path))'"
    }

    static func typeName(_ value: JSONValue) -> String {
        switch value {
        case .null: return "null"
        case .bool: return "boolean"
        case .number(let number): return number.isFinite && number == number.rounded() ? "integer" : "number"
        case .string: return "string"
        case .array: return "array"
        case .object: return "object"
        }
    }

    private func matchesType(_ value: JSONValue, _ type: String) -> Bool {
        switch (type, value) {
        case ("null", .null), ("boolean", .bool), ("string", .string), ("array", .array), ("object", .object), ("number", .number):
            return true
        case ("integer", .number(let number)):
            return number.isFinite && number == number.rounded()
        default:
            return false
        }
    }

    func evaluate(_ schema: JSONValue, in document: String, _ instance: JSONValue, path: [String], depth: Int) -> Outcome {
        var outcome = Outcome()
        if depth > 256 {
            outcome.errors.append(violation(path, "invalid_value", "The schema nests too deeply to check."))
            return outcome
        }
        switch schema {
        case .bool(true):
            return everything(instance)
        case .bool(false):
            outcome.errors.append(violation(path, "unknown_field", "\(name(path)) is not allowed."))
            return outcome
        case .object(let keywords):
            evaluateKeywords(keywords, in: document, instance, path: path, depth: depth, into: &outcome)
        default:
            return everything(instance)
        }
        return outcome
    }

    private func everything(_ instance: JSONValue) -> Outcome {
        var outcome = Outcome()
        if case .object(let object) = instance { outcome.properties = Set(object.keys) }
        if case .array = instance { outcome.items = Int.max }
        return outcome
    }

    private func evaluateKeywords(
        _ keywords: JSONObject, in document: String, _ instance: JSONValue, path: [String], depth: Int, into outcome: inout Outcome
    ) {
        let next = depth + 1

        if let ref = keywords["$ref"]?.string {
            if let target = resolveRef(ref, from: document) {
                let result = evaluate(target.value, in: target.document, instance, path: path, depth: next)
                outcome.errors += result.errors
                // Kept even on failure: the schema has failed either way, and
                // an `unevaluatedProperties` would only repeat the error.
                outcome.merge(annotations: result)
            } else {
                outcome.errors.append(violation(path, "invalid_value", "The schema reference '\(ref)' cannot be resolved."))
            }
        }

        if let type = keywords["type"] {
            let types = type.array?.compactMap(\.string) ?? type.string.map { [$0] } ?? []
            if !types.isEmpty, !types.contains(where: { matchesType(instance, $0) }) {
                let expected = types.map { ($0.first.map { "aeiou".contains($0) } ?? false ? "an " : "a ") + $0 }
                outcome.errors.append(violation(
                    path, "type_mismatch",
                    "\(path.last ?? "The value") must be \(expected.joined(separator: " or ")), not \(Self.typeName(instance)) (at '\(pointer(path))')."
                ))
                // Nothing further about a value of the wrong type is useful.
                return
            }
        }

        if let options = keywords["enum"]?.array, !options.contains(instance) {
            outcome.errors.append(violation(
                path, "invalid_value",
                "\(name(path)) is \(instance.serialized()), which is not one of \(JSONValue.array(options).serialized())."
            ))
        }
        if let constant = keywords["const"], constant != instance {
            outcome.errors.append(violation(path, "invalid_value", "\(name(path)) is \(instance.serialized()), not \(constant.serialized())."))
        }

        switch instance {
        case .string(let text): checkString(text, keywords, path: path, into: &outcome)
        case .number(let number): checkNumber(number, keywords, path: path, into: &outcome)
        case .object(let object): checkObject(object, keywords, in: document, path: path, depth: next, into: &outcome)
        case .array(let array): checkArray(array, keywords, in: document, path: path, depth: next, into: &outcome)
        default: break
        }

        if let all = keywords["allOf"]?.array {
            for subschema in all {
                let result = evaluate(subschema, in: document, instance, path: path, depth: next)
                outcome.errors += result.errors
                outcome.merge(annotations: result)
            }
        }
        if let any = keywords["anyOf"]?.array {
            var results: [Outcome] = []
            var passed = false
            for subschema in any {
                let result = evaluate(subschema, in: document, instance, path: path, depth: next)
                if result.valid {
                    passed = true
                    outcome.merge(annotations: result)
                }
                results.append(result)
            }
            if !passed {
                outcome.errors += bestFailure(results, instance, path: path)
                for result in results { outcome.merge(annotations: result) }
            }
        }
        if let one = keywords["oneOf"]?.array {
            var results: [Outcome] = []
            var passing: [Outcome] = []
            for subschema in one {
                let result = evaluate(subschema, in: document, instance, path: path, depth: next)
                if result.valid { passing.append(result) }
                results.append(result)
            }
            if passing.count == 1 {
                outcome.merge(annotations: passing[0])
            } else if passing.isEmpty {
                outcome.errors += bestFailure(results, instance, path: path)
                for result in results { outcome.merge(annotations: result) }
            } else {
                outcome.errors.append(violation(path, "invalid_value", "\(name(path)) matches more than one of the shapes allowed there."))
            }
        }
        if let not = keywords["not"] {
            if evaluate(not, in: document, instance, path: path, depth: next).valid {
                outcome.errors.append(violation(path, "invalid_value", "\(name(path)) has a form that is not allowed there."))
            }
        }
        if let condition = keywords["if"] {
            let result = evaluate(condition, in: document, instance, path: path, depth: next)
            if result.valid {
                outcome.merge(annotations: result)
                if let then = keywords["then"] {
                    let branch = evaluate(then, in: document, instance, path: path, depth: next)
                    outcome.errors += branch.errors
                    if branch.valid { outcome.merge(annotations: branch) }
                }
            } else if let otherwise = keywords["else"] {
                let branch = evaluate(otherwise, in: document, instance, path: path, depth: next)
                outcome.errors += branch.errors
                if branch.valid { outcome.merge(annotations: branch) }
            }
        }

        // The unevaluated keywords see everything else's annotations.
        if case .object(let object) = instance, let unevaluated = keywords["unevaluatedProperties"] {
            for (key, value) in object.entries where !outcome.properties.contains(key) {
                let result = evaluate(unevaluated, in: document, value, path: path + [key], depth: next)
                if result.valid {
                    outcome.properties.insert(key)
                } else if unevaluated == .bool(false) {
                    outcome.errors.append(violation(path + [key], "unknown_field", "Unknown property '\(key)' at '\(pointer(path))'."))
                } else {
                    outcome.errors += result.errors
                }
            }
        }
        if case .array(let array) = instance, let unevaluated = keywords["unevaluatedItems"], outcome.items < array.count {
            for index in outcome.items..<array.count {
                let result = evaluate(unevaluated, in: document, array[index], path: path + [String(index)], depth: next)
                outcome.errors += result.errors
            }
            outcome.items = Int.max
        }
    }

    /// The errors to report when no branch of a union matched: the one branch
    /// that recognised the value's shape and failed inside it, if there is
    /// one, else one error at the union itself.
    private func bestFailure(_ results: [Outcome], _ instance: JSONValue, path: [String]) -> [SchemaViolation] {
        let here = pointer(path)
        let deep = results.filter { result in
            result.errors.contains { $0.path.count > here.count } && !result.errors.contains { $0.path == here && $0.code == "type_mismatch" }
        }
        if let best = deep.min(by: { $0.errors.count < $1.errors.count }) { return best.errors }
        let allTypes = results.allSatisfy { result in result.errors.allSatisfy { $0.code == "type_mismatch" && $0.path == here } }
        let unknown = results.flatMap(\.errors).filter { $0.code == "unknown_field" }
        if !allTypes, results.count > 0, results.allSatisfy({ !$0.errors.isEmpty && $0.errors.allSatisfy { $0.code == "unknown_field" } }),
           let first = unknown.first {
            return [first]
        }
        return [violation(
            path, allTypes ? "type_mismatch" : "invalid_value",
            "\(name(path)) (\(Self.typeName(instance))) does not match any of the shapes allowed there."
        )]
    }

    private func checkString(_ text: String, _ keywords: JSONObject, path: [String], into outcome: inout Outcome) {
        let length = text.unicodeScalars.count
        if let minimum = keywords["minLength"]?.int, length < minimum {
            outcome.errors.append(violation(path, "invalid_value", "\(name(path)) is shorter than \(minimum) characters."))
        }
        if let maximum = keywords["maxLength"]?.int, length > maximum {
            outcome.errors.append(violation(path, "invalid_value", "\(name(path)) is longer than \(maximum) characters."))
        }
        if let pattern = keywords["pattern"]?.string, !matches(pattern, text) {
            outcome.errors.append(violation(path, "pattern_mismatch", "\(name(path)) does not match the pattern \(pattern)."))
        }
    }

    func matches(_ pattern: String, _ text: String) -> Bool {
        let regex: A2UIRegex?
        if let cached = regexCache[pattern] {
            regex = cached
        } else {
            regex = try? A2UIRegex(pattern, dialect: .schema)
            regexCache[pattern] = regex
        }
        guard let regex else { return false }
        return (try? regex.test(text)) ?? false
    }

    private func checkNumber(_ number: Double, _ keywords: JSONObject, path: [String], into outcome: inout Outcome) {
        func fail(_ text: String) { outcome.errors.append(violation(path, "invalid_value", "\(name(path)) \(text).")) }
        if let minimum = keywords["minimum"]?.double, number < minimum { fail("is less than \(JSONValue.format(minimum))") }
        if let maximum = keywords["maximum"]?.double, number > maximum { fail("is more than \(JSONValue.format(maximum))") }
        if let minimum = keywords["exclusiveMinimum"]?.double, number <= minimum { fail("must be more than \(JSONValue.format(minimum))") }
        if let maximum = keywords["exclusiveMaximum"]?.double, number >= maximum { fail("must be less than \(JSONValue.format(maximum))") }
        if let divisor = keywords["multipleOf"]?.double, divisor > 0 {
            let quotient = number / divisor
            if !quotient.isFinite || abs(quotient - quotient.rounded()) > 1e-9 { fail("is not a multiple of \(JSONValue.format(divisor))") }
        }
    }

    private func checkObject(
        _ object: JSONObject, _ keywords: JSONObject, in document: String, path: [String], depth: Int, into outcome: inout Outcome
    ) {
        if let required = keywords["required"]?.array {
            for key in required.compactMap(\.string) where object[key] == nil {
                outcome.errors.append(violation(path + [key], "missing_field", "Missing required property '\(key)' at '\(pointer(path))'."))
            }
        }
        if let minimum = keywords["minProperties"]?.int, object.count < minimum {
            outcome.errors.append(violation(path, "invalid_value", "\(name(path)) has fewer than \(minimum) properties."))
        }
        if let maximum = keywords["maxProperties"]?.int, object.count > maximum {
            outcome.errors.append(violation(path, "invalid_value", "\(name(path)) has more than \(maximum) properties."))
        }
        if let dependent = keywords["dependentRequired"]?.object {
            for (key, needs) in dependent.entries where object[key] != nil {
                for need in needs.arrayValue.compactMap(\.string) where object[need] == nil {
                    outcome.errors.append(violation(path + [need], "missing_field", "Property '\(need)' is required when '\(key)' is present."))
                }
            }
        }
        if let dependent = keywords["dependentSchemas"]?.object {
            for (key, subschema) in dependent.entries where object[key] != nil {
                let result = evaluate(subschema, in: document, .object(object), path: path, depth: depth)
                outcome.errors += result.errors
                if result.valid { outcome.merge(annotations: result) }
            }
        }
        if let names = keywords["propertyNames"] {
            for key in object.keys {
                let result = evaluate(names, in: document, .string(key), path: path + [key], depth: depth)
                if !result.valid {
                    outcome.errors.append(violation(path + [key], "invalid_value", "The property name '\(key)' at '\(pointer(path))' is not allowed."))
                }
            }
        }

        var matched = Set<String>()
        if let properties = keywords["properties"]?.object {
            for (key, subschema) in properties.entries {
                guard let value = object[key] else { continue }
                matched.insert(key)
                let result = evaluate(subschema, in: document, value, path: path + [key], depth: depth)
                outcome.errors += result.errors
            }
        }
        if let patterns = keywords["patternProperties"]?.object {
            for (pattern, subschema) in patterns.entries {
                for (key, value) in object.entries where matches(pattern, key) {
                    matched.insert(key)
                    let result = evaluate(subschema, in: document, value, path: path + [key], depth: depth)
                    outcome.errors += result.errors
                }
            }
        }
        if let additional = keywords["additionalProperties"] {
            for (key, value) in object.entries where !matched.contains(key) {
                if additional == .bool(false) {
                    outcome.errors.append(violation(path + [key], "unknown_field", "Unknown property '\(key)' at '\(pointer(path))'."))
                    continue
                }
                let result = evaluate(additional, in: document, value, path: path + [key], depth: depth)
                outcome.errors += result.errors
                matched.insert(key)
            }
        }
        outcome.properties.formUnion(matched)
    }

    private func checkArray(
        _ array: [JSONValue], _ keywords: JSONObject, in document: String, path: [String], depth: Int, into outcome: inout Outcome
    ) {
        if let minimum = keywords["minItems"]?.int, array.count < minimum {
            outcome.errors.append(violation(path, "invalid_value", "\(name(path)) has fewer than \(minimum) items."))
        }
        if let maximum = keywords["maxItems"]?.int, array.count > maximum {
            outcome.errors.append(violation(path, "invalid_value", "\(name(path)) has more than \(maximum) items."))
        }
        if keywords["uniqueItems"] == .bool(true) {
            for i in array.indices {
                for j in array.indices where j > i && array[i] == array[j] {
                    outcome.errors.append(violation(path, "invalid_value", "\(name(path)) repeats an item."))
                }
            }
        }
        var evaluated = 0
        if let prefix = keywords["prefixItems"]?.array {
            for (index, subschema) in prefix.enumerated() where index < array.count {
                outcome.errors += evaluate(subschema, in: document, array[index], path: path + [String(index)], depth: depth).errors
            }
            evaluated = min(prefix.count, array.count)
        }
        if let items = keywords["items"] {
            for index in evaluated..<array.count {
                outcome.errors += evaluate(items, in: document, array[index], path: path + [String(index)], depth: depth).errors
            }
            evaluated = Int.max
        }
        if let contains = keywords["contains"] {
            var count = 0
            for (index, item) in array.enumerated() where evaluate(contains, in: document, item, path: path + [String(index)], depth: depth).valid {
                count += 1
            }
            let minimum = keywords["minContains"]?.int ?? 1
            if count < minimum {
                outcome.errors.append(violation(path, "invalid_value", "\(name(path)) does not contain an item that is required there."))
            }
            if let maximum = keywords["maxContains"]?.int, count > maximum {
                outcome.errors.append(violation(path, "invalid_value", "\(name(path)) contains too many matching items."))
            }
        }
        outcome.items = max(outcome.items, evaluated)
    }

    // MARK: defaults

    /// `instance` with the schema's `default`s filled in where properties are
    /// absent, following `properties`, `allOf` and `$ref`.
    func applyingDefaults(_ instance: JSONValue, schema: JSONValue, in document: String, depth: Int = 0) -> JSONValue {
        guard depth < 64, case .object(let keywords) = schema else { return instance }
        var value = instance
        if let ref = keywords["$ref"]?.string, let target = resolveRef(ref, from: document) {
            value = applyingDefaults(value, schema: target.value, in: target.document, depth: depth + 1)
        }
        for subschema in keywords["allOf"]?.array ?? [] {
            value = applyingDefaults(value, schema: subschema, in: document, depth: depth + 1)
        }
        guard case .object(var object) = value, let properties = keywords["properties"]?.object else { return value }
        for (key, subschema) in properties.entries {
            if let existing = object[key] {
                object[key] = applyingDefaults(existing, schema: subschema, in: document, depth: depth + 1)
            } else if let fallback = defaultValue(subschema, in: document, depth: depth + 1) {
                object[key] = applyingDefaults(fallback, schema: subschema, in: document, depth: depth + 1)
            }
        }
        return .object(object)
    }

    private func defaultValue(_ schema: JSONValue, in document: String, depth: Int) -> JSONValue? {
        guard depth < 64 else { return nil }
        if let value = schema["default"] as JSONValue?, schema.has("default") { return value }
        if let ref = schema["$ref"].string, let target = resolveRef(ref, from: document) {
            return defaultValue(target.value, in: target.document, depth: depth + 1)
        }
        return nil
    }
}
