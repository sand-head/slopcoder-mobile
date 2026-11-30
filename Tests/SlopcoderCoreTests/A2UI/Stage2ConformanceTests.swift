// The A2UI v1.0 conformance suites for expressions and functions, node
// resolution, actions, and the RPC layer with agent-function routing.

import Foundation
import Testing
@testable import SlopcoderCore

private let outOfVersion = "protocol version other than 1.0 is out of scope"

// MARK: - expressions

@Suite struct A2UIExpressionConformanceTests {
    @Test func expressions() throws {
        let run = SuiteRun("expressions")
        for testCase in try A2UIFixtures.suite("expressions") {
            if testCase["action"] == "parse_expression_template" {
                run.run(testCase) { Self.parseCase(testCase) }
            } else {
                Stage2.dispatch(testCase, run: run)
            }
        }
        run.finish()
    }

    static func describe(_ expression: A2UIExpression, argument: Bool) -> JSONValue {
        switch expression {
        case .literal(let value): return value.isNull ? (argument ? "" : .null) : value
        case .path(let path): return ["path": .string(path)]
        case .call(let name, let arguments):
            var args = JSONObject()
            for item in arguments { args[item.name] = describe(item.value, argument: true) }
            return ["call": .string(name), "args": .object(args), "returnType": "any"]
        }
    }

    static func parseCase(_ testCase: JSONValue) -> [String] {
        var problems = A2UIHarness.assertKnownKeys(testCase, ["action", "input", "expect", "expect_error"], "case")
        do {
            let parts = try A2UITemplate.parse(testCase["input"].stringValue)
            if testCase.has("expect_error") { return problems + ["expected an error, parsed \(parts)"] }
            var out: [JSONValue] = []
            for part in parts {
                let value: JSONValue
                switch part {
                case .text(let text): value = .string(text)
                case .expression(let expression): value = describe(expression, argument: false)
                }
                if case .string(let text) = value, case .string(let previous)? = out.last {
                    out[out.count - 1] = .string(previous + text)
                } else {
                    out.append(value)
                }
            }
            out.removeAll { $0 == "" }
            if JSONValue.array(out) != testCase["expect"] { problems.append("parsed \(JSONValue.array(out).serialized())") }
        } catch {
            if !testCase.has("expect_error") { return problems + ["unexpected error \(error)"] }
            problems += A2UIHarness.errorProblems(error, outbound: [], expected: testCase["expect_error"])
        }
        return problems
    }
}

// MARK: - functions

@Suite struct A2UIFunctionConformanceTests {
    @Test func functions() throws {
        let run = SuiteRun("functions")
        for testCase in try A2UIFixtures.suite("functions") {
            if testCase["action"] == "evaluate_function" {
                if let version = A2UIHarness.version(testCase), !A2UIHarness.isV1(version) {
                    run.skip(testCase["name"].stringValue, outOfVersion)
                    continue
                }
                run.run(testCase) { try Self.evaluateCase(testCase) }
            } else {
                Stage2.dispatch(testCase, run: run)
            }
        }
        run.finish()
    }

    /// An unversioned case runs against the v1.0 functions. Where it expects
    /// a boolean from a validation function, which v0.9 returns, the v1.0
    /// `ValidationResult` is compared by its validity.
    static func evaluateCase(_ testCase: JSONValue) throws -> [String] {
        var problems = A2UIHarness.assertKnownKeys(
            testCase, ["action", "protocolVersion", "function", "args", "expect", "expectError", "surface", "catalogPaths", "catalogId", "dataModel"],
            "case"
        )
        let surface: A2UISurfaceModel
        if testCase.has("surface") {
            var catalogs: [A2UICatalog] = []
            for path in testCase["catalogPaths"].arrayValue.compactMap(\.string) {
                if path.contains("basic/v1/") {
                    catalogs.append(A2UIBasicCatalog.catalog)
                } else {
                    let document = try A2UIFixtures.json(path)
                    catalogs.append(try A2UICatalog.fromJSON(document, protocolVersion: document["protocolVersion"].string ?? "v0.9"))
                }
            }
            let available = catalogs.filter { $0.isCompatible(with: A2UIVersion.v1) }
            let defaultCatalog = testCase["surface"]["catalogId"].string.flatMap { id in available.first { $0.id == id } }
            surface = A2UISurfaceModel(id: "s", defaultCatalog: defaultCatalog, availableCatalogs: available)
        } else {
            surface = A2UISurfaceModel(id: "s", defaultCatalog: A2UIBasicCatalog.catalog, availableCatalogs: [A2UIBasicCatalog.catalog])
        }
        if case .object = testCase["dataModel"] { try surface.dataModel.set("/", testCase["dataModel"]) }
        var call: JSONObject = ["@call": testCase["function"], "args": testCase["args"].isNull ? [:] : testCase["args"]]
        if let catalogId = testCase["catalogId"].string { call["catalogId"] = .string(catalogId) }
        // Called directly, a function runs as an action would: with user
        // activation, nothing to wait on.
        let evaluator = A2UIEvaluator(surface: surface, kind: testCase.has("surface") ? .binding : .oneShot, userActivated: !testCase.has("surface"))
        evaluator.checksArguments = testCase.has("surface")
        let outcome = evaluator.evaluate(.object(call), in: .root)
        if testCase.has("expectError") {
            return problems + A2UIHarness.errorProblems(evaluator.errors.first, outbound: [], expected: testCase["expectError"])
        }
        if let error = evaluator.errors.first { return problems + ["unexpected error \(error)"] }
        var actual = outcome.value ?? .null
        if case .bool = testCase["expect"], A2UICoercion.isValidationResult(actual) { actual = actual["valid"] }
        if actual != testCase["expect"] { problems.append("got \(actual.serialized()), expected \(testCase["expect"].serialized())") }
        return problems
    }
}

@Suite struct A2UIValidationConformanceTests {
    @Test func indexFunction() throws {
        let run = SuiteRun("index_function")
        for testCase in try A2UIFixtures.suite("index_function") { Stage2.dispatch(testCase, run: run) }
        run.finish()
    }

    @Test func validationResult() throws {
        let run = SuiteRun("validation_result")
        for testCase in try A2UIFixtures.suite("validation_result") { Stage2.dispatch(testCase, run: run) }
        run.finish()
    }

    @Test func dataContext() throws {
        let run = SuiteRun("data_context")
        for testCase in try A2UIFixtures.suite("data_context") {
            // Path resolution is the same in every version; the cases are
            // tagged v0.9 but hold for 1.0.
            run.run(testCase) {
                var problems = A2UIHarness.assertKnownKeys(testCase, ["action", "catalog", "args", "expect"], "case")
                let resolved = A2UIPath.resolve(testCase["args"]["path"].stringValue, in: testCase["args"]["contextPath"].string ?? "/")
                if .string(resolved) != testCase["expect"] { problems.append("resolved \(resolved)") }
                return problems
            }
        }
        run.finish()
    }
}

/// The runners stage 2 adds for actions other suites share.
enum Stage2 {
    static func dispatch(_ testCase: JSONValue, run: SuiteRun) {
        MessageRunners.dispatch(testCase, run: run)
    }
}

// MARK: - actions

@Suite struct A2UIActionConformanceTests {
    /// The local functions the actions suite names.
    static let localFunctions: [String: A2UIFunctionImplementation] = [
        "incrementCounter": A2UIFunctionImplementation { arguments, context in
            let path = arguments["path"]?.string ?? "/count"
            let step = arguments["step"]?.double ?? 1
            let current = arguments["current"]?.double
            context.write(path, .number((current ?? 0) + step))
            return .null
        },
        "failingAction": A2UIFunctionImplementation { _, _ in
            throw A2UIError(.rpc, "failingAction failed, as it always does.")
        },
    ]

    @Test func actions() throws {
        let v09Binding = "unversioned case binds context with the v0.9 {\"path\"} form, which v1.0 reads as a literal object"
        let run = SuiteRun("actions", skips: [
            "test_action_event_with_data_binding": v09Binding,
            "test_action_event_with_relative_scope": v09Binding,
        ])
        for testCase in try A2UIFixtures.suite("actions") {
            if let version = A2UIHarness.version(testCase), !A2UIHarness.isV1(version) {
                run.skip(testCase["name"].stringValue, outOfVersion)
                continue
            }
            run.run(testCase) { try Self.actionCase(testCase) }
        }
        run.finish()
    }

    static func actionCase(_ testCase: JSONValue) throws -> [String] {
        var problems = A2UIHarness.assertKnownKeys(testCase, [
            "action", "protocolVersion", "actionPayload", "dataModel", "scope", "surfaceId", "sourceComponentId", "userActivation",
            "metadata", "expectDispatched", "expectDataModel", "expectError",
        ], "case")
        var catalog = A2UIBasicCatalog.catalog
        // incrementCounter reads the counter it adds to.
        catalog = catalog.adding(localFunctions)
        let surface = A2UISurfaceModel(id: testCase["surfaceId"].string ?? "s", defaultCatalog: catalog, availableCatalogs: [catalog])
        if case .object = testCase["dataModel"] { try surface.dataModel.set("/", testCase["dataModel"]) }
        var payload = testCase["actionPayload"]
        if case .object(var call) = payload["functionCall"], call["@call"] == "incrementCounter",
           let path = call["args"]?["path"].string {
            var args = call["args"]?.object ?? JSONObject()
            args["current"] = ["@path": .string(path)]
            call["args"] = .object(args)
            payload = ["functionCall": .object(call)]
        }
        var dispatched: [JSONValue] = []
        var errors: [A2UIError] = []
        surface.onAction.subscribe { dispatched.append($0) }
        surface.onError.subscribe { errors.append($0) }
        let path = testCase["scope"].string ?? "/"
        let index = path.split(separator: "/").last.flatMap { Int($0) }
        A2UIActions.run(
            payload, on: surface, sourceComponentId: testCase["sourceComponentId"].string ?? "button",
            scope: A2UIScope(path: path, indices: index.map { [$0] } ?? []),
            userActivated: testCase["userActivation"].bool ?? true,
            metadata: testCase.has("metadata") ? testCase["metadata"] : nil,
            now: { Date(timeIntervalSince1970: 1_780_000_000) }
        )
        if testCase.has("expectError") {
            let expected = testCase["expectError"]
            guard let error = errors.first else { return problems + ["expected an error, none was reported"] }
            if let code = expected["code"].string, error.wireCode != code { problems.append("code \(error.wireCode), expected \(code)") }
            if let surfaceId = expected["surfaceId"].string, error.surfaceId != surfaceId { problems.append("surfaceId \(error.surfaceId ?? "nil")") }
            if let message = expected["message"].string, !A2UIHarness.messageMatches(error.message, message) {
                problems.append("message '\(error.message)' does not match '\(message)'")
            }
            if let name = expected["category"].string, let kind = A2UIHarness.category(name), !error.is(kind) {
                problems.append("category \(error.kind), expected \(name)")
            }
        } else if let error = errors.first {
            problems.append("unexpected error \(error)")
        }
        if testCase.has("expectDispatched") {
            let want = testCase["expectDispatched"]
            if want.isNull {
                if !dispatched.isEmpty { problems.append("dispatched \(dispatched) where nothing should be") }
            } else if let action = dispatched.first {
                for (key, value) in want.objectValue.entries {
                    switch key {
                    case "timestampIso8601":
                        if A2UIDateTime.parse(action["timestamp"].stringValue) == nil { problems.append("timestamp \(action["timestamp"])") }
                    case "context":
                        if action["context"] != value { problems.append("context \(action["context"].serialized())") }
                    default:
                        if action[key] != value { problems.append("\(key) is \(action[key].serialized()), expected \(value.serialized())") }
                    }
                }
            } else {
                problems.append("nothing was dispatched")
            }
        }
        if testCase.has("expectDataModel"), surface.dataModel.root != testCase["expectDataModel"] {
            problems.append("data model \(surface.dataModel.root.serialized())")
        }
        return problems
    }
}
