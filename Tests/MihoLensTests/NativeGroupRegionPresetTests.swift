import Foundation
import Testing
import Yams

@testable import MihoLens

struct NativeGroupRegionPresetTests {
    @Test func commonNamesAndFlagsMatchEveryPreset() throws {
        let examples: [(NativeGroupRegionPreset, [String])] = [
            (.hongKong, ["🇭🇰 01", "HK01", "hkBN｜Hong-Kong-4", "香港 01"]),
            (.taiwan, ["🇹🇼 01", "TW02", "Taipei 06", "臺灣 05"]),
            (.japan, ["🇯🇵 01", "JP01", "Tokyo-03", "日本 04"]),
            (.singapore, ["🇸🇬 01", "SG01", "Singapore 2", "狮城 05"]),
            (.unitedStates, ["🇺🇸 01", "US01", "United States 2", "美國 01"]),
            (.southKorea, ["🇰🇷 01", "KR01", "South Korea 3", "首爾 06"]),
            (.unitedKingdom, ["🇬🇧 01", "UK05", "United_Kingdom-04", "英国 5"]),
            (.canada, ["🇨🇦 01", "CA01", "Toronto 2", "加拿大 2"]),
            (.australia, ["🇦🇺 01", "AUS01", "Australia 2", "悉尼 3"]),
            (.germany, ["🇩🇪 01", "DE01", "Germany 2", "德國 5"]),
            (.france, ["🇫🇷 01", "FR01", "France 2", "法国 2"]),
            (.netherlands, ["🇳🇱 01", "NL01", "Amsterdam 2", "荷蘭 5"]),
            (.malaysia, ["🇲🇾 01", "MY01", "Kuala Lumpur 2", "马来西亚 4"]),
            (.thailand, ["🇹🇭 01", "TH01", "Thailand 3", "曼谷 6"]),
        ]
        #expect(Set(examples.map { $0.0 }) == Set(NativeGroupRegionPreset.allCases))
        for (preset, names) in examples {
            let pattern = try #require(NativeGroupRegionPreset.pattern(for: [preset]))
            let regex = try NSRegularExpression(pattern: pattern)
            for name in names {
                #expect(self.matches(regex, name), "\(preset.rawValue) did not match \(name)")
            }
        }
    }

    @Test func combinationMatchesEitherRegionWithoutMatchingLetterFragments() throws {
        let selection: Set<NativeGroupRegionPreset> = [.unitedStates, .japan]
        let pattern = try #require(NativeGroupRegionPreset.pattern(for: selection))
        let regex = try NSRegularExpression(pattern: pattern)
        for name in ["US-01", "Premium_us02|线路", "高速US03", "🇯🇵 JP02", "Tokyo-3"] {
            #expect(self.matches(regex, name), "Did not match \(name)")
        }
        for name in ["AUS01", "Russia", "Status", "USWestCoast", "JPX", "TOKYONODE", "🇭🇰 HK01", "🇦🇺 Australia 01"] {
            #expect(!self.matches(regex, name), "Incorrect match for \(name)")
        }
        #expect(NativeGroupRegionPreset.selection(in: pattern) == selection)
        #expect(NativeGroupRegionPreset.selection(in: pattern + "|manual").isEmpty)
        #expect(NativeGroupRegionPreset.selection(in: "(?i)US|JP").isEmpty)
        #expect(NativeGroupRegionPreset.pattern(for: []) == nil)
    }

    @Test func nativeSavePreservesThePreviewPatternAndManualExclude() throws {
        let service = NativeProxyProviderService()
        let document = try service.read(configURL: URL(fileURLWithPath: "/tmp/group-region-fixture.yaml"), data: Data("""
            proxy-providers:
              Sample: {type: file, path: ./sample.yaml}
            rules: ['MATCH,DIRECT']
            """.utf8))
        let pattern = try #require(NativeGroupRegionPreset.pattern(for: [.hongKong, .singapore]))
        let draft = NativeGroupDraft(use: ["Sample"], filter: pattern, excludeFilter: "(?i)到期|traffic")
        let edit = try service.prepare(.configureGroup(name: "Asia", draft: draft, create: true), in: document)
        let group = try #require(edit.document.groups.first)
        #expect(group.filter == pattern)
        #expect(group.excludeFilter == draft.excludeFilter)
        #expect(NativeGroupRegionPreset.selection(in: group.filter) == [.hongKong, .singapore])
        let yaml = try service.expandedConfig(edit.file.updatedData)
        let raw = try #require(yaml["proxy-groups"]?.array().first)
        #expect(Set(raw.mapping?.map { $0.key.string ?? "" } ?? []) == ["name", "type", "use", "filter", "exclude-filter"])
    }

    private func matches(_ regex: NSRegularExpression, _ name: String) -> Bool {
        regex.firstMatch(in: name, range: NSRange(name.startIndex..<name.endIndex, in: name)) != nil
    }
}
