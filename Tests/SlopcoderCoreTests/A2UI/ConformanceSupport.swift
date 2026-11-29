// Shared plumbing for the A2UI conformance runners, after
// `conformance/conformance_harness_implementation_guide.md` upstream.
//
// The suites live in `Fixtures/a2ui/`, a byte-identical copy of slopcoder's
// `tests/fixtures/a2ui/` (google/A2UI at the commit `UPSTREAM.json` names,
// YAML converted to JSON). Paths the suites name resolve against that
// directory the way they do against the upstream repository.
//
// Every case is accounted for: it passes, fails, or is skipped with a reason
// — by rule (a protocol version this core does not speak, an action out of
// scope) or by name in a runner's skip list. A skip entry that matches no
// case fails the run, so the lists cannot go stale.

import Foundation
import Testing
@testable import SlopcoderCore

enum A2UIFixtures {
    static func url(_ relative: String) -> URL {
        let name = "Fixtures/a2ui/" + relative
        return Bundle.module.url(forResource: name, withExtension: nil)
            ?? Bundle.module.bundleURL.appendingPathComponent(name)
    }

    static func json(_ relative: String) throws -> JSONValue {
        let data = try Data(contentsOf: url(relative))
        return try #require(JSONValue.parse(data), "\(relative) is not JSON")
    }

    static func suite(_ name: String) throws -> [JSONValue] {
        let cases = try json("conformance/core/\(name).json").arrayValue
        #expect(!cases.isEmpty, "suite \(name) is empty")
        return cases
    }
}

/// One suite's tally.
final class SuiteRun {
    let suite: String
    private(set) var passed = 0
    private(set) var failed = 0
    private(set) var skipped: [(String, String)] = []
    private var namedSkips: [String: String]
    private var usedSkips = Set<String>()

    init(_ suite: String, skips: [String: String] = [:]) {
        self.suite = suite
        namedSkips = skips
    }

    /// The reason a case is skipped by name, if it is.
    func skipReason(_ name: String) -> String? {
        guard let reason = namedSkips[name] else { return nil }
        usedSkips.insert(name)
        return reason
    }

    func skip(_ name: String, _ reason: String) { skipped.append((name, reason)) }

    func run(_ testCase: JSONValue, _ body: () throws -> [String]) {
        let name = testCase["name"].stringValue
        if let reason = skipReason(name) {
            skip(name, reason)
            return
        }
        do {
            let problems = try body()
            if problems.isEmpty {
                passed += 1
            } else {
                failed += 1
                let text = "[\(suite)] \(name):\n  " + problems.joined(separator: "\n  ")
                Issue.record(Comment(rawValue: text))
            }
        } catch {
            failed += 1
            Issue.record("[\(suite)] \(name): threw \(error)")
        }
    }

    /// Prints the tally and fails on stale skip entries.
    func finish() {
        for stale in Set(namedSkips.keys).subtracting(usedSkips).sorted() {
            Issue.record("[\(suite)] skip entry '\(stale)' matches no case")
        }
        let executed = passed + failed
        print("A2UI conformance \(suite): executed \(executed), passed \(passed), failed \(failed), skipped \(skipped.count)")
        let reasons = Dictionary(grouping: skipped, by: \.1).mapValues(\.count)
        for (reason, count) in reasons.sorted(by: { $0.key < $1.key }) {
            print("    skipped \(count): \(reason)")
        }
    }
}

enum A2UIHarness {
    /// The version a case runs under: its own, else its catalog block's.
    static func version(_ testCase: JSONValue) -> String? {
        if let version = testCase["protocolVersion"].string { return version }
        if let version = testCase["catalog"]["protocolVersion"].string { return version }
        for item in testCase["catalogs"].arrayValue {
            if let version = item["protocolVersion"].string ?? item["catalogSchema"]["protocolVersion"].string { return version }
        }
        return nil
    }

    static func isV1(_ version: String?) -> Bool { version.map(A2UIVersion.isSupported) ?? false }

    // MARK: catalogs

    static let basic: A2UICatalog = {
        // The bundled document is the published one, so this is the SDK's
        // own basic catalog as well as the fixture's.
        A2UIBasicCatalog.catalog
    }()

    /// A catalog with the basic catalog's components (and its leaf `$defs`)
    /// under another id — the stand-in the reference harnesses use for an
    /// id a case names without defining.
    static func standIn(_ id: String, version: String, functions: Bool = false) -> A2UICatalog {
        var document = A2UISchemas.basicCatalogDocument.objectValue
        document["catalogId"] = .string(id)
        document["protocolVersion"] = .string(version)
        document["$id"] = nil
        if !functions {
            document["functions"] = nil
            var defs = document["$defs"]?.object ?? JSONObject()
            defs["anyFunction"] = ["not": [:]]
            document["$defs"] = .object(defs)
        }
        let made = (try? A2UICatalog.fromJSON(.object(document))) ?? basic
        return functions ? made.adding(A2UIBasicCatalog.implementations) : made
    }

    static func inlineCatalog(_ spec: JSONValue, id: String, version: String, forbidUnlistedFunctions: Bool, capabilities: Bool) throws -> A2UICatalog {
        let components = spec["components"].object
        let functions = spec["functions"].object
        guard components != nil || functions != nil || spec.has("theme") else {
            if capabilities {
                var document: JSONObject = ["catalogId": .string(id)]
                if let version = spec["protocolVersion"].string { document["protocolVersion"] = .string(version) }
                return try A2UICatalog.fromJSON(.object(document), protocolVersion: version)
            }
            return standIn(id, version: version)
        }
        var document = JSONObject()
        if let schema = spec["$schema"].string { document["$schema"] = .string(schema) }
        if let declared = spec["protocolVersion"].string { document["protocolVersion"] = .string(declared) }
        document["catalogId"] = .string(id)
        if forbidUnlistedFunctions, functions == nil, !spec.has("$defs") { document["$defs"] = ["anyFunction": ["not": [:]]] }
        if let components { document["components"] = .object(components) }
        if let functions { document["functions"] = .object(functions) }
        if spec.has("$defs") { document["$defs"] = spec["$defs"] }
        return try A2UICatalog.fromJSON(.object(document), protocolVersion: version)
    }

    static func isBasicPath(_ path: String) -> Bool { path.contains("basic/v1/") || path.contains("basic/catalog.json") }

    /// Every catalog a case names, plus the stand-ins its messages need, in
    /// the order the reference harnesses build them.
    static func catalogs(for testCase: JSONValue, stepAdded: Set<String> = []) throws -> [A2UICatalog] {
        let version = self.version(testCase) ?? A2UIVersion.v1
        let capabilities = testCase["action"].string == "get_renderer_capabilities"
        var specified: [A2UICatalog] = []
        func add(_ catalog: A2UICatalog) {
            specified.removeAll { $0.id == catalog.id }
            specified.append(catalog)
        }

        if case .object = testCase["catalog"] {
            let spec = testCase["catalog"]
            if spec.has("catalogSchema") {
                let schema = spec["catalogSchema"]
                let id = schema["catalogId"].string ?? spec["catalogId"].string ?? "catalog-\(testCase["name"].stringValue)"
                add(try A2UICatalog.fromJSON(schema, catalogId: id, protocolVersion: version))
            } else if spec.has("components") || spec.has("catalogId") || spec.has("functions") {
                let id = spec["catalogId"].string ?? "catalog-\(testCase["name"].stringValue)"
                add(try inlineCatalog(spec, id: id, version: version, forbidUnlistedFunctions: true, capabilities: capabilities))
            }
        }
        for item in testCase["catalogs"].arrayValue {
            if item.has("catalogSchema") {
                let schema = item["catalogSchema"]
                if let id = schema["catalogId"].string ?? item["catalogId"].string {
                    add(try A2UICatalog.fromJSON(schema, catalogId: id, protocolVersion: item["protocolVersion"].string ?? schema["protocolVersion"].string ?? "v0.9"))
                }
            } else if let id = item["catalogId"].string {
                add(try inlineCatalog(item, id: id, version: item["protocolVersion"].string ?? version, forbidUnlistedFunctions: false, capabilities: capabilities))
            }
        }
        for path in testCase["catalogPaths"].arrayValue.compactMap(\.string) {
            if path.contains("/v0_") {
                // A pre-1.0 catalog: loaded, but no 1.0 surface may use it.
                let document = try A2UIFixtures.json(path)
                add(try A2UICatalog.fromJSON(document, protocolVersion: document["protocolVersion"].string ?? "v0.9"))
                continue
            }
            if isBasicPath(path) {
                if path.contains("basic/v1/") { add(basic) } else {
                    // A pre-1.0 basic catalog: loaded, but no 1.0 surface may use it.
                    let document = try A2UIFixtures.json(path)
                    add(try A2UICatalog.fromJSON(document, protocolVersion: document["protocolVersion"].string ?? "v0.9"))
                }
                continue
            }
            let document = try A2UIFixtures.json(path)
            let id = document["catalogId"].string ?? "test-catalog"
            add(try A2UICatalog.fromJSON(document, catalogId: id, protocolVersion: document["protocolVersion"].string ?? version))
            if id != "test-catalog" { add(try A2UICatalog.fromJSON(document, catalogId: "test-catalog", protocolVersion: version)) }
        }
        if capabilities, !specified.isEmpty { return specified }

        var all = specified
        func ensure(_ catalog: A2UICatalog) {
            if !all.contains(where: { $0.id == catalog.id }) { all.append(catalog) }
        }
        ensure(basic)
        if isV1(version) { ensure(standIn("basic", version: A2UIVersion.v1, functions: true)) }

        let expectsCatalogError = testCase["expectError"]["category"].string == "CatalogError"
        if !expectsCatalogError {
            for id in createSurfaceCatalogIds(testCase) where !stepAdded.contains(id) {
                ensure(standIn(id, version: version))
            }
        }
        return all
    }

    static func messages(of testCase: JSONValue) -> [JSONValue] {
        var found: [JSONValue] = []
        for key in ["messages", "payload"] { found.append(testCase[key]) }
        for step in testCase["steps"].arrayValue {
            found.append(step["messages"])
            found.append(step["payload"])
            found.append(step["message"])
        }
        return found
    }

    static func createSurfaceCatalogIds(_ testCase: JSONValue) -> [String] {
        var ids: [String] = []
        var stack = messages(of: testCase)
        while let item = stack.popLast() {
            switch item {
            case .array(let items): stack.append(contentsOf: items)
            case .object(let object):
                if let messages = object["messages"] { stack.append(messages) }
                if let id = object["createSurface"]?["catalogId"].string, !ids.contains(id) { ids.append(id) }
            default: break
            }
        }
        return ids
    }

    // MARK: errors

    static func category(_ name: String) -> A2UIError.Kind? {
        switch name {
        case "ValidationError": return .validation
        case "IntegrityError": return .integrity
        case "RecursionError": return .recursion
        case "CatalogError": return .catalog
        case "DataError": return .data
        case "ExpressionError": return .expression
        case "ParseError": return .parse
        case "StateError": return .state
        default: return nil
        }
    }

    /// Whether `actual` says what `expected` asks: as a case-insensitive
    /// substring, as a regular expression, or with the rewordings the
    /// reference harnesses reconcile between SDKs.
    static func messageMatches(_ actual: String, _ expected: String) -> Bool {
        let a = actual.lowercased().replacingOccurrences(of: "\"", with: "'")
        let e = expected.lowercased().replacingOccurrences(of: "\"", with: "'")
        if a.contains(e) { return true }
        if actual.range(of: expected, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        return (e.contains("orphan") && (a.contains("orphan") || a.contains("not reachable")))
            || (e.contains("circular") && (a.contains("circular") || a.contains("self-reference")))
    }

    static func normalizedDetailPath(_ path: String) -> String {
        guard path.hasPrefix("/") else { return path }
        return path.dropFirst().replacingOccurrences(of: "/", with: ".")
    }

    static func detailPathMatches(_ actual: String, _ expected: String) -> Bool {
        let a = normalizedDetailPath(actual)
        let e = normalizedDetailPath(expected)
        if a == e { return true }
        let parts = a.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        if parts.count == 3, parts[0] == "components", Int(parts[1]) != nil { return String(parts[2]) == e }
        return false
    }

    /// Problems with how `error` (and the outbound error message it caused)
    /// meets `expected`; empty when it does.
    static func errorProblems(_ error: Error?, outbound: [JSONValue], expected: JSONValue) -> [String] {
        guard let error else { return ["expected an error \(expected.serialized()), got none"] }
        guard let a2ui = error as? A2UIError else { return ["expected an A2UIError, got \(error)"] }
        var problems: [String] = []
        if let text = expected.string {
            if !messageMatches(a2ui.message, text) { problems.append("message '\(a2ui.message)' does not match '\(text)'") }
            return problems
        }
        if let name = expected["category"].string {
            if let kind = category(name) {
                // As the reference harnesses map them: a cycle is reported to
                // an IntegrityError expectation, and an expression error to a
                // ParseError one.
                let alias = (name == "IntegrityError" && a2ui.kind == .recursion) || (name == "ParseError" && a2ui.kind == .expression)
                if !a2ui.is(kind), !alias { problems.append("category \(a2ui.kind), expected \(name): \(a2ui.message)") }
            } else {
                problems.append("unknown category \(name)")
            }
        }
        if let message = expected["message"].string, !message.isEmpty, !messageMatches(a2ui.message, message) {
            problems.append("message '\(a2ui.message)' does not match '\(message)'")
        }
        let rendererError = outbound.last { $0.has("error") }?["error"]
        if let code = expected["code"].string {
            let codes = [a2ui.wireCode] + a2ui.details.map(\.code) + [rendererError?["code"].string ?? ""]
            if !codes.contains(code) { problems.append("code \(a2ui.wireCode), expected \(code)") }
        }
        if let path = expected["path"].string {
            let paths = [a2ui.path ?? "", rendererError?["path"].string ?? ""]
            if !paths.contains(path), !a2ui.details.contains(where: { detailPathMatches($0.path, path) }) {
                problems.append("path \(a2ui.path ?? "nil"), expected \(path)")
            }
        }
        for detail in expected["details"].arrayValue {
            let found = a2ui.details.contains { actual in
                actual.code == detail["code"].stringValue && detailPathMatches(actual.path, detail["path"].stringValue)
                    && (detail["message"].string.map { messageMatches(actual.message, $0) } ?? true)
            }
            if !found {
                problems.append("no detail \(detail.serialized()) in \(a2ui.details.map { "\($0.path) \($0.code)" })")
            }
        }
        for key in ["surfaceId", "functionCallId"] {
            if let value = expected[key].string {
                if rendererError?[key].string != value {
                    problems.append("outbound error \(key) \(rendererError?[key].serialized() ?? "none"), expected \(value)")
                }
            }
        }
        let wanted = expected["rendererError"]
        if case .object = wanted {
            guard let sent = outbound.last(where: { $0.has("error") }) else {
                problems.append("no outbound error message was sent")
                return problems
            }
            if sent["version"] != wanted["version"] { problems.append("outbound version \(sent["version"].serialized())") }
            for key in ["code", "surfaceId", "functionCallId", "path"] {
                if let value = wanted["error"][key].string, sent["error"][key].string != value {
                    problems.append("outbound error.\(key) \(sent["error"][key].serialized()), expected \(value)")
                }
            }
            if let message = wanted["error"]["message"].string, !messageMatches(sent["error"]["message"].stringValue, message) {
                problems.append("outbound message '\(sent["error"]["message"].stringValue)' does not match '\(message)'")
            }
            let validator = SchemaValidator(registry: A2UISchemas.registry)
            let violations = validator.validate(sent, document: "renderer_to_agent.json")
            if !violations.isEmpty { problems.append("outbound error does not validate: \(violations.map(\.message))") }
        }
        return problems
    }

    // MARK: surfaces

    /// A component as the suites show it: the literal it evaluates to, so
    /// `@@path` reads `@path`.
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

    static func surfaceProblems(_ processor: A2UIMessageProcessor, _ expected: JSONValue) -> [String] {
        var problems: [String] = []
        for (id, want) in expected["surfaces"].objectValue.entries {
            let surface = processor.model.getSurface(id)
            if let exists = want["exists"].bool, exists != (surface != nil) {
                problems.append("surface \(id) exists: \(surface != nil), expected \(exists)")
                continue
            }
            guard let surface else {
                if want["exists"].bool != false { problems.append("surface \(id) does not exist") }
                continue
            }
            if let send = want["sendDataModel"].bool, send != surface.sendDataModel {
                problems.append("surface \(id) sendDataModel \(surface.sendDataModel)")
            }
            if want.has("dataModel"), surface.dataModel.root != want["dataModel"] {
                problems.append("surface \(id) data model \(surface.dataModel.root.serialized()), expected \(want["dataModel"].serialized())")
            }
            if want.has("metadata"), (surface.metadata ?? .null) != want["metadata"] {
                problems.append("surface \(id) metadata \(surface.metadata?.serialized() ?? "none")")
            }
            let resolved = instances(processor, id)
            func actual(_ key: String, _ model: A2UIComponentModel?) -> JSONObject {
                var object: JSONObject
                if let node = resolved[key] {
                    object = ["id": .string(node.componentId), "component": .string(node.type ?? "")]
                    for field in node.props { object[field.name] = normalized(field.value, resolved: processor.resolver(id)) }
                    if let metadata = node.metadata { object["@metadata"] = metadata }
                } else if let model {
                    object = displayed(.object(model.json(defaultCatalogId: model.catalogId))).objectValue
                } else {
                    return JSONObject()
                }
                object["@catalogId"] = nil
                return object
            }
            func matches(_ have: JSONValue?, _ want: JSONValue) -> Bool {
                let have = have ?? .null
                if have == want { return true }
                // As the reference harness: a number reads as its decimal text.
                if case .number(let number) = have, case .string(let text) = want { return A2UINumberText.javascript(number) == text }
                return false
            }
            switch want["components"] {
            case .array(let list):
                if list.count != surface.components.count {
                    problems.append("surface \(id) has \(surface.components.count) components, expected \(list.count)")
                }
                for item in list {
                    let componentId = item["id"].stringValue
                    guard surface.components.get(componentId) != nil || resolved[componentId] != nil else {
                        problems.append("surface \(id) lacks component \(componentId)")
                        continue
                    }
                    let have = actual(componentId, surface.components.get(componentId))
                    for (key, value) in item.objectValue.entries where !matches(have[key], value) {
                        problems.append("component \(componentId) is \(JSONValue.object(have).serialized()), expected \(item.serialized())")
                        break
                    }
                }
            case .object(let map):
                for (componentId, item) in map.entries {
                    guard surface.components.get(componentId) != nil || resolved[componentId] != nil else {
                        problems.append("surface \(id) lacks component \(componentId)")
                        continue
                    }
                    let have = actual(componentId, surface.components.get(componentId))
                    for (key, value) in item.objectValue.entries where !matches(have[key], value) {
                        problems.append("component \(componentId).\(key) is \(have[key]?.serialized() ?? "absent"), expected \(value.serialized())")
                    }
                }
            default:
                break
            }
            for field in ["isValid", "validationErrors", "validationResults", "validationResult"] where want.has(field) {
                for (componentId, value) in want[field].objectValue.entries {
                    guard let node = resolved[componentId] else {
                        problems.append("no resolved node \(componentId) for \(field)")
                        continue
                    }
                    let have: JSONValue
                    switch field {
                    case "isValid": have = .bool(node.validation?.isValid ?? true)
                    case "validationErrors": have = .array((node.validation?.errors ?? []).map(JSONValue.string))
                    case "validationResults": have = .array(node.validation?.results ?? [])
                    default: have = node.validation?.first ?? ["valid": true]
                    }
                    if have != value { problems.append("\(componentId).\(field) is \(have.serialized()), expected \(value.serialized())") }
                }
            }
        }
        return problems
    }

    /// The resolved nodes of a surface by the names the suites give them: a
    /// component's id at the root scope, and `<id>_<index>` for an instance
    /// in a list template, after the innermost index.
    static func instances(_ processor: A2UIMessageProcessor, _ surfaceId: String) -> [String: A2UINode] {
        guard let resolver = processor.resolver(surfaceId) else { return [:] }
        let tree = resolver.snapshot()
        var out: [String: A2UINode] = [:]
        for node in tree.nodes.values.sorted(by: { $0.id < $1.id }) {
            let last = node.dataPath.split(separator: "/").last.map(String.init)
            let key = last.flatMap(Int.init).map { "\(node.componentId)_\($0)" } ?? node.componentId
            if out[key] == nil { out[key] = node }
        }
        return out
    }

    /// A resolved value as the suites write one: a binding as its value, a
    /// child as its component id.
    static func normalized(_ value: A2UIValue, resolved resolver: A2UINodeResolver?) -> JSONValue {
        switch value {
        case .literal(let literal): return literal
        case .binding(let binding): return binding.value ?? .null
        case .action: return ["action": true]
        case .child(let id): return resolver?.node(id).map { .string($0.componentId) } ?? .null
        case .children(let ids, _): return .array(ids.map { resolver?.node($0).map { .string($0.componentId) } ?? .null })
        case .list(let items): return .array(items.map { normalized($0, resolved: resolver) })
        case .object(let fields):
            return .object(JSONObject(fields.map { ($0.name, normalized($0.value, resolved: resolver)) }))
        }
    }

    static func assertKnownKeys(_ object: JSONValue, _ allowed: Set<String>, _ place: String) -> [String] {
        let metadata: Set<String> = ["name", "description", "features"]
        return object.objectValue.keys.filter { !allowed.contains($0) && !metadata.contains($0) }.map { "Unknown \(place) key '\($0)'" }
    }
}

extension A2UICatalog {
    static func fromJSONOrEmpty() -> A2UICatalog {
        // swiftlint:disable:next force_try
        try! A2UICatalog.fromJSON(["catalogId": "empty", "protocolVersion": "1.0"])
    }
}
