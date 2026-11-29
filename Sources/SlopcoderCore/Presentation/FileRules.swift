// What files a prompt may carry, mirrored from the server's
// `FileAttachmentRules`: any type, twenty per prompt, a gigabyte each.
// Checking here means a refusal is said beside the composer before the bytes
// are sent, not after a long upload.

import Foundation

public enum FileRules {
    public static let maxFiles = 20
    public static let maxFileBytes: Int64 = 1024 * 1024 * 1024
    public static let maxFileSize = "1 GB"

    public static let tooMany = "At most \(maxFiles) files per prompt."

    /// Why a file cannot be uploaded, or nil when it can.
    public static func problem(name: String, size: Int64) -> String? {
        if size <= 0 { return "\(name) is empty." }
        if size > maxFileBytes { return "\(name) is over \(maxFileSize)." }
        return nil
    }

    /// "820 KB", "14.2 MB": a chip's second line.
    public static func sizeLabel(_ bytes: Int64) -> String {
        switch bytes {
        case ..<1024: return "\(bytes) B"
        case ..<(1024 * 1024): return String(format: "%.0f KB", Double(bytes) / 1024)
        case ..<(1024 * 1024 * 1024): return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
        default: return String(format: "%.2f GB", Double(bytes) / (1024 * 1024 * 1024))
        }
    }
}
