import Foundation

/// Finds and runs the bundled command-line encoders. They run as separate
/// processes so a malformed file can crash an encoder but never the app.
enum Toolbox {
    static let directory: URL = {
        if let bundled = Bundle.main.url(forResource: "encoders", withExtension: nil) { return bundled }
        #if DEBUG
        // `swift run` and the tests have no app bundle: use the build output.
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Vendor/bin")
        #else
        // A release never looks outside its own bundle for something to run.
        return Bundle.main.bundleURL.appending(path: "Contents/Resources/encoders")
        #endif
    }()

    static let svgo = Bundle.main.url(forResource: "svgo", withExtension: "js")
        ?? directory.deletingLastPathComponent().appending(path: "js/svgo.js")

    /// Runs a tool and returns its exit code. Codes outside `accepting` throw.
    @discardableResult
    static func run(_ name: String, _ arguments: [String], accepting: Set<Int32> = [0]) async throws -> Int32 {
        try await launch(name, arguments, accepting).code
    }

    /// Runs a tool and returns what it wrote to stderr.
    static func output(_ name: String, _ arguments: [String], accepting: Set<Int32> = [0]) async throws -> String {
        try await launch(name, arguments, accepting).log
    }

    private static func launch(
        _ name: String, _ arguments: [String], _ accepting: Set<Int32>
    ) async throws -> (code: Int32, log: String) {
        let tool = directory.appending(path: name)
        guard FileManager.default.isExecutableFile(atPath: tool.path) else { throw ShekelError.missingTool(name) }
        try Task.checkCancellation()

        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        // stderr goes to a file: a pipe nobody drains blocks a talkative tool.
        let log = FileManager.default.temporaryDirectory.appending(path: "shekel-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let logHandle = try FileHandle(forWritingTo: log)
        process.standardError = logHandle
        defer {
            try? logHandle.close()
            try? FileManager.default.removeItem(at: log)
        }

        let code: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do { try process.run() } catch { continuation.resume(throwing: error) }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        try Task.checkCancellation()
        // Lossy decoding: a file's own title can hold anything.
        let text = (try? Data(contentsOf: log)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        guard accepting.contains(code) else {
            let last = text.split(separator: "\n").last.map(String.init) ?? "exit code \(code)"
            throw ShekelError.toolFailed(name, last)
        }
        return (code, text)
    }
}

extension URL {
    var fileBytes: Int64 {
        let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber
        return size?.int64Value ?? 0
    }
}
