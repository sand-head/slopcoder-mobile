// What the Storage page says: sizes, shares, the disk, and how a measurement
// stands. Every figure the page prints comes from here, where it is tested.
//
// Sizes are binary multiples (1 KB = 1024 bytes) labelled KB, MB, GB, TB — the
// way the rest of the app prints an attachment's size (`Media.megabytes`), and
// the way `du` and `df -h` count, which is what an admin will check it against.

import Foundation

public enum ByteSize {
    private static let units = ["KB", "MB", "GB", "TB", "PB"]

    /// "0 bytes", "512 bytes", "12 KB", "3.2 GB". Kilobytes are whole, the
    /// larger units carry one decimal, as `Media.megabytes` does; a figure that
    /// would round up to 1024 of a unit is said in the next one.
    public static func format(_ bytes: Int) -> String {
        let bytes = max(0, bytes)
        if bytes < 1024 { return bytes == 1 ? "1 byte" : "\(bytes) bytes" }
        var value = Double(bytes) / 1024
        var unit = 0
        while unit < units.count - 1 {
            let shown = unit == 0 ? value.rounded(.toNearestOrAwayFromZero) : (value * 10).rounded(.toNearestOrAwayFromZero) / 10
            if shown < 1024 { break }
            value /= 1024
            unit += 1
        }
        if unit == 0 { return "\(Int(value.rounded(.toNearestOrAwayFromZero))) KB" }
        return "\(jsToFixed(value, 1)) \(units[unit])"
    }

    /// A size that is an estimate: "about 3.2 GB".
    public static func format(_ bytes: Int, approximate: Bool) -> String {
        approximate ? "about \(format(bytes))" : format(bytes)
    }
}

/// A part's share of a whole, as the page prints it.
public enum StorageShare {
    /// 0…1. Nothing of nothing is nothing.
    public static func fraction(_ part: Int, of whole: Int) -> Double {
        guard whole > 0, part > 0 else { return 0 }
        return min(1, Double(part) / Double(whole))
    }

    /// "42%", or "<1%" for a part that is there but rounds to nothing.
    public static func percent(_ part: Int, of whole: Int) -> String {
        let share = fraction(part, of: whole)
        if share == 0 { return "0%" }
        let whole = Int((share * 100).rounded(.toNearestOrAwayFromZero))
        return whole < 1 ? "<1%" : "\(whole)%"
    }
}

/// One category as the breakdown draws it: its colour slot, size and share.
public struct StorageSlice: Hashable, Sendable, Identifiable {
    public var key: String
    public var label: String
    public var bytes: Int
    public var approximate: Bool
    /// Into `SeriesPalette`: the category's position in the server's list, so
    /// it keeps its colour from one measurement to the next. Nil is the grey,
    /// for "other" and for anything past the six slots.
    public var slot: Int?
    public var share: Double
    public var percent: String
    public var size: String

    public var id: String { key }
}

public enum StorageWords {
    /// The six colours there are; the seventh category onwards is grey.
    public static let slots = 6

    /// The colour slot of the category at `index` in the server's list: its
    /// position, or nil (grey) for "other" and past the sixth.
    public static func slot(_ report: StorageReport, at index: Int) -> Int? {
        guard report.categories.indices.contains(index), report.categories[index].key != "other", index < slots else { return nil }
        return index
    }

    /// Every category with something in it, in the server's order (the stacked
    /// bar), each with the slot it keeps.
    public static func slices(_ report: StorageReport) -> [StorageSlice] {
        let whole = max(report.totalBytes, report.categories.reduce(0) { $0 + $1.bytes })
        return report.categories.enumerated().compactMap { index, category in
            guard category.bytes > 0 else { return nil }
            return StorageSlice(
                key: category.key.isEmpty ? "#\(index)" : category.key,
                label: category.label.isEmpty ? "Unnamed" : category.label,
                bytes: category.bytes,
                approximate: category.approximate,
                slot: slot(report, at: index),
                share: StorageShare.fraction(category.bytes, of: whole),
                percent: StorageShare.percent(category.bytes, of: whole),
                size: ByteSize.format(category.bytes, approximate: category.approximate)
            )
        }
    }

    /// The same slices, largest first (the ranked list). Ties keep the server's order.
    public static func ranked(_ report: StorageReport) -> [StorageSlice] {
        slices(report).enumerated().sorted { a, b in
            a.element.bytes != b.element.bytes ? a.element.bytes > b.element.bytes : a.offset < b.offset
        }.map(\.element)
    }

    /// Whether any part of the total is an estimate, so the total is too.
    public static func approximate(_ report: StorageReport) -> Bool {
        report.categories.contains(where: \.approximate)
    }

    /// The headline figure: "48.3 GB", or "about 48.3 GB".
    public static func total(_ report: StorageReport) -> String {
        ByteSize.format(report.totalBytes, approximate: approximate(report))
    }

    /// The shared agent workspace: the category the page puts first, if the
    /// server sent it.
    public static func sharedWorkspaces(_ report: StorageReport) -> StorageCategory? {
        report.categories.first(where: \.isSharedWorkspaces)
    }

    /// Every category but the shared workspaces, in the server's order.
    public static func others(_ report: StorageReport) -> [StorageCategory] {
        report.categories.filter { !$0.isSharedWorkspaces }
    }

    /// "3 owners · 18.2 GB", the line under the shared workspaces' heading.
    public static func sharedSummary(_ category: StorageCategory) -> String {
        let owners = category.items.count
        let count = owners == 1 ? "1 owner" : "\(owners) owners"
        return "\(count) · \(ByteSize.format(category.bytes, approximate: category.approximate))"
    }

    /// When the figures are from, and whether newer ones are on their way.
    public static func measured(_ report: StorageReport, in context: TimeContext = .current) -> String {
        guard let at = report.measuredAt else {
            return report.measuring ? "measuring now" : "not measured yet"
        }
        let ago = Captions.ago(at, in: context)
        return report.measuring ? "measuring again · last measured \(ago)" : "measured \(ago)"
    }

    // MARK: the disk

    /// The disk as the meter draws it: slopcoder's part of the used space, the
    /// rest of the used space, and what is free — each a fraction of the disk.
    public struct DiskMeter: Hashable, Sendable {
        public var slopcoder: Double
        public var otherUsed: Double
        public var free: Double
    }

    public static func meter(_ disk: StorageDisk, slopcoderBytes: Int) -> DiskMeter {
        let total = disk.totalBytes
        let used = disk.usedBytes
        // slopcoder's figure can exceed what the disk reports as used: a
        // measurement from before a clean-up, or data on another mount.
        let ours = min(max(0, slopcoderBytes), used)
        return DiskMeter(
            slopcoder: StorageShare.fraction(ours, of: total),
            otherUsed: StorageShare.fraction(used - ours, of: total),
            free: StorageShare.fraction(total - used, of: total)
        )
    }

    /// How full the disk is, in the four tones the page draws it in — those of
    /// a plan limit on the Usage page: fine, tight, about to run out, out.
    ///
    /// A disk that runs out takes everything with it — sessions cannot write,
    /// builds fail, the database stops — and nothing on the phone says so
    /// unless this does. Both a share and an amount, because either alone is
    /// wrong somewhere: 10% free of a 4 TB disk is plenty, 10 GB free of a
    /// 64 GB one is a day's builds.
    public enum Fullness: Equatable, Sendable {
        case comfortable
        /// 80% used or more, or under 25 GB free: worth a look, not yet urgent.
        case filling
        /// 90% used or more, or under 10 GB free.
        case nearlyFull
        /// 98% used or more, or under 1 GB free.
        case full
    }

    /// The tone's icon, by its name in the Kubai set: so the state is never colour alone.
    public static func icon(_ fullness: Fullness) -> String {
        switch fullness {
        case .comfortable: return "circle-check"
        case .filling: return "circle-alert"
        case .nearlyFull: return "triangle-alert"
        case .full: return "circle-x"
        }
    }

    public static let fillingShare = 0.80
    public static let fillingFreeBytes = 25 * 1024 * 1024 * 1024
    public static let nearlyFullShare = 0.90
    public static let nearlyFullFreeBytes = 10 * 1024 * 1024 * 1024
    public static let fullShare = 0.98
    public static let fullFreeBytes = 1024 * 1024 * 1024

    public static func fullness(_ disk: StorageDisk) -> Fullness {
        guard disk.totalBytes > 0 else { return .comfortable }
        let free = min(disk.freeBytes, disk.totalBytes)
        let used = StorageShare.fraction(disk.usedBytes, of: disk.totalBytes)
        if used >= fullShare || free < fullFreeBytes { return .full }
        if used >= nearlyFullShare || free < nearlyFullFreeBytes { return .nearlyFull }
        if used >= fillingShare || free < fillingFreeBytes { return .filling }
        return .comfortable
    }

    /// The disk's headline: "57% full".
    public static func diskHeadline(_ disk: StorageDisk) -> String {
        "\(StorageShare.percent(disk.usedBytes, of: disk.totalBytes)) full"
    }

    /// What a nearly full or full disk means, said beside the meter; nil when it is fine.
    public static func diskWarning(_ disk: StorageDisk) -> String? {
        let free = ByteSize.format(min(disk.freeBytes, disk.totalBytes))
        switch fullness(disk) {
        case .comfortable:
            return nil
        case .filling:
            return "The disk is filling up: \(free) left."
        case .nearlyFull:
            return "The disk is nearly full: \(free) left. Sessions, builds and the database start failing when it runs out."
        case .full:
            return "The disk is full: \(free) left. Sessions, builds and the database fail until space is freed."
        }
    }

    /// Said where the disk meter would be when the server could not read the
    /// disk: its own words, which name the setting to make.
    public static func diskMissing(_ report: StorageReport) -> String? {
        guard report.disk == nil else { return nil }
        return report.diskProblem.map { "How full the disk is is not known. \($0)" }
    }

    /// "412.0 GB free of 931.5 GB".
    public static func diskSummary(_ disk: StorageDisk) -> String {
        "\(ByteSize.format(min(disk.freeBytes, disk.totalBytes))) free of \(ByteSize.format(disk.totalBytes))"
    }

    /// "519.5 GB used · slopcoder is 9% of it"; just "519.5 GB used" before
    /// anything has been measured (`slopcoderBytes` nil), when its share is
    /// not known rather than none.
    public static func diskUse(_ disk: StorageDisk, slopcoderBytes: Int?) -> String {
        let used = disk.usedBytes
        guard used > 0 else { return "Nothing used" }
        guard let slopcoderBytes else { return "\(ByteSize.format(used)) used" }
        let ours = min(max(0, slopcoderBytes), used)
        return "\(ByteSize.format(used)) used · slopcoder is \(StorageShare.percent(ours, of: used)) of it"
    }

    /// What VoiceOver reads for the meter, which is otherwise only colour.
    public static func diskAccessibility(_ disk: StorageDisk, slopcoderBytes: Int?) -> String {
        let name = disk.label.isEmpty ? "The disk" : disk.label
        var text = "\(name), \(diskHeadline(disk)): \(diskSummary(disk)). \(diskUse(disk, slopcoderBytes: slopcoderBytes))."
        if let warning = diskWarning(disk) { text += " \(warning)" }
        return text
    }

    /// A category's one line for VoiceOver: name, size, share, and any problem.
    public static func accessibility(_ slice: StorageSlice, problem: String? = nil) -> String {
        var text = "\(slice.label), \(slice.size), \(slice.percent)"
        if let problem { text += ". \(problemLine(problem))" }
        return text
    }

    /// A category the server could not measure fully, in words. The server's
    /// own sentence, as it wrote it: it already says what happened ("Could not
    /// be measured: …", "Docker did not report a size for …"), and a prefix of
    /// ours would only stutter in front of it.
    public static func problemLine(_ problem: String) -> String {
        problem.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
