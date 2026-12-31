import CoreFoundation
import Darwin
import Foundation

enum EgressIPType: String, Equatable, Sendable {
    case residential
    case isp
    case mobile
    case hosting
    case business
    case education
    case unknown
}

enum EgressIPAddressFamily: String, Equatable, Sendable {
    case ipv4
    case ipv6

    var displayName: String {
        switch self {
        case .ipv4: "IPv4"
        case .ipv6: "IPv6"
        }
    }

    var sortOrder: Int {
        switch self {
        case .ipv4: 0
        case .ipv6: 1
        }
    }

    static func from(ip: String) -> Self? {
        if BatchIPQualityProbe.validIPv4(ip) { return .ipv4 }
        if BatchIPQualityProbe.validIPv6(ip) { return .ipv6 }
        return nil
    }
}

enum EgressIPOriginSource: String, Equatable, Sendable {
    case providerFlag
    case asnComparison
    case rirComparison
}

enum EgressRiskFlagCoverage: String, Equatable, Sendable {
    case complete
    case partial
    case unchecked
}

enum EgressIPOrigin: Equatable, Sendable {
    case native(country: String)
    case broadcast(asnCountry: String?, locationCountry: String?)
    case unknown
}

enum EgressIPRiskLevel: String, Equatable, Sendable {
    case clean
    case moderate
    case high
    case unknown

    var sortRank: Int {
        switch self {
        case .clean: 0
        case .unknown: 1
        case .moderate: 2
        case .high: 3
        }
    }
}

enum EgressIPRiskFlag: String, Equatable, Sendable, CaseIterable {
    case proxy
    case vpn
    case tor
    case abuser
    case datacenter
}

/// Shared provider parsing helpers and unified risk rules for batch IP quality checks.
enum EgressIPIntelligence {
    private static let countries = Set(Locale.Region.isoRegions.map(\.identifier))

    static func country(_ value: Any?) -> String? {
        guard let code = (value as? String)?.trimmed.uppercased(), code.utf8.count == 2, self.countries.contains(code) else {
            return nil
        }
        return code
    }

    static func strictBool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber else { return nil }
        guard CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    static func strictScore(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber else { return nil }
        guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let doubleValue = number.doubleValue
        guard doubleValue.isFinite, (0.0...100.0).contains(doubleValue) else { return nil }
        return Int(doubleValue.rounded())
    }

    static func connectionType(_ text: Any?) -> EgressIPType? {
        switch (text as? String)?.trimmed.lowercased() {
        case "residential": .residential
        case "isp": .isp
        case "mobile", "cellular": .mobile
        case "hosting", "datacenter", "data center": .hosting
        case "business", "commercial": .business
        case "education", "educational": .education
        default: nil
        }
    }

    static func asnTag(_ raw: Any?) -> String? {
        let value: String?
        if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            value = number.stringValue
        } else {
            value = (raw as? String)?.trimmed
        }
        let digits = value?.uppercased().replacingOccurrences(of: #"^AS"#, with: "", options: .regularExpression)
        return digits.flatMap(UInt32.init).map { "AS\($0)" }
    }

    static func cloudOrg(_ name: String?) -> Bool {
        guard let name else { return false }
        return [
            "amazon technologies", "amazon data services", "amazon.com, inc",
            "google cloud", "digitalocean", "hetzner", "linode", "ovh", "vultr", "cloudflare",
        ].contains { name.localizedCaseInsensitiveContains($0) }
    }

    static func riskFlagCoverage(in riskObject: [String: Any], keys: [String] = ["is_proxy", "is_vpn", "is_tor"]) -> EgressRiskFlagCoverage {
        let presentCount = keys.count(where: { self.strictBool(riskObject[$0]) != nil })
        if presentCount == 0 { return .unchecked }
        if presentCount == keys.count { return .complete }
        return .partial
    }

    /// Single source of truth for effective risk level across batch IP quality checks and filters.
    static func unifiedRiskLevel(
        score: Int?,
        flags: [EgressIPRiskFlag],
        highAbuseSignal: Bool = false) -> EgressIPRiskLevel
    {
        if flags.contains(.tor) || flags.contains(.abuser) || highAbuseSignal {
            return .high
        }
        let hasProxyOrVPN = flags.contains(.proxy) || flags.contains(.vpn)
        if let score {
            switch NodeIPPurityTier.from(score: score) {
            case .high: return .high
            case .moderate: return .moderate
            case .veryClean, .low:
                return hasProxyOrVPN ? .moderate : .clean
            case .unknown:
                break
            }
        }
        if hasProxyOrVPN {
            return .moderate
        }
        return .unknown
    }
}
