import SwiftUI

private typealias T = MenuBarLayoutTokens

enum NetworkCheckContext: Hashable, Identifiable {
    case current
    case batch(BatchUnlockSource)

    var id: Self { self }
}

struct NetworkCheckSession {
    enum Tab: Hashable {
        case current, batch
    }

    let initialSource: BatchUnlockSource?
    var tab: Tab {
        didSet { openedTabs.insert(tab) }
    }
    private(set) var openedTabs: Set<Tab>
    var target: BatchAIUnlockTarget = .geminiAndGoogle
    var isBatchRunning = false

    init(context: NetworkCheckContext) {
        switch context {
        case .current:
            self.initialSource = nil
            self.tab = .current
        case let .batch(source):
            self.initialSource = source
            self.tab = .batch
        }
        self.openedTabs = [self.tab]
    }

    func canSelect(_ target: BatchAIUnlockTarget) -> Bool {
        !self.isBatchRunning || self.target == target
    }

    mutating func findNodes(for target: BatchAIUnlockTarget) {
        guard self.canSelect(target) else { return }
        self.target = target
        self.tab = .batch
    }
}

extension ReachabilitySite {
    func batchTarget(for result: SiteCheckResult) -> BatchAIUnlockTarget? {
        switch result {
        case .regionRestricted, .unconfirmed: break
        default: return nil
        }
        switch self {
        case .gemini: return .geminiAndGoogle
        case .chatGPTRegion: return .chatGPT
        case .claudeRegion: return .claude
        case .chatGPT, .youtube: return nil
        }
    }
}

struct NetworkCheckSheet: TranslatingView {
    static let width: CGFloat = 520
    @EnvironmentObject var appViewModel: AppViewModel
    @State private var session: NetworkCheckSession

    init(context: NetworkCheckContext) {
        self._session = State(initialValue: NetworkCheckSession(context: context))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: T.space10) {
                IconBadge(symbol: "stethoscope", size: 32)
                Text(self.tr("ui.network_checks.title"))
                    .font(.app(size: T.FontSize.title3, weight: .semibold))
                Spacer(minLength: 0)
                if self.session.isBatchRunning {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(self.tr("ui.batch_unlock.status.checking"))
                }
                Picker(self.tr("ui.network_checks.title"), selection: self.$session.tab) {
                    Text(self.tr("ui.network_checks.current")).tag(NetworkCheckSession.Tab.current)
                    Text(self.tr("ui.network_checks.batch")).tag(NetworkCheckSession.Tab.batch)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            .padding(T.space16)
            Divider()
            ZStack {
                if self.session.openedTabs.contains(.current) {
                    SiteReachabilityView(session: self.$session)
                        .networkCheckPage(active: self.session.tab == .current)
                }
                if self.session.openedTabs.contains(.batch) {
                    BatchAIUnlockView(initialSource: self.session.initialSource,
                                      target: self.$session.target, isRunning: self.$session.isBatchRunning)
                        .networkCheckPage(active: self.session.tab == .batch)
                }
            }
        }
        .font(.app(size: T.FontSize.body))
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(width: Self.width, height: T.Sheet.tallHeight)
    }
}

private extension View {
    func networkCheckPage(active: Bool) -> some View {
        self.opacity(active ? 1 : 0)
            .disabled(!active)
            .allowsHitTesting(active)
            .accessibilityHidden(!active)
    }
}
