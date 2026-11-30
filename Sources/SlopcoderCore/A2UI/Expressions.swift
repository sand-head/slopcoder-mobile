// The `formatString` template language (protocol §"The formatString
// function"): literal text with `${...}` interpolations, each a literal, a
// data path, a function call with named arguments, or another interpolation.
// `\${` is a literal `${`.
//
// The grammar is written out here, numbers included, rather than handed to
// the platform's parsers, so every SDK reads a template the same way. Nesting
// is bounded (100 levels, interpolations and call arguments alike), and so
// are a template's length and number of parts.

import Foundation

public indirect enum A2UIExpression: Hashable, Sendable {
    case literal(JSONValue)
    case path(String)
    case call(name: String, arguments: [A2UIExpressionArgument])
}

public struct A2UIExpressionArgument: Hashable, Sendable {
    public var name: String
    public var value: A2UIExpression
}

public enum A2UITemplatePart: Hashable, Sendable {
    case text(String)
    case expression(A2UIExpression)
}

public enum A2UITemplate {
    public static let maxDepth = 100

    /// Parses a template. Throws `.expression` with the reason.
    public static func parse(_ text: String) throws -> [A2UITemplatePart] {
        let scalars = Array(text.unicodeScalars)
        guard scalars.count <= A2UILimits.maxExpressionLength else {
            throw A2UIError(.expression, "The template is longer than \(A2UILimits.maxExpressionLength) characters.")
        }
        var parser = Parser(scalars: scalars)
        let parts = try parser.template()
        guard parts.count <= A2UILimits.maxExpressionParts else {
            throw A2UIError(.expression, "The template has more than \(A2UILimits.maxExpressionParts) parts.")
        }
        return parts
    }

    private struct Parser {
        let scalars: [Unicode.Scalar]
        var index = 0

        var current: Unicode.Scalar? { index < scalars.count ? scalars[index] : nil }

        func peek(_ offset: Int) -> Unicode.Scalar? { index + offset < scalars.count ? scalars[index + offset] : nil }

        mutating func template() throws -> [A2UITemplatePart] {
            var parts: [A2UITemplatePart] = []
            var text = String.UnicodeScalarView()
            func flush() {
                if !text.isEmpty {
                    parts.append(.text(String(text)))
                    text = String.UnicodeScalarView()
                }
            }
            while let scalar = current {
                if scalar == "\\", peek(1) == "$", peek(2) == "{" {
                    text.append("$")
                    text.append("{")
                    index += 3
                } else if scalar == "$", peek(1) == "{" {
                    flush()
                    index += 2
                    let expression = try interpolation(depth: 1)
                    if case .literal(.null) = expression { continue }
                    parts.append(.expression(expression))
                    if parts.count > A2UILimits.maxExpressionParts {
                        throw A2UIError(.expression, "The template has more than \(A2UILimits.maxExpressionParts) parts.")
                    }
                } else {
                    text.append(scalar)
                    index += 1
                }
            }
            flush()
            return parts
        }

        /// After a `${`: one expression and its closing brace.
        mutating func interpolation(depth: Int) throws -> A2UIExpression {
            guard depth <= maxDepth else { throw A2UIError(.expression, "Max recursion depth of \(maxDepth) exceeded in the template.") }
            skipSpace()
            guard current != nil else { throw A2UIError(.expression, "Unclosed interpolation: '${' has no closing '}'.") }
            let expression = try self.expression(depth: depth)
            skipSpace()
            guard let scalar = current else { throw A2UIError(.expression, "Unclosed interpolation: '${' has no closing '}'.") }
            guard scalar == "}" else { throw A2UIError(.expression, "Unexpected characters at \(index) in the template: '\(scalar)'.") }
            index += 1
            return expression
        }

        mutating func skipSpace() {
            while let scalar = current, scalar.properties.isWhitespace { index += 1 }
        }

        static func isPathScalar(_ scalar: Unicode.Scalar) -> Bool {
            scalar == "/" || scalar == "." || scalar == "-" || scalar == "@" || scalar == "~" || scalar.properties.isXIDContinue
        }

        mutating func expression(depth: Int) throws -> A2UIExpression {
            guard depth <= maxDepth else { throw A2UIError(.expression, "Max recursion depth of \(maxDepth) exceeded in the template.") }
            guard let scalar = current else { throw A2UIError(.expression, "Unclosed interpolation: the template ends inside an expression.") }
            if scalar == "$", peek(1) == "{" {
                index += 2
                return try interpolation(depth: depth + 1)
            }
            if scalar == "'" || scalar == "\"" { return .literal(.string(try string(quote: scalar))) }
            if startsNumber() { return .literal(.number(try number())) }
            // A path, a keyword or a function name.
            let start = index
            while let next = current, Self.isPathScalar(next) { index += 1 }
            let token = String(String.UnicodeScalarView(scalars[start..<index]))
            guard !token.isEmpty else { throw A2UIError(.expression, "Unexpected characters at \(index) in the template: '\(scalar)'.") }
            if current == "(" {
                index += 1
                return try call(token, depth: depth)
            }
            switch token {
            case "true": return .literal(true)
            case "false": return .literal(false)
            case "null": return .literal(.null)
            default: return .path(token)
            }
        }

        func startsNumber() -> Bool {
            var offset = 0
            if let sign = peek(0), sign == "+" || sign == "-" { offset = 1 }
            guard let first = peek(offset) else { return false }
            if ("0"..."9").contains(first) { return true }
            if first == ".", let digit = peek(offset + 1), ("0"..."9").contains(digit) { return true }
            return false
        }

        mutating func number() throws -> Double {
            let start = index
            if let sign = current, sign == "+" || sign == "-" { index += 1 }
            var sawPoint = false
            var invalid = false
            while let scalar = current, ("0"..."9").contains(scalar) || scalar == "." {
                if scalar == "." {
                    if sawPoint { invalid = true }
                    sawPoint = true
                }
                index += 1
            }
            if let scalar = current, scalar == "e" || scalar == "E" {
                index += 1
                if let sign = current, sign == "+" || sign == "-" { index += 1 }
                var digits = 0
                while let scalar = current, ("0"..."9").contains(scalar) { index += 1; digits += 1 }
                if digits == 0 { invalid = true }
            }
            let text = String(String.UnicodeScalarView(scalars[start..<index]))
            if invalid { throw A2UIError(.expression, "Invalid number literal '\(text)'.") }
            if let next = current, next.properties.isXIDContinue || next == "." || next == "/" {
                throw A2UIError(.expression, "Unexpected characters after the number '\(text)' in the template.")
            }
            var normalized = text
            if normalized.hasPrefix("+") { normalized.removeFirst() }
            if normalized.hasPrefix("-.") { normalized = "-0." + normalized.dropFirst(2) }
            if normalized.hasPrefix(".") { normalized = "0" + normalized }
            normalized = normalized.replacingOccurrences(of: ".e", with: ".0e").replacingOccurrences(of: ".E", with: ".0E")
            if normalized.hasSuffix(".") { normalized += "0" }
            guard let value = Double(normalized) else { throw A2UIError(.expression, "Invalid number literal '\(text)'.") }
            guard value.isFinite else { throw A2UIError(.expression, "The number '\(text)' is out of range.") }
            return value == 0 ? 0 : value
        }

        mutating func string(quote: Unicode.Scalar) throws -> String {
            index += 1
            var out = String.UnicodeScalarView()
            while let scalar = current {
                index += 1
                if scalar == quote { return String(out) }
                if scalar == "\\" {
                    guard let escaped = current else { break }
                    index += 1
                    switch escaped {
                    case "n": out.append("\n")
                    case "t": out.append("\t")
                    case "r": out.append("\r")
                    default: out.append(escaped)
                    }
                    continue
                }
                out.append(scalar)
            }
            throw A2UIError(.expression, "Unclosed interpolation: a string literal is not closed.")
        }

        mutating func call(_ name: String, depth: Int) throws -> A2UIExpression {
            var arguments: [A2UIExpressionArgument] = []
            skipSpace()
            if current == ")" {
                index += 1
                return .call(name: name, arguments: [])
            }
            while true {
                skipSpace()
                let start = index
                if let first = current, first == "_" || first.properties.isXIDStart {
                    index += 1
                    while let next = current, next.properties.isXIDContinue { index += 1 }
                }
                let argument = String(String.UnicodeScalarView(scalars[start..<index]))
                skipSpace()
                guard current == ":", !argument.isEmpty else {
                    throw A2UIError(.expression, "Expected ':' after argument name '\(argument)' in a call to '\(name)'.")
                }
                index += 1
                skipSpace()
                let value = try expression(depth: depth + 1)
                arguments.append(A2UIExpressionArgument(name: argument, value: value))
                skipSpace()
                if current == "," {
                    index += 1
                    skipSpace()
                    if current == ")" {
                        index += 1
                        return .call(name: name, arguments: arguments)
                    }
                    continue
                }
                if current == ")" {
                    index += 1
                    return .call(name: name, arguments: arguments)
                }
                throw A2UIError(.expression, "Expected ',' or ')' after function arguments in a call to '\(name)'.")
            }
        }
    }
}
