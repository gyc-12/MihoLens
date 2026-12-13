import Foundation

enum EgressIPType: String, Equatable, Sendable { case residential, hosting, business, education, unknown }
enum EgressIPOrigin: Equatable, Sendable {
    case native(country: String)
    case broadcast(asnCountry: String?, locationCountry: String?)
    case unknown
}
enum EgressIPRiskLevel: String, Equatable, Sendable { case clean, moderate, high, unknown }
enum EgressIPRiskFlag: String, Equatable, Sendable { case proxy, vpn, tor, abuser, datacenter }

struct EgressIPIntelligence: Equatable, Sendable {
    let ipType: EgressIPType
    let ipOrigin: EgressIPOrigin
    let riskLevel: EgressIPRiskLevel
    let riskFlags: [EgressIPRiskFlag]
    let asnNumber: String?
    let asnOrg: String?
    let abuserScore: String?

    private static let countries = Set(Locale.Region.isoRegions.map(\.identifier))
    private static func country(_ value: Any?) -> String? {
        guard let code = (value as? String)?.trimmed.uppercased(), code.utf8.count == 2, countries.contains(code) else { return nil }
        return code
    }
    private static func type(_ text: Any?) -> EgressIPType? {
        switch (text as? String)?.trimmed.lowercased() {
        case "isp", "residential": .residential
        case "hosting", "datacenter", "data center": .hosting
        case "business", "commercial": .business
        case "education", "educational": .education
        default: nil
        }
    }
    private static func asnTag(_ raw: Any?) -> String? {
        let value = (raw as? NSNumber)?.stringValue ?? (raw as? String)?.trimmed
        let digits = value?.uppercased().replacingOccurrences(of: #"^AS"#, with: "", options: .regularExpression)
        return digits.flatMap(UInt32.init).map { "AS\($0)" }
    }
    private static func cloudOrg(_ name: String?) -> Bool {
        guard let name else { return false }
        return ["amazon technologies", "amazon data services", "amazon.com, inc", "google cloud", "digitalocean", "hetzner", "linode", "ovh", "vultr", "cloudflare"].contains { name.localizedCaseInsensitiveContains($0) }
    }
    static func fallback(org: String?) -> Self? {
        guard cloudOrg(org) else { return nil }
        return Self(ipType: .hosting, ipOrigin: .unknown, riskLevel: .moderate, riskFlags: [.datacenter], asnNumber: nil, asnOrg: org, abuserScore: nil)
    }

    static func classify(_ data: Data, for info: EgressIPInfo) -> Self? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["error"] == nil, (object["ip"] as? String).map({ $0 == info.ip }) != false else { return nil }
        if object["isResidential"] != nil || object["isBroadcast"] != nil || object["fraudScore"] != nil {
            return classifyIPPure(object, for: info)
        }
        if let risk = object["risk"] as? [String: Any] {
            return classifyIPQuery(object, risk: risk, for: info)
        }
        return classifyIPAPI(object, for: info)
    }

    private static func classifyIPPure(_ object: [String: Any], for info: EgressIPInfo) -> Self? {
        let residential = object["isResidential"] as? Bool
        let broadcast = object["isBroadcast"] as? Bool
        let score = (object["fraudScore"] as? NSNumber)?.intValue
        let ipType: EgressIPType = switch residential {
        case true: .residential
        case false: .hosting
        case nil: cloudOrg(info.org) ? .hosting : .unknown
        }
        let located = country(object["countryCode"]) ?? country(info.country)
        let origin: EgressIPOrigin = switch broadcast {
        case false: located.map(EgressIPOrigin.native) ?? .unknown
        case true: .broadcast(asnCountry: nil, locationCountry: located)
        case nil: .unknown
        }
        var flags: [EgressIPRiskFlag] = []
        if ipType == .hosting { flags.append(.datacenter) }
        let risk: EgressIPRiskLevel
        if let score, score >= 70 { risk = .high }
        else if let score, score >= 30 { risk = .moderate }
        else if !flags.isEmpty { risk = .moderate }
        else if ipType == .residential || (score != nil && score! < 30) { risk = .clean }
        else { risk = .unknown }
        let number = asnTag(object["asn"])
        let org = (object["asOrganization"] as? String)?.trimmedNonEmpty ?? info.org
        let scoreText = score.map { "\($0)/100" }
        guard ipType != .unknown || origin != .unknown || risk != .unknown else { return nil }
        return Self(ipType: ipType, ipOrigin: origin, riskLevel: risk, riskFlags: flags, asnNumber: number, asnOrg: org, abuserScore: scoreText)
    }

    private static func classifyIPQuery(_ object: [String: Any], risk riskObject: [String: Any], for info: EgressIPInfo) -> Self? {
        let isp = object["isp"] as? [String: Any] ?? [:]
        let isDatacenter = riskObject["is_datacenter"] as? Bool
        let ipType: EgressIPType = switch isDatacenter {
        case true: .hosting
        case false: .residential
        case nil: cloudOrg(info.org) ? .hosting : .unknown
        }
        var flags: [EgressIPRiskFlag] = [.proxy, .vpn, .tor].filter { riskObject["is_" + $0.rawValue] as? Bool == true }
        if ipType == .hosting { flags.append(.datacenter) }
        let score = (riskObject["risk_score"] as? NSNumber)?.intValue
        let risk: EgressIPRiskLevel
        if flags.contains(.tor) || (score ?? 0) >= 70 { risk = .high }
        else if !flags.isEmpty || (score ?? 0) >= 30 { risk = .moderate }
        else if ipType == .residential { risk = .clean }
        else { risk = .unknown }
        let number = asnTag(isp["asn"])
        let org = (isp["org"] as? String)?.trimmedNonEmpty ?? (isp["isp"] as? String)?.trimmedNonEmpty ?? info.org
        let scoreText = score.map { "\($0)/100" }
        guard ipType != .unknown || risk != .unknown else { return nil }
        return Self(ipType: ipType, ipOrigin: .unknown, riskLevel: risk, riskFlags: flags, asnNumber: number, asnOrg: org, abuserScore: scoreText)
    }

    private static func classifyIPAPI(_ object: [String: Any], for info: EgressIPInfo) -> Self? {
        let asn = object["asn"] as? [String: Any] ?? [:], company = object["company"] as? [String: Any] ?? [:]
        let location = object["location"] as? [String: Any]
        let ipType: EgressIPType = object["is_datacenter"] as? Bool == true ? .hosting :
            type(asn["type"]) ?? type(company["type"]) ?? (cloudOrg(info.org) ? .hosting : .unknown)
        let origin: EgressIPOrigin
        if let registered = country(asn["country"]), let located = country(location?["country_code"]) {
            origin = registered == located ? .native(country: located) : .broadcast(asnCountry: registered, locationCountry: located)
        } else { origin = .unknown }
        var flags: [EgressIPRiskFlag] = [.proxy, .vpn, .tor, .abuser].filter { object["is_" + $0.rawValue] as? Bool == true }
        if ipType == .hosting { flags.append(.datacenter) }
        let scores = [object["abuser_score"], company["abuser_score"], asn["abuser_score"]].compactMap { raw -> (String, Double, Bool)? in
            let text = (raw as? String)?.trimmedNonEmpty ?? (raw as? NSNumber)?.stringValue
            guard let text, let first = text.split(whereSeparator: { $0.isWhitespace || $0 == "(" }).first,
                  let number = Double(first), number.isFinite, number >= 0 else { return nil }
            return (text, number, number >= 0.05 || text.localizedCaseInsensitiveContains("high"))
        }
        let risk: EgressIPRiskLevel
        if flags.contains(.tor) || flags.contains(.abuser) || scores.contains(where: { $0.2 }) { risk = .high }
        else if !flags.isEmpty { risk = .moderate }
        else if ipType == .residential { risk = .clean }
        else { risk = .unknown }
        let number = asnTag(asn["asn"])
        let org = (asn["org"] as? String)?.trimmedNonEmpty ?? (asn["descr"] as? String)?.trimmedNonEmpty ?? (company["name"] as? String)?.trimmedNonEmpty
        let score = scores.max { $0.1 < $1.1 }?.0
        guard ipType != .unknown || origin != .unknown || risk != .unknown || number != nil || org != nil || score != nil else { return nil }
        return Self(ipType: ipType, ipOrigin: origin, riskLevel: risk, riskFlags: flags, asnNumber: number, asnOrg: org ?? info.org, abuserScore: score)
    }
}
