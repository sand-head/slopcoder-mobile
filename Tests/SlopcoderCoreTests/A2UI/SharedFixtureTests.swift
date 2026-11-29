// The slopcoder-owned shared A2UI fixtures, which the C# core replays too:
// one-shot node trees, plain text, visible labels, `action` envelopes with
// `a2uiRendererDataModel`, snapshots, and errors as code/surfaceId/path.
//
// `Fixtures/a2ui-slopcoder/` is a byte-for-byte copy of
// `tests/fixtures/a2ui-slopcoder/` in the slopcoder repo; re-copy it from
// there rather than editing it here.

import Foundation
import Testing
@testable import SlopcoderCore

enum A2UISharedFixtures {
    static func json(_ name: String) throws -> JSONValue {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/a2ui-slopcoder/" + name, withExtension: nil), "missing \(name)")
        return try #require(JSONValue.parse(try Data(contentsOf: url)), "\(name) is not JSON")
    }

    static func cases(_ name: String) throws -> [JSONValue] {
        let cases = try json(name + ".json").arrayValue
        #expect(!cases.isEmpty, "\(name) has no cases")
        return cases
    }

    static func catalogs() throws -> [A2UICatalog] {
        [A2UIBasicCatalog.catalog, try A2UICatalog.fromJSON(try json("catalogs/tool_catalog.json"))]
    }

    static func processor(_ testCase: JSONValue, clock: Date? = nil) throws -> A2UIMessageProcessor {
        let processor = try A2UIMessageProcessor(catalogs: try catalogs())
        if let clock { processor.now = { clock } }
        for message in testCase["messages"].arrayValue { try processor.processThrowing(message) }
        return processor
    }

    /// Local writes, as a renderer's two-way bindings make them.
    static func write(_ testCase: JSONValue, on processor: A2UIMessageProcessor) throws {
        let surface = try #require(processor.model.getSurface(testCase["surfaceId"].stringValue))
        for write in testCase["writes"].arrayValue { try surface.dataModel.set(write["path"].stringValue, write["value"]) }
    }

    static func problem(_ name: String, _ have: JSONValue, _ want: JSONValue) -> String? {
        have == want ? nil : "\(name):\n  got      \(have.serialized())\n  expected \(want.serialized())"
    }
}

@Suite struct A2UISharedFixtureTests {
    @Test func oneShotTrees() throws {
        let run = SuiteRun("shared one_shot")
        let catalogs = try A2UISharedFixtures.catalogs()
        for testCase in try A2UISharedFixtures.cases("one_shot") {
            run.run(testCase) {
                let result = A2UIOneShot.resolve(testCase["message"], catalogs: catalogs)
                guard let tree = result.tree else { return ["no surface; errors \(result.errors)"] }
                return [A2UISharedFixtures.problem("tree", A2UITreeDescription.describe(tree), testCase["expected"])].compactMap { $0 }
            }
        }
        run.finish()
    }

    @Test func oneShotCacheReturnsTheSameTree() throws {
        let cache = A2UIOneShot.Cache(catalogs: try A2UISharedFixtures.catalogs(), capacity: 2)
        let message = try A2UISharedFixtures.cases("one_shot")[0]["message"]
        let first = cache.resolve(message)
        #expect(cache.resolve(message) == first)
        #expect(first.tree != nil)
    }

    @Test func plainText() throws {
        let run = SuiteRun("shared plain_text")
        for testCase in try A2UISharedFixtures.cases("plain_text") {
            run.run(testCase) {
                let processor = try A2UISharedFixtures.processor(testCase)
                let resolver = try #require(processor.resolver(testCase["surfaceId"].stringValue))
                let tree = resolver.snapshot()
                var problems: [String] = []
                let surface = A2UIPlainText.describe(tree)
                if let problem = A2UISharedFixtures.problem("surface", .string(surface), testCase["expected"]["surface"]) { problems.append(problem) }
                if let id = testCase["subtree"].string {
                    let node = try #require(tree.ordered.first { $0.componentId == id })
                    let text = A2UIPlainText.describe(node, in: tree)
                    if let problem = A2UISharedFixtures.problem("subtree", .string(text), testCase["expected"]["subtree"]) { problems.append(problem) }
                }
                return problems
            }
        }
        run.finish()
    }

    @Test func visibleLabels() throws {
        let run = SuiteRun("shared visible_label")
        for testCase in try A2UISharedFixtures.cases("visible_label") {
            run.run(testCase) {
                let processor = try A2UISharedFixtures.processor(testCase)
                let resolver = try #require(processor.resolver(testCase["surfaceId"].stringValue))
                try A2UISharedFixtures.write(testCase, on: processor)
                let label = A2UIPlainText.visibleLabel(testCase["componentId"].stringValue, in: resolver)
                return [A2UISharedFixtures.problem("label", label.map(JSONValue.string) ?? .null, testCase["expected"])].compactMap { $0 }
            }
        }
        run.finish()
    }

    @Test func actionEnvelopes() throws {
        let run = SuiteRun("shared action_envelopes")
        for testCase in try A2UISharedFixtures.cases("action_envelopes") {
            run.run(testCase) {
                let clock = try #require(A2UIDateTime.parse(testCase["clock"]).map { Date(timeIntervalSince1970: Double($0.epochMilliseconds) / 1000) })
                let processor = try A2UISharedFixtures.processor(testCase, clock: clock)
                var outbound: [JSONValue] = []
                let subscription = processor.onOutbound.subscribe { outbound.append($0) }
                defer { subscription.unsubscribe() }
                let resolver = try #require(processor.resolver(testCase["surfaceId"].stringValue))
                try A2UISharedFixtures.write(testCase, on: processor)
                let pressed = try #require(resolver.snapshot().ordered.first { $0.componentId == testCase["press"].stringValue })
                resolver.invoke(pressed.id, ["action"])
                var problems: [String] = []
                let actions = outbound.filter { $0.has("action") }
                if actions.count != 1 { problems.append("\(actions.count) action messages; outbound \(outbound)") }
                if let problem = A2UISharedFixtures.problem("action", actions.first ?? .null, testCase["expected"]["action"]) { problems.append(problem) }
                let metadata = processor.transportMetadata()?["a2uiRendererDataModel"] ?? .null
                if let problem = A2UISharedFixtures.problem("a2uiRendererDataModel", metadata, testCase["expected"]["a2uiRendererDataModel"]) {
                    problems.append(problem)
                }
                return problems
            }
        }
        run.finish()
    }

    @Test func snapshots() throws {
        let run = SuiteRun("shared snapshot")
        for testCase in try A2UISharedFixtures.cases("snapshot") {
            run.run(testCase) {
                let processor = try A2UISharedFixtures.processor(testCase)
                let snapshot = processor.snapshot(testCase["surfaceId"].stringValue).map(JSONValue.array) ?? .null
                return [A2UISharedFixtures.problem("snapshot", snapshot, testCase["expected"])].compactMap { $0 }
            }
        }
        run.finish()
    }

    @Test func errors() throws {
        let run = SuiteRun("shared errors", skips: [
            "apply_batch_rejects_whole_batch": "all-or-nothing batch apply is server-only, out of the renderer's scope",
        ])
        for testCase in try A2UISharedFixtures.cases("errors") {
            run.run(testCase) {
                let processor = try A2UIMessageProcessor(
                    catalogs: try A2UISharedFixtures.catalogs(), options: A2UIProcessorOptions(validation: .strict)
                )
                // Each message on its own: one refused message does not stop the next.
                var errors: [A2UIError] = []
                for message in testCase["messages"].arrayValue {
                    do { try processor.processThrowing(message) } catch let error as A2UIError { errors.append(error) }
                }
                var problems: [String] = []
                if let problem = A2UISharedFixtures.problem("errors", A2UIErrorList.describe(errors), testCase["expected"]["errors"]) {
                    problems.append(problem)
                }
                let surfaces = JSONValue.array(processor.model.order.map(JSONValue.string))
                if let problem = A2UISharedFixtures.problem("surfaces", surfaces, testCase["expected"]["surfaces"]) { problems.append(problem) }
                return problems
            }
        }
        run.finish()
    }
}
