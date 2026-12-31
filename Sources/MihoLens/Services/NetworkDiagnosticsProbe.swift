import Darwin
import Foundation

enum IPCIDRMatcher {
    static func matches(_ ip: String, cidr: String) -> Bool {
        guard !ip.utf8.contains(0), !cidr.utf8.contains(0) else { return false }
        let parts = cidr.trimmed.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2,
              let prefixLength = Int(parts[1]), prefixLength >= 0
        else { return false }
        let networkText = String(parts[0]).trimmed

        var ip4 = in_addr()
        var net4 = in_addr()
        if inet_pton(AF_INET, ip, &ip4) == 1, inet_pton(AF_INET, networkText, &net4) == 1 {
            guard prefixLength <= 32 else { return false }
            let ipValue = UInt32(bigEndian: ip4.s_addr)
            let netValue = UInt32(bigEndian: net4.s_addr)
            if prefixLength == 0 { return true }
            let mask = UInt32.max << (32 - prefixLength)
            return (ipValue & mask) == (netValue & mask)
        }

        var ip6 = in6_addr()
        var net6 = in6_addr()
        if inet_pton(AF_INET6, ip, &ip6) == 1, inet_pton(AF_INET6, networkText, &net6) == 1 {
            guard prefixLength <= 128 else { return false }
            let ipBytes = withUnsafeBytes(of: &ip6) { Array($0) }
            let netBytes = withUnsafeBytes(of: &net6) { Array($0) }
            let fullBytes = prefixLength / 8
            for idx in 0..<fullBytes where ipBytes[idx] != netBytes[idx] {
                return false
            }
            let remainingBits = prefixLength % 8
            if remainingBits > 0 {
                let mask = UInt8(0xFF) << (8 - remainingBits)
                return (ipBytes[fullBytes] & mask) == (netBytes[fullBytes] & mask)
            }
            return true
        }
        return false
    }

    static func ipv4Prefix24(_ ip: String) -> String? {
        guard !ip.utf8.contains(0) else { return nil }
        var addr = in_addr()
        guard inet_pton(AF_INET, ip, &addr) == 1 else { return nil }
        let hostOrder = UInt32(bigEndian: addr.s_addr) & 0xFFFF_FF00
        var masked = in_addr(s_addr: hostOrder.bigEndian)
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &masked, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
        let prefix = String(decoding: buffer.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
        return "\(prefix)/24"
    }

    static func ipv6Prefix(_ ip: String, bits: Int = 64) -> String? {
        guard !ip.utf8.contains(0), (0...128).contains(bits) else { return nil }
        var addr = in6_addr()
        guard inet_pton(AF_INET6, ip, &addr) == 1 else { return nil }
        var bytes = withUnsafeBytes(of: &addr) { Array($0) }
        let fullBytes = bits / 8
        let remainingBits = bits % 8
        if fullBytes < 16 {
            if remainingBits > 0 {
                bytes[fullBytes] &= UInt8(0xFF) << (8 - remainingBits)
                for idx in (fullBytes + 1)..<16 { bytes[idx] = 0 }
            } else {
                for idx in fullBytes..<16 { bytes[idx] = 0 }
            }
        }
        var masked = in6_addr()
        withUnsafeMutableBytes(of: &masked) { dest in
            dest.copyBytes(from: bytes)
        }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &masked, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else { return nil }
        let prefix = String(decoding: buffer.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
        return "\(prefix)/\(bits)"
    }
}

struct ClaudeRegionEvaluation: Sendable {
    let trace: GeminiPage?
    let page: GeminiPage

    static let blockedRegions: Set<String> = ["CN", "HK", "MO", "RU", "BY", "IR", "KP", "SY", "CU"]

    var traceLocation: String? {
        CloudflareTraceParser.location(from: trace, expectedHostSuffix: "claude.ai")
    }

    var traceIP: String? {
        CloudflareTraceParser.ip(from: trace, expectedHostSuffix: "claude.ai")
    }

    var regionResult: SiteCheckResult {
        let loc = traceLocation
        if page.status == 429 { return .unconfirmed(.rateLimited) }
        if page.isCloudflareChallengeHeader { return .unconfirmed(.challenge) }
        let visible = page.visibleText
        let lower = page.html.lowercased()
        let denial = #"(?i)(?:app\s+unavailable[^\n.]{0,80}(?:country|region)|claude\s+is\s+(?:currently\s+)?(?:not\s+available|unavailable)\s+in\s+your\s+(?:country|region)|anthropic.{0,40}not\s+available\s+in\s+your\s+(?:country|region))"#
        if visible.range(of: denial, options: .regularExpression) != nil { return .regionRestricted(loc) }
        if CloudflareTraceParser.looksLikeChallenge(page) { return .unconfirmed(.challenge) }
        if page.status == 403 || page.status == 451 {
            return .unconfirmed(.accessDenied)
        }
        if let loc, Self.blockedRegions.contains(loc) { return .regionRestricted(loc) }
        guard page.url.scheme == "https",
              let host = page.url.host?.lowercased(), host == "claude.ai" || host.hasSuffix(".claude.ai"),
              page.status == 200, page.isHTML else { return .indeterminate }
        guard (lower.contains("claude") || lower.contains("anthropic")), let loc else { return .indeterminate }
        return .regionSupported(loc)
    }
}

enum NetworkDiagnosticsProbe {
    static let ipv4FallbackURL = "https://api.ipify.org?format=json"
    static let ipv6URL = "https://api6.ipify.org?format=json"
    static let ipPureURL = "https://my.ippure.com/v1/info"
    static let ipQueryBaseURL = "https://api.ipquery.io/"
    static let claudeURL = "https://claude.ai/"
    static let claudeTraceURL = "https://claude.ai/cdn-cgi/trace"

    static func checkClaudeWithObservation(
        proxy: URL,
        fetch: @Sendable (URL, String) async throws -> GeminiPage = GeminiRegionProbe.fetchPage) async -> (result: SiteCheckResult, observedIP: String?)
    {
        let trace = try? await fetch(proxy, claudeTraceURL)
        let observedIP = CloudflareTraceParser.ip(from: trace, expectedHostSuffix: "claude.ai")
        do {
            try Task.checkCancellation()
            let page = try await fetch(proxy, claudeURL)
            let evaluation = ClaudeRegionEvaluation(trace: trace, page: page)
            return (evaluation.regionResult, observedIP)
        }
        catch URLError.timedOut { return (.timeout, observedIP) }
        catch URLError.cannotConnectToHost { return (.proxyUnavailable, observedIP) }
        catch URLError.userAuthenticationRequired { return (.proxyAuthRequired, observedIP) }
        catch URLError.cannotParseResponse, URLError.httpTooManyRedirects, URLError.dataLengthExceedsMaximum {
            return (.indeterminate, observedIP)
        }
        catch { return (.unreachable, observedIP) }
    }
}
