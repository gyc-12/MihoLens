import SwiftUI

private typealias T = MenuBarLayoutTokens

enum NetworkCheckContext: Hashable, Identifiable {
    case ipQuality(BatchUnlockSource?)

    var id: Self { self }
}

struct NetworkCheckSession {
    let initialSource: BatchUnlockSource?
    var isIPQualityRunning = false

    var isAnyBatchRunning: Bool {
        self.isIPQualityRunning
    }

    init(context: NetworkCheckContext) {
        switch context {
        case let .ipQuality(source):
            self.initialSource = source
        }
    }
}

struct NetworkCheckSheet: TranslatingView {
    static let width: CGFloat = 560
    @EnvironmentObject var appViewModel: AppViewModel
    @State private var session: NetworkCheckSession
    let preview: BatchIPQualityPreviewState?

    init(context: NetworkCheckContext, preview: BatchIPQualityPreviewState? = nil) {
        self._session = State(initialValue: NetworkCheckSession(context: context))
        self.preview = preview
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: T.space10) {
                IconBadge(symbol: "stethoscope", size: 32)
                VStack(alignment: .leading, spacing: T.space2) {
                    Text(self.tr("ui.ip_quality.title"))
                        .font(.app(size: T.FontSize.title3, weight: .semibold))
                    Text(self.tr("ui.ip_quality.subtitle"))
                        .font(.app(size: T.FontSize.subheadline))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
                if self.session.isIPQualityRunning {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(self.tr("ui.batch_unlock.status.checking"))
                }
            }
            .padding(T.space16)
            Divider()
            BatchIPQualityView(
                initialSource: self.session.initialSource ?? self.appViewModel.ipQualityHistory.lastSource,
                isRunning: self.$session.isIPQualityRunning,
                preview: self.preview)
        }
        .font(.app(size: T.FontSize.body))
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(width: Self.width, height: T.Sheet.tallHeight)
    }
}
