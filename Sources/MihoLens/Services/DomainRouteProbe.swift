import Darwin
import Foundation

struct DomainRouteQuery: Equatable, Hashable, Sendable {
    let host: String
    let port: Int

    var target: String { "\(self.host):\(self.port)" }

    /// Normalize a domain, host:port, or HTTP(S) URL into a probe target.
    static func parse(_ raw: String) -> DomainRouteQuery? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return nil }

        let hasScheme = trimmed.contains("://")
        let candidate = hasScheme ? trimmed : "https://\(trimmed)"
        guard let components = URLComponents(string: candidate),
              let rawHost = components.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !rawHost.isEmpty,
              !rawHost.contains(" ")
        else { return nil }

        var host = rawHost
        if host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty, host.utf8.count <= 253 else { return nil }

        let isIPv4 = Self.isValidIPv4(host)
        if !isIPv4 {
            let labels = host.split(separator: ".", omittingEmptySubsequences: false)
            guard labels.count >= 2,
                  labels.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("-") && !$0.hasSuffix("-") })
            else { return nil }
        }

        let scheme = components.scheme?.lowercased()
        if hasScheme, !["http", "https"].contains(scheme ?? "") { return nil }
        let defaultPort = (hasScheme && scheme == "http") ? 80 : 443
        let port = components.port ?? defaultPort
        guard (1...65535).contains(port) else { return nil }

        return DomainRouteQuery(host: host, port: port)
    }

    private static func isValidIPv4(_ value: String) -> Bool {
        var addr = in_addr()
        return value.withCString { inet_pton(AF_INET, $0, &addr) == 1 }
    }
}

struct DomainRouteLogMatch: Equatable, Sendable {
    let ruleType: String?
    let rulePayload: String?
    let policy: String
    let leafProxy: String?
    let dialError: String?

    /// Parse mihomo `[TCP]` log lines emitted by `/logs?level=info`.
    /// Handles both normal match lines and dial-error warning lines across Rule/Global/Direct modes.
    static func parse(
        payload: String,
        expectedHost: String,
        expectedPort: Int,
        expectedSourcePort: UInt16?,
        requireSourcePort: Bool,
        knownProxies: Set<String> = []) -> DomainRouteLogMatch?
    {
        guard payload.hasPrefix("[TCP] ") else { return nil }
        let expectedTarget = "\(expectedHost.lowercased()):\(expectedPort)"
        guard let arrowRange = payload.range(of: " --> ") else { return nil }

        let beforeArrow = String(payload[..<arrowRange.lowerBound])
        let afterArrow = String(payload[arrowRange.upperBound...])

        let dstParts = afterArrow.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let dstToken = dstParts.first,
              dstToken.lowercased() == expectedTarget
        else { return nil }
        let trailing = dstParts.count > 1 ? String(dstParts[1]).trimmed : ""

        let sourceInfo = Self.extractSourceEndpoint(from: beforeArrow)
        let srcToken = sourceInfo?.token ?? ""
        let parsedSourcePort = sourceInfo?.port
        if requireSourcePort {
            guard let expectedSourcePort, parsedSourcePort == expectedSourcePort else { return nil }
        } else if let expectedSourcePort, let parsedSourcePort, parsedSourcePort != expectedSourcePort {
            // Remote NAT may rewrite source ports; still match if the host:port matches.
        }

        if payload.hasPrefix("[TCP] dial ") {
            return Self.parseDialError(
                beforeArrow: beforeArrow,
                srcToken: srcToken,
                trailing: trailing,
                knownProxies: knownProxies)
        }

        return Self.parseNormalMatch(trailing: trailing, knownProxies: knownProxies)
    }

    private static func parseNormalMatch(
        trailing: String,
        knownProxies: Set<String>) -> DomainRouteLogMatch?
    {
        if trailing.hasPrefix("match ") {
            guard let usingRange = trailing.range(of: " using ", options: .backwards) else { return nil }
            let matchStart = trailing.index(trailing.startIndex, offsetBy: 6)
            let matchExpr = String(trailing[matchStart..<usingRange.lowerBound]).trimmed
            let usingExpr = String(trailing[usingRange.upperBound...]).trimmed
            guard !matchExpr.isEmpty, !usingExpr.isEmpty else { return nil }

            let (ruleType, rulePayload) = Self.parseParenMatch(matchExpr)
            let (policy, leaf) = Self.parseUsingExpression(usingExpr, knownProxies: knownProxies)
            guard !policy.isEmpty else { return nil }
            return DomainRouteLogMatch(
                ruleType: ruleType,
                rulePayload: rulePayload,
                policy: policy,
                leafProxy: leaf,
                dialError: nil)
        }

        if trailing.hasPrefix("using ") {
            let usingExpr = String(trailing.dropFirst(6)).trimmed
            let (policy, leaf) = Self.parseUsingExpression(usingExpr, knownProxies: knownProxies)
            guard !policy.isEmpty else { return nil }
            return DomainRouteLogMatch(
                ruleType: nil,
                rulePayload: nil,
                policy: policy,
                leafProxy: leaf,
                dialError: nil)
        }

        return nil
    }

    private static func parseDialError(
        beforeArrow: String,
        srcToken: String,
        trailing: String,
        knownProxies: Set<String>) -> DomainRouteLogMatch?
    {
        let bodyStart = beforeArrow.index(beforeArrow.startIndex, offsetBy: 11) // "[TCP] dial "
        let body = String(beforeArrow[bodyStart...])
        guard body.hasSuffix(" " + srcToken) else { return nil }
        let descriptor = String(body.dropLast(srcToken.count + 1)).trimmed
        guard !descriptor.isEmpty else { return nil }

        let dialError: String? = if trailing.hasPrefix("error: ") {
            String(trailing.dropFirst(7)).trimmedNonEmpty
        } else {
            trailing.trimmedNonEmpty
        }

        if let matchRange = descriptor.range(of: " (match ", options: .backwards), descriptor.hasSuffix(")") {
            let policyExpr = String(descriptor[..<matchRange.lowerBound]).trimmed
            let inner = String(descriptor[matchRange.upperBound..<descriptor.index(before: descriptor.endIndex)])
                .trimmed
            let (policy, leaf) = Self.parseUsingExpression(policyExpr, knownProxies: knownProxies)
            let (ruleType, rulePayload) = Self.parseSlashMatch(inner)
            guard !policy.isEmpty else { return nil }
            return DomainRouteLogMatch(
                ruleType: ruleType,
                rulePayload: rulePayload,
                policy: policy,
                leafProxy: leaf,
                dialError: dialError)
        }

        let (policy, leaf) = Self.parseUsingExpression(descriptor, knownProxies: knownProxies)
        guard !policy.isEmpty else { return nil }
        return DomainRouteLogMatch(
            ruleType: nil,
            rulePayload: nil,
            policy: policy,
            leafProxy: leaf,
            dialError: dialError)
    }

    private static func parseParenMatch(_ expr: String) -> (String, String?) {
        guard let open = expr.firstIndex(of: "("), expr.hasSuffix(")") else {
            return (expr, nil)
        }
        let type = String(expr[..<open]).trimmed
        let payload = String(expr[expr.index(after: open)..<expr.index(before: expr.endIndex)]).trimmedNonEmpty
        return (type, payload)
    }

    private static func parseSlashMatch(_ expr: String) -> (String, String?) {
        guard let slash = expr.firstIndex(of: "/") else {
            return (expr, nil)
        }
        let type = String(expr[..<slash]).trimmed
        let payload = String(expr[expr.index(after: slash)...]).trimmedNonEmpty
        return (type, payload)
    }

    static func parseUsingExpression(_ expr: String, knownProxies: Set<String> = []) -> (String, String?) {
        let trimmed = expr.trimmed
        if knownProxies.contains(trimmed) || ["DIRECT", "REJECT", "REJECT-DROP", "PASS", "GLOBAL"].contains(trimmed) {
            return (trimmed, nil)
        }
        guard trimmed.hasSuffix("]") else { return (trimmed, nil) }

        // Find the `[` whose prefix is a known group name if possible; otherwise fall back to first `[`.
        var idx = trimmed.startIndex
        var fallbackOpen: String.Index?
        while idx < trimmed.endIndex {
            if trimmed[idx] == "[" {
                if fallbackOpen == nil { fallbackOpen = idx }
                let prefix = String(trimmed[..<idx])
                if knownProxies.contains(prefix) || prefix == "GLOBAL" {
                    let leaf = String(trimmed[trimmed.index(after: idx)..<trimmed.index(before: trimmed.endIndex)])
                        .trimmedNonEmpty
                    return (prefix, leaf)
                }
            }
            idx = trimmed.index(after: idx)
        }

        if let open = fallbackOpen, open > trimmed.startIndex {
            let prefix = String(trimmed[..<open])
            let leaf = String(trimmed[trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)])
                .trimmedNonEmpty
            return (prefix, leaf)
        }
        return (trimmed, nil)
    }

    /// Extract the trailing source endpoint token and port from the prefix before `" --> "`.
    /// Handles optional process annotations appended by mihomo under `find-process-mode: strict/always`,
    /// e.g. `127.0.0.1:59812(MihoLens)` or `[::1]:59812(My App)`.
    private static func extractSourceEndpoint(from beforeArrow: String) -> (token: String, port: UInt16)? {
        let trimmed = beforeArrow.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        let endpointEnd: String.Index
        if trimmed.hasSuffix(")"), let openParen = trimmed.lastIndex(of: "(") {
            endpointEnd = openParen
        } else {
            endpointEnd = trimmed.endIndex
        }

        let prefixBeforeParen = trimmed[..<endpointEnd]
        let tokenStart: String.Index = if let space = prefixBeforeParen.lastIndex(of: " ") {
            trimmed.index(after: space)
        } else {
            trimmed.startIndex
        }

        let endpointPart = String(trimmed[tokenStart..<endpointEnd])
        guard let port = Self.extractPort(from: endpointPart) else { return nil }
        let fullToken = String(trimmed[tokenStart..<trimmed.endIndex])
        return (fullToken, port)
    }

    private static func extractPort(from endpoint: String) -> UInt16? {
        guard let colon = endpoint.lastIndex(of: ":") else { return nil }
        return UInt16(endpoint[endpoint.index(after: colon)...])
    }
}

struct DomainRouteResult: Equatable, Sendable {
    let query: DomainRouteQuery
    let mode: CoreMode
    let ruleType: String?
    let rulePayload: String?
    let policy: String
    let chain: [String]
    let finalNode: String
    let finalNodeType: String?
    let dialError: String?

    var canonicalRuleType: String? {
        guard let ruleType = self.ruleType?.trimmedNonEmpty else { return nil }
        switch NativeRuleSyntax.normalizedType(ruleType) {
        case "DOMAIN": return "DOMAIN"
        case "DOMAINSUFFIX": return "DOMAIN-SUFFIX"
        case "DOMAINKEYWORD": return "DOMAIN-KEYWORD"
        case "DOMAINWILDCARD": return "DOMAIN-WILDCARD"
        case "DOMAINREGEX": return "DOMAIN-REGEX"
        case "RULESET": return "RULE-SET"
        case "GEOSITE": return "GEOSITE"
        case "GEOIP": return "GEOIP"
        case "IPCIDR": return "IP-CIDR"
        case "IPCIDR6": return "IP-CIDR6"
        case "PROCESSNAME": return "PROCESS-NAME"
        case "PROCESSPATH": return "PROCESS-PATH"
        case "PROCESSPATHREGEX": return "PROCESS-PATH-REGEX"
        case "DSTPORT": return "DST-PORT"
        case "SRCPORT": return "SRC-PORT"
        case "MATCH": return "MATCH"
        default: return ruleType.uppercased()
        }
    }
}

enum DomainRouteProbeOutcome: Equatable, Sendable {
    case matched(DomainRouteResult)
    case invalidDomain
    case controllerError
    case proxyUnavailable
    case proxyAuthRequired
    case timeout
}

struct DomainRouteContext: Identifiable, Equatable {
    let id = UUID()
    let session: UUID
    let initialDomain: String
}

private final class ProbeSocketHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32

    init(fd: Int32) {
        self.fd = fd
    }

    func close() {
        self.lock.lock()
        let current = self.fd
        self.fd = -1
        self.lock.unlock()
        if current >= 0 {
            Darwin.shutdown(current, SHUT_RDWR)
            Darwin.close(current)
        }
    }

    deinit {
        self.close()
    }
}

private enum ProxyConnectFailure: Error {
    case unavailable
    case authRequired
}

private final class WebSocketOpenObserver: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    private var resolved: Bool?

    func waitForOpen() async -> Bool {
        await withCheckedContinuation { continuation in
            self.lock.lock()
            if let resolved = self.resolved {
                self.lock.unlock()
                continuation.resume(returning: resolved)
                return
            }
            self.continuation = continuation
            self.lock.unlock()
        }
    }

    func resolve(_ value: Bool) {
        self.lock.lock()
        guard self.resolved == nil else {
            self.lock.unlock()
            return
        }
        self.resolved = value
        let cont = self.continuation
        self.continuation = nil
        self.lock.unlock()
        cont?.resume(returning: value)
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?)
    {
        self.resolve(true)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        self.resolve(false)
    }
}

enum DomainRouteProbe {
    static let defaultTimeoutSeconds: TimeInterval = 8.0

    static func resolveChain(
        policy: String,
        leafProxy: String?,
        proxies: [String: ProxyGroup]) -> (chain: [String], finalNode: String, finalNodeType: String?)
    {
        var chain = [policy]
        var visited: Set<String> = [policy]
        var current = policy

        for _ in 0..<16 {
            guard let next = proxies[current]?.now?.trimmedNonEmpty,
                  !visited.contains(next)
            else { break }
            chain.append(next)
            visited.insert(next)
            current = next
        }

        if let leaf = leafProxy?.trimmedNonEmpty {
            if let existingIndex = chain.firstIndex(of: leaf) {
                chain = Array(chain[...existingIndex])
            } else if chain.count == 1 {
                chain.append(leaf)
            } else if let parent = chain.dropLast().last,
                      proxies[parent]?.all.contains(leaf) == true
            {
                chain[chain.count - 1] = leaf
            } else if proxies[chain.last ?? ""]?.all.contains(leaf) == true {
                chain.append(leaf)
            } else {
                chain.append(leaf)
            }
        }

        let finalNode = chain.last ?? policy
        let finalNodeType = proxies[finalNode]?.type?.trimmedNonEmpty
        return (chain, finalNode, finalNodeType)
    }

    static func probe(
        rawInput: String,
        client: MihomoAPIService,
        proxyHost: String?,
        timeoutSeconds: TimeInterval = defaultTimeoutSeconds) async -> DomainRouteProbeOutcome
    {
        guard let query = DomainRouteQuery.parse(rawInput) else { return .invalidDomain }

        let config: ConfigSnapshot
        let proxiesMap: [String: ProxyGroup]
        do {
            async let fetchedConfig: ConfigSnapshot = client.request(.getConfigs)
            async let fetchedProxies: ProxyGroupsResponse = client.request(.proxies)
            config = try await fetchedConfig
            proxiesMap = (try? await fetchedProxies)?.proxies ?? [:]
        } catch {
            return .controllerError
        }

        guard !Task.isCancelled else { return .controllerError }
        guard let proxyURL = GeminiRegionProbe.proxyURL(host: proxyHost, config: config),
              let resolvedHost = proxyURL.host?.trimmedNonEmpty,
              let resolvedPort = proxyURL.port
        else {
            return .proxyUnavailable
        }

        let mode = CoreMode(rawValue: (config.mode ?? "rule").lowercased()) ?? .rule
        let wsTask: URLSessionWebSocketTask
        do {
            wsTask = try client.makeWebSocketTask(for: .logs(level: "info"))
        } catch {
            return .controllerError
        }

        let openObserver = WebSocketOpenObserver()
        wsTask.delegate = openObserver
        wsTask.resume()
        defer { (wsTask as URLSessionTask).cancel() }

        guard await Self.awaitWebSocketReady(wsTask, observer: openObserver, timeoutSeconds: 2.0) else {
            return .controllerError
        }
        // Give mihomo a brief moment after HTTP 101 upgrade to register the log subscriber.
        try? await Task.sleep(nanoseconds: 30_000_000)

        guard !Task.isCancelled else { return .controllerError }
        let connectOutcome: Result<(ProbeSocketHandle, UInt16), ProxyConnectFailure> =
            await Task.detached(priority: .userInitiated) {
                Self.openProxyConnect(
                    proxyHost: resolvedHost,
                    proxyPort: resolvedPort,
                    targetHost: query.host,
                    targetPort: query.port)
            }.value

        let socketHandle: ProbeSocketHandle
        let sourcePort: UInt16
        switch connectOutcome {
        case let .success((handle, port)):
            socketHandle = handle
            sourcePort = port
        case .failure(.authRequired):
            return .proxyAuthRequired
        case .failure(.unavailable):
            return .proxyUnavailable
        }
        defer { socketHandle.close() }

        let requireSourcePort = Self.isLoopbackHost(resolvedHost)
        let knownProxies = Set(proxiesMap.keys)

        let criteria = LogMatchCriteria(
            query: query,
            sourcePort: sourcePort,
            requireSourcePort: requireSourcePort,
            knownProxies: knownProxies)

        guard let logMatch = await Self.waitForLogMatch(
            wsTask: wsTask,
            criteria: criteria,
            timeoutSeconds: timeoutSeconds)
        else {
            return .timeout
        }

        let (chain, finalNode, finalNodeType) = Self.resolveChain(
            policy: logMatch.policy,
            leafProxy: logMatch.leafProxy,
            proxies: proxiesMap)

        return .matched(DomainRouteResult(
            query: query,
            mode: mode,
            ruleType: logMatch.ruleType,
            rulePayload: logMatch.rulePayload,
            policy: logMatch.policy,
            chain: chain,
            finalNode: finalNode,
            finalNodeType: finalNodeType,
            dialError: logMatch.dialError))
    }

    private struct LogMatchCriteria: Sendable {
        let query: DomainRouteQuery
        let sourcePort: UInt16
        let requireSourcePort: Bool
        let knownProxies: Set<String>
    }

    private static func isLoopbackHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        return lower == "127.0.0.1" || lower == "localhost" || lower == "::1" || lower == "[::1]"
    }

    private static func awaitWebSocketReady(
        _ wsTask: URLSessionWebSocketTask,
        observer: WebSocketOpenObserver,
        timeoutSeconds: TimeInterval) async -> Bool
    {
        await withTaskCancellationHandler {
            await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    await observer.waitForOpen()
                }
                group.addTask {
                    do {
                        try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                    } catch {
                        return false
                    }
                    observer.resolve(false)
                    (wsTask as URLSessionTask).cancel()
                    return false
                }
                let ready = await group.next() ?? false
                group.cancelAll()
                return ready
            }
        } onCancel: {
            observer.resolve(false)
            (wsTask as URLSessionTask).cancel()
        }
    }

    private static func waitForLogMatch(
        wsTask: URLSessionWebSocketTask,
        criteria: LogMatchCriteria,
        timeoutSeconds: TimeInterval) async -> DomainRouteLogMatch?
    {
        let decoder = JSONDecoder()
        return await withTaskCancellationHandler {
            await withTaskGroup(of: DomainRouteLogMatch?.self) { group in
                group.addTask {
                    while !Task.isCancelled {
                        do {
                            let message = try await wsTask.receive()
                            let data: Data
                            switch message {
                            case let .string(text):
                                data = Data(text.utf8)
                            case let .data(raw):
                                data = raw
                            @unknown default:
                                continue
                            }
                            guard let entry = try? decoder.decode(LogLine.self, from: data),
                                  let linePayload = entry.payload
                            else { continue }
                            if let matched = DomainRouteLogMatch.parse(
                                payload: linePayload,
                                expectedHost: criteria.query.host,
                                expectedPort: criteria.query.port,
                                expectedSourcePort: criteria.sourcePort,
                                requireSourcePort: criteria.requireSourcePort,
                                knownProxies: criteria.knownProxies)
                            {
                                return matched
                            }
                        } catch {
                            return nil
                        }
                    }
                    return nil
                }
                group.addTask {
                    do {
                        try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                    } catch {
                        return nil
                    }
                    (wsTask as URLSessionTask).cancel()
                    return nil
                }
                let result = await group.next().flatMap { $0 }
                (wsTask as URLSessionTask).cancel()
                group.cancelAll()
                return result
            }
        } onCancel: {
            (wsTask as URLSessionTask).cancel()
        }
    }

    private static func openProxyConnect(
        proxyHost: String,
        proxyPort: Int,
        targetHost: String,
        targetPort: Int) -> Result<(ProbeSocketHandle, UInt16), ProxyConnectFailure>
    {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        hints.ai_family = AF_UNSPEC
        var infoList: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(proxyHost, String(proxyPort), &hints, &infoList) == 0,
              let firstInfo = infoList
        else { return .failure(.unavailable) }
        defer { freeaddrinfo(firstInfo) }

        var connectedFD: Int32 = -1
        var cursor: UnsafeMutablePointer<addrinfo>? = firstInfo
        while let info = cursor {
            defer { cursor = info.pointee.ai_next }
            let fd = Darwin.socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            guard fd >= 0 else { continue }

            var tv = timeval(tv_sec: 2, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var rtv = timeval(tv_sec: 0, tv_usec: 150_000)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &rtv, socklen_t(MemoryLayout<timeval>.size))

            if Darwin.connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 {
                connectedFD = fd
                break
            }
            Darwin.close(fd)
        }

        guard connectedFD >= 0 else { return .failure(.unavailable) }
        let handle = ProbeSocketHandle(fd: connectedFD)

        guard let localPort = Self.localPort(for: connectedFD) else {
            handle.close()
            return .failure(.unavailable)
        }

        let request = "CONNECT \(targetHost):\(targetPort) HTTP/1.1\r\nHost: \(targetHost):\(targetPort)\r\n\r\n"
        let bytes = Array(request.utf8)
        let sent = bytes.withUnsafeBytes { rawBuffer in
            Darwin.send(connectedFD, rawBuffer.baseAddress, rawBuffer.count, 0)
        }
        guard sent == bytes.count else {
            handle.close()
            return .failure(.unavailable)
        }

        // Peek briefly to detect immediate 407 Proxy Authentication Required.
        var reply = [UInt8](repeating: 0, count: 128)
        let received = Darwin.recv(connectedFD, &reply, reply.count, 0)
        if received > 0,
           let text = String(bytes: reply.prefix(received), encoding: .utf8),
           text.hasPrefix("HTTP/"),
           text.contains(" 407 ")
        {
            handle.close()
            return .failure(.authRequired)
        }

        return .success((handle, localPort))
    }

    private static func localPort(for fd: Int32) -> UInt16? {
        var storage = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let status = withUnsafeMutablePointer(to: &storage) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                getsockname(fd, sockPtr, &length)
            }
        }
        guard status == 0 else { return nil }
        switch Int32(storage.ss_family) {
        case AF_INET:
            let addr = withUnsafePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            }
            return UInt16(bigEndian: addr.sin_port)
        case AF_INET6:
            let addr = withUnsafePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
            }
            return UInt16(bigEndian: addr.sin6_port)
        default:
            return nil
        }
    }
}
