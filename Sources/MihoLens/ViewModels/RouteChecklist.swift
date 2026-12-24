import Combine
import Foundation

/// Session-only probe inputs and reference policies. The running core remains the sole matcher.
@MainActor
final class RouteChecklist: ObservableObject {
    struct Entry: Equatable {
        let raw: String
        let query: DomainRouteQuery?
        let expected: String?

        init(_ line: String) {
            let fields = line.components(separatedBy: "=>")
            raw = fields[0].trimmed
            query = fields.count <= 2 ? DomainRouteQuery.parse(raw) : nil
            expected = fields.count == 2 ? fields[1].trimmedNonEmpty : nil
        }
    }

    struct Row: Identifiable {
        let id: Int
        let entry: Entry
        let reference: String?
        let outcome: DomainRouteProbeOutcome

        var mismatch: Bool {
            guard let reference, case let .matched(result) = outcome else { return false }
            return result.policy != reference
        }
    }

    @Published var input = "" {
        didSet { if oldValue != input { rows = [] } }
    }
    @Published private(set) var rows: [Row] = []
    @Published private(set) var running = false
    private var baseline: [DomainRouteQuery: String] = [:]
    private var operation: Task<Void, Never>?
    private var generation = UUID()

    var entries: [Entry] {
        input.split(whereSeparator: \.isNewline).compactMap { String($0).trimmedNonEmpty.map(Entry.init) }
    }

    func cancel() {
        generation = UUID()
        operation?.cancel()
        operation = nil
        running = false
    }

    func clear() {
        cancel()
        input = ""
        baseline = [:]
        rows = []
    }

    func start(model: AppViewModel, session: UUID) {
        guard model.isCurrentControllerSession(session), !running else { return }
        operation = Task {
            await run(valid: { model.isCurrentControllerSession(session) },
                      probe: { await model.testDomainRoute($0) })
        }
    }

    func run(valid: () -> Bool, probe: (String) async -> DomainRouteProbeOutcome) async {
        let inputs = entries
        guard !running, !inputs.isEmpty, valid() else { return }
        running = true
        rows = []
        let id = UUID()
        generation = id
        defer { if generation == id { running = false; operation = nil } }
        var next = baseline
        for (index, entry) in inputs.enumerated() {
            guard generation == id, !Task.isCancelled, valid() else { return }
            let outcome: DomainRouteProbeOutcome
            if let query = entry.query {
                outcome = await probe(query.target)
                guard generation == id, !Task.isCancelled, valid() else { return }
                if case let .matched(result) = outcome { next[query] = result.policy }
            } else {
                outcome = .invalidDomain
            }
            rows.append(Row(id: index, entry: entry,
                            reference: entry.expected ?? entry.query.flatMap { baseline[$0] }, outcome: outcome))
        }
        // A cancelled run must not become a partial baseline.
        let keys = Set(inputs.compactMap(\.query))
        baseline = next.filter { keys.contains($0.key) }
    }
}
