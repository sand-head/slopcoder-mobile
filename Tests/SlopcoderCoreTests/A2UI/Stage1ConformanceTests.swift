// The A2UI v1.0 conformance suites for the catalog, schema, validation,
// data model and message processing layers, one runner per upstream action.
//
// Out of scope by rule, and counted as skipped with the reason: cases for
// protocol versions other than 1.0 (this core speaks 1.0 only), and the
// schema-generation actions (`common_types_schema`, `agent_to_renderer_schema`,
// `validation_schema`), since this core reads the published schemas rather
// than generating them from models.

import Foundation
import Testing
@testable import SlopcoderCore

private let outOfVersion = "protocol version other than 1.0 is out of scope"

@Suite struct A2UIBundledDocumentTests {
    /// The schemas and basic catalog the core embeds are the vendored files,
    /// byte for byte.
    @Test func embeddedDocumentsAreTheVendoredFiles() throws {
        for (name, path) in A2UIBundledDocuments.paths {
            let vendored = try String(contentsOf: A2UIFixtures.url(path), encoding: .utf8)
            #expect(A2UIBundledDocuments.text(name) == vendored, "\(path) differs from its embedded copy")
            #expect(JSONValue.parse(vendored) != nil)
        }
    }
}

// MARK: - data model

@Suite struct A2UIDataModelConformanceTests {
    @Test func dataModel() throws {
        let run = SuiteRun("data_model")
        for testCase in try A2UIFixtures.suite("data_model") {
            // The data model is the same in every protocol version; the
            // suite's cases are tagged v0.9 but describe it for all of them.
            run.run(testCase) { try Self.dataModelCase(testCase) }
        }
        run.finish()
    }

    static func dataModelCase(_ testCase: JSONValue) throws -> [String] {
        var problems = A2UIHarness.assertKnownKeys(testCase, ["action", "catalog", "initial", "watch", "steps"], "case")
        let model = DataModel(testCase["initial"].isNull ? .object(JSONObject()) : testCase["initial"])
        var notified: [String] = []
        var subscriptions: [A2UISubscription] = []
        for path in testCase["watch"].arrayValue.compactMap(\.string) {
            subscriptions.append(try model.subscribe(path) { _ in notified.append(path) })
        }
        for (index, step) in testCase["steps"].arrayValue.enumerated() {
            problems += A2UIHarness.assertKnownKeys(
                step, ["op", "path", "value", "expect", "expect_absent", "expect_type", "expect_error", "expect_notified", "expect_values"], "step"
            )
            notified.removeAll()
            let path = step["path"].stringValue
            var result: JSONValue?
            var thrown: Error?
            do {
                switch step["op"].stringValue {
                case "get": result = try model.get(path)
                case "set": try model.set(path, step["value"])
                case "delete": try model.delete(path)
                case "dispose": model.dispose()
                case "mutate_input": break // Values are copied on write; nothing the caller holds can reach in.
                default: problems.append("step \(index): unknown op \(step["op"].stringValue)")
                }
            } catch {
                thrown = error
            }
            if step.has("expect_error") {
                problems += A2UIHarness.errorProblems(thrown, outbound: [], expected: step["expect_error"]).map { "step \(index): \($0)" }
                continue
            }
            if let thrown { problems.append("step \(index): unexpected error \(thrown)") }
            if step.has("expect"), (result ?? .null) != step["expect"] {
                problems.append("step \(index): got \(result?.serialized() ?? "nothing"), expected \(step["expect"].serialized())")
            }
            if step["expect_absent"] == .bool(true), result != nil {
                problems.append("step \(index): expected nothing at \(path), got \(result!.serialized())")
            }
            if let type = step["expect_type"].string {
                let actual: String
                switch result {
                case .object?: actual = "object"
                case .array?: actual = "list"
                default: actual = result.map { SchemaValidator.typeName($0) } ?? "absent"
                }
                if actual != type { problems.append("step \(index): type \(actual), expected \(type)") }
            }
            if step.has("expect_notified") {
                let expected = step["expect_notified"].arrayValue.compactMap(\.string).sorted()
                if notified.sorted() != expected { problems.append("step \(index): notified \(notified.sorted()), expected \(expected)") }
            }
            for (watched, value) in step["expect_values"].objectValue.entries {
                let current = try model.get(watched)
                if (current ?? .null) != value {
                    problems.append("step \(index): value at \(watched) is \(current?.serialized() ?? "nothing"), expected \(value.serialized())")
                }
            }
        }
        _ = subscriptions
        return problems
    }
}

// MARK: - validate and process_messages

enum MessageRunners {
    static let validateCaseKeys: Set<String> = [
        "action", "catalog", "catalogPaths", "catalogs", "expect", "expectError", "messages", "payload", "protocolVersion", "steps", "strictMode",
    ]
    static let processCaseKeys = validateCaseKeys.union(["validationConfig"])

    static func config(_ flags: JSONValue) -> A2UIValidationConfig {
        A2UIValidationConfig(
            allowOrphanComponents: flags["allowOrphanComponents"].boolValue,
            allowDanglingReferences: flags["allowDanglingReferences"].boolValue,
            allowMissingRoot: flags["allowMissingRoot"].boolValue,
            allowUnknownElements: flags["allowUnknownElements"].boolValue
        )
    }

    static func stepMessages(_ step: JSONValue) -> JSONValue {
        if !step["messages"].isNull { return step["messages"] }
        if !step["payload"].isNull { return step["payload"] }
        if !step["message"].isNull { return [step["message"]] }
        return .null
    }

    /// Runs a case as `validate` (strict unless `strictMode: false`) or as
    /// `process_messages` (the case's config, else strict with `strictMode`,
    /// else none).
    static func run(_ testCase: JSONValue, validate: Bool) throws -> [String] {
        var problems = A2UIHarness.assertKnownKeys(testCase, validate ? validateCaseKeys : processCaseKeys, "case")
        let addedPaths = testCase["steps"].arrayValue.flatMap { $0["addCatalogPaths"].arrayValue.compactMap(\.string) }
        let added = try addedPaths.map { try A2UICatalog.fromJSON(try A2UIFixtures.json($0)) }
        let catalogs = try A2UIHarness.catalogs(for: testCase, stepAdded: Set(added.map(\.id)))
        let config: A2UIValidationConfig?
        if validate {
            config = testCase["strictMode"] == .bool(false) ? .relaxed : .strict
        } else if testCase.has("validationConfig") {
            config = Self.config(testCase["validationConfig"])
        } else {
            config = testCase["strictMode"] == .bool(true) ? .strict : nil
        }
        let processor = try A2UIMessageProcessor(catalogs: catalogs, options: A2UIProcessorOptions(validation: config))
        var outbound: [JSONValue] = []
        processor.onOutbound.subscribe { outbound.append($0) }

        let steps = testCase.has("steps") ? testCase["steps"].arrayValue : [testCase]
        for (index, step) in steps.enumerated() {
            if testCase.has("steps") {
                problems += A2UIHarness.assertKnownKeys(
                    step, ["messages", "payload", "message", "expect", "expectError", "expect_error", "addCatalogPaths", "validationConfig"], "step"
                )
            }
            let last = index == steps.count - 1
            let expectError = !step["expectError"].isNull ? step["expectError"]
                : !step["expect_error"].isNull ? step["expect_error"] : (last ? testCase["expectError"] : .null)
            let expected = !step["expect"].isNull ? step["expect"] : (last ? testCase["expect"] : .null)
            let override: A2UIValidationConfig?? = step.has("validationConfig") ? .some(Self.config(step["validationConfig"])) : nil
            outbound.removeAll()
            var thrown: Error?
            do {
                for path in step["addCatalogPaths"].arrayValue.compactMap(\.string) {
                    try processor.addCatalog(try A2UICatalog.fromJSON(try A2UIFixtures.json(path)))
                }
                let messages = stepMessages(step)
                if !messages.isNull { try processor.processThrowing(messages, validation: override) }
            } catch {
                thrown = error
            }
            if !expectError.isNull {
                // A payload that processed may still fail to resolve: the
                // first error resolution reports counts, as a validation error.
                if thrown == nil {
                    for surface in processor.model.all {
                        if let first = processor.resolver(surface.id)?.errors.first {
                            thrown = A2UIError(.validation, first.message, code: first.code, surfaceId: first.surfaceId, path: first.path)
                            break
                        }
                    }
                }
                problems += A2UIHarness.errorProblems(thrown, outbound: outbound, expected: expectError).map { "step \(index): \($0)" }
                continue
            }
            if let thrown {
                problems.append("step \(index): unexpected error \(thrown)")
                continue
            }
            if !expected.isNull { problems += A2UIHarness.surfaceProblems(processor, expected).map { "step \(index): \($0)" } }
        }
        return problems
    }

    static func capabilities(_ testCase: JSONValue) throws -> [String] {
        var problems = A2UIHarness.assertKnownKeys(testCase, ["action", "args", "catalog", "catalogs", "expect", "protocolVersion"], "case")
        problems += A2UIHarness.assertKnownKeys(testCase["args"], ["version", "versions", "includeInlineCatalogs", "componentEnvelopeRef"], "args")
        let processor = try A2UIMessageProcessor(catalogs: try A2UIHarness.catalogs(for: testCase))
        let capabilities = processor.rendererCapabilities(includeInlineCatalogs: testCase["args"]["includeInlineCatalogs"].boolValue)
        func sorted(_ value: JSONValue) -> JSONValue {
            var object = value.objectValue
            for (version, body) in object.entries {
                var inner = body.objectValue
                if let ids = inner["supportedCatalogIds"]?.array {
                    inner["supportedCatalogIds"] = .array(ids.sorted { $0.stringValue < $1.stringValue })
                }
                object[version] = .object(inner)
            }
            return .object(object)
        }
        if sorted(capabilities) != sorted(testCase["expect"]) {
            problems.append("capabilities \(capabilities.serialized()), expected \(testCase["expect"].serialized())")
        }
        return problems
    }

    static func dataModelRequest(_ testCase: JSONValue) throws -> [String] {
        var problems = A2UIHarness.assertKnownKeys(
            testCase, ["action", "args", "catalogPaths", "catalogs", "expect", "messages", "protocolVersion", "steps"], "case"
        )
        let processor = try A2UIMessageProcessor(catalogs: try A2UIHarness.catalogs(for: testCase))
        let batches = testCase.has("steps") ? testCase["steps"].arrayValue.map(stepMessages) : [testCase["messages"]]
        for batch in batches { try processor.processThrowing(batch) }
        let model = processor.rendererDataModel(version: testCase["args"]["version"].string ?? A2UIVersion.v1) ?? .null
        if model != testCase["expect"] { problems.append("data model \(model.serialized()), expected \(testCase["expect"].serialized())") }
        return problems
    }

    /// Runs any case of a message-processing suite by its action.
    static func dispatch(_ testCase: JSONValue, run: SuiteRun, needsV09: Set<String> = []) {
        let name = testCase["name"].stringValue
        let action = testCase["action"].stringValue
        let version = A2UIHarness.version(testCase)
        if let version, !A2UIHarness.isV1(version) {
            if run.skipReason(name) == nil { run.skip(name, outOfVersion) }
            return
        }
        if needsV09.contains(name) {
            run.skip(name, "sends v0.9 messages, and v0.9 is out of scope")
            return
        }
        run.run(testCase) {
            switch action {
            case "validate": return try MessageRunners.run(testCase, validate: true)
            case "process_messages": return try MessageRunners.run(testCase, validate: false)
            case "get_renderer_capabilities": return try MessageRunners.capabilities(testCase)
            case "get_renderer_data_model": return try MessageRunners.dataModelRequest(testCase)
            default: return ["Unknown action '\(action)'"]
            }
        }
    }
}

@Suite struct A2UIMessageConformanceTests {
    @Test func validatorV1() throws {
        let run = SuiteRun("validator_v1_0")
        for testCase in try A2UIFixtures.suite("validator_v1_0") { MessageRunners.dispatch(testCase, run: run) }
        run.finish()
    }

    @Test func dataModelPointers() throws {
        let run = SuiteRun("data_model_pointers")
        for testCase in try A2UIFixtures.suite("data_model_pointers") { MessageRunners.dispatch(testCase, run: run) }
        run.finish()
    }

    @Test func dataDeletion() throws {
        let run = SuiteRun("data_deletion")
        for testCase in try A2UIFixtures.suite("data_deletion") { MessageRunners.dispatch(testCase, run: run) }
        run.finish()
    }

    @Test func reservedKeys() throws {
        let run = SuiteRun("reserved_keys")
        for testCase in try A2UIFixtures.suite("reserved_keys") { MessageRunners.dispatch(testCase, run: run) }
        run.finish()
    }

    @Test func compositionConstraints() throws {
        let run = SuiteRun("composition_constraints")
        for testCase in try A2UIFixtures.suite("composition_constraints") { MessageRunners.dispatch(testCase, run: run) }
        run.finish()
    }

    @Test func messageProcessorV1() throws {
        let run = SuiteRun("message_processor_v1_0")
        let v09 = [
            "test_v10_get_renderer_data_model_filters_by_surface_protocol_version",
        ]
        for testCase in try A2UIFixtures.suite("message_processor_v1_0") { MessageRunners.dispatch(testCase, run: run, needsV09: Set(v09)) }
        run.finish()
    }

    @Test func addCatalog() throws {
        let run = SuiteRun("add_catalog")
        for testCase in try A2UIFixtures.suite("add_catalog") { MessageRunners.dispatch(testCase, run: run) }
        run.finish()
    }

    @Test func errorResponses() throws {
        let run = SuiteRun("error_responses")
        for testCase in try A2UIFixtures.suite("error_responses") { MessageRunners.dispatch(testCase, run: run) }
        run.finish()
    }

    @Test func multiCatalog() throws {
        let run = SuiteRun("multi_catalog")
        for testCase in try A2UIFixtures.suite("multi_catalog") {
            if testCase["action"] == "select_catalog" {
                run.run(testCase) { try Self.selectCatalog(testCase) }
            } else {
                MessageRunners.dispatch(testCase, run: run)
            }
        }
        run.finish()
    }

    static func selectCatalog(_ testCase: JSONValue) throws -> [String] {
        var problems = A2UIHarness.assertKnownKeys(testCase, ["action", "catalog", "args", "expectSelected", "expectError"], "case")
        problems += A2UIHarness.assertKnownKeys(testCase["args"], ["surface", "components", "functionCall", "catalogs"], "args")
        let args = testCase["args"]
        let declared = args["catalogs"].objectValue
        func catalog(_ id: String) throws -> A2UICatalog {
            let version = declared[id]?["protocolVersion"].string ?? A2UIVersion.v1
            return try A2UICatalog.fromJSON(["catalogId": .string(id), "protocolVersion": .string(version)])
        }
        var selected: String?
        var thrown: Error?
        do {
            let supported = try args["surface"]["supportedCatalogIds"].arrayValue.compactMap(\.string).map(catalog)
            let surface = A2UISurfaceModel(
                id: args["surface"]["id"].stringValue,
                defaultCatalog: try args["surface"]["defaultCatalogId"].string.map(catalog),
                availableCatalogs: supported.filter { $0.isCompatible(with: A2UIVersion.v1) },
                incompatibleCatalogs: Dictionary(uniqueKeysWithValues: supported.filter { !$0.isCompatible(with: A2UIVersion.v1) }
                    .map { ($0.id, $0.protocolVersion ?? "v0.9") })
            )
            // A surface may only declare catalogs it can mix.
            for item in supported { _ = try surface.resolveCatalog(item.id) }
            for (_, component) in args["components"].objectValue.entries {
                selected = try surface.resolveCatalog(component["catalogId"].string).id
            }
            if args.has("functionCall") {
                selected = try surface.resolveCatalog(args["functionCall"]["catalogId"].string).id
            }
        } catch {
            thrown = error
        }
        if testCase.has("expectError") {
            return problems + A2UIHarness.errorProblems(thrown, outbound: [], expected: testCase["expectError"])
        }
        if let thrown { return problems + ["unexpected error \(thrown)"] }
        if selected != testCase["expectSelected"].string {
            problems.append("selected \(selected ?? "nothing"), expected \(testCase["expectSelected"].stringValue)")
        }
        return problems
    }
}

// MARK: - catalogs and common types

@Suite struct A2UICatalogConformanceTests {
    @Test func catalog() throws {
        let run = SuiteRun("catalog")
        for testCase in try A2UIFixtures.suite("catalog") {
            let name = testCase["name"].stringValue
            let action = testCase["action"].stringValue
            if let version = A2UIHarness.version(testCase), !A2UIHarness.isV1(version) {
                run.skip(name, outOfVersion)
                continue
            }
            switch action {
            case "from_json": run.run(testCase) { try Self.fromJSON(testCase) }
            case "round_trip": run.run(testCase) { try Self.roundTrip(testCase) }
            case "to_json": run.run(testCase) { try Self.toJSON(testCase) }
            case "validation_schema": run.skip(name, "schema generation (validationSchema goldens) is out of scope")
            case "derive": run.skip(name, "Catalog.derive is agent-side catalog composition, not part of this core")
            default: run.run(testCase) { ["Unknown action '\(action)'"] }
            }
        }
        run.finish()
    }

    static func source(_ testCase: JSONValue) throws -> JSONValue {
        if let path = testCase["catalogPath"].string { return try A2UIFixtures.json(path) }
        return testCase["catalog"]
    }

    static func fromJSON(_ testCase: JSONValue) throws -> [String] {
        var problems = A2UIHarness.assertKnownKeys(
            testCase, ["action", "catalog", "catalogPath", "catalogId", "protocolVersion", "expect", "expectError"], "case"
        )
        let expect = testCase["expect"]
        problems += A2UIHarness.assertKnownKeys(expect, [
            "catalogId", "protocolVersion", "components", "functions", "selfContained", "matchesBuiltinCatalog",
            "validComponents", "invalidComponents", "componentMetadata",
        ], "expect")
        let loaded: A2UICatalog
        do {
            loaded = try A2UICatalog.fromJSON(
                try source(testCase), catalogId: testCase["catalogId"].string, protocolVersion: testCase["protocolVersion"].string
            )
        } catch {
            if testCase.has("expectError") { return problems + A2UIHarness.errorProblems(error, outbound: [], expected: testCase["expectError"]) }
            return problems + ["unexpected error \(error)"]
        }
        if testCase.has("expectError") { return problems + ["expected an error, the catalog loaded"] }
        if let id = expect["catalogId"].string, id != loaded.id { problems.append("catalogId \(loaded.id)") }
        if let version = expect["protocolVersion"].string, version != loaded.protocolVersion { problems.append("protocolVersion \(loaded.protocolVersion ?? "nil")") }
        switch expect["components"] {
        case .array(let names):
            if Set(names.compactMap(\.string)) != Set(loaded.componentNames) { problems.append("components \(loaded.componentNames)") }
        case .object(let map):
            if Set(map.keys) != Set(loaded.componentNames) { problems.append("components \(loaded.componentNames)") }
            for (name, schema) in map.entries where loaded.components[name]?.schema != schema {
                problems.append("component \(name) schema \(loaded.components[name]?.schema.serialized() ?? "absent")")
            }
        default: break
        }
        switch expect["functions"] {
        case .array(let names):
            if Set(names.compactMap(\.string)) != Set(loaded.functionNames) { problems.append("functions \(loaded.functionNames)") }
        case .object(let map):
            if Set(map.keys) != Set(loaded.functionNames) { problems.append("functions \(loaded.functionNames)") }
            for (name, want) in map.entries {
                guard let function = loaded.functions[name] else { continue }
                let have: JSONObject = [
                    "returnType": .string(function.returnType), "allowedCallers": .string(function.allowedCallers.rawValue),
                    "requiresUserActivation": .bool(function.requiresUserActivation),
                ]
                for (key, value) in want.objectValue.entries where have[key] != nil && have[key] != value {
                    problems.append("function \(name).\(key) is \(have[key]!.serialized())")
                }
            }
        default: break
        }
        if expect["selfContained"] == .bool(true) { problems += selfContainedProblems(loaded.selfContainedSchema()) }
        if expect["matchesBuiltinCatalog"] == .bool(true) {
            let builtin = A2UIHarness.basic
            if builtin.id != loaded.id || builtin.componentNames != loaded.componentNames || builtin.functionNames != loaded.functionNames
                || builtin.protocolVersion != loaded.protocolVersion {
                problems.append("the loaded catalog differs from the built-in basic catalog")
            }
            for name in builtin.functionNames where builtin.functions[name] != loaded.functions[name] {
                problems.append("function \(name) differs from the built-in")
            }
        }
        let validator = A2UIPayloadValidator(catalog: loaded)
        for component in expect["validComponents"].arrayValue {
            do { try validator.validateComponent(component.objectValue) } catch {
                problems.append("valid component \(component.serialized()) was refused: \(error)")
            }
        }
        for component in expect["invalidComponents"].arrayValue {
            if (try? validator.validateComponent(component.objectValue)) != nil {
                problems.append("invalid component \(component.serialized()) was accepted")
            }
        }
        for (name, metadata) in expect["componentMetadata"].objectValue.entries {
            let have = loaded.components[name]?.metadata ?? .null
            if have != metadata { problems.append("component \(name) metadata \(have.serialized())") }
        }
        return problems
    }

    static func selfContainedProblems(_ schema: JSONValue) -> [String] {
        var problems: [String] = []
        var refs: [String] = []
        var stack = [schema]
        while let value = stack.popLast() {
            switch value {
            case .object(let object):
                if let ref = object["$ref"]?.string { refs.append(ref) }
                stack.append(contentsOf: object.values)
            case .array(let items): stack.append(contentsOf: items)
            default: break
            }
        }
        if refs.isEmpty { problems.append("the schema has no references at all") }
        for ref in refs {
            guard ref.hasPrefix("#") else {
                problems.append("reference '\(ref)' leaves the document")
                continue
            }
            var target = schema
            for token in ref.dropFirst().split(separator: "/") {
                let key = token.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
                guard target.has(key) else {
                    problems.append("reference '\(ref)' does not resolve")
                    break
                }
                target = target[key]
            }
        }
        return problems
    }

    static func roundTrip(_ testCase: JSONValue) throws -> [String] {
        let problems = A2UIHarness.assertKnownKeys(testCase, ["action", "catalog", "catalogPath", "protocolVersion"], "case")
        let input = try source(testCase)
        let out = try A2UICatalog.fromJSON(input).toJSON()
        if out != input { return problems + ["toJSON differs from the input"] }
        if try A2UICatalog.fromJSON(out).toJSON() != out { return problems + ["the second round trip differs"] }
        return problems
    }

    static func toJSON(_ testCase: JSONValue) throws -> [String] {
        let problems = A2UIHarness.assertKnownKeys(testCase, ["action", "builtinCatalog", "expectFile", "protocolVersion"], "case")
        let expected = try A2UIFixtures.json(testCase["expectFile"].stringValue)
        return problems + (A2UIHarness.basic.toJSON() == expected ? [] : ["the built-in basic catalog serializes differently from \(testCase["expectFile"].stringValue)"])
    }

    @Test func commonTypes() throws {
        let run = SuiteRun("common_types")
        for testCase in try A2UIFixtures.suite("common_types") {
            let name = testCase["name"].stringValue
            if let version = A2UIHarness.version(testCase), !A2UIHarness.isV1(version) {
                run.skip(name, outOfVersion)
                continue
            }
            switch testCase["action"].stringValue {
            case "common_types_schema": run.skip(name, "schema generation from models is out of scope; the core reads the published schema")
            case "validate_common_type": run.run(testCase) { Self.validateCommonType(testCase) }
            default: run.run(testCase) { ["Unknown action"] }
            }
        }
        run.finish()
    }

    static func validateCommonType(_ testCase: JSONValue) -> [String] {
        var problems = A2UIHarness.assertKnownKeys(testCase, ["action", "protocolVersion", "definition", "steps"], "case")
        let validator = A2UISchemas.envelopeValidator()
        let definition = testCase["definition"].stringValue
        for (index, step) in testCase["steps"].arrayValue.enumerated() {
            problems += A2UIHarness.assertKnownKeys(step, ["value", "expectError"], "step")
            let violations = validator.validate(step["value"], document: "common_types.json", pointer: "/$defs/\(definition)")
            if step.has("expectError") {
                if violations.isEmpty { problems.append("step \(index): \(step["value"].serialized()) was accepted") }
            } else if !violations.isEmpty {
                problems.append("step \(index): \(step["value"].serialized()) was refused: \(violations.map(\.message))")
            }
        }
        return problems
    }
}
