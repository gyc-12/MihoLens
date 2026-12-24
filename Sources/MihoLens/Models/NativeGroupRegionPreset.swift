import Foundation

/// Name-based shortcuts for the group's native `filter`. No preset state is written to YAML.
enum NativeGroupRegionPreset: String, CaseIterable, Identifiable {
    case hongKong = "HK"
    case taiwan = "TW"
    case japan = "JP"
    case singapore = "SG"
    case unitedStates = "US"
    case southKorea = "KR"
    case unitedKingdom = "GB"
    case canada = "CA"
    case australia = "AU"
    case germany = "DE"
    case france = "FR"
    case netherlands = "NL"
    case malaysia = "MY"
    case thailand = "TH"

    var id: String { rawValue }
    var titleKey: String { "ui.groups.filter_region.\(rawValue.lowercased())" }

    var flag: String {
        let indicators = self.rawValue.unicodeScalars.compactMap { Unicode.Scalar($0.value + 0x1F1A5) }
        return String(String.UnicodeScalarView(indicators))
    }

    private var aliases: (local: String, latin: String) {
        switch self {
        case .hongKong: ("香港", "HKG|Hong[ ._-]*Kong")
        case .taiwan: ("台湾|台灣|臺灣|台北|臺北", "TWN|TPE|Taiwan|Taipei")
        case .japan: ("日本|东京|東京|大阪", "JPN|NRT|HND|KIX|Japan|Tokyo|Osaka")
        case .singapore: ("新加坡|狮城|獅城", "SGP|Singapore")
        case .unitedStates: ("美国|美國|纽约|紐約|洛杉矶|洛杉磯", "USA|United[ ._-]*States|New[ ._-]*York|Los[ ._-]*Angeles|LAX|SFO")
        case .southKorea: ("韩国|韓國|南韩|南韓|首尔|首爾", "KOR|ICN|South[ ._-]*Korea|Seoul")
        case .unitedKingdom: ("英国|英國|伦敦|倫敦", "UK|GBR|LHR|United[ ._-]*Kingdom|London")
        case .canada: ("加拿大|多伦多|多倫多|温哥华|溫哥華", "YYZ|YVR|Canada|Toronto|Vancouver")
        case .australia: ("澳大利亚|澳大利亞|澳洲|悉尼|雪梨", "AUS|SYD|Australia|Sydney")
        case .germany: ("德国|德國|法兰克福|法蘭克福", "DEU|Germany|Frankfurt")
        case .france: ("法国|法國|巴黎", "CDG|France|Paris")
        case .netherlands: ("荷兰|荷蘭|阿姆斯特丹", "NLD|AMS|Netherlands|Amsterdam")
        case .malaysia: ("马来西亚|馬來西亞|吉隆坡", "MYS|KUL|Malaysia|Kuala[ ._-]*Lumpur")
        case .thailand: ("泰国|泰國|曼谷", "THA|BKK|Thailand|Bangkok")
        }
    }

    private var fragment: String {
        let names = self.aliases
        // Require a token boundary around Latin aliases, while allowing a suffix like US01.
        return "\(self.flag)|\(names.local)|(?:^|[^a-z0-9])(?:\(self.rawValue)|\(names.latin))[0-9]*(?:$|[^a-z0-9])"
    }

    static func pattern(for selection: Set<Self>) -> String? {
        let selected = self.allCases.filter(selection.contains)
        guard !selected.isEmpty else { return nil }
        return "(?i)(?:\(selected.map(\.fragment).joined(separator: "|")))"
    }

    static func selection(in pattern: String?) -> Set<Self> {
        guard let pattern, pattern.hasPrefix("(?i)(?:") else { return [] }
        let selected = Set(self.allCases.filter { pattern.contains($0.fragment) })
        // Only restore a pattern we could have produced; don't infer choices from hand-written regex.
        return self.pattern(for: selected) == pattern ? selected : []
    }
}
