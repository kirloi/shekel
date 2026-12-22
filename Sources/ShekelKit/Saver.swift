import Foundation

public enum SaveMode: String, CaseIterable, Sendable {
    /// Next to the original, as “name-compact.ext”.
    case beside
    /// In a chosen folder, under the original name.
    case folder
    /// In place of the original, which goes to the Trash.
    case replace
}

public enum Saver {
    /// Copies a result to its destination and returns where it went. Never overwrites
    /// a file, and never removes an original except by moving it to the Trash.
    public static func save(_ result: URL, original: URL, mode: SaveMode, folder: URL?) throws -> URL {
        let files = FileManager.default
        let name = original.deletingPathExtension().lastPathComponent
        // photo.jpeg stays .jpeg when the format hasn't changed.
        let sameType = MediaKind(url: original) == .image
            ? (try? ImageInput(original).format) == (try? ImageInput(result).format)
            : original.pathExtension.lowercased() == result.pathExtension.lowercased()
        let ext = sameType ? original.pathExtension : result.pathExtension
        let home = original.deletingLastPathComponent()

        switch mode {
        case .beside, .folder:
            let directory = mode == .folder ? folder ?? home : home
            let target = free(mode == .beside ? "\(name)-compact" : name, ext, in: directory)
            try files.copyItem(at: result, to: target)
            return target
        case .replace:
            // The copy lands first, so a full disk fails before the original moves.
            let landing = free(".\(name)-shekel", ext, in: home)
            try files.copyItem(at: result, to: landing)
            do {
                try files.trashItem(at: original, resultingItemURL: nil)
            } catch {
                try? files.removeItem(at: landing)
                throw error
            }
            let target = free(name, ext, in: home)
            try files.moveItem(at: landing, to: target)
            return target
        }
    }

    private static func free(_ name: String, _ ext: String, in directory: URL) -> URL {
        var url = directory.appending(path: "\(name).\(ext)"), n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appending(path: "\(name) \(n).\(ext)")
            n += 1
        }
        return url
    }
}
