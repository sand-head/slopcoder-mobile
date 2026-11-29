// A surface's data: RFC 6901 pointers over a JSON document, with the A2UI
// rules on top (blueprint §E "DataModel"):
//
// - Relative paths (no leading `/`) resolve against a scope; empty segments
//   collapse, so `//a///b//` is `/a/b` and `""` and `/` are the root.
// - `__proto__`, `constructor` and `prototype` are refused everywhere, so a
//   payload behaves the same in every SDK.
// - Writes create what is missing — a list when the next segment is an index,
//   else an object — and refuse to go through a primitive rather than
//   replacing it. A null write deletes: an object key goes, a list keeps its
//   length with a hole, and the root resets to `{}`.
// - Observers are told when the value at their own path changed: on writes
//   to it, to a container above it, or to anything inside it.
//
// The model owns what it stores. `JSONValue` is a value type, so a caller can
// never reach into committed state after a write.

import Foundation

public struct A2UIPointer: Hashable, Sendable, CustomStringConvertible {
    /// Decoded segments: `~1` is already `/`.
    public var segments: [String]

    public init(_ segments: [String] = []) { self.segments = segments }

    public static let root = A2UIPointer()

    public static let forbiddenSegments: Set<String> = ["__proto__", "constructor", "prototype"]

    /// Parses an absolute pointer. Throws `.validation` for bad escapes (the
    /// wire's "Invalid path syntax"), `.data` for a forbidden segment.
    public static func parse(_ text: String) throws -> A2UIPointer {
        var segments: [String] = []
        for raw in text.split(separator: "/", omittingEmptySubsequences: true) {
            let segment = try decode(String(raw), in: text)
            if forbiddenSegments.contains(segment) {
                throw A2UIError(.data, "Forbidden path segment '\(segment)' in path '\(text)'.")
            }
            segments.append(segment)
        }
        return A2UIPointer(segments)
    }

    private static func decode(_ raw: String, in text: String) throws -> String {
        guard raw.contains("~") else { return raw }
        var out = ""
        var scalars = raw.unicodeScalars.makeIterator()
        while let scalar = scalars.next() {
            guard scalar == "~" else {
                out.unicodeScalars.append(scalar)
                continue
            }
            switch scalars.next() {
            case "0": out.append("~")
            case "1": out.append("/")
            default: throw A2UIError(.validation, "Invalid path syntax: '\(text)' has a '~' that is not '~0' or '~1'.")
            }
        }
        return out
    }

    /// Whether `text` is a pointer the data model would accept.
    public static func isValidSyntax(_ text: String) -> Bool {
        (try? parse(text)) != nil
    }

    public var description: String {
        segments.isEmpty ? "/" : segments.map { "/" + Self.escape($0) }.joined()
    }

    public static func escape(_ segment: String) -> String {
        segment.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
    }

    public func appending(_ segment: String) -> A2UIPointer {
        A2UIPointer(segments + [segment])
    }

    public func hasPrefix(_ other: A2UIPointer) -> Bool {
        segments.count >= other.segments.count && Array(segments.prefix(other.segments.count)) == other.segments
    }

    /// A list index as RFC 6901 writes one: `0`, or digits with no leading zero.
    static func index(_ segment: String) -> Int? {
        guard !segment.isEmpty, segment.unicodeScalars.allSatisfy({ (0x30...0x39).contains($0.value) }) else { return nil }
        if segment.unicodeScalars.count > 1, segment.unicodeScalars.first == "0" { return nil }
        guard segment.unicodeScalars.count <= 12 else { return Int.max }
        return Int(segment)
    }
}

/// Paths as bindings write them: absolute, or relative to a scope.
public enum A2UIPath {
    /// `relative` resolved against `scope`, as a pointer string. `.` and `""`
    /// are the scope itself.
    public static func resolve(_ relative: String, in scope: String) -> String {
        if relative.hasPrefix("/") { return relative }
        var segments = scope.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        for segment in relative.split(separator: "/", omittingEmptySubsequences: true) {
            if segment == "." { continue }
            if segment == ".." {
                if !segments.isEmpty { segments.removeLast() }
                continue
            }
            segments.append(String(segment))
        }
        return "/" + segments.joined(separator: "/")
    }

    public static func isAbsolute(_ path: String) -> Bool { path.hasPrefix("/") || path.isEmpty }
}

public final class DataModel {
    public private(set) var root: JSONValue
    private var observers: [(id: Int, pointer: A2UIPointer, handler: (JSONValue?) -> Void)] = []
    private var nextId = 0
    private var batchDepth = 0
    /// Every committed write, by the pointer it wrote: what reactive
    /// consumers use to find what they must re-evaluate.
    public let onWrite = A2UIEventSource<A2UIPointer>()
    private var pendingWrites: [A2UIPointer] = []
    private var pendingNotifications: [(Int, JSONValue?)] = []

    /// The serialized size of `root` in UTF-8 bytes, kept as a running
    /// total: each write adds what it writes and takes away what it
    /// replaces, so no write pays for the size of the whole model. Exact for
    /// whole values; a key's quotes and separators are counted as 4 bytes.
    public private(set) var byteCount: Int

    public init(_ initial: JSONValue = .object(JSONObject())) {
        root = initial
        byteCount = initial.serialized().utf8.count
    }

    static func size(_ value: JSONValue?) -> Int { value.map { $0.serialized().utf8.count } ?? 0 }

    /// What `byteCount` would be after writing `value` at `pointer` (nil
    /// deletes), or nil when the write would create containers on its way,
    /// whose size is only known by writing.
    public func byteCount(afterWriting value: JSONValue?, at pointer: A2UIPointer) -> Int? {
        let deleting = value == nil || value?.isNull == true
        guard let last = pointer.segments.last else { return deleting ? 2 : Self.size(value) }
        let parent = Self.rawValue(in: root, at: A2UIPointer(Array(pointer.segments.dropLast())))
        let members: Int
        let isObject: Bool
        switch parent {
        case .object(let object)?: members = object.count; isObject = true
        case .array(let array)?: members = array.count; isObject = false
        default: return nil
        }
        // An array write past the end pads with nulls: leave that to writing.
        if !isObject, let index = A2UIPointer.index(last), index > members { return nil }
        let old: JSONValue? = isObject ? parent?.object?[last] : A2UIPointer.index(last).flatMap { parent?.array?.indices.contains($0) == true ? parent?.array?[$0] : nil }
        // A member's own bytes beyond its value: `"key":` and, unless it is
        // the only one, a comma.
        let overhead = (isObject ? JSONValue.string(last).serialized().utf8.count + 1 : 0)
        var total = byteCount
        if let old {
            total -= Self.size(old)
            if !deleting {
                total += Self.size(value)
            } else if isObject {
                total -= overhead + (members > 1 ? 1 : 0)
            } else {
                total += 4 // a list keeps its length: the item becomes null
            }
        } else if !deleting {
            total += Self.size(value) + overhead + (members > 0 ? 1 : 0)
        }
        return total
    }

    /// The value at `pointer`, a null included.
    static func rawValue(in document: JSONValue, at pointer: A2UIPointer) -> JSONValue? {
        var current = document
        for segment in pointer.segments {
            switch current {
            case .object(let object):
                guard let next = object[segment] else { return nil }
                current = next
            case .array(let array):
                guard let index = A2UIPointer.index(segment), array.indices.contains(index) else { return nil }
                current = array[index]
            default:
                return nil
            }
        }
        return current
    }

    // MARK: reading

    /// The value at `path`, or nil when nothing is there. A null hole reads as
    /// nothing, as an absent key does.
    public func get(_ path: String) throws -> JSONValue? {
        Self.value(in: root, at: try A2UIPointer.parse(path))
    }

    public func get(_ pointer: A2UIPointer) -> JSONValue? {
        Self.value(in: root, at: pointer)
    }

    static func value(in document: JSONValue, at pointer: A2UIPointer) -> JSONValue? {
        var current = document
        for segment in pointer.segments {
            switch current {
            case .object(let object):
                guard let next = object[segment] else { return nil }
                current = next
            case .array(let array):
                guard let index = A2UIPointer.index(segment), array.indices.contains(index) else { return nil }
                current = array[index]
            default:
                return nil
            }
        }
        return current.isNull ? nil : current
    }

    // MARK: writing

    /// Writes `value` at `path`; nil or `.null` deletes.
    public func set(_ path: String, _ value: JSONValue?) throws {
        try set(try A2UIPointer.parse(path), value, text: path)
    }

    public func set(_ pointer: A2UIPointer, _ value: JSONValue?, text: String? = nil) throws {
        let deleting = value == nil || value?.isNull == true
        let label = text ?? pointer.description
        if pointer.segments.isEmpty {
            let next = deleting ? JSONValue.object(JSONObject()) : value!
            byteCount = Self.size(next)
            commit(next, at: pointer)
            return
        }
        // A null write where nothing is creates nothing and tells nobody.
        if deleting, Self.value(in: root, at: pointer) == nil, !Self.holdsExplicitNull(root, pointer) { return }
        let total = byteCount(afterWriting: value, at: pointer)
        let next = try Self.writing(root, pointer.segments[...], deleting ? nil : value, path: label, depth: 0)
        byteCount = total ?? Self.size(next)
        commit(next, at: pointer)
    }

    public func delete(_ path: String) throws { try set(path, nil) }

    /// Several writes that observers see as one: each is told once, at the end,
    /// with the value it then has.
    public func batch(_ body: () throws -> Void) rethrows {
        batchDepth += 1
        defer {
            batchDepth -= 1
            if batchDepth == 0 { flush() }
        }
        try body()
    }

    private static func holdsExplicitNull(_ document: JSONValue, _ pointer: A2UIPointer) -> Bool {
        var current = document
        for segment in pointer.segments {
            switch current {
            case .object(let object):
                guard let next = object[segment] else { return false }
                current = next
            case .array(let array):
                guard let index = A2UIPointer.index(segment), array.indices.contains(index) else { return false }
                current = array[index]
            default:
                return false
            }
        }
        return current.isNull
    }

    private static func writing(
        _ container: JSONValue, _ segments: ArraySlice<String>, _ value: JSONValue?, path: String, depth: Int
    ) throws -> JSONValue {
        let segment = segments.first!
        let rest = segments.dropFirst()
        switch container {
        case .object(var object):
            if rest.isEmpty {
                object[segment] = value
                return .object(object)
            }
            let child = object[segment] ?? .null
            object[segment] = try descend(child, rest, value, path: path, depth: depth)
            return .object(object)
        case .array(var array):
            guard let index = A2UIPointer.index(segment) else {
                throw A2UIError(.data, "Cannot set path '\(path)': non-numeric segment '\(segment)' for a list.")
            }
            guard index <= A2UILimits.maxListIndex else {
                throw A2UIError(.data, "Cannot set path '\(path)': list index \(segment) is above the limit of \(A2UILimits.maxListIndex).")
            }
            if rest.isEmpty {
                if index < array.count {
                    array[index] = value ?? .null
                } else if let value {
                    array.append(contentsOf: repeatElement(.null, count: index - array.count))
                    array.append(value)
                }
                return .array(array)
            }
            let child = index < array.count ? array[index] : .null
            let written = try descend(child, rest, value, path: path, depth: depth)
            if index < array.count {
                array[index] = written
            } else {
                array.append(contentsOf: repeatElement(.null, count: index - array.count))
                array.append(written)
            }
            return .array(array)
        default:
            throw A2UIError(.data, "Cannot set path '\(path)': it goes through a primitive value.")
        }
    }

    private static func descend(
        _ child: JSONValue, _ rest: ArraySlice<String>, _ value: JSONValue?, path: String, depth: Int
    ) throws -> JSONValue {
        switch child {
        case .object, .array:
            return try writing(child, rest, value, path: path, depth: depth + 1)
        case .null:
            // Missing, or an explicit null placeholder: vivify, a list when the
            // next segment is an index.
            if let next = rest.first, A2UIPointer.index(next) != nil {
                return try writing(.array([]), rest, value, path: path, depth: depth + 1)
            }
            return try writing(.object(JSONObject()), rest, value, path: path, depth: depth + 1)
        default:
            throw A2UIError(.data, "Cannot set path '\(path)': it goes through a primitive value.")
        }
    }

    // MARK: observing

    /// Calls `handler` with the new value at `path` each time it changes.
    public func subscribe(_ path: String, _ handler: @escaping (JSONValue?) -> Void) throws -> A2UISubscription {
        subscribe(try A2UIPointer.parse(path), handler)
    }

    public func subscribe(_ pointer: A2UIPointer, _ handler: @escaping (JSONValue?) -> Void) -> A2UISubscription {
        let id = nextId
        nextId += 1
        observers.append((id, pointer, handler))
        return A2UISubscription { [weak self] in self?.observers.removeAll { $0.id == id } }
    }

    public var observerCount: Int { observers.count }

    /// Detaches every observer. The data stays readable.
    public func dispose() {
        observers.removeAll()
        onWrite.removeAll()
        pendingNotifications.removeAll()
    }

    private func commit(_ next: JSONValue, at pointer: A2UIPointer) {
        let old = root
        root = next
        pendingWrites.append(pointer)
        guard !observers.isEmpty else {
            if batchDepth == 0 { flush() }
            return
        }
        let leafChanged = Self.value(in: old, at: pointer) != Self.value(in: next, at: pointer)
            || Self.holdsExplicitNull(old, pointer) != Self.holdsExplicitNull(next, pointer)
        for observer in observers {
            let changed: Bool
            if pointer.hasPrefix(observer.pointer) {
                // The write is at or below the observer: its value changed
                // exactly when the written one did.
                changed = leafChanged
            } else if observer.pointer.hasPrefix(pointer) {
                changed = Self.value(in: old, at: observer.pointer) != Self.value(in: next, at: observer.pointer)
            } else {
                changed = false
            }
            if changed { pendingNotifications.append((observer.id, nil)) }
        }
        if batchDepth == 0 { flush() }
    }

    private func flush() {
        let writes = pendingWrites
        pendingWrites.removeAll()
        var seen = Set<Int>()
        let pending = pendingNotifications.filter { seen.insert($0.0).inserted }
        pendingNotifications.removeAll()
        for (id, _) in pending {
            guard let observer = observers.first(where: { $0.id == id }) else { continue }
            observer.handler(Self.value(in: root, at: observer.pointer))
        }
        for write in writes { onWrite.emit(write) }
    }
}
