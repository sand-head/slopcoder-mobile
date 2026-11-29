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
