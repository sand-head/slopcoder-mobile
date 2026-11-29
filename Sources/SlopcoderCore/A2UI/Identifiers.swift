// UAX #31 identifiers: `^[\p{XID_Start}_][\p{XID_Continue}]*$`.
//
// Component names, function names, argument and property names, component
// ids and extension keys must all be identifiers (protocol §"Catalog Entity
// Naming Rules"). The predicates come from the standard library's own Unicode
// tables, never from hand-kept ranges, and the scan is by code point so an
// astral character such as 𝑥 is one character, as UAX #31 sees it.

import Foundation

public enum A2UIIdentifier {
    public static func isValid(_ name: String) -> Bool {
        var scalars = name.unicodeScalars.makeIterator()
        guard let first = scalars.next() else { return false }
        guard first == "_" || first.properties.isXIDStart else { return false }
        while let next = scalars.next() {
            guard next.properties.isXIDContinue else { return false }
        }
        return true
    }

    /// The single-`@` directive rule: `^@([^@]|$)`. `@@path` is an escape.
    public static func isReservedKey(_ key: String) -> Bool {
        let scalars = Array(key.unicodeScalars.prefix(2))
        guard scalars.first == "@" else { return false }
        return scalars.count == 1 || scalars[1] != "@"
    }

    /// `@@path` → `@path`; any other key as it is.
    public static func unescape(_ key: String) -> String {
        key.hasPrefix("@@") ? String(key.dropFirst()) : key
    }
}
