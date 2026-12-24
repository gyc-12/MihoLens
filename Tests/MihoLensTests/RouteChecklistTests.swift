import Foundation
import Testing
@testable import MihoLens

@MainActor
struct RouteChecklistTests {
    private func match(_ input: String, _ policy: String, _ node: String) -> DomainRouteProbeOutcome {
        guard let query = DomainRouteQuery.parse(input) else { return .invalidDomain }
        return .matched(.init(query: query, mode: .rule, ruleType: "Match", rulePayload: nil,
                              policy: policy, chain: [node, policy], finalNode: node, finalNodeType: nil, dialError: nil))
    }

    @Test func comparesPoliciesAndSkipsInvalidEntries() async {
        let list = RouteChecklist()
        list.input = "https://example.org/path\nbad\n\nhttp://example.net => DIRECT"
        var targets: [String] = []
        await list.run(valid: { true }) { target in
            targets.append(target)
            return match(target, "Work", "A")
        }
        #expect(targets == ["example.org:443", "example.net:80"])
        #expect(list.rows.map(\.mismatch) == [false, false, true])
        await list.run(valid: { true }) { match($0, "Work", "B") }
        #expect(list.rows.first?.mismatch == false)
        await list.run(valid: { true }) { match($0, "DIRECT", "B") }
        #expect(list.rows.map(\.mismatch) == [true, false, false])
    }

    @Test func cancelledOrStaleRunsNeverReplaceBaseline() async {
        let session = ControllerSessionCoordinator()
        let list = session.routeChecklist
        list.input = "one.test\ntwo.test"
        await list.run(valid: { true }) { match($0, "Work", "A") }
        await list.run(valid: { true }) { target in
            if target == "two.test:443" { list.cancel() }
            return match(target, "Other", "X")
        }
        #expect(list.rows.count == 1 && !list.running)
        await list.run(valid: { true }) { match($0, "Work", "A") }
        #expect(list.rows.allSatisfy { $0.reference == "Work" })
        let id = session.id
        await list.run(valid: { session.id == id }) { _ in session.invalidate(); return .timeout }
        #expect(list.rows.isEmpty && list.input.isEmpty && !list.running)
    }
}
