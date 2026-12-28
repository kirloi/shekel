import Foundation
import Testing
@testable import ShekelKit

/// With small apps and a disk image of their own, made as the real ones are.
@Suite struct UpdateInstallerTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "shekel-update-\(UUID().uuidString)")

    @discardableResult
    private func run(_ tool: String, _ arguments: String...) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    private func app(_ place: String, version: String, id: String = "io.github.kirloi.shekel") throws -> URL {
        let app = folder.appending(path: place).appending(path: "Shekel.app")
        let contents = app.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: contents.appending(path: "MacOS/Shekel"))
        let info = ["CFBundleIdentifier": id, "CFBundleExecutable": "Shekel", "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
        #expect(try run("/usr/bin/codesign", "--force", "--sign", "-", app.path) == 0)
        return app
    }

    private func image(of app: URL) throws -> URL {
        let image = folder.appending(path: "\(UUID().uuidString).dmg")
        #expect(try run("/usr/bin/hdiutil", "create", "-quiet", "-srcfolder", app.deletingLastPathComponent().path, "-volname", "Shekel", "-fs", "HFS+", image.path) == 0)
        return image
    }

    private func version(_ app: URL) throws -> String? {
        NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
    }

    @Test func aNewVersionTakesTheOldOnesPlace() async throws {
        let old = try app("Applications", version: "1.0.0")
        let image = try image(of: try app("new", version: "2.0.0"))
        #expect(UpdateInstaller.canReplace(old))
        let new = try await UpdateInstaller.prepare(image, replacing: old, version: "2.0.0")
        #expect(try version(old) == "1.0.0")
        try UpdateInstaller.swap(new, into: old)
        #expect(try version(old) == "2.0.0")
        #expect(try run("/usr/bin/codesign", "--verify", "--deep", "--strict", old.path) == 0)
    }

    @Test func anythingElseIsLeftOut() async throws {
        let old = try app("Applications", version: "1.0.0")
        let other = try image(of: try app("other", version: "2.0.0", id: "com.example.other"))
        await #expect(throws: (any Error).self) { try await UpdateInstaller.prepare(other, replacing: old, version: "2.0.0") }
        let stale = try image(of: try app("stale", version: "1.5.0"))
        await #expect(throws: (any Error).self) { try await UpdateInstaller.prepare(stale, replacing: old, version: "2.0.0") }
        let changed = try app("changed", version: "2.0.0")
        try Data("x".utf8).write(to: changed.appending(path: "Contents/MacOS/Shekel"))
        await #expect(throws: (any Error).self) { try await UpdateInstaller.prepare(try image(of: changed), replacing: old, version: "2.0.0") }
        #expect(try version(old) == "1.0.0")
    }

    @Test func onlyWhereItCanBeReplaced() {
        #expect(!UpdateInstaller.canReplace(URL(filePath: "/Volumes/Shekel/Shekel.app")))
        #expect(!UpdateInstaller.canReplace(URL(filePath: "/private/var/folders/x/AppTranslocation/y/d/Shekel.app")))
        #expect(!UpdateInstaller.canReplace(URL(filePath: "/System/Applications/Calculator.app")))
    }

    @Test func onlyItsOwnDiskImageIsOffered() {
        func release(_ url: String) -> UpdateCheck.Release? {
            UpdateCheck.release(in: Data(#"{"tag_name":"v9.0.0","assets":[{"name":"Shekel-9.0.0.dmg","browser_download_url":"\#(url)","size":7}]}"#.utf8))
        }
        let own = "https://github.com/kirloi/shekel/releases/download/v9.0.0/Shekel-9.0.0.dmg"
        #expect(release(own)?.version == "9.0.0")
        #expect(release(own)?.image?.absoluteString == own)
        #expect(release("https://example.com/Shekel-9.0.0.dmg")?.image == nil)
        #expect(UpdateCheck.release(in: Data(#"{"tag_name":"v9.0.0"}"#.utf8))?.image == nil)
    }
}
