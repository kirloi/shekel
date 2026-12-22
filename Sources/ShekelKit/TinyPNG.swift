import Foundation

public enum TinyPNGError: LocalizedError, Equatable {
    case noKey, invalidKey
    case limitReached(used: Int)
    case usageUnknown
    case unsupported(String)
    case server(String)

    public var errorDescription: String? {
        switch self {
        case .noKey: "Add your TinyPNG API key in Settings."
        case .invalidKey: "TinyPNG didn’t accept the API key. Check it in Settings."
        case .limitReached(let used):
            "Not sent: \(used) of \(TinyPNG.monthlyCap) free compressions are used this month."
        case .usageUnknown: "Not sent: TinyPNG didn’t say how many compressions are left. Try again later."
        case .unsupported(let format): "TinyPNG can’t write \(format). Choose another format."
        case .server(let detail): "TinyPNG: \(detail)"
        }
    }
}

/// The API never redirects, so a redirect would only take the key or the image elsewhere.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}

/// The TinyPNG API, held to the free monthly allowance.
///
/// Rule: nothing is uploaded unless TinyPNG has just reported a count that leaves
/// room for it. The count is asked for before every upload, not remembered, because
/// other tools may use the same key. Uploads go one at a time, so two can't both
/// take the last credit. An unknown count means no upload.
public actor TinyPNG {
    public static let monthlyCap = 500
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private let key: String
    private let transport: Transport
    private var queue: Task<Void, Never>?
    public private(set) var used: Int?

    public init(key: String, transport: Transport? = nil) {
        self.key = key
        // Nothing about a request is written to disk: no cache, cookies or stored
        // credentials. The shared session keeps all three.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        self.transport = transport ?? { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (data, http)
        }
    }

    /// An empty upload is rejected without being charged, and the answer carries the count.
    @discardableResult
    public func refreshUsage() async throws -> Int {
        used = nil
        let (_, response) = try await transport(request("https://api.tinify.com/shrink", body: Data()))
        if response.statusCode == 401 || response.statusCode == 403 { throw TinyPNGError.invalidKey }
        record(response)
        guard let used else { throw TinyPNGError.usageUnknown }
        return used
    }

    /// Compresses `data`. Converting to another format costs a second credit.
    public func compress(_ data: Data, from: ImageFormat, to: ImageFormat) async throws -> Data {
        guard to != .heic else { throw TinyPNGError.unsupported(to.label) }
        let previous = queue
        let job = Task {
            await previous?.value
            try Task.checkCancellation()
            // Its own task: once the upload starts it is paid for, so cancelling
            // the job no longer interrupts it.
            return try await Task { try await self.upload(data, from: from, to: to) }.value
        }
        queue = Task { _ = try? await job.value }
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }

    private func upload(_ data: Data, from: ImageFormat, to: ImageFormat) async throws -> Data {
        let cost = from == to ? 1 : 2
        let count = try await refreshUsage()
        guard count + cost <= Self.monthlyCap else { throw TinyPNGError.limitReached(used: count) }

        let (body, response) = try await transport(request("https://api.tinify.com/shrink", body: data))
        record(response)
        try check(body, response)
        // The key goes with the next request, so the address must be TinyPNG's own.
        guard let location = response.value(forHTTPHeaderField: "Location"),
              let url = URL(string: location), url.scheme == "https", url.host() == "api.tinify.com"
        else { throw TinyPNGError.server("the answer had no download address") }

        var download = request(url.absoluteString, body: nil)
        if from != to {
            var options: [String: Any] = ["convert": ["type": to.type.preferredMIMEType ?? "image/\(to.rawValue)"]]
            if to == .jpeg { options["transform"] = ["background": "white"] }
            download = request(url.absoluteString, body: try JSONSerialization.data(withJSONObject: options))
            download.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (result, answer) = try await transport(download)
        record(answer)
        try check(result, answer)
        return result
    }

    private func request(_ address: String, body: Data?) -> URLRequest {
        var request = URLRequest(url: URL(string: address)!, timeoutInterval: 120)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.httpBody = body
        request.setValue(
            "Basic " + Data("api:\(key)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        return request
    }

    private func record(_ response: HTTPURLResponse) {
        if let count = response.value(forHTTPHeaderField: "Compression-Count").flatMap(Int.init) { used = count }
    }

    private func check(_ body: Data, _ response: HTTPURLResponse) throws {
        switch response.statusCode {
        case 200..<300: return
        case 401, 403: throw TinyPNGError.invalidKey
        default:
            let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            throw TinyPNGError.server(json?["message"] as? String ?? "error \(response.statusCode)")
        }
    }
}
