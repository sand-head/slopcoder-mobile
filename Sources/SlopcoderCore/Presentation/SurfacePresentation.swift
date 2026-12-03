// The decisions the SwiftUI surface renderer makes that can be made without
// a screen: which SF Symbol an icon name is, which media URLs may load, how a
// date input reads and writes ISO 8601, what a choice toggles, how a slider's
// range and steps come out, and what a node says to assistive technology.
// Kept here so they are tested on Linux (`SurfacePresentationTests`).

import Foundation

// MARK: - icons

public enum SurfaceIcons {
    /// The basic catalog's icon names (catalogs/basic/v1) and the SF Symbol
    /// each is drawn as.
    public static let symbols: [String: String] = [
        "accountCircle": "person.crop.circle", "add": "plus", "arrowBack": "arrow.backward", "arrowForward": "arrow.forward",
        "attachFile": "paperclip", "calendarToday": "calendar", "call": "phone", "camera": "camera", "check": "checkmark",
        "close": "xmark", "delete": "trash", "download": "arrow.down.circle", "edit": "pencil", "event": "calendar.badge.clock",
        "error": "exclamationmark.circle", "fastForward": "forward", "favorite": "heart.fill", "favoriteOff": "heart",
        "folder": "folder", "help": "questionmark.circle", "home": "house", "info": "info.circle", "locationOn": "mappin.and.ellipse",
        "lock": "lock", "lockOpen": "lock.open", "mail": "envelope", "menu": "line.3.horizontal", "moreVert": "ellipsis.vertical",
        "moreHoriz": "ellipsis", "notificationsOff": "bell.slash", "notifications": "bell", "pause": "pause", "payment": "creditcard",
        "person": "person", "phone": "iphone", "photo": "photo", "play": "play", "print": "printer", "refresh": "arrow.clockwise",
        "rewind": "backward", "search": "magnifyingglass", "send": "paperplane", "settings": "gearshape",
        "share": "square.and.arrow.up", "shoppingCart": "cart", "skipNext": "forward.end", "skipPrevious": "backward.end",
        "star": "star.fill", "starHalf": "star.leadinghalf.filled", "starOff": "star", "stop": "stop", "upload": "arrow.up.circle",
        "visibility": "eye", "visibilityOff": "eye.slash", "volumeDown": "speaker.wave.1", "volumeMute": "speaker",
        "volumeOff": "speaker.slash", "volumeUp": "speaker.wave.3", "warning": "exclamationmark.triangle",
    ]

    /// Names whose symbol is a near miss rather than the same picture.
    public static let approximate: Set<String> = [
        // Material's "event" is a calendar with a marked day; SF has no such page.
        "event",
        // "volumeMute" is a speaker with a minus sign in Material; SF's plain speaker is the nearest.
        "volumeMute",
        // Material's "phone" is a handset like "call"; SF's handset is taken by "call", so this is a phone.
        "phone",
    ]

    /// The SF Symbol for an icon name, or nil for a name the catalog does not
    /// have (and an `svgPath` icon, which is not drawn).
    public static func symbol(_ name: String) -> String? { symbols[name] }
}

// MARK: - media

/// What a connector surface's image draws as.
public enum ConnectorImage: Equatable, Sendable {
    /// Fetched from the server's own route, with the key.
    case load(MediaSource)
    /// The server couldn't fetch it: a local placeholder naming the host.
    case placeholder(host: String?)
    /// Not the server's route: drawn as blocked, never fetched.
    case blocked
}

public enum SurfaceMedia {
    /// The basic catalog's media URL rules (implementation guide, "Media
    /// URLs"): trimmed, then only `http:`/`https:` with `//` and a host,
    /// `data:`, or a relative path that does not reach another host. Anything
    /// else draws nothing. Only the start of the string is inspected.
    public static func allowed(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.controlCharacters))
        guard !trimmed.isEmpty else { return nil }
        // What a URL parser would see: tabs and newlines dropped, `\` read as `/`.
        let head = String(trimmed.prefix(64).unicodeScalars.filter { $0 != "\t" && $0 != "\n" && $0 != "\r" })
            .replacingOccurrences(of: "\\", with: "/")
        let lower = head.lowercased()
        if lower.hasPrefix("data:") { return trimmed }
        if lower.hasPrefix("http:") || lower.hasPrefix("https:") {
            let rest = lower.drop(while: { $0 != ":" }).dropFirst()
            guard rest.hasPrefix("//") else { return nil }
            let host = rest.dropFirst(2).prefix { $0 != "/" && $0 != "?" && $0 != "#" }
            return host.isEmpty ? nil : trimmed
        }
        // A scheme of any other kind.
        if let colon = lower.firstIndex(of: ":"), lower[..<colon].allSatisfy({ $0.isLetter || $0.isNumber || "+-.".contains($0) }),
           !lower[..<colon].isEmpty {
            return nil
        }
        if head.hasPrefix("//") { return nil }
        return trimmed
    }

    /// Where an image loads from, and whether the key goes with it.
    public static func source(_ raw: String, baseUrl: String?) -> MediaSource? {
        guard let url = allowed(raw) else { return nil }
        return Media.resolve(url, baseUrl: baseUrl)
    }

    /// An image on a connector's surface. Only the server's own route,
    /// exactly `/api/seam/sessions/{guid}/surface-images/{id}` relative to the
    /// server (and, when the session is known, this session's), is fetched,
    /// with the key. A `p-` id is the server's placeholder for an image it
    /// couldn't fetch: drawn here, naming the host, rather than fetched as
    /// the SVG the route serves. Anything else is blocked, drawn locally.
    /// `sessionId` is the session whose transcript holds the surface: an image
    /// naming any other session, or a surface whose session isn't known, is blocked.
    public static func connectorImage(_ raw: String, baseUrl: String?, sessionId: String?) -> ConnectorImage {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        // "", "api", "seam", "sessions", guid, "surface-images", id
        guard text.hasPrefix(ConnectorRoutes.surfaceImagePrefix), parts.count == 7, parts[0].isEmpty,
              parts[1] == "api", parts[2] == "seam", parts[3] == "sessions", parts[5] == ConnectorRoutes.surfaceImageSegment,
              isGuid(parts[4]), isImageId(parts[6]), let base = baseUrl.truthy.map(trimTrailingSlashes),
              let sessionId, parts[4].lowercased() == sessionId.lowercased()
        else { return .blocked }
        let id = parts[6]
        if id.hasPrefix("p-") { return .placeholder(host: placeholderHost(String(id.dropFirst(2)))) }
        return .load(MediaSource(uri: "\(base)\(text)", authed: true))
    }

    static func isImageId(_ id: String) -> Bool {
        (1...128).contains(id.count) && id.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_"
        }
    }

    static func isGuid(_ text: String) -> Bool {
        let groups = text.split(separator: "-", omittingEmptySubsequences: false)
        guard groups.map(\.count) == [8, 4, 4, 4, 12] else { return false }
        return groups.allSatisfy { $0.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0) } }
    }

    /// The host a `p-` id names (base64url), when it decodes to something host-like.
    static func placeholderHost(_ encoded: String) -> String? {
        var base64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64), let host = String(data: data, encoding: .utf8),
              !host.isEmpty, host.count <= 253,
              host.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || ".-:[]".unicodeScalars.contains($0) })
        else { return nil }
        return host.lowercased()
    }

    /// A video or a sound's address: http or https, the key only to our server.
    public static func stream(_ raw: String, baseUrl: String?) -> MediaSource? {
        guard let url = allowed(raw), !url.lowercased().hasPrefix("data:") else { return nil }
        return Media.resolve(url, baseUrl: baseUrl)
    }
}

// MARK: - dates

public enum SurfaceDates {
    public enum Mode: Hashable, Sendable { case date, time, dateAndTime }

    public static func mode(enableDate: Bool?, enableTime: Bool?) -> Mode {
        switch (enableDate ?? true, enableTime ?? false) {
        case (true, true): return .dateAndTime
        case (false, true): return .time
        default: return .date
        }
    }

    private static let utc = TimeZone(identifier: "UTC")!

    /// An ISO 8601 value as a date: a full timestamp (any offset), a date, or a
    /// time of day (on 1 January 2000, UTC, so it round-trips).
    public static func parse(_ text: String) -> Date? {
        let text = text.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return nil }
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = full.date(from: text) { return date }
        full.formatOptions = [.withInternetDateTime]
        if let date = full.date(from: text) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = utc
        for pattern in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"] {
            formatter.dateFormat = pattern
            if let date = formatter.date(from: text) { return date }
        }
        for pattern in ["HH:mm:ss", "HH:mm"] {
            formatter.dateFormat = "yyyy-MM-dd'T'" + pattern
            if let date = formatter.date(from: "2000-01-01T" + text) { return date }
        }
        return nil
    }

    /// What a picker writes: `2026-05-15T19:30:00Z`, `2026-05-15` or `19:30`, in UTC.
    public static func format(_ date: Date, _ mode: Mode) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = utc
        switch mode {
        case .dateAndTime: formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        case .date: formatter.dateFormat = "yyyy-MM-dd"
        case .time: formatter.dateFormat = "HH:mm"
        }
        return formatter.string(from: date)
    }
}

// MARK: - choices, sliders, text fields

public enum SurfaceChoices {
    public struct Option: Hashable, Sendable {
        public var label: String
        public var value: String
    }

    /// The options a `ChoicePicker` offers, from its resolved `options`.
    public static func options(_ raw: JSONValue?) -> [Option] {
        (raw?.array ?? []).compactMap { item in
            guard case .object(let object) = item else { return nil }
            let value = A2UINumberText.interpolated(object["value"])
            let label = A2UINumberText.interpolated(object["label"])
            return value.isEmpty && label.isEmpty ? nil : Option(label: label.isEmpty ? value : label, value: value)
        }
    }

    /// The selection after tapping `value`: one of many toggles; one of one replaces.
    public static func toggle(_ selection: [String], _ value: String, exclusive: Bool) -> [String] {
        if exclusive { return [value] }
        return selection.contains(value) ? selection.filter { $0 != value } : selection + [value]
    }

    /// The options a filter's text leaves: a case-insensitive substring of the label.
    public static func filter(_ options: [Option], _ query: String) -> [Option] {
        let query = query.trimmingCharacters(in: .whitespaces)
        if query.isEmpty { return options }
        return options.filter { $0.label.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}

public enum SurfaceSlider {
    public struct Track: Hashable, Sendable {
        public var lower: Double
        public var upper: Double
        /// Nil for a continuous track.
        public var step: Double?
        public var value: Double
    }

    /// The track a slider draws: `min`..`max` (0..100 when missing or
    /// reversed), `steps` intervals when given, the value held inside.
    public static func track(min: Double?, max: Double?, steps: Int?, value: Double) -> Track {
        var lower = min ?? 0
        var upper = max ?? 100
        if !(lower.isFinite && upper.isFinite) || upper <= lower { lower = 0; upper = 100 }
        var step: Double?
        if let steps, steps > 0 { step = (upper - lower) / Double(steps) }
        let held = value.isFinite ? Swift.min(Swift.max(value, lower), upper) : lower
        return Track(lower: lower, upper: upper, step: step, value: held)
    }

    /// How the current value reads beside the track: at most two decimals, as
    /// ECMAScript would print them.
    public static func label(_ value: Double) -> String {
        A2UINumberText.javascript((value * 100).rounded() / 100)
    }
}

public enum SurfaceTextField {
    public enum Kind: Hashable, Sendable { case shortText, longText, number, obscured }

    public static func kind(_ variant: String?) -> Kind {
        switch variant {
        case "longText": return .longText
        case "number": return .number
        case "obscured": return .obscured
        default: return .shortText
        }
    }
}

// MARK: - accessibility

/// What a node says to assistive technology: its resolved `@accessibility`,
/// which overrides what the view would infer.
public struct SurfaceAccessibility: Hashable, Sendable {
    public enum Live: String, Hashable, Sendable { case off, polite, assertive }

    public var label: String?
    public var description: String?
    public var live: Live
    public var hidden: Bool

    public init(_ node: A2UINode) {
        let value = node.accessibility
        func text(_ key: String) -> String? {
            let resolved = A2UINumberText.interpolated(value?[key])
            return resolved.isEmpty ? nil : resolved
        }
        label = text("label")
        description = text("description")
        live = Live(rawValue: value?["live"].string ?? "off") ?? .off
        hidden = A2UICoercion.bool(value?["hidden"])
    }
}

// MARK: - layout

public enum SurfaceLayout {
    /// The tallest a vertical `List` draws before it scrolls inside its row, as
    /// a tool card's output box is capped: a row that is laid out at its full
    /// height cannot hold a scroll view that wants all of it.
    public static let listMaxHeight: Double = 320
    /// The leaf margin of the implementation guide's section 3.
    public static let leafMargin: Double = 4

    /// Leaves and outlined containers carry the margin; invisible containers none.
    public static func carriesMargin(_ type: String?) -> Bool {
        switch type {
        case "Row", "Column", "List", "Modal", "Tabs", nil: return false
        default: return true
        }
    }
}
