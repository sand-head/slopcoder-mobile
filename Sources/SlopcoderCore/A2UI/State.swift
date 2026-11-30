// The state layer (blueprint §E "The State Models"): `SurfaceGroupModel`,
// `SurfaceModel`, `SurfaceComponentsModel`, `ComponentModel` and the
// `DataModel` in `DataModel.swift`.
//
// They are reference types with listeners, owned by one isolation domain —
// in the app, the main actor; see `Events.swift`.

import Foundation

public final class A2UIComponentModel {
    public let id: String
    public let type: String
    /// The catalog the component resolved to.
    public let catalogId: String
    /// The schema-defined properties, without the envelope.
    public private(set) var properties: JSONObject
    /// `@accessibility`, `@checks` and `@metadata`, as sent.
    public private(set) var envelope: JSONObject
    public private(set) var childReferences: [A2UIChildReference]

    public let onUpdated = A2UIEventSource<A2UIComponentModel>()
    public let onMetadataChanged = A2UIEventSource<JSONValue?>()

    init(id: String, type: String, catalogId: String, properties: JSONObject, envelope: JSONObject, childReferences: [A2UIChildReference]) {
        self.id = id
        self.type = type
        self.catalogId = catalogId
        self.properties = properties
        self.envelope = envelope
        self.childReferences = childReferences
    }

    public var metadata: JSONValue? { envelope["@metadata"] }
    public var accessibility: JSONValue? { envelope["@accessibility"] }
    public var checks: [JSONValue] { envelope["@checks"]?.array ?? [] }

    /// Replaces the definition in full, as an `updateComponents` entry does:
    /// metadata that the entry leaves out is cleared.
    func update(properties newProperties: JSONObject, envelope newEnvelope: JSONObject, childReferences newReferences: [A2UIChildReference]) {
        let propertiesChanged = newProperties != properties || newEnvelope["@checks"] != envelope["@checks"]
            || newEnvelope["@accessibility"] != envelope["@accessibility"]
        let metadataChanged = newEnvelope["@metadata"] != envelope["@metadata"]
        properties = newProperties
        envelope = newEnvelope
        childReferences = newReferences
        if propertiesChanged { onUpdated.emit(self) }
        if metadataChanged { onMetadataChanged.emit(metadata) }
    }

    /// The component as the wire writes it. `@catalogId` is written when it
    /// differs from `defaultCatalogId`.
    public func json(defaultCatalogId: String?) -> JSONObject {
        var object = JSONObject()
        object["id"] = .string(id)
        object["component"] = .string(type)
        if catalogId != defaultCatalogId { object["@catalogId"] = .string(catalogId) }
        for (key, value) in envelope.entries { object[key] = value }
        for (key, value) in properties.entries { object[key] = value }
        return object
    }
}

public final class A2UISurfaceComponentsModel {
    public private(set) var order: [String] = []
    public private(set) var byId: [String: A2UIComponentModel] = [:]
    /// Child id → parent id → how many references.
    private(set) var parents: [String: [String: Int]] = [:]

    public let onCreated = A2UIEventSource<A2UIComponentModel>()
    public let onDeleted = A2UIEventSource<String>()
    /// The id of every component that was added, replaced, updated or removed.
    public let onChanged = A2UIEventSource<String>()

    public var count: Int { order.count }

    public func get(_ id: String) -> A2UIComponentModel? { byId[id] }

    public var all: [A2UIComponentModel] { order.compactMap { byId[$0] } }

    /// The mutation guard: an id already on the surface is a state error.
    /// It checks nothing else; validation happens before.
    public func addComponent(_ component: A2UIComponentModel) throws {
        guard byId[component.id] == nil else {
            throw A2UIError(.state, "Component '\(component.id)' is already on the surface.")
        }
        byId[component.id] = component
        order.append(component.id)
        link(component)
        onCreated.emit(component)
        onChanged.emit(component.id)
    }

    /// Puts `component` where an earlier one of its id was, or at the end.
    func replace(_ component: A2UIComponentModel) {
        if let old = byId[component.id] {
            unlink(old)
            byId[component.id] = component
            link(component)
            onDeleted.emit(component.id)
            onCreated.emit(component)
            onChanged.emit(component.id)
        } else {
            try? addComponent(component)
        }
    }

    func updated(_ component: A2UIComponentModel, oldReferences: [A2UIChildReference]) {
        for reference in oldReferences { decrement(reference.id, parent: component.id) }
        link(component)
        onChanged.emit(component.id)
    }

    public func removeComponent(_ id: String) {
        guard let old = byId.removeValue(forKey: id) else { return }
        unlink(old)
        order.removeAll { $0 == id }
        onDeleted.emit(id)
        onChanged.emit(id)
    }

    public func dispose() {
        for id in order { onDeleted.emit(id) }
        order.removeAll()
        byId.removeAll()
        parents.removeAll()
    }

    public func childIds(_ id: String) -> [String] { byId[id]?.childReferences.map(\.id) ?? [] }

    public func parentIds(_ id: String) -> [String] { parents[id].map { Array($0.keys) } ?? [] }

    private func link(_ component: A2UIComponentModel) {
        for reference in component.childReferences {
            parents[reference.id, default: [:]][component.id, default: 0] += 1
        }
    }

    private func unlink(_ component: A2UIComponentModel) {
        for reference in component.childReferences { decrement(reference.id, parent: component.id) }
    }

    private func decrement(_ child: String, parent: String) {
        guard var entry = parents[child], let count = entry[parent] else { return }
        if count <= 1 { entry[parent] = nil } else { entry[parent] = count - 1 }
        parents[child] = entry.isEmpty ? nil : entry
    }
}

public final class A2UISurfaceModel {
    public let id: String
    public let version: String
    /// The catalog `createSurface.catalogId` named, if it named one.
    public let defaultCatalog: A2UICatalog?
    /// Every catalog this surface may draw from, by id.
    public let availableCatalogs: [String: A2UICatalog]
    /// Ids of catalogs the processor held but that target another version,
    /// to explain a resolution failure.
    let incompatibleCatalogs: [String: String]
    public let sendDataModel: Bool
    public let rootId = "root"
    public let dataModel = DataModel()
    public let components = A2UISurfaceComponentsModel()

    public private(set) var metadata: JSONValue?
    public let onMetadataChanged = A2UIEventSource<JSONValue?>()
    /// Errors found while this surface evaluated something (expressions,
    /// functions), as outbound `error` bodies would carry them.
    public let onError = A2UIEventSource<A2UIError>()
    /// Actions this surface dispatched: the `action` body of each.
    public let onAction = A2UIEventSource<JSONValue>()
    /// Fires when an update the processor is applying is complete, so
    /// resolvers settle once per message rather than once per change.
    public let onUpdateEnd = A2UIEventSource<Void>()
    public private(set) var updateDepth = 0

    func beginUpdate() { updateDepth += 1 }

    func endUpdate() {
        updateDepth = max(0, updateDepth - 1)
        if updateDepth == 0 { onUpdateEnd.emit(()) }
    }

    public init(
        id: String, version: String = A2UIVersion.v1, defaultCatalog: A2UICatalog?, availableCatalogs: [A2UICatalog],
        incompatibleCatalogs: [String: String] = [:], sendDataModel: Bool = false, metadata: JSONValue? = nil
    ) {
        self.id = id
        self.version = version
        self.defaultCatalog = defaultCatalog
        var available: [String: A2UICatalog] = [:]
        for catalog in availableCatalogs where available[catalog.id] == nil { available[catalog.id] = catalog }
        self.availableCatalogs = available
        self.incompatibleCatalogs = incompatibleCatalogs
        self.sendDataModel = sendDataModel
        self.metadata = metadata
    }

    /// The one resolution rule: the named catalog if this surface has it,
    /// else the default; no other fallback.
    public func resolveCatalog(_ catalogId: String?, subject: String? = nil) throws -> A2UICatalog {
        if let catalogId {
            if let catalog = availableCatalogs[catalogId] { return catalog }
            if let version = incompatibleCatalogs[catalogId] {
                throw A2UIError(
                    .catalog,
                    "Protocol version mismatch: cannot mix catalog '\(catalogId)' (\(version)) with surface version \(self.version).",
                    surfaceId: id
                )
            }
            throw A2UIError(
                .catalog, "Catalog not found: \(catalogId). Catalog '\(catalogId)' is not supported by surface '\(id)'.", surfaceId: id
            )
        }
        if let defaultCatalog { return defaultCatalog }
        let who = subject.map { "\($0) names no catalog and " } ?? ""
        throw A2UIError(.catalog, "\(who)surface '\(id)' has no default catalogId.", surfaceId: id)
    }

    /// Validates every extension key, and tells listeners when the value
    /// changes. Setting an equal value does nothing.
    public func setMetadata(_ value: JSONValue?) throws {
        if let extensions = value?["extensions"].object {
            for key in extensions.keys where !A2UIIdentifier.isValid(key) {
                throw A2UIError(.validation, "Extension key '\(key)' must be a valid UAX #31 identifier.", surfaceId: id)
            }
        }
        let next = value?.object?.isEmpty == true ? nil : value
        guard next != metadata else { return }
        metadata = next
        onMetadataChanged.emit(next)
    }

    public func setExtension(_ key: String, _ value: JSONValue) throws {
        var envelope = metadata?.object ?? JSONObject()
        var extensions = envelope["extensions"]?.object ?? JSONObject()
        extensions[key] = value
        envelope["extensions"] = .object(extensions)
        try setMetadata(.object(envelope))
    }

    public func removeExtension(_ key: String) throws {
        guard var envelope = metadata?.object, var extensions = envelope["extensions"]?.object, extensions[key] != nil else { return }
        extensions[key] = nil
        envelope["extensions"] = extensions.isEmpty ? nil : .object(extensions)
        try setMetadata(envelope.isEmpty ? nil : .object(envelope))
    }

    public private(set) var isDisposed = false

    func dispose() {
        isDisposed = true
        components.dispose()
        dataModel.dispose()
        onError.removeAll()
        onMetadataChanged.removeAll()
    }
}

public final class A2UISurfaceGroupModel {
    public private(set) var order: [String] = []
    public private(set) var surfaces: [String: A2UISurfaceModel] = [:]

    public let onSurfaceCreated = A2UIEventSource<A2UISurfaceModel>()
    public let onSurfaceDeleted = A2UIEventSource<String>()

    public func getSurface(_ id: String) -> A2UISurfaceModel? { surfaces[id] }

    public var all: [A2UISurfaceModel] { order.compactMap { surfaces[$0] } }

    public func addSurface(_ surface: A2UISurfaceModel) throws {
        guard surfaces[surface.id] == nil else {
            throw A2UIError(
                .integrity, "Surface '\(surface.id)' already exists; delete it before creating it again.", surfaceId: surface.id
            )
        }
        surfaces[surface.id] = surface
        order.append(surface.id)
        onSurfaceCreated.emit(surface)
    }

    public func deleteSurface(_ id: String) {
        guard let surface = surfaces.removeValue(forKey: id) else { return }
        order.removeAll { $0 == id }
        surface.dispose()
        onSurfaceDeleted.emit(id)
    }
}
