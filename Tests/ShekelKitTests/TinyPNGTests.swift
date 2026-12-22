import Foundation
import Testing
@testable import ShekelKit

/// Stands in for api.tinify.com and charges like it does.
final class FakeServer: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var count: Int
    private(set) var uploads = 0
    private(set) var charged = 0
    var hidesCount = false
    var status = 201
    var location = "https://api.tinify.com/output/abc"

    init(count: Int) { self.count = count }

    func respond(_ request: URLRequest) -> (Data, HTTPURLResponse) {
        lock.withLock {
            var code = 200, headers: [String: String] = [:]
            let body = request.httpBody ?? Data()
            if request.url!.path == "/shrink" {
                if body.isEmpty { code = 400 } else { uploads += 1; charge(); code = status; headers["Location"] = location }
            } else if !body.isEmpty {
                charge()
            }
            if !hidesCount { headers["Compression-Count"] = "\(count)" }
            return (Data("ok".utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: headers)!)
        }
    }

    private func charge() { count += 1; charged += 1 }
    var client: TinyPNG { TinyPNG(key: "test") { self.respond($0) } }
}

@Suite struct TinyPNGTests {
    let image = Data([1, 2, 3])

    @Test func usesTheLastFreeCredit() async throws {
        let server = FakeServer(count: 499)
        _ = try await server.client.compress(image, from: .png, to: .png)
        #expect(server.count == 500)
    }

    @Test func refusesPastTheLimit() async throws {
        let server = FakeServer(count: 500)
        await #expect(throws: TinyPNGError.limitReached(used: 500)) {
            _ = try await server.client.compress(image, from: .png, to: .png)
        }
        #expect(server.uploads == 0)
    }

    @Test func conversionNeedsTwoCredits() async throws {
        let server = FakeServer(count: 499)
        await #expect(throws: TinyPNGError.limitReached(used: 499)) {
            _ = try await server.client.compress(image, from: .png, to: .webp)
        }
        #expect(server.uploads == 0)
        let roomy = FakeServer(count: 498)
        _ = try await roomy.client.compress(image, from: .png, to: .webp)
        #expect(roomy.count == 500)
    }

    @Test func parallelRequestsNeverPassTheLimit() async {
        let server = FakeServer(count: 490)
        let client = server.client
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<40 {
                group.addTask { _ = try? await client.compress(image, from: .png, to: i % 2 == 0 ? .png : .webp) }
            }
        }
        #expect(server.count <= TinyPNG.monthlyCap)
        #expect(server.count >= 499)
    }

    @Test func seesCreditsSpentElsewhere() async throws {
        let server = FakeServer(count: 498)
        let client = server.client
        _ = try await client.compress(image, from: .png, to: .png)
        _ = server.respond({ var r = URLRequest(url: URL(string: "https://api.tinify.com/shrink")!); r.httpBody = image; return r }())
        await #expect(throws: TinyPNGError.limitReached(used: 500)) {
            _ = try await client.compress(image, from: .png, to: .png)
        }
    }

    @Test func cancellingKeepsAPaidResult() async throws {
        let server = FakeServer(count: 3)
        let started = AsyncStream<Void>.makeStream()
        let client = TinyPNG(key: "test") { request in
            let answer = server.respond(request)
            if server.uploads == 1 {
                started.continuation.yield()
                try await Task.sleep(for: .milliseconds(50))
            }
            return answer
        }
        let job = Task { try await client.compress(image, from: .png, to: .png) }
        for await _ in started.stream { break }
        job.cancel()
        #expect(try await job.value == Data("ok".utf8))
    }

    @Test func unknownCountMeansNoUpload() async {
        let server = FakeServer(count: 3)
        server.hidesCount = true
        await #expect(throws: TinyPNGError.usageUnknown) {
            _ = try await server.client.compress(image, from: .png, to: .png)
        }
        #expect(server.uploads == 0)
    }

    @Test func keyIsNotSentToAnotherHost() async {
        let server = FakeServer(count: 3)
        server.location = "https://example.com/output/abc"
        await #expect(throws: TinyPNGError.self) {
            _ = try await server.client.compress(image, from: .png, to: .png)
        }
    }
}
