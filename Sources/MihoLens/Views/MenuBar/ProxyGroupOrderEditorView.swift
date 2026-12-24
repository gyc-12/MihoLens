import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct ProxyGroupOrderEditorView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    let context: ProxyGroupOrderEditorContext
    @State private var draft: ProxyGroupOrderDraft
    @State private var saveFailed = false

    init(context: ProxyGroupOrderEditorContext) {
        self.context = context
        self._draft = State(initialValue: context.initialDraft)
    }

    var body: some View {
        let hiddenNames = Set(self.context.defaultGroups.filter { $0.hidden == true }.map(\.name))
        return ModalSheetContainer(
            title: self.tr("ui.groups.reorder"),
            subtitle: self.context.scopeTitle,
            symbol: "arrow.up.arrow.down")
        {
            VStack(alignment: .leading, spacing: T.space10) {
                SheetNote(text: self.tr("ui.groups.reorder_note"))
                List {
                    ForEach(Array(self.draft.names.enumerated()), id: \.element) { index, name in
                        self.groupRow(name, index: index, isHidden: hiddenNames.contains(name))
                    }
                    .onMove { self.draft.move(from: $0, to: $1) }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .frame(height: min(410, max(88, CGFloat(self.draft.names.count) * 36 + 6)))
                .appSectionCard(padding: 0)
                .accessibilityIdentifier("proxy-group-display-order-list")
                if self.saveFailed {
                    SheetNote(text: self.tr("ui.groups.reorder_context_changed"), tint: self.nativeCritical,
                              symbol: "exclamationmark.triangle")
                }
            }
        } footer: {
            HStack {
                Button(self.tr("ui.groups.reorder_reset")) { self.draft.restoreDefault() }
                    .disabled(!self.draft.canRestoreDefault)
                Spacer()
                Button(self.tr("ui.action.cancel")) { self.dismiss() }.keyboardShortcut(.cancelAction)
                Button(self.tr("ui.proxy_provider.save")) {
                    if self.appViewModel.saveProxyGroupOrder(self.draft.savedNames, context: self.context) {
                        self.dismiss()
                    } else {
                        self.saveFailed = true
                    }
                }
                .appBorderedButtonStyle(prominent: true)
                .keyboardShortcut(.defaultAction)
                .disabled(!self.draft.hasChanges)
            }
        }
    }

    private func groupRow(_ name: String, index: Int, isHidden: Bool) -> some View {
        HStack(spacing: T.space8) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(self.nativeTertiaryLabel)
                .accessibilityHidden(true)
            Text(verbatim: name)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(name)
            if isHidden {
                Label(self.tr("ui.groups.reorder_hidden"), systemImage: "eye.slash")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(self.nativeSecondaryLabel)
                    .help(self.tr("ui.groups.reorder_hidden"))
            }
            self.moveButton(name, offset: -1, disabled: index == 0)
            self.moveButton(name, offset: 1, disabled: index == self.draft.names.count - 1)
        }
        .padding(.horizontal, T.space4)
        .frame(minHeight: 34)
        .accessibilityIdentifier("proxy-group-order-" + name)
    }

    private func moveButton(_ name: String, offset: Int, disabled: Bool) -> some View {
        let label = self.tr(offset < 0 ? "ui.groups.move_up" : "ui.groups.move_down", name)
        return Button {
            self.draft.move(name, by: offset)
        } label: {
            Image(systemName: offset < 0 ? "chevron.up" : "chevron.down")
                .font(.app(size: T.FontSize.subheadline, weight: .semibold))
                .frame(width: 24, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
        .disabled(disabled)
    }
}
