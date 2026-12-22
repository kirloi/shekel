import Foundation

/// Asks GitHub for the latest version. Sends nothing about the user or their files.
public enum UpdateCheck {
    public static let page = URL(string: "https://github.com/kirloi/shekel/releases/latest")!

    public static func latest() async throws -> String {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/kirloi/shekel/releases/latest")!)
        // GitHub wants a name; the default one also tells the macOS version.
        request.setValue("Shekel", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await PrivateSession.make().data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let version = version(in: data)
        else { throw URLError(.badServerResponse) }
        return version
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
