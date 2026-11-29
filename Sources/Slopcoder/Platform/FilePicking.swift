#if canImport(UIKit)
import CoreTransferable
import PhotosUI
import SlopcoderCore
import SwiftUI
import UniformTypeIdentifiers

/// Why a picked file was not attached, in words for the person.
struct FileRefusal: Error {
    let message: String
}

/// A picked file, copied to a temporary file of ours and ready to stream up.
/// The copy is the uploader's to delete.
struct PickedFile: Sendable {
    let name: String
    let url: URL
    let size: Int64
}

/// Turning a picked video or document into a file to upload.
///
/// Nothing is read into memory: a gigabyte of video is copied on disk and
/// streamed from there. The size is checked from the file's metadata before
/// the copy, so an oversized file is refused at once.
enum PickedFiles {
    /// A video from the photo library, copied out of the picker's sandbox.
    static func load(_ item: PhotosPickerItem) async -> Result<PickedFile, FileRefusal> {
        let movie: PickedMovie?
        do {
            movie = try await item.loadTransferable(type: PickedMovie.self)
        } catch {
            return .failure(FileRefusal(message: "That video could not be read: \(error.localizedDescription)"))
        }
        guard let movie else { return .failure(FileRefusal(message: "That video could not be read.")) }
        let size = fileSize(movie.url)
        if let problem = FileRules.problem(name: movie.name, size: size) {
            try? FileManager.default.removeItem(at: movie.url)
            return .failure(FileRefusal(message: problem))
        }
        return .success(PickedFile(name: movie.name, url: movie.url, size: size))
    }

    /// A file from the Files app or another provider, whose URL must be opened
    /// for access; it is copied while open, so the upload needs no access.
    static func read(_ url: URL) async -> Result<PickedFile, FileRefusal> {
        let name = url.lastPathComponent
        return await Task.detached(priority: .userInitiated) {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            if fileSize(url) > FileRules.maxFileBytes, let problem = FileRules.problem(name: name, size: fileSize(url)) {
                return .failure(FileRefusal(message: problem))
            }
            do {
                let copy = try temporaryCopy(of: url, named: name)
                let size = fileSize(copy)
                if let problem = FileRules.problem(name: name, size: size) {
                    try? FileManager.default.removeItem(at: copy)
                    return .failure(FileRefusal(message: problem))
                }
                return .success(PickedFile(name: name, url: copy, size: size))
            } catch {
                return .failure(FileRefusal(message: "\(name) could not be read: \(error.localizedDescription)"))
            }
        }.value
    }

    /// A copy under a fresh name, so two picks of `IMG_0001.MOV` never collide.
    fileprivate static func temporaryCopy(of url: URL, named name: String) throws -> URL {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-\(name)")
        try FileManager.default.copyItem(at: url, to: target)
        return target
    }

    private static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
}

/// A video handed over by the photo picker as a file. The picker's copy goes
/// away when the import returns, so it is copied somewhere of ours.
private struct PickedMovie: Transferable {
    let url: URL
    let name: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let name = received.file.lastPathComponent
            let target = try PickedFiles.temporaryCopy(of: received.file, named: name)
            return PickedMovie(url: target, name: name)
        }
    }
}
#endif
