// What the conformance suites leave to each SDK: the regex engine's own
// semantics and bounds, snapshots, limits, and hostile input.

import Foundation
import Testing
@testable import SlopcoderCore

@Suite struct A2UIRegexTests {
    private func regex(_ pattern: String) throws -> A2UIRegex { try A2UIRegex(pattern, dialect: .dialect) }

    private func rejection(_ pattern: String) -> String? {
        do {
            _ = try regex(pattern)
            return nil
        } catch let error as A2UIError {
            return error.message
        } catch {
            return "\(error)"
        }
    }

    @Test func acceptsTheSpecsExamples() throws {
        #expect(try regex(#"^[a-z]+@[a-z]+\.com$"#).test("ada@example.com"))
        #expect(try regex(#"^(?=.*\d).{8,}$"#).test("password1"))
        #expect(try !regex(#"^(?=.*\d).{8,}$"#).test("password"))
        #expect(try regex(#"\w+\s+\w+"#).test("two words"))
        #expect(try regex(#"^\d{10}$"#).test("1234567890"))
    }

    @Test func rejectsTheSpecsExamplesWithTheirTokens() {
        #expect(rejection("(a+)+$")?.hasPrefix("NESTED_QUANTIFIER") == true)
        #expect(rejection("(a|ab)*c")?.hasPrefix("OVERLAPPING_ALTERNATION") == true)
        #expect(rejection(#"\d+\s*\d+"#)?.hasPrefix("ADJACENT_OVERLAP") == true)
        #expect(rejection(#"(\w)\1"#)?.hasPrefix("UNSUPPORTED_SYNTAX") == true)
        #expect(rejection(String(repeating: "a", count: 257))?.hasPrefix("PATTERN_TOO_LONG") == true)
        for pattern in [#"(?<=a)b"#, #"(?<name>a)"#, #"\p{L}"#, #"\cA"#, #"\01"#, "(?i)a", #"\k<a>"#, "a{2,1}", "[z-a]", "*a", "a**"] {
            #expect(rejection(pattern)?.hasPrefix("UNSUPPORTED_SYNTAX") == true, "accepted \(pattern)")
        }
    }

    @Test func matchesAsECMAScriptDoesInUnicodeMode() throws {
        // `$` does not match before a final newline; `.` stops at line terminators.
        #expect(try !regex("^a$").test("a\n"))
        #expect(try !regex("^.$").test("\n"))
        #expect(try !regex("^.$").test("\u{2028}"))
        #expect(try regex("^.$").test("😀"))
        // \d, \w and \b are ASCII.
        #expect(try !regex(#"^\d$"#).test("٣"))
        #expect(try !regex(#"^\w$"#).test("é"))
        #expect(try !regex(#"\bé"#).test("é"))  // é is not an ASCII word character
        // \s is ECMAScript's set.
        #expect(try regex(#"^\s$"#).test("\u{00A0}"))
        #expect(try regex(#"^\s$"#).test("\u{FEFF}"))
        // Search semantics, escapes, classes, lazy quantifiers, lookahead.
        #expect(try regex("b").test("abc"))
        #expect(try regex(#"^\u{1F600}\x41B$"#).test("😀AB"))
        #expect(try regex(#"^😀$"#).test("😀"))
        #expect(try regex("^[^a-c]+$").test("xyz"))
        #expect(try regex("^a+?b$").test("aaab"))
        #expect(try regex("^(?!x)a").test("ab"))
        #expect(try regex("^(?:ab){2,3}$").test("ababab"))
        #expect(try !regex("^(?:ab){2,3}$").test("abababab"))
    }

    @Test func givesUpRatherThanRunningLong() throws {
        // The schema dialect has no static check, so the budget is the bound.
        let slow = try A2UIRegex("^(a*)*$", dialect: .schema)
        #expect(throws: A2UIError.self) { try slow.test(String(repeating: "a", count: 40) + "b") }
    }

    @Test func knowsTheIdentifierProperties() throws {
        let identifier = try A2UIRegex(#"^[\p{XID_Start}_][\p{XID_Continue}]*$"#, dialect: .schema)
        #expect(try identifier.test("user_card"))
        #expect(try identifier.test("𝑥Label"))
        #expect(try !identifier.test("user-card"))
        #expect(try !identifier.test("1st"))
    }
}

@Suite struct A2UIProcessorTests {
    private func processor(_ options: A2UIProcessorOptions = A2UIProcessorOptions(validation: .strict)) throws -> A2UIMessageProcessor {
        try A2UIMessageProcessor(catalogs: [A2UIHarness.basic], options: options)
    }

    private let basicId = A2UISchemas.basicCatalogId

    @Test func aSnapshotRecreatesTheSurfaceAndLaterUpdatesReplayOnIt() throws {
        let live = try processor()
        let messages: JSONValue = [
            ["version": "1.0", "createSurface": [
                "surfaceId": "card", "catalogId": .string(basicId), "sendDataModel": true,
                "metadata": ["extensions": ["com_example_trace": "t1"]],
                "dataModel": ["user": ["name": "Ada"], "items": [1, 2]],
            ]],
            ["version": "1.0", "updateComponents": ["surfaceId": "card", "components": [
                ["id": "root", "component": "Column", "children": ["name", "field"]],
                ["id": "name", "component": "Text", "text": ["@path": "/user/name"], "@metadata": ["extensions": ["com_example_x": 1]]],
                ["id": "field", "component": "TextField", "label": "Name", "value": ["@path": "/user/name"],
                 "@checks": [["condition": ["@call": "required", "args": ["value": ["@path": "/user/name"]]]]]],
            ]]],
            ["version": "1.0", "updateDataModel": ["surfaceId": "card", "path": "/user/name", "value": "Grace"]],
        ]
        try live.processThrowing(messages)
        let snapshot = try #require(live.snapshot("card"))
        #expect(snapshot.count == 1)

        let copy = try processor()
        try copy.processThrowing(.array(snapshot))
        #expect(copy.snapshot("card") == snapshot)
        // Deterministic, down to key order.
        #expect(copy.snapshot("card")?.map { $0.serialized() } == snapshot.map { $0.serialized() })

        let later: JSONValue = [
            ["version": "1.0", "updateDataModel": ["surfaceId": "card", "path": "/items/2", "value": 3]],
            ["version": "1.0", "updateComponents": ["surfaceId": "card", "components": [["id": "name", "component": "Text", "text": "Done"]]]],
        ]
        try live.processThrowing(later)
        try copy.processThrowing(later)
        #expect(copy.snapshot("card")?.map { $0.serialized() } == live.snapshot("card")?.map { $0.serialized() })
        #expect(copy.rendererDataModel() == live.rendererDataModel())
        #expect(live.rendererDataModel() == ["version": "1.0", "surfaces": ["card": ["user": ["name": "Grace"], "items": [1, 2, 3]]]])
    }

    @Test func aSnapshotOfAPrimitiveRootAddsTheWriteThatMakesIt() throws {
        let live = try processor()
        try live.processThrowing([
            ["version": "1.0", "createSurface": ["surfaceId": "s"]],
            ["version": "1.0", "updateDataModel": ["surfaceId": "s", "value": 7]],
        ])
        let snapshot = try #require(live.snapshot("s"))
        #expect(snapshot.count == 2)
        let copy = try processor()
        try copy.processThrowing(.array(snapshot))
        #expect(copy.model.getSurface("s")?.dataModel.root == 7)
    }

    @Test func limitsAreValidationErrorsNotTraps() throws {
        var limits = A2UIProcessingLimits()
        limits.maxComponentsPerSurface = 2
        limits.maxStringLength = 70
        limits.maxDataModelChars = 40
        limits.maxMessageChars = 400
        let small = try processor(A2UIProcessorOptions(validation: .relaxed, limits: limits))
        var sent: [JSONValue] = []
        small.onOutbound.subscribe { sent.append($0) }
        try small.processThrowing(["version": "1.0", "createSurface": ["surfaceId": "s", "catalogId": .string(basicId)]])

        func refused(_ payload: JSONValue) -> A2UIError? {
            do {
                try small.processThrowing(payload)
                return nil
            } catch let error as A2UIError {
                return error
            } catch {
                return nil
            }
        }
        let many: JSONValue = ["version": "1.0", "updateComponents": ["surfaceId": "s", "components": [
            ["id": "root", "component": "Text", "text": "a"], ["id": "b", "component": "Text", "text": "b"],
            ["id": "c", "component": "Text", "text": "c"],
        ]]]
        #expect(refused(many)?.is(.validation) == true)
        let long: JSONValue = ["version": "1.0", "updateDataModel": ["surfaceId": "s", "value": ["k": .string(String(repeating: "x", count: 80))]]]
        #expect(refused(long)?.is(.validation) == true)
        let big: JSONValue = ["version": "1.0", "updateDataModel": ["surfaceId": "s", "value": ["a": "0123456789", "b": "0123456789", "c": "0123456789", "d": "0123456789"]]]
        #expect(refused(big)?.is(.validation) == true)
        #expect(throws: A2UIError.self) { try small.processThrowing(text: String(repeating: " ", count: 500) + "{}") }
        // Each refusal was told to the agent, and nothing it refused landed.
        #expect(sent.count == 4)
        #expect(small.model.getSurface("s")?.components.count == 0)
        #expect(small.model.getSurface("s")?.dataModel.root == .object(JSONObject()))
    }

    @Test func theDataModelLimitIsARunningTotalPerSurface() throws {
        var limits = A2UIProcessingLimits()
        limits.maxDataModelChars = 100
        let processor = try processor(A2UIProcessorOptions(limits: limits))
        try processor.processThrowing(["version": "1.0", "createSurface": ["surfaceId": "s"]])
        try processor.processThrowing(["version": "1.0", "createSurface": ["surfaceId": "t"]])
        func write(_ surface: String, _ key: String) throws {
            try processor.processThrowing(["version": "1.0", "updateDataModel": ["surfaceId": .string(surface), "path": .string("/" + key), "value": "0123456789"]])
        }
        // Each write is small; together they pass the limit.
        var accepted = 0
        for index in 0..<20 {
            do {
                try write("s", "k\(index)")
                accepted += 1
            } catch let error as A2UIError {
                #expect(error.is(.validation))
                break
            }
        }
        #expect(accepted > 2 && accepted < 20)
        let model = try #require(processor.model.getSurface("s")?.dataModel)
        #expect(model.size <= 100)
        #expect(abs(model.size - DataModel.approximateSize(model.root)) <= accepted)
        // Another surface has its own total; deleting frees room.
        try write("t", "a")
        try processor.processThrowing(["version": "1.0", "updateDataModel": ["surfaceId": "s", "path": "/k0", "value": .null]])
        try write("s", "again")
        #expect(model.size > 0)
    }

    /// The C# core's measure, write by write (`DataModel.Set`): the leaf's
    /// approximate text, its key at length + 4, each created parent at length + 6.
    @Test func theRunningTotalCountsAsTheCSharpCoreDoes() throws {
        let model = DataModel()
        #expect(model.size == 2)
        let steps: [(String, JSONValue?, Int)] = [
            ("/a", "x", 10),                // "x" is 3, the key 1 + 4
            ("/b", ["c": [1]], 24),         // {"c":[1]} is 9, the key 5
            ("/a", nil, 16),
            ("/new/x", 1, 31),              // 1, the key 5, the parent "new" 3 + 6
            ("/é", "😀", 31 + 4 + 5),         // UTF-16 units: the emoji is 2, the key 1
            ("/", ["fresh": "start"], DataModel.approximateSize(["fresh": "start"])),
        ]
        for (path, value, expected) in steps {
            try model.set(path, value)
            #expect(model.size == expected, "after writing \(path)")
        }
    }

    @Test func processingCarriesOnPastARefusedMessage() throws {
        let messages: JSONValue = [
            ["version": "1.0", "createSurface": ["surfaceId": "a"]],
            ["version": "1.0", "updateDataModel": ["surfaceId": "nowhere", "path": "/x", "value": 1]],
            ["version": "1.0", "createSurface": ["surfaceId": "b"]],
        ]
        let carrying = try processor()
        var sent: [JSONValue] = []
        carrying.onOutbound.subscribe { sent.append($0) }
        let refusals = carrying.process(messages)
        #expect(refusals.map(\.surfaceId) == ["nowhere"])
        #expect(carrying.model.order == ["a", "b"])
        #expect(sent.count == 1 && sent[0].has("error"))

        let stopping = try processor()
        #expect(stopping.process(messages, stopAtFirstError: true).count == 1)
        #expect(stopping.model.order == ["a"])
        #expect(throws: A2UIError.self) { try (try processor()).processThrowing(messages) }
    }

    @Test func aRendererCanFollowChangesNodeByNode() throws {
        let processor = try processor()
        try processor.processThrowing(["version": "1.0", "createSurface": [
            "surfaceId": "s", "catalogId": .string(basicId),
            "components": [
                ["id": "root", "component": "Column", "children": ["agree", "name", "list"]],
                ["id": "agree", "component": "CheckBox", "label": "Agree", "value": ["@path": "/agree"]],
                ["id": "name", "component": "TextField", "label": "Name", "value": ["@path": "/name"]],
                ["id": "list", "component": "List", "children": ["componentId": "row", "path": "/rows"]],
                ["id": "row", "component": "Text", "text": ["@path": "n"]],
            ],
            "dataModel": ["agree": "TRUE", "name": 5, "rows": [["n": "a"], ["n": "b"]]],
        ]])
        let resolver = try #require(processor.resolver("s"))
        _ = resolver.takeChanges()
        let tree = resolver.snapshot()
        // Every node read one at a time is the node in the whole tree.
        for (id, node) in tree.nodes { #expect(resolver.snapshot(of: id) == node) }
        #expect(tree.ordered.map(\.position) == ["root", "root/children/0", "root/children/1", "root/children/2", "root/children/2/children/0", "root/children/2/children/1"])

        // Declared kinds tell the renderer how to draw an uncoerced value.
        let agree = try #require(tree.ordered.first { $0.componentId == "agree" })
        guard case .binding(let flag)? = agree.prop("value") else { Issue.record("no binding"); return }
        #expect(flag.kind == .boolean && flag.value == true && flag.boolValue)
        let name = try #require(tree.ordered.first { $0.componentId == "name" })
        guard case .binding(let text)? = name.prop("value") else { Issue.record("no binding"); return }
        #expect(text.kind == .string && text.textValue == "5")

        // One process call, two refreshes: the changes accumulate until taken.
        processor.process([
            ["version": "1.0", "updateDataModel": ["surfaceId": "s", "path": "/rows/2", "value": ["n": "c"]]],
            ["version": "1.0", "updateDataModel": ["surfaceId": "s", "path": "/name", "value": "Ada"]],
        ])
        let changes = resolver.takeChanges()
        #expect(changes.created.count == 1)
        #expect(Set(changes.updated) == [name.id, tree.ordered.first { $0.componentId == "list" }!.id])
        #expect(resolver.takeChanges().isEmpty)
        #expect(resolver.snapshot(of: changes.created[0])?.position == "root/children/2/children/2")
    }

    @Test func hostileNestingIsRefusedQuietly() throws {
        var deep: JSONValue = "leaf"
        for _ in 0..<200 { deep = ["next": deep] }
        let live = try processor()
        try live.processThrowing(["version": "1.0", "createSurface": ["surfaceId": "s"]])
        #expect(throws: A2UIError.self) {
            try live.processThrowing(["version": "1.0", "updateDataModel": ["surfaceId": "s", "value": deep]])
        }
        // Deeper than the JSON parser takes at all.
        let text = String(repeating: "[", count: 5_000) + String(repeating: "]", count: 5_000)
        #expect(throws: A2UIError.self) { try live.processThrowing(text: text) }
        // Wrappers nested past the limit.
        var wrapped: JSONValue = ["version": "1.0", "deleteSurface": ["surfaceId": "s"]]
        for _ in 0..<40 { wrapped = ["messages": [wrapped]] }
        #expect(throws: A2UIError.self) { try live.processThrowing(wrapped) }
    }

    @Test func everyOutboundErrorIsAValidRendererToAgentMessage() throws {
        let live = try processor()
        var sent: [JSONValue] = []
        live.onOutbound.subscribe { sent.append($0) }
        let bad: [JSONValue] = [
            ["version": "1.0", "updateComponents": ["surfaceId": "nowhere", "components": [["id": "root", "component": "Text", "text": "x"]]]],
            ["createSurface": ["surfaceId": "s"]],
            ["version": "1.0", "callRendererFunction": ["functionCallId": "c1"]],
            ["version": "1.0", "createSurface": ["surfaceId": "s", "catalogId": "unknown"]],
            "not an object",
        ]
        for message in bad { _ = try? live.processThrowing(message) }
        #expect(sent.count == bad.count)
        let validator = SchemaValidator(registry: A2UISchemas.registry)
        for message in sent {
            #expect(validator.validate(message, document: "renderer_to_agent.json").isEmpty, "\(message.serialized())")
        }
    }

    @Test func componentModelsKeepIdentityAcrossUpdatesAndAreReplacedOnTypeChange() throws {
        let live = try processor(A2UIProcessorOptions(validation: .relaxed))
        try live.processThrowing([
            ["version": "1.0", "createSurface": ["surfaceId": "s", "catalogId": .string(basicId)]],
            ["version": "1.0", "updateComponents": ["surfaceId": "s", "components": [["id": "root", "component": "Text", "text": "a"]]]],
        ])
        let surface = try #require(live.model.getSurface("s"))
        let first = try #require(surface.components.get("root"))
        var updates = 0
        first.onUpdated.subscribe { _ in updates += 1 }
        try live.processThrowing(["version": "1.0", "updateComponents": ["surfaceId": "s", "components": [["id": "root", "component": "Text", "text": "b"]]]])
        #expect(surface.components.get("root") === first)
        #expect(updates == 1)
        try live.processThrowing(["version": "1.0", "updateComponents": ["surfaceId": "s", "components": [["id": "root", "component": "Column", "children": []]]]])
        #expect(surface.components.get("root") !== first)
    }
}
