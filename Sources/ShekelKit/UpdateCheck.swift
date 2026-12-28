import Foundation

/// Asks GitHub for the latest version. Sends nothing about the user or their files.
public enum UpdateCheck {
    public static let page = URL(string: "https://github.com/kirloi/shekel/releases/latest")!

    public static func latest() async throws -> Release {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/kirloi/shekel/releases/latest")!)
        // GitHub wants a name; the default one also tells the macOS version.
        request.setValue("Shekel", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await PrivateSession.make().data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let release = release(in: data)
        else { throw URLError(.badServerResponse) }
        return release
    }

    public struct Release: Sendable {
        public let version: String
        /// The disk image, when the release has one.
        public let image: URL?
        let size: Int
    }

    static func release(in answer: Data) -> Release? {
        struct Answer: Decodable {
            struct Asset: Decodable { let name: String, browser_download_url: String, size: Int }
            let assets: [Asset]?
        }
        guard let version = version(in: answer), let found = try? JSONDecoder().decode(Answer.self, from: answer) else { return nil }
        let file = found.assets?.first {
            $0.name == "Shekel-\(version).dmg" && $0.browser_download_url.hasPrefix("https://github.com/kirloi/shekel/releases/download/")
        }
        return Release(version: version, image: file.flatMap { URL(string: $0.browser_download_url) }, size: file?.size ?? 0)
    }

    /// The disk image, whole, in the temporary folder.
    public static func download(_ release: Release) async throws -> URL {
        guard let address = release.image else { throw URLError(.badURL) }
        var request = URLRequest(url: address, timeoutInterval: 60)
        request.setValue("Shekel", forHTTPHeaderField: "User-Agent")
        // Here GitHub does send elsewhere, to where it keeps the files.
        let session = PrivateSession.make(followsRedirects: true)
        defer { session.finishTasksAndInvalidate() }
        let (file, response) = try await session.download(for: request)
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard (response as? HTTPURLResponse)?.statusCode == 200, size == release.size else { throw URLError(.badServerResponse) }
        let image = FileManager.default.temporaryDirectory.appending(path: "Shekel-\(UUID().uuidString).dmg")
        try FileManager.default.moveItem(at: file, to: image)
        return image
    }

    /// Only digits and dots get through, because the text ends up on screen.
    static func version(in answer: Data) -> String? {
        struct Release: Decodable { let tag_name: String }
        guard let tag = try? JSONDecoder().decode(Release.self, from: answer).tag_name else { return nil }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return version.wholeMatch(of: #/\d+(\.\d+){1,3}/#) == nil ? nil : version
    }

    public static func isNewer(_ version: String, than current: String) -> Bool {
        version.compare(current, options: .numeric) == .orderedDescending
    }
}
