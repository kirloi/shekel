import Foundation

public enum SaveMode: String, CaseIterable, Sendable {
    /// Next to the original, under a new name.
    case beside
    /// In a chosen folder, under a new name.
    case folder
    /// Over the original, which is gone.
    case replace
}

/// The name of a new file. “{name}” stands for the original's name, so one
/// pattern works for a whole batch; without it every file gets the same name
/// and `Saver` numbers them.
public struct NamePattern: Equatable, Sendable {
    public static let token = "{name}"
    public static let standard = NamePattern("{name}-compact")
    public var text: String

    public init(_ text: String) { self.text = text }

    public func name(for original: String) -> String {
        // A slash or colon would point to another folder, a leading dot hides the file.
        let safe = text.components(separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters)).joined()
        let name = safe.replacingOccurrences(of: Self.token, with: original)
            .trimmingCharacters(in: .whitespaces)
        let visible = String(name.drop { $0 == "." })
        return visible.isEmpty ? original : visible
    }
}

public enum Saver {
    /// Copies a result to its destination and returns where it went. Only
    /// `.replace` touches an original, and no mode overwrites any other file.
    public static func save(
        _ result: URL, original: URL, mode: SaveMode, folder: URL?, pattern: NamePattern = .standard
    ) throws -> URL {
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
            let target = free(pattern.name(for: name), ext, in: directory)
            try files.copyItem(at: result, to: target)
            return target
        case .replace:
            // The copy lands next to it first, so a full disk or a crash leaves the
            // original whole. A link is followed: the file is replaced, not the link.
            let original = original.resolvingSymlinksInPath(), home = original.deletingLastPathComponent()
            let landing = free(".\(name)-shekel", ext, in: home)
            do {
                try files.copyItem(at: result, to: landing)
                if ext == original.pathExtension {
                    // Swaps the two in one step, and keeps the tags and the creation date.
                    return try files.replaceItemAt(original, withItemAt: landing) ?? original
                }
                // A new format has a new name, so the original goes once the new file is there.
                let target = free(original.deletingPathExtension().lastPathComponent, ext, in: home)
                try files.moveItem(at: landing, to: target)
                try files.removeItem(at: original)
                return target
            } catch {
                try? files.removeItem(at: landing)
                throw error
            }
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
