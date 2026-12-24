import SwiftUI

struct RouteChecklistView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var checklist: RouteChecklist
    let session: UUID
    let available: Bool
    let back: () -> Void

    var body: some View {
        ModalSheetContainer(title: tr("ui.routes.batch"), subtitle: appViewModel.isRemoteTarget
                            ? appViewModel.controller : appViewModel.selectedConfigName,
                            symbol: "list.bullet.clipboard", width: 460, onBack: back) {
            VStack(alignment: .leading, spacing: 10) {
                Text(tr("ui.routes.format")).font(.callout)
                TextEditor(text: $checklist.input)
                    .font(.system(.body, design: .monospaced))
                    .frame(height: 96)
                    .disabled(checklist.running)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
                SheetNote(text: tr("ui.routes.note"))
                if !available { SheetNote(text: tr("ui.domain_route.error.core_stopped"), tint: nativeWarning) }
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(checklist.rows) { row in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: row.entry.query?.target ?? tr("ui.domain_route.error.invalid")).bold()
                            result(row)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .appSectionCard(padding: 10)
                    }
                }
            }
        } footer: {
            HStack {
                if checklist.running {
                    Button(tr("ui.action.cancel")) { checklist.cancel() }
                    ProgressView().controlSize(.small)
                } else {
                    Button(tr("ui.domain_route.test")) { checklist.start(model: appViewModel, session: session) }
                        .appBorderedButtonStyle(prominent: true)
                        .disabled(!available || checklist.entries.isEmpty)
                    Button(tr("ui.routes.clear")) { checklist.clear() }
                }
                Text("\(checklist.rows.count) / \(checklist.entries.count)").monospacedDigit()
                Spacer()
                Button(tr("ui.action.close")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .onDisappear { checklist.cancel() }
    }

    @ViewBuilder private func result(_ row: RouteChecklist.Row) -> some View {
        switch row.outcome {
        case let .matched(match):
            if let reference = row.reference {
                Label(tr(row.mismatch ? "ui.routes.changed" : "ui.routes.same", reference),
                      systemImage: row.mismatch ? "exclamationmark.triangle" : "checkmark.circle")
                    .foregroundStyle(row.mismatch ? Color.orange : Color.secondary)
            }
            Text(verbatim: match.policy + (match.finalNode == match.policy ? "" : " → " + match.finalNode))
            if let rule = match.ruleType {
                Text(verbatim: [rule, match.rulePayload].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary)
            } else {
                Text(tr(match.mode == .global ? "ui.domain_route.mode_bypass_global" :
                            match.mode == .direct ? "ui.domain_route.mode_bypass_direct" : "ui.routes.unknown"))
            }
            if match.dialError != nil { Text(tr("ui.routes.dial")).foregroundStyle(.orange) }
        case .invalidDomain: Text(tr("ui.routes.skip"))
        case .controllerError: Text(tr("ui.domain_route.error.controller"))
        case .proxyAuthRequired: Text(tr("ui.domain_route.error.proxy_auth"))
        case .proxyUnavailable: Text(tr("ui.domain_route.error.proxy_unavailable"))
        case .timeout: Text(tr("ui.domain_route.error.timeout"))
        }
    }
}
