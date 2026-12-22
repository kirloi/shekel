import Foundation

/// Finds the files that are new in a folder and finished arriving.
public struct WatchedFolder {
    /// Results go here, inside the folder. Folders inside aren't watched, so results
    /// never come back as new files.
    public static let outputName = "Compressed"
    public let url: URL
    /// Files already dealt with. Name, size and date, so a new version counts as new.
    public private(set) var seen: Set<String>
    private var arriving: Set<String> = []

    public init(_ url: URL, seen: Set<String> = []) {
        self.url = url
        self.seen = seen
    }

    public var output: URL { url.appending(path: Self.outputName) }

    /// What is there now is left alone: only what arrives later gets compressed.
    public mutating func ignoreCurrentFiles() { seen = Set(files().keys) }

    /// New files whose size and date held still since the last look, and whether
    /// others are still being copied or downloaded.
    public mutating func look() -> (ready: [URL], waiting: Bool) {
        let files = files()
        seen.formIntersection(files.keys)
        let new = files.filter { !seen.contains($0.key) }
        let ready = new.filter { arriving.contains($0.key) }
        arriving = Set(new.keys).subtracting(ready.keys)
        seen.formUnion(ready.keys)
        return (ready.values.sorted { $0.path < $1.path }, !arriving.isEmpty)
    }

    private func files() -> [String: URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let all = try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
        var found: [String: URL] = [:]
        for file in all ?? [] where MediaKind(url: file) != nil {
            // Asked anew: a URL remembers the size it had before.
            var file = file
            file.removeAllCachedResourceValues()
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let size = values.fileSize, size > 0
            else { continue }
            let date = values.contentModificationDate?.timeIntervalSince1970 ?? 0
            found["\(file.lastPathComponent)|\(size)|\(date)"] = file
        }
        return found
    }
}
