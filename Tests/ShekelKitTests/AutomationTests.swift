import Foundation
import Testing
@testable import ShekelKit

@Suite struct WatchedFolderTests {
    @Test func onlyNewAndFinishedFiles() throws {
        let folder = try Samples.folder()
        func put(_ name: String, _ size: Int) throws { try Data(count: size).write(to: folder.appending(path: name)) }
        try put("old.jpg", 10)
        var watched = WatchedFolder(folder)
        watched.ignoreCurrentFiles()
        #expect(watched.look().ready.isEmpty)

        try put("new.jpg", 10)
        try put("notes.txt", 10)
        try put("film.mp4.crdownload", 10)
        #expect(watched.look() == ([], true))
        // Still growing: not ready yet.
        try put("new.jpg", 20)
        #expect(watched.look() == ([], true))
        let (ready, waiting) = watched.look()
        #expect(ready.map(\.lastPathComponent) == ["new.jpg"] && !waiting)
        #expect(watched.look() == ([], false))

        // Results are in a folder inside, which isn't watched.
        try FileManager.default.createDirectory(at: watched.output, withIntermediateDirectories: true)
        try put("\(WatchedFolder.outputName)/new.jpg", 5)
        #expect(watched.look() == ([], false))

        // After a restart it knows what it did, and finds what came meanwhile.
        try put("later.png", 10)
        var again = WatchedFolder(folder, seen: watched.seen)
        _ = again.look()
        #expect(again.look().ready.map(\.lastPathComponent) == ["later.png"])
    }
}

@Suite struct UpdateTests {
    @Test func versions() {
        #expect(UpdateCheck.isNewer("1.10.0", than: "1.9.2"))
        #expect(!UpdateCheck.isNewer("1.1.0", than: "1.1.0"))
        #expect(!UpdateCheck.isNewer("1.0.9", than: "1.1.0"))
        let version = { (tag: String) in UpdateCheck.version(in: Data(#"{"tag_name":"\#(tag)"}"#.utf8)) }
        #expect(version("v1.2.3") == "1.2.3")
        #expect(version("v1.2 Click here") == nil)
        #expect(UpdateCheck.version(in: Data("no".utf8)) == nil)
    }
}
