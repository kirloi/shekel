import Foundation
import Security

/// Puts a new version of Shekel in the place of the one that is open: takes it out of its disk
/// image, checks it, and swaps the two as the app quits.
public enum UpdateInstaller {
    public enum Failure: Error { case tool(String), wrongApp, otherSignature }

    /// Not from the disk image, nor where macOS keeps an app that was never moved out of Downloads.
    public static func canReplace(_ app: URL) -> Bool {
        let path = app.path
        return app.pathExtension == "app" && !path.contains("/AppTranslocation/") && !path.hasPrefix("/Volumes/")
            && FileManager.default.isWritableFile(atPath: path)
            && FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path)
    }

    /// The new app, checked and on the same disk as the old one, so that they can be swapped in one step.
    public static func prepare(_ image: URL, replacing app: URL, version: String) async throws -> URL {
        try await Task.detached {
            let work = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
            let disk = work.appending(path: "disk")
            try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: true)
            try run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", disk.path, image.path])
            defer { try? run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", disk.path]) }
            let new = work.appending(path: "Shekel.app")
            try run("/usr/bin/ditto", [disk.appending(path: "Shekel.app").path, new.path])
            try check(new, against: app, version: version)
            return new
        }.value
    }

    public static func swap(_ new: URL, into app: URL) throws {
        _ = try FileManager.default.replaceItemAt(app, withItemAt: new)
    }

    /// Opens the app once this one is gone: before that, macOS would only bring this one forward.
    public static func reopen(_ app: URL) throws {
        let wait = "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$2\""
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", wait, "sh", String(ProcessInfo.processInfo.processIdentifier), app.path]
        try process.run()
    }

    static func check(_ new: URL, against old: URL, version: String) throws {
        let (newInfo, oldInfo) = (try info(new), try info(old))
        guard newInfo["CFBundleShortVersionString"] as? String == version,
              let id = newInfo["CFBundleIdentifier"] as? String, id == oldInfo["CFBundleIdentifier"] as? String
        else { throw Failure.wrongApp }
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", new.path])
        // Signed with a certificate, the next one must be signed with the same. macOS ties the
        // app's permissions to it, too.
        guard let requirement = try requirement(of: old) else { return }
        guard SecStaticCodeCheckValidity(try code(new), SecCSFlags(rawValue: 0), requirement) == errSecSuccess
        else { throw Failure.otherSignature }
    }

    private static func info(_ app: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: app.appending(path: "Contents/Info.plist"))
        return try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] ?? [:]
    }

    private static func code(_ app: URL) throws -> SecStaticCode {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { throw Failure.otherSignature }
        return code
    }

    /// What a signature with a certificate asks of the next version. Nil without one: an ad-hoc
    /// signature only ever matches the very same build.
    private static func requirement(of app: URL) throws -> SecRequirement? {
        let code = try code(app)
        var details: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &details) == errSecSuccess,
              let certificates = (details as? [String: Any])?[kSecCodeInfoCertificates as String] as? [Any], !certificates.isEmpty
        else { return nil }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess else { throw Failure.otherSignature }
        return requirement
    }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure.tool(tool) }
    }
}
