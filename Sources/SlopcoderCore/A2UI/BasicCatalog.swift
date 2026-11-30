// The basic catalog's renderer functions (catalogs/basic/v1, implementation
// guide §2). `A2UIBasicCatalog.catalog` is the published document with these
// attached; `formatString` is evaluated by the evaluator itself, since it
// reads its template against the data context.

import Foundation

public enum A2UIBasicCatalog {
    /// The published v1.0 basic catalog, with its functions implemented.
    public static let catalog: A2UICatalog = {
        let declared = (try? A2UICatalog.fromJSON(A2UISchemas.basicCatalogDocument))
            ?? (try? A2UICatalog.fromJSON(["catalogId": .string(A2UISchemas.basicCatalogId), "protocolVersion": "1.0"]))!
        return declared.adding(implementations)
    }()

    static func valid(_ flag: Bool) -> JSONValue { ["valid": .bool(flag)] }

    static func atLeastTwo(_ arguments: JSONObject, _ name: String) throws {
        guard (arguments["values"]?.array?.count ?? 0) >= 2 else {
            throw A2UIError(.expression, "\(name) takes a list of at least two values.")
        }
    }

    public static let implementations: [String: A2UIFunctionImplementation] = [
        "formatString": .template,
        "required": A2UIFunctionImplementation { arguments, _ in
            switch arguments["value"] {
            case nil, .null?: return valid(false)
            case .string(let text)?: return valid(!text.isEmpty)
            case .array(let items)?: return valid(!items.isEmpty)
            default: return valid(true)
            }
        },
        "regex": A2UIFunctionImplementation { arguments, _ in
            let pattern = arguments["pattern"]?.string ?? ""
            let regex = try A2UIRegexCache.compile(pattern)
            let value = A2UINumberText.interpolated(arguments["value"])
            guard value.unicodeScalars.count <= A2UILimits.maxRegexValueLength else { return valid(false) }
            return valid(try regex.test(value))
        },
        "length": A2UIFunctionImplementation { arguments, _ in
            let count: Int
            switch arguments["value"] {
            case nil, .null?: count = 0
            case .array(let items)?: count = items.count
            case .string(let text)?: count = text.unicodeScalars.count
            case let other?: count = A2UINumberText.interpolated(other).unicodeScalars.count
            }
            if let minimum = arguments["min"]?.double, Double(count) < minimum { return valid(false) }
            if let maximum = arguments["max"]?.double, Double(count) > maximum { return valid(false) }
            return valid(true)
        },
        "numeric": A2UIFunctionImplementation { arguments, _ in
            guard let number = A2UICoercion.number(arguments["value"], strict: true) else { return valid(false) }
            if let minimum = arguments["min"]?.double, number < minimum { return valid(false) }
            if let maximum = arguments["max"]?.double, number > maximum { return valid(false) }
            return valid(true)
        },
        "email": A2UIFunctionImplementation { arguments, _ in
            guard A2UICoercion.isEmail(A2UINumberText.interpolated(arguments["value"])) else {
                return [
                    "valid": false, "code": "INVALID_EMAIL",
                    "message": "Please enter a valid email address (e.g. user@example.com).", "severity": "error",
                ]
            }
            return valid(true)
        },
        "formatNumber": A2UIFunctionImplementation { arguments, _ in
            let value = A2UICoercion.number(arguments["value"], strict: false) ?? 0
            let decimals = arguments["decimals"].flatMap { A2UICoercion.number($0, strict: false) }.map { Int($0) }
            let grouping = arguments["grouping"].map { A2UICoercion.bool($0) } ?? true
            return .string(A2UILocaleRules.number(value, decimals: decimals, grouping: grouping))
        },
        "formatCurrency": A2UIFunctionImplementation { arguments, _ in
            let value = A2UICoercion.number(arguments["value"], strict: false) ?? 0
            let decimals = arguments["decimals"].flatMap { A2UICoercion.number($0, strict: false) }.map { Int($0) }
            let grouping = arguments["grouping"].map { A2UICoercion.bool($0) } ?? true
            let code = arguments["currency"]?.string ?? "USD"
            return .string(A2UILocaleRules.currency(value, code: code, decimals: decimals, grouping: grouping))
        },
        "formatDate": A2UIFunctionImplementation { arguments, _ in
            guard let value = arguments["value"], let date = A2UIDateTime.parse(value) else { return "" }
            return .string(date.format(arguments["format"]?.string ?? "ISO"))
        },
        "pluralize": A2UIFunctionImplementation { arguments, _ in
            let count = A2UICoercion.number(arguments["value"], strict: false) ?? 0
            let exact = count == 0 ? "zero" : count == 1 ? "one" : count == 2 ? "two" : nil
            if let exact, let text = arguments[exact] { return .string(A2UINumberText.interpolated(text)) }
            let category = A2UILocaleRules.pluralCategory(count)
            return .string(A2UINumberText.interpolated(arguments[category] ?? arguments["other"]))
        },
        "openUrl": A2UIFunctionImplementation { arguments, context in
            let text = arguments["url"]?.string ?? ""
            guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host != nil else {
                throw A2UIError(.expression, "openUrl refuses '\(text)': only http and https URLs open.")
            }
            if let open = context.openURL, !open(url) {
                throw A2UIError(.rpc, "openUrl could not open '\(text)'.")
            }
            return .null
        },
        "and": A2UIFunctionImplementation { arguments, _ in
            try atLeastTwo(arguments, "and")
            return .bool((arguments["values"]?.arrayValue ?? []).allSatisfy { A2UICoercion.bool($0) })
        },
        "or": A2UIFunctionImplementation { arguments, _ in
            try atLeastTwo(arguments, "or")
            return .bool((arguments["values"]?.arrayValue ?? []).contains { A2UICoercion.bool($0) })
        },
        "not": A2UIFunctionImplementation { arguments, _ in
            .bool(!A2UICoercion.bool(arguments["value"]))
        },
    ]
}

/// slopcoder's transcript catalog: components only, no functions.
public enum A2UITranscriptCatalog {
    public static let catalog: A2UICatalog = (try? A2UICatalog.fromJSON(A2UISchemas.transcriptCatalogDocument))
        ?? (try? A2UICatalog.fromJSON(["catalogId": .string(ToolCardSurface.catalogId), "protocolVersion": "1.0"]))!

    /// What every surface in the app is drawn with: the basic catalog, then this one.
    public static let withBasic: [A2UICatalog] = [A2UIBasicCatalog.catalog, catalog]
}

/// Compiled dialect patterns, kept so a check re-run per keystroke does not
/// re-parse its pattern.
enum A2UIRegexCache {
    private static let cache = Locked([String: A2UIRegex]())

    static func compile(_ pattern: String) throws -> A2UIRegex {
        if let hit = cache.withLock({ $0[pattern] }) { return hit }
        let regex = try A2UIRegex(pattern, dialect: .dialect)
        cache.withLock { store in
            if store.count > 256 { store.removeAll() }
            store[pattern] = regex
        }
        return regex
    }
}

/// The protocol's coercions (protocol §"DynamicBoolean and CheckRule
/// Coercion", blueprint "Type Coercion Standards").
public enum A2UICoercion {
    /// A resolved `DynamicBoolean`.
    public static func bool(_ value: JSONValue?) -> Bool {
        switch value {
        case .bool(let flag)?: return flag
        case .string(let text)?: return text.lowercased() == "true"
        case .number(let number)?: return number != 0 && !number.isNaN
        case .object(let object)?:
            if case .bool(let flag)? = object["valid"] { return flag }
            return false
        default: return false
        }
    }

    /// A number, or nil. `strict` refuses what does not parse; otherwise
    /// null and unparseable strings read as 0.
    public static func number(_ value: JSONValue?, strict: Bool) -> Double? {
        switch value {
        case .number(let number)?: return number
        case .string(let text)?:
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if let parsed = Double(trimmed), parsed.isFinite, !trimmed.isEmpty,
               trimmed.unicodeScalars.allSatisfy({ $0.isASCII && "0123456789+-.eE".unicodeScalars.contains($0) }) {
                return parsed
            }
            return strict ? nil : 0
        case .bool(let flag)?: return strict ? nil : (flag ? 1 : 0)
        case nil, .null?: return strict ? nil : 0
        default: return strict ? nil : 0
        }
    }

    /// `^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$`, without a regex:
    /// upstream's Python implementation (and the C# core's), not the looser
    /// pattern in the implementation guide. As in Python and .NET, `$` also
    /// matches before one final newline.
    static func isEmail(_ text: String) -> Bool {
        var scalars = Array(text.unicodeScalars)
        if scalars.last == "\n" { scalars.removeLast() }
        func letter(_ c: Unicode.Scalar) -> Bool { ("a"..."z").contains(c) || ("A"..."Z").contains(c) }
        func digit(_ c: Unicode.Scalar) -> Bool { ("0"..."9").contains(c) }
        guard let at = scalars.firstIndex(of: "@"), at > 0 else { return false }
        let local = scalars[..<at], domain = Array(scalars[(at + 1)...])
        guard local.allSatisfy({ letter($0) || digit($0) || "._%+-".unicodeScalars.contains($0) }) else { return false }
        guard domain.allSatisfy({ letter($0) || digit($0) || $0 == "." || $0 == "-" }) else { return false }
        // The top-level part is letters only, so it follows the last dot.
        guard let dot = domain.lastIndex(of: "."), dot > 0 else { return false }
        let top = domain[(dot + 1)...]
        return top.count >= 2 && top.allSatisfy(letter)
    }

    /// Whether a value is a `ValidationResult`: an object with a boolean `valid`.
    public static func isValidationResult(_ value: JSONValue?) -> Bool {
        if case .bool? = value?["valid"] { return value?.object != nil }
        return false
    }
}
