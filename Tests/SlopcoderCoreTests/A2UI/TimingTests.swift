// Timing: upstream's message_processor_scaling cases, and the cost of one
// keystroke on a large form. Both run only with A2UI_RUN_TIMING=1, as the
// implementation guide asks ("Timing cases"), so ordinary test runs neither
// slow down nor flake:
//
//     A2UI_RUN_TIMING=1 swift test --filter A2UITiming
//     A2UI_RUN_TIMING=1 swift test -c release -Xswiftc -enable-testing --filter A2UITiming

import Foundation
import Testing
@testable import SlopcoderCore

private let timingEnabled = ProcessInfo.processInfo.environment["A2UI_RUN_TIMING"] == "1"

private func seconds(_ body: () throws -> Void) rethrows -> Double {
    let start = DispatchTime.now().uptimeNanoseconds
    try body()
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
}

private func median(_ values: [Double]) -> Double {
    let sorted = values.sorted()
    return sorted[sorted.count / 2]
}

@Suite struct A2UITimingTests {
    @Test func messageProcessorScaling() throws {
        let run = SuiteRun("message_processor_scaling")
        for testCase in try A2UIFixtures.suite("message_processor_scaling") {
            guard timingEnabled else {
                run.skip(testCase["name"].stringValue, "timing case; runs with A2UI_RUN_TIMING=1")
                continue
            }
            run.run(testCase) { try Self.measureGrowth(testCase) }
        }
        run.finish()
    }

    static func expand(_ template: JSONValue, _ n: Int) -> String {
        template.arrayValue.map { segment -> String in
            if let text = segment.string { return text }
            let unit = segment["repeat"].stringValue
            return (0..<n).map { unit.replacingOccurrences(of: "{i}", with: String($0)) }.joined(separator: segment["separator"].stringValue)
        }.joined()
    }

    static func measureGrowth(_ testCase: JSONValue) throws -> [String] {
        var catalogs: [A2UICatalog] = []
        for path in testCase["catalogPaths"].arrayValue.compactMap(\.string) {
            catalogs.append(path.contains("basic/v1/") ? A2UIBasicCatalog.catalog : try A2UICatalog.fromJSON(try A2UIFixtures.json(path)))
        }
        let validation: A2UIValidationConfig? = switch testCase["args"]["validation_config"].string {
        case "relaxed": .relaxed
        case "strict": .strict
        default: nil
        }
        let sizes = testCase["sizes"].arrayValue.compactMap { $0.double.map(Int.init) }
        guard sizes.count == 2 else { return ["expected two sizes"] }
        let payloads = sizes.map { expand(testCase["payload"], $0) }
        func once(_ text: String) throws -> Double {
            let processor = try A2UIMessageProcessor(catalogs: catalogs, options: A2UIProcessorOptions(validation: validation))
            return try seconds { try processor.processThrowing(text: text) }
        }
        _ = try once(payloads[0])
        _ = try once(payloads[1])
        var small: [Double] = []
        var large: [Double] = []
        for _ in 0..<5 {
            small.append(try once(payloads[0]))
            large.append(try once(payloads[1]))
        }
        let ratio = median(large) / median(small)
        let limit = testCase["max_ratio"].double ?? 8
        print(String(format: "    %@: n=%d %.2f ms, 4n=%d %.2f ms, ratio %.2f (max %.0f)",
                     testCase["name"].stringValue, sizes[0], median(small) * 1000, sizes[1], median(large) * 1000, ratio, limit))
        return ratio <= limit ? [] : ["ratio \(ratio) is above \(limit)"]
    }

    /// Item D: a form of 40 bound text fields, each with a `required`
    /// check, and a 100-row list template, one keystroke at a time.
    @Test(.enabled(if: timingEnabled)) func keystrokeCost() throws {
        var components: [JSONValue] = [
            ["id": "root", "component": "Column", "children": ["form", "list"]],
            ["id": "form", "component": "Column", "children": .array((0..<40).map { .string("field\($0)") })],
            ["id": "list", "component": "List", "children": ["componentId": "row", "path": "/rows"]],
            ["id": "row", "component": "Row", "children": ["rowName", "rowButton"]],
            ["id": "rowName", "component": "Text", "text": ["@call": "formatString", "args": ["value": "${@index(offset: 1)}. ${name}"]]],
            ["id": "rowButton", "component": "Button", "child": "rowLabel", "action": ["event": ["name": "pick", "context": ["name": ["@path": "name"]]]]],
            ["id": "rowLabel", "component": "Text", "text": ["@path": "name"]],
        ]
        var form = JSONObject()
        for index in 0..<40 {
            form["f\(index)"] = ""
            components.append([
                "id": .string("field\(index)"), "component": "TextField", "label": .string("Field \(index)"),
                "value": ["@path": .string("/form/f\(index)")],
                "@checks": [["condition": ["@call": "required", "args": ["value": ["@path": .string("/form/f\(index)")]]], "message": "Required."]],
            ])
        }
        let rows = JSONValue.array((0..<100).map { ["name": .string("Row \($0)")] })
        let processor = try A2UIMessageProcessor(catalogs: [A2UIBasicCatalog.catalog])
        try processor.processThrowing(["version": "1.0", "createSurface": [
            "surfaceId": "s", "catalogId": .string(A2UISchemas.basicCatalogId), "components": .array(components),
            "dataModel": ["form": .object(form), "rows": rows],
        ]])
        let resolver = try #require(processor.resolver("s"))
        let surface = try #require(processor.model.getSurface("s"))
        let tree = resolver.snapshot()
        let field = try #require(tree.ordered.first { $0.componentId == "field7" })
        print("    keystroke: \(tree.nodes.count) nodes mounted")

        var text = ""
        var write: [Double] = []
        var writeAndChanged: [Double] = []
        var writeAndSnapshot: [Double] = []
        var fresh: [Double] = []
        var lastChanges = A2UIChangeSet()
        for round in 0..<205 {
            text += "x"
            let w = try seconds { lastChanges = try resolver.write(field.id, ["value"], .string(text)) }
            text += "y"
            let c = try seconds {
                let changes = try resolver.write(field.id, ["value"], .string(text))
                for id in changes.updated + changes.created { _ = resolver.node(id)?.snapshot }
            }
            text += "z"
            let s = try seconds {
                _ = try resolver.write(field.id, ["value"], .string(text))
                _ = resolver.snapshot()
            }
            let f = seconds {
                let scratch = A2UINodeResolver(surface: surface, routes: false)
                _ = scratch.snapshot()
                scratch.dispose()
            }
            if round >= 5 {
                write.append(w)
                writeAndChanged.append(c)
                writeAndSnapshot.append(s)
                fresh.append(f)
            }
        }
        #expect(lastChanges.updated.count == 1)
        func ms(_ values: [Double]) -> String { String(format: "%.3f ms (p90 %.3f)", median(values) * 1000, values.sorted()[values.count * 9 / 10] * 1000) }
        print("    keystroke: write + incremental re-resolve: \(ms(write)); nodes changed per keystroke: \(lastChanges.updated.count)")
        print("    keystroke: write + re-resolve + snapshot of the changed nodes: \(ms(writeAndChanged))")
        print("    keystroke: write + re-resolve + whole-tree snapshot: \(ms(writeAndSnapshot))")
        print("    keystroke: resolving the whole surface from scratch: \(ms(fresh))")
    }
}
