import Foundation
import Testing
import Yams
@testable import MihoLens

struct SnifferSettingsTests {
    private let service = NativeSnifferSettingsService()
    private let url = URL(fileURLWithPath: "/tmp/sniffer-test.yaml")

    @Test func roundTripPreservesOtherSectionsUnknownFieldsAndCRLF() throws {
        let input = "# retained\r\nmixed-port: 1234 # port\r\nsniffer: # header\r\n  enable: true\r\n  sniff: {HTTP: {ports: [80, 8080-8880], override-destination: false, future: keep}, TLS: {ports: [443]}}\r\n  skip-src-address: [192.0.2.0/24]\r\n# rule note\r\nrules: ['MATCH,DIRECT']\r\n"
        let original = try service.read(configURL: url, data: Data(input.utf8))
        #expect(try !service.prepare(original.settings, snapshot: original).hasChanges)
        var draft = original.settings
        draft.parsePureIP = false; draft.overrideDestination = false; draft.forceDNSMapping = false
        draft.protocols[.http]?.ports = ["80", "8000-9000"]; draft.httpOverrideDestination = nil
        draft.protocols[.tls]?.enabled = false; draft.protocols[.quic]?.enabled = true
        draft.forceDomain = ["+.example.org"]; draft.skipDomain = NativeSnifferSettings.recommendedSkipDomains
        let edit = try service.prepare(draft, snapshot: original)
        let output = String(decoding: edit.updatedData, as: UTF8.self)
        #expect(output.hasPrefix("# retained\r\nmixed-port: 1234 # port\r\nsniffer: # header"))
        #expect(output.hasSuffix("# rule note\r\nrules: ['MATCH,DIRECT']\r\n"))
        let node = try #require(try Yams.compose(yaml: output)?["sniffer"])
        #expect(node["skip-src-address"] != nil && node["sniff"]?["HTTP"]?["future"]?.string == "keep")
        #expect(node["sniff"]?["HTTP"]?["override-destination"] == nil && node["sniff"]?["TLS"] == nil)
        let read = try service.read(configURL: url, data: edit.updatedData).settings
        #expect(read.enable && !read.parsePureIP && !read.forceDNSMapping && !read.overrideDestination)
        #expect(read.protocols[.quic]?.ports == ["443", "8443"] && read.skipDomain == draft.skipDomain && read.forceDomain == draft.forceDomain)
    }

    @Test func insertsBeforeDocumentEndAndRejectsInvalidRanges() throws {
        for text in ["---\n# shared\nrules: ['MATCH,DIRECT']\n...\n", "{mode: rule, rules: ['MATCH,DIRECT']}"] {
            let snap = try service.read(configURL: url, data: Data(text.utf8)); var draft = snap.settings
            draft.enable = true; draft.protocols[.http]?.enabled = true
            let edit = try service.prepare(draft, snapshot: snap)
            #expect(try service.read(configURL: url, data: edit.updatedData).settings == draft)
            for invalid in ["0", "65536", "-80", "443-80", "1-2-3", "x", "", "80-"] {
                draft.protocols[.http]?.ports = [invalid]
                #expect(throws: SnifferSettingsError.invalidPort("HTTP", invalid)) { try service.prepare(draft, snapshot: snap) }
            }
        }
    }

    @MainActor @Test func savesThroughNativeTransactionAndRejectsStaleDraft() async throws {
        let env = try NativeRuleTestEnvironment(); defer { env.clean() }
        let snap = try #require(env.model.nativeSnifferSnapshot); var draft = snap.settings; draft.enable = true
        try await env.model.saveNativeSniffer(draft, snapshot: snap)
        #expect(try service.read(configURL: env.config).settings.enable)
        draft.forceDNSMapping = false
        await #expect(throws: QuickRuleError.self) { try await env.model.saveNativeSniffer(draft, snapshot: snap) }
        #expect(try service.read(configURL: env.config).settings.forceDNSMapping)
    }
}
