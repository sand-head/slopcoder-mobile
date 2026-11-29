// Formatting, written out by hand so Linux and iOS give the same answer: a
// number as JavaScript's `String(n)` prints it (the protocol's "standard
// string representation", which every client compares against), and the
// en_US rules behind formatNumber, formatCurrency, formatDate and pluralize.
//
// The locale is one seam, `A2UILocaleRules`: en_US today, with no locale in
// the public API yet. Foundation's formatters are not used, because their
// output differs between swift-corelibs-foundation and Apple's Foundation and
// between ICU versions.

import Foundation

public enum A2UINumberText {
    /// `Number.prototype.toString()` for a finite double.
    public static func javascript(_ value: Double) -> String {
        if value.isNaN { return "NaN" }
        if value.isInfinite { return value < 0 ? "-Infinity" : "Infinity" }
        if value == 0 { return "0" }
        let (digits, exponent) = shortestDigits(abs(value))
        let sign = value < 0 ? "-" : ""
        let k = digits.count
        let n = exponent // position of the decimal point: value = 0.d1d2... × 10^n
        if k <= n, n <= 21 {
            return sign + digits + String(repeating: "0", count: n - k)
        }
        if 0 < n, n <= 21 {
            return sign + String(digits.prefix(n)) + "." + String(digits.dropFirst(n))
        }
        if -6 < n, n <= 0 {
            return sign + "0." + String(repeating: "0", count: -n) + digits
        }
        let e = n - 1
        let exponentText = e >= 0 ? "+\(e)" : "\(e)"
        if k == 1 { return sign + digits + "e" + exponentText }
        return sign + String(digits.prefix(1)) + "." + String(digits.dropFirst()) + "e" + exponentText
    }

    /// The shortest round-tripping decimal digits of `value` (> 0) and where
    /// the point goes, read off Swift's own shortest description.
    static func shortestDigits(_ value: Double) -> (String, Int) {
        var text = "\(value)"
        var exponent = 0
        if let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            exponent = Int(text[text.index(after: e)...]) ?? 0
            text = String(text[..<e])
        }
        var integer = text
        var fraction = ""
        if let dot = text.firstIndex(of: ".") {
            integer = String(text[..<dot])
            fraction = String(text[text.index(after: dot)...])
        }
        var digits = integer + fraction
        var point = integer.count + exponent
        while digits.hasPrefix("0"), digits.count > 1 {
            digits.removeFirst()
            point -= 1
        }
        while digits.hasSuffix("0"), digits.count > 1 { digits.removeLast() }
        return (digits, point)
    }

    /// A value as a template interpolates it: strings as they are, numbers
    /// and booleans in their standard form, null and absent as nothing, and
    /// objects and arrays as JSON.
    public static func interpolated(_ value: JSONValue?) -> String {
        switch value {
        case nil, .null?: return ""
        case .string(let text)?: return text
        case .number(let number)?: return javascript(number)
        case .bool(let flag)?: return flag ? "true" : "false"
        case let other?: return stringify(other)
        }
    }

    /// `JSON.stringify`, with JavaScript's numbers.
    static func stringify(_ value: JSONValue) -> String {
        switch value {
        case .null: return "null"
        case .bool(let flag): return flag ? "true" : "false"
        case .number(let number): return number.isFinite ? javascript(number) : "null"
        case .string: return value.serialized()
        case .array(let items): return "[" + items.map(stringify).joined(separator: ",") + "]"
        case .object(let object):
            return "{" + object.entries.map { JSONValue.string($0.key).serialized() + ":" + stringify($0.value) }.joined(separator: ",") + "}"
        }
    }
}

/// The en_US rules.
enum A2UILocaleRules {
    static let groupingSeparator = ","
    static let decimalSeparator = "."

    /// `value` rounded half away from zero to `decimals` places, as digits.
    /// A minimum fraction length keeps trailing zeros; beyond it they go.
    static func decimal(_ value: Double, minFraction: Int, maxFraction: Int, grouping: Bool) -> String {
        guard value.isFinite else { return value.isNaN ? "NaN" : (value < 0 ? "-∞" : "∞") }
        let maxFraction = max(0, min(maxFraction, 20))
        let minFraction = max(0, min(minFraction, maxFraction))
        let negative = value < 0
        // Round on the shortest decimal digits, so 1.005 is the 1.005 a
        // person wrote rather than its binary neighbour.
        let (digits, point) = A2UINumberText.shortestDigits(abs(value))
        var integerDigits: [Int]
        var fractionDigits: [Int]
        let all = digits.compactMap { $0.wholeNumberValue }
        if point >= all.count {
            integerDigits = all + Array(repeating: 0, count: point - all.count)
            fractionDigits = []
        } else if point <= 0 {
            integerDigits = [0]
            fractionDigits = Array(repeating: 0, count: -point) + all
        } else {
            integerDigits = Array(all[0..<point])
            fractionDigits = Array(all[point...])
        }
        if fractionDigits.count > maxFraction {
            let roundUp = fractionDigits[maxFraction] >= 5
            fractionDigits = Array(fractionDigits.prefix(maxFraction))
            if roundUp {
                var carry = 1
                for index in fractionDigits.indices.reversed() where carry > 0 {
                    let sum = fractionDigits[index] + carry
                    fractionDigits[index] = sum % 10
                    carry = sum / 10
                }
                for index in integerDigits.indices.reversed() where carry > 0 {
                    let sum = integerDigits[index] + carry
                    integerDigits[index] = sum % 10
                    carry = sum / 10
                }
                if carry > 0 { integerDigits.insert(carry, at: 0) }
            }
        }
        while fractionDigits.count > minFraction, fractionDigits.last == 0 { fractionDigits.removeLast() }
        while fractionDigits.count < minFraction { fractionDigits.append(0) }
        while integerDigits.count > 1, integerDigits.first == 0 { integerDigits.removeFirst() }
        var integer = integerDigits.map(String.init).joined()
        if grouping, integer.count > 3 {
            var grouped = ""
            for (offset, character) in integer.enumerated() {
                if offset > 0, (integer.count - offset) % 3 == 0 { grouped += groupingSeparator }
                grouped.append(character)
            }
            integer = grouped
        }
        let body = fractionDigits.isEmpty ? integer : integer + decimalSeparator + fractionDigits.map(String.init).joined()
        let isZero = integerDigits.allSatisfy { $0 == 0 } && fractionDigits.allSatisfy { $0 == 0 }
        return (negative && !isZero ? "-" : "") + body
    }

    static func number(_ value: Double, decimals: Int?, grouping: Bool) -> String {
        if let decimals { return decimal(value, minFraction: decimals, maxFraction: decimals, grouping: grouping) }
        return decimal(value, minFraction: 0, maxFraction: 3, grouping: grouping)
    }

    /// Symbols and minor units for the currencies a person meets most; any
    /// other code is written before the amount, as `Intl` does.
    static let currencies: [String: (symbol: String, digits: Int)] = [
        "USD": ("$", 2), "EUR": ("€", 2), "GBP": ("£", 2), "JPY": ("¥", 0), "CNY": ("CN¥", 2), "INR": ("₹", 2),
        "CAD": ("CA$", 2), "AUD": ("A$", 2), "CHF": ("CHF\u{00A0}", 2), "KRW": ("₩", 0), "BRL": ("R$", 2),
        "MXN": ("MX$", 2), "SEK": ("SEK\u{00A0}", 2), "NZD": ("NZ$", 2), "HKD": ("HK$", 2), "ILS": ("₪", 2),
    ]

    static func currency(_ value: Double, code: String, decimals: Int?, grouping: Bool) -> String {
        let upper = code.uppercased()
        let known = currencies[upper]
        let places = decimals ?? known?.digits ?? 2
        let amount = decimal(abs(value), minFraction: places, maxFraction: places, grouping: grouping)
        let symbol = known?.symbol ?? upper + "\u{00A0}"
        let zero = decimal(abs(value), minFraction: places, maxFraction: places, grouping: false).allSatisfy { $0 == "0" || $0 == "." }
        return (value < 0 && !zero ? "-" : "") + symbol + amount
    }

    /// English plural categories: `one` for exactly 1, `other` otherwise.
    static func pluralCategory(_ value: Double) -> String {
        value == 1 ? "one" : "other"
    }

    static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
    static let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
}

/// A calendar date and wall-clock time, as written: no time zone arithmetic
/// except for `ISO`, which is UTC.
struct A2UIDateTime: Hashable, Sendable {
    var year: Int
    var month: Int
    var day: Int
    var hour = 0
    var minute = 0
    var second = 0
    var millisecond = 0
    /// Minutes east of UTC, when the value carried an offset.
    var offset: Int?

    static func parse(_ value: JSONValue) -> A2UIDateTime? {
        switch value {
        case .number(let milliseconds):
            guard milliseconds.isFinite, abs(milliseconds) < 8.64e15 else { return nil }
            return fromEpoch(milliseconds)
        case .string(let text):
            return parse(text)
        default:
            return nil
        }
    }

    static func fromEpoch(_ milliseconds: Double) -> A2UIDateTime {
        let total = Int64(milliseconds.rounded(.down))
        var days = Int(floorDiv(total, 86_400_000))
        let rest = Int(total - Int64(days) * 86_400_000)
        // Civil from days (Howard Hinnant's algorithm).
        days += 719_468
        let era = (days >= 0 ? days : days - 146_096) / 146_097
        let doe = days - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        let year = yoe + era * 400 + (month <= 2 ? 1 : 0)
        return A2UIDateTime(
            year: year, month: month, day: day, hour: rest / 3_600_000, minute: rest / 60_000 % 60,
            second: rest / 1000 % 60, millisecond: rest % 1000, offset: 0
        )
    }

    private static func floorDiv(_ a: Int64, _ b: Int64) -> Int64 {
        a >= 0 ? a / b : -((-a + b - 1) / b)
    }

    /// `YYYY-MM-DD`, optionally `THH:mm[:ss[.sss]]`, optionally `Z` or `±HH:mm`.
    static func parse(_ text: String) -> A2UIDateTime? {
        let s = Array(text.trimmingCharacters(in: .whitespaces).unicodeScalars)
        var i = 0
        func digits(_ count: Int) -> Int? {
            guard i + count <= s.count else { return nil }
            var value = 0
            for offset in 0..<count {
                guard let digit = s[i + offset].properties.numericType == .decimal ? Int(String(s[i + offset])) : nil,
                      s[i + offset].isASCII else { return nil }
                value = value * 10 + digit
            }
            i += count
            return value
        }
        func expect(_ scalar: Unicode.Scalar) -> Bool {
            guard i < s.count, s[i] == scalar else { return false }
            i += 1
            return true
        }
        guard let year = digits(4), expect("-"), let month = digits(2), expect("-"), let day = digits(2) else { return nil }
        var result = A2UIDateTime(year: year, month: month, day: day)
        if i < s.count, s[i] == "T" || s[i] == " " {
            i += 1
            guard let hour = digits(2), expect(":"), let minute = digits(2) else { return nil }
            result.hour = hour
            result.minute = minute
            if expect(":") {
                guard let second = digits(2) else { return nil }
                result.second = second
                if expect(".") {
                    var fraction = ""
                    while i < s.count, s[i].isASCII, ("0"..."9").contains(s[i]) {
                        fraction.unicodeScalars.append(s[i])
                        i += 1
                    }
                    guard !fraction.isEmpty else { return nil }
                    result.millisecond = Int((fraction + "00").prefix(3)) ?? 0
                }
            }
            if expect("Z") {
                result.offset = 0
            } else if i < s.count, s[i] == "+" || s[i] == "-" {
                let sign = s[i] == "-" ? -1 : 1
                i += 1
                guard let hours = digits(2) else { return nil }
                _ = expect(":")
                guard let minutes = digits(2) else { return nil }
                result.offset = sign * (hours * 60 + minutes)
            }
        }
        guard i == s.count, result.isValid else { return nil }
        return result
    }

    static func daysIn(_ month: Int, of year: Int) -> Int {
        switch month {
        case 2: return (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    var isValid: Bool {
        (1...12).contains(month) && day >= 1 && day <= Self.daysIn(month, of: year)
            && (0...23).contains(hour) && (0...59).contains(minute) && (0...59).contains(second)
    }

    /// 0 for Sunday.
    var weekday: Int {
        // Sakamoto's method.
        let t = [0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4]
        let y = month < 3 ? year - 1 : year
        return (y + y / 4 - y / 100 + y / 400 + t[month - 1] + day) % 7
    }

    /// Milliseconds since the epoch, for `ISO`.
    var epochMilliseconds: Int64 {
        let y = Int64(month <= 2 ? year - 1 : year)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let m = Int64(month)
        let doy = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + Int64(day) - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146_097 + doe - 719_468
        let local = days * 86_400_000 + Int64(hour) * 3_600_000 + Int64(minute) * 60_000 + Int64(second) * 1000 + Int64(millisecond)
        return local - Int64(offset ?? 0) * 60_000
    }

    /// The value formatted with a Unicode TR35 pattern, in en_US.
    func format(_ pattern: String) -> String {
        if pattern == "ISO" {
            let utc = A2UIDateTime.fromEpoch(Double(epochMilliseconds))
            return String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ", utc.year, utc.month, utc.day, utc.hour, utc.minute, utc.second, utc.millisecond)
        }
        var out = ""
        let scalars = Array(pattern)
        var i = 0
        while i < scalars.count {
            let character = scalars[i]
            if character == "'" {
                // A quoted literal; '' is a quote.
                var j = i + 1
                if j < scalars.count, scalars[j] == "'" {
                    out.append("'")
                    i += 2
                    continue
                }
                while j < scalars.count, scalars[j] != "'" {
                    out.append(scalars[j])
                    j += 1
                }
                i = j + 1
                continue
            }
            guard character.isLetter, character.isASCII else {
                out.append(character)
                i += 1
                continue
            }
            var count = 1
            while i + count < scalars.count, scalars[i + count] == character { count += 1 }
            i += count
            out += field(character, count)
        }
        return out
    }

    private func pad(_ value: Int, _ width: Int) -> String {
        let text = String(abs(value))
        return (value < 0 ? "-" : "") + String(repeating: "0", count: max(0, width - text.count)) + text
    }

    private func field(_ letter: Character, _ count: Int) -> String {
        switch letter {
        case "y", "Y", "u":
            return count == 2 ? pad(year % 100, 2) : pad(year, count)
        case "M", "L":
            switch count {
            case 1: return String(month)
            case 2: return pad(month, 2)
            case 3: return String(A2UILocaleRules.months[month - 1].prefix(3))
            case 4: return A2UILocaleRules.months[month - 1]
            default: return String(A2UILocaleRules.months[month - 1].prefix(1))
            }
        case "d": return count == 1 ? String(day) : pad(day, 2)
        case "E", "c", "e":
            let name = A2UILocaleRules.weekdays[weekday]
            switch count {
            case 4: return name
            case 5: return String(name.prefix(1))
            case 6: return String(name.prefix(2))
            default: return String(name.prefix(3))
            }
        case "h":
            let twelve = hour % 12 == 0 ? 12 : hour % 12
            return count == 1 ? String(twelve) : pad(twelve, 2)
        case "K": return count == 1 ? String(hour % 12) : pad(hour % 12, 2)
        case "H": return count == 1 ? String(hour) : pad(hour, 2)
        case "k": return count == 1 ? String(hour == 0 ? 24 : hour) : pad(hour == 0 ? 24 : hour, 2)
        case "m": return count == 1 ? String(minute) : pad(minute, 2)
        case "s": return count == 1 ? String(second) : pad(second, 2)
        case "S": return String(pad(millisecond, 3).prefix(count)) + String(repeating: "0", count: max(0, count - 3))
        case "a": return hour < 12 ? "AM" : "PM"
        case "D":
            var dayOfYear = day
            for m in 1..<month { dayOfYear += Self.daysIn(m, of: year) }
            return pad(dayOfYear, count)
        default:
            return String(repeating: letter, count: count)
        }
    }
}
