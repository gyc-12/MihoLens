import Foundation

protocol AIAdvisorHTTPTransport: Sendable {
    func send(
        _ request: URLRequest,
        route: AIAdvisorNetworkRoute,
        proxyEndpoint: AIAdvisorProxyEndpoint?,
        maxBytes: Int) async throws -> (Data, HTTPURLResponse)
}

final class AIAdvisorURLSessionDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let expectedProxyHost: String?
    private let expectedProxyPort: Int?
    private let stateLock = NSLock()
    private var proxyAuthChallengeSeen = false

    init(proxyEndpoint: AIAdvisorProxyEndpoint?) {
        self.expectedProxyHost = proxyEndpoint?.host.lowercased()
        self.expectedProxyPort = proxyEndpoint?.port
    }

    /// URLSession maps a cancelled proxy auth challenge to URLError.cancelled; keep a thread-safe flag
    /// so the transport can surface `.proxyAuthRequired` instead of silently treating it as user cancellation.
    var sawProxyAuthChallenge: Bool {
        self.stateLock.lock()
        defer { self.stateLock.unlock() }
        return self.proxyAuthChallengeSeen
    }

    private func markProxyAuthChallenge() {
        self.stateLock.lock()
        self.proxyAuthChallengeSeen = true
        self.stateLock.unlock()
    }

    /// Never follow HTTP redirects: prevents Authorization / API key headers and POST bodies from leaking to another host.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void)
    {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void)
    {
        self.handle(challenge, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void)
    {
        self.handle(challenge, completionHandler: completionHandler)
    }

    private func handle(
        _ challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void)
    {
        let space = challenge.protectionSpace
        // Target API 401 challenges are never answered with proxy credentials.
        guard space.isProxy() else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        self.markProxyAuthChallenge()
        // Runtime /configs does not expose plaintext proxy passwords; never supply credentials,
        // never prompt, and only consider a challenge that exactly matches the configured proxy endpoint.
        guard challenge.previousFailureCount == 0,
              let expectedHost = self.expectedProxyHost,
              let expectedPort = self.expectedProxyPort,
              space.host.lowercased() == expectedHost,
              space.port == expectedPort
        else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.cancelAuthenticationChallenge, nil)
    }
}

struct AIAdvisorURLSessionTransport: AIAdvisorHTTPTransport {
    static let errorResponseLimit = 16 * 1024

    static func proxyDictionary(
        for route: AIAdvisorNetworkRoute,
        proxyEndpoint: AIAdvisorProxyEndpoint?) throws -> [AnyHashable: Any]?
    {
        switch route {
        case .system:
            return nil
        case .direct:
            // An empty dictionary explicitly disables system proxy settings.
            return [:]
        case .activeProxy:
            guard let endpoint = proxyEndpoint, (1...65535).contains(endpoint.port), !endpoint.host.trimmed.isEmpty else {
                throw AIAdvisorError.activeProxyUnavailable
            }
            switch endpoint.scheme {
            case .http:
                return [
                    "HTTPEnable": 1,
                    "HTTPProxy": endpoint.host,
                    "HTTPPort": endpoint.port,
                    "HTTPSEnable": 1,
                    "HTTPSProxy": endpoint.host,
                    "HTTPSPort": endpoint.port,
                ]
            case .socks5:
                return [
                    "SOCKSEnable": 1,
                    "SOCKSProxy": endpoint.host,
                    "SOCKSPort": endpoint.port,
                ]
            }
        }
    }

    func send(
        _ request: URLRequest,
        route: AIAdvisorNetworkRoute,
        proxyEndpoint: AIAdvisorProxyEndpoint?,
        maxBytes: Int) async throws -> (Data, HTTPURLResponse)
    {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 90
        config.timeoutIntervalForResource = 180
        if let dictionary = try Self.proxyDictionary(for: route, proxyEndpoint: proxyEndpoint) {
            config.connectionProxyDictionary = dictionary
        }
        let delegate = AIAdvisorURLSessionDelegate(proxyEndpoint: route == .activeProxy ? proxyEndpoint : nil)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw AIAdvisorError.invalidResponse }
            if http.statusCode == 407 || delegate.sawProxyAuthChallenge {
                throw AIAdvisorError.proxyAuthRequired
            }
            let limit = (200...299).contains(http.statusCode)
                ? max(1, maxBytes)
                : min(max(1, maxBytes), Self.errorResponseLimit)
            if response.expectedContentLength > 0, response.expectedContentLength > Int64(limit) {
                throw AIAdvisorError.responseTooLarge
            }
            var data = Data()
            data.reserveCapacity(min(limit, 64 * 1024))
            for try await byte in bytes {
                if Task.isCancelled { throw AIAdvisorError.cancelled }
                guard data.count < limit else { throw AIAdvisorError.responseTooLarge }
                data.append(byte)
            }
            return (data, http)
        } catch is CancellationError {
            if !Task.isCancelled, delegate.sawProxyAuthChallenge {
                throw AIAdvisorError.proxyAuthRequired
            }
            throw AIAdvisorError.cancelled
        } catch let error as AIAdvisorError {
            throw error
        } catch let error as URLError {
            switch error.code {
            case .timedOut:
                throw AIAdvisorError.networkTimeout
            case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet, .networkConnectionLost:
                throw AIAdvisorError.networkCannotConnect
            case .userAuthenticationRequired:
                throw AIAdvisorError.proxyAuthRequired
            case .cancelled:
                if !Task.isCancelled, delegate.sawProxyAuthChallenge {
                    throw AIAdvisorError.proxyAuthRequired
                }
                throw AIAdvisorError.cancelled
            case .badServerResponse, .cannotParseResponse, .httpTooManyRedirects:
                throw AIAdvisorError.invalidResponse
            default:
                throw AIAdvisorError.networkUnreachable
            }
        } catch {
            throw AIAdvisorError.networkUnreachable
        }
    }
}
