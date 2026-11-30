// The v1.0 protocol schemas, parsed once, and the in-memory registry that
// resolves the references between them — `common_types.json`,
// `agent_to_renderer.json` — with no file or network access.

import Foundation

public enum A2UISchemas {
    static func parse(_ text: String) -> JSONValue {
        // The texts are the vendored upstream files, checked by a test.
        JSONValue.parse(text) ?? .object(JSONObject())
    }

    public static let commonTypes = parse(A2UIBundledDocuments.commonTypes)
    public static let agentToRenderer = parse(A2UIBundledDocuments.agentToRenderer)
    public static let rendererToAgent = parse(A2UIBundledDocuments.rendererToAgent)
    public static let catalogDefinition = parse(A2UIBundledDocuments.catalogDefinition)
    public static let rendererCapabilities = parse(A2UIBundledDocuments.rendererCapabilities)
    public static let rendererDataModel = parse(A2UIBundledDocuments.rendererDataModel)

    /// The published v1.0 basic catalog, declarations only. Its functions'
    /// implementations are added by `A2UIBasicCatalog`.
    public static let basicCatalogDocument = parse(A2UIBundledDocuments.basicCatalog)

    /// slopcoder's transcript catalog (`urn:slopcoder:a2ui:catalog:transcript:v1`):
    /// the components tool cards are drawn with, which agents may use too.
    public static let transcriptCatalogDocument = parse(A2UIBundledDocuments.transcriptCatalog)

    /// The id of the published basic catalog.
    public static let basicCatalogId = basicCatalogDocument["catalogId"].stringValue

    static let stubsDocument = "a2ui-core-stubs.json"

    /// Stand-ins for the catalog placeholders, used where the catalog is not
    /// the question being asked: checking an envelope, which needs no
    /// catalog, and checking a nested function call only as an envelope, since
    /// it may belong to another catalog than the component it sits in.
    static let stubs: JSONValue = [
        "$defs": [
            "anyValue": true,
            "anyComponent": [
                "type": "object",
                "properties": ["component": ["type": "string"]],
                "required": ["component"],
                "additionalProperties": true,
            ],
            "anyFunction": [
                "type": "object",
                "properties": [
                    "@call": ["type": "string", "not": ["const": "@index"]],
                    "args": ["type": "object"],
                    "catalogId": ["type": "string"],
                ],
                "required": ["@call"],
                "additionalProperties": false,
            ],
        ],
    ]

    public static let registry: SchemaRegistry = {
        var registry = SchemaRegistry()
        registry.add(commonTypes, named: "common_types.json")
        registry.add(agentToRenderer, named: "agent_to_renderer.json")
        registry.add(rendererToAgent, named: "renderer_to_agent.json")
        registry.add(catalogDefinition, named: "catalog_definition.json")
        registry.add(rendererCapabilities, named: "renderer_capabilities.json")
        registry.add(rendererDataModel, named: "renderer_data_model.json")
        registry.add(stubs, named: stubsDocument)
        return registry
    }()

    static let anyComponentRef = "catalog.json#/$defs/anyComponent"
    static let anyFunctionRef = "catalog.json#/$defs/anyFunction"

    /// A validator that reads `catalog.json` as the stubs: for envelopes.
    static func envelopeValidator() -> SchemaValidator {
        let validator = SchemaValidator(registry: registry)
        validator.refOverrides[anyComponentRef] = (stubsDocument, "/$defs/anyComponent")
        validator.refOverrides[anyFunctionRef] = (stubsDocument, "/$defs/anyFunction")
        return validator
    }
}
