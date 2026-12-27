import Foundation

/// A completed batch can outlive the sheet, but only within the same local core session.
struct BatchIPQualityRun: Equatable {
    let session: UUID
    let generation: Int
    let providers: BatchUnlockProviderSnapshot
    let scope: BatchIPQualityResultScope
    let skipTimedOut: Bool
    let skippedCount: Int
    let startedAt: Date
    private let members: [String]
    private let nodes: [String]

    @MainActor
    init(model: AppViewModel, source: BatchUnlockSource, selection: BatchUnlockCandidateSelection,
         skipTimedOut: Bool, includeIPv6: Bool) {
        self.session = model.controllerSessionID
        self.generation = model.proxyProviderPresentationGeneration
        self.providers = BatchUnlockProviderSnapshot(source: source, providers: model.proxyProvidersDetail)
        self.scope = .capture(includeIPv6: includeIPv6, nodes: selection.nodes,
                              groups: model.proxyGroups, dialers: model.proxyStore.proxyDialerProxies)
        self.skipTimedOut = skipTimedOut
        self.skippedCount = selection.skippedTimedOutCount
        self.startedAt = Date()
        self.members = Self.members(of: source, in: model)
        self.nodes = selection.nodes
    }

    @MainActor
    private static func members(of source: BatchUnlockSource, in model: AppViewModel) -> [String] {
        switch source {
        case let .group(name): model.proxyGroups.first { $0.name == name }?.all ?? []
        case let .provider(name): model.proxyProvidersDetail[name]?.proxies?.map(\.name) ?? []
        }
    }

    @MainActor
    func isCurrent(in model: AppViewModel) -> Bool {
        !model.isRemoteTarget && self.session == model.controllerSessionID
            && self.generation == model.proxyProviderPresentationGeneration
            && self.providers.matches(model.proxyProvidersDetail)
            && self.members == Self.members(of: self.providers.source, in: model)
            && self.scope == .capture(includeIPv6: self.scope.includeIPv6, nodes: self.nodes,
                                      groups: model.proxyGroups, dialers: model.proxyStore.proxyDialerProxies)
    }

    func isComplete(_ items: [BatchIPQualityNodeItem]) -> Bool {
        !items.isEmpty && items.allSatisfy { $0.status.isFinished }
            && items.map(\.nodeName) == self.nodes
    }
}

struct BatchIPQualityHistory {
    struct Result {
        let run: BatchIPQualityRun
        let items: [BatchIPQualityNodeItem]
    }

    private var results: [BatchUnlockSource: Result] = [:]
    private(set) var lastSource: BatchUnlockSource?

    mutating func save(_ items: [BatchIPQualityNodeItem], for run: BatchIPQualityRun) {
        guard run.isComplete(items) else { return }
        let source = run.providers.source
        self.results[source] = Result(run: run, items: items)
        self.lastSource = source
    }

    @MainActor
    func result(for source: BatchUnlockSource, in model: AppViewModel) -> Result? {
        guard let result = self.results[source], result.run.isCurrent(in: model) else { return nil }
        return result
    }
}
