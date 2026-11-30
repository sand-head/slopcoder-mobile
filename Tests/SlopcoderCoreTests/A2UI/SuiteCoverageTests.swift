// Every vendored suite is run by a runner here, skipped whole with a
// reason, or recorded as excluded from the mirror in UPSTREAM.json (the
// suites wholly for protocol versions before 1.0). A suite added to the
// mirror without a decision here fails this test.

import Foundation
import Testing
@testable import SlopcoderCore

@Suite struct A2UISuiteCoverageTests {
    /// Suites with a runner in these tests.
    static let run: Set<String> = [
        "actions", "add_catalog", "agent_function_routing", "catalog", "common_types", "composition_constraints", "data_context",
        "data_deletion", "data_model", "data_model_pointers", "error_responses", "expressions", "functions", "index_function",
        "message_processor_scaling", "message_processor_v1_0", "multi_catalog", "node_resolution", "reserved_keys", "rpc_functions",
        "validation_result", "validator_v1_0",
    ]

    /// Suites skipped whole, with what their cases observe.
    static let skipped: [String: String] = [
        "adapter_conformance": "observes a mounted framework view tree (tab switching, open modals, unmount and subscription release); a framework adapter suite, for the SwiftUI renderer, as upstream's headless cores skip it",
        "accessibility": "observes the accessibility tree a framework adapter mounts; a framework adapter suite, for the SwiftUI renderer",
        "agent_to_renderer": "observes a schema generated from SDK models; the core reads the published schema instead of generating one",
    ]

    @Test func everyVendoredSuiteIsRunSkippedOrExcluded() throws {
        let manifest = try A2UIFixtures.json("UPSTREAM.json")
        let vendored = manifest["suites"].arrayValue.compactMap { suite -> String? in
            guard let file = suite["file"].string, file.hasPrefix("conformance/core/") else { return nil }
            return String(file.dropFirst("conformance/core/".count).dropLast(".json".count))
        }
        for name in vendored where !Self.run.contains(name) && Self.skipped[name] == nil {
            Issue.record("suite \(name) has neither a runner nor a skip reason")
        }
        for name in Self.run.union(Self.skipped.keys) where !vendored.contains(name) {
            Issue.record("suite \(name) is not in the mirror")
        }
        for (name, reason) in Self.skipped.sorted(by: { $0.key < $1.key }) {
            let cases = manifest["suites"].arrayValue.first { $0["file"].string == "conformance/core/\(name).json" }?["cases"].double ?? 0
            print("A2UI conformance \(name): skipped whole, \(Int(cases)) cases: \(reason)")
        }
        for suite in manifest["excluded"]["suites"].arrayValue {
            print("A2UI conformance \(suite["file"].stringValue): excluded from the mirror, \(Int(suite["cases"].double ?? 0)) cases (pre-1.0 protocol versions)")
        }
    }
}
