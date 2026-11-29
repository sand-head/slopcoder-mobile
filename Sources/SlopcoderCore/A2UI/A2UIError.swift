// The A2UI core's errors, after `a2ui.core.exceptions` in the upstream
// blueprint (`blueprints/modules/a2ui_core.blueprint.md` §G).
//
// The blueprint has a class hierarchy; Swift gets one struct with a `kind`,
// and `is(_:)` answers the hierarchy's questions: an integrity or recursion
// error *is* a validation error, as `A2uiIntegrityError` and
// `A2uiRecursionError` derive from `A2uiValidationError` there. Everything the
// core throws is an `A2UIError`, so a caller never has to catch a stray
// language error raised by agent-authored input.

import Foundation

/// One problem found while validating, with where it is.
public struct A2UIErrorDetail: Hashable, Sendable {
    /// A JSON Pointer, relative to whatever the error's `path` is relative to.
    public var path: String
    /// `missing_field`, `type_mismatch`, `invalid_value`, `unknown_field`,
    /// `UNALLOWED_PARENT`, ... — stable, for machines.
    public var code: String
    public var message: String
    public var surfaceId: String?

    public init(path: String, code: String, message: String, surfaceId: String? = nil) {
        self.path = path
        self.code = code
        self.message = message
        self.surfaceId = surfaceId
    }
}

public struct A2UIError: Error, Hashable, Sendable, CustomStringConvertible {
    public enum Kind: String, Hashable, Sendable {
        case validation, integrity, recursion, catalog, data, expression, state, parse, rpc
    }

    public var kind: Kind
    public var message: String
    /// The wire code to report it with, when it differs from the kind's default
    /// (`UNALLOWED_PARENT`, an RPC code such as `TIMEOUT`).
    public var code: String?
    public var surfaceId: String?
    public var functionCallId: String?
    /// A JSON Pointer to the offending field, relative to the message body.
    public var path: String?
    public var details: [A2UIErrorDetail]

    public init(
        _ kind: Kind, _ message: String, code: String? = nil, surfaceId: String? = nil,
        functionCallId: String? = nil, path: String? = nil, details: [A2UIErrorDetail] = []
    ) {
        self.kind = kind
        self.message = message
        self.code = code
        self.surfaceId = surfaceId
        self.functionCallId = functionCallId
        self.path = path
        self.details = details
    }

    public var description: String { "\(kind): \(message)" }

    /// The blueprint's inheritance: integrity and recursion errors are
    /// validation errors.
    public func `is`(_ other: Kind) -> Bool {
        if kind == other { return true }
        return other == .validation && (kind == .integrity || kind == .recursion)
    }

    /// The code the outbound `error` message carries.
    public var wireCode: String {
        if let code { return code }
        switch kind {
        case .validation, .parse: return "VALIDATION_FAILED"
        case .integrity, .state: return "INTEGRITY_ERROR"
        case .recursion: return "RECURSION_LIMIT_EXCEEDED"
        case .catalog: return "CATALOG_NOT_FOUND"
        case .data: return "DATA_ERROR"
        case .expression: return "EXPRESSION_ERROR"
        case .rpc: return "EXECUTION_ERROR"
        }
    }

    func with(surfaceId: String?) -> A2UIError {
        var copy = self
        if copy.surfaceId == nil { copy.surfaceId = surfaceId }
        return copy
    }

    func prefixingPath(_ prefix: String) -> A2UIError {
        var copy = self
        copy.path = prefix + (path ?? "")
        copy.details = details.map {
            var detail = $0
            detail.path = prefix + detail.path
            return detail
        }
        return copy
    }
}

/// The RPC layer's error codes (`RpcErrorCode`).
public enum A2UIRpcCode {
    public static let invalidFunctionCall = "INVALID_FUNCTION_CALL"
    public static let executionError = "EXECUTION_ERROR"
    public static let timeout = "TIMEOUT"
    public static let cancelled = "CANCELLED"
    public static let disposed = "DISPOSED"
    public static let duplicate = "DUPLICATE"
    public static let noListener = "NO_LISTENER"
}

/// The limits the spec and blueprint fix, in one place.
public enum A2UILimits {
    /// Per-message JSON nesting, the component graph's depth, and call nesting.
    public static let maxDepth = 50
    /// How deep a resolved tree goes before a branch is cut as cyclic: the C#
    /// resolver's `MaxTreeDepth`, deeper than validation allows, so whatever
    /// validated resolves.
    public static let maxResolvedDepth = 64
    /// The highest list index a data model write may create.
    public static let maxListIndex = 10_000
    public static let maxPatternLength = 256
    public static let maxRegexValueLength = 4_096
    /// Backtracking steps one regex match may take before it gives up.
    public static let regexStepBudget = 1_000_000
    public static let maxExpressionLength = 10_000
    public static let maxExpressionParts = 1_000
}
