import Foundation

/// The only way Shekel reaches the network.
enum PrivateSession {
    /// Nothing about a request is written to disk: no cache, cookies or stored
    /// credentials. The shared session keeps all three.
    /// Redirects are followed only for a new version of Shekel: nothing of the user's is in that request.
    static func make(followsRedirects: Bool = false) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        return URLSession(configuration: configuration, delegate: followsRedirects ? nil : NoRedirects(), delegateQueue: nil)
    }
}

/// Neither API redirects, so a redirect would only take the key or an image elsewhere.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}
