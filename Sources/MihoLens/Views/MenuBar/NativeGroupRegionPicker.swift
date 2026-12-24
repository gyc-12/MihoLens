import SwiftUI

struct NativeGroupRegionPicker: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @Binding var selection: Set<NativeGroupRegionPreset>
    let originalPattern: String?
    let onCancel: () -> Void
    let onApply: (String) -> Void

    var body: some View {
        let originalSelection = NativeGroupRegionPreset.selection(in: self.originalPattern)
        let replacingManual = self.originalPattern != nil && originalSelection.isEmpty
        return VStack(alignment: .leading, spacing: 10) {
            AppSectionHeader(self.tr("ui.groups.filter_regions"))
            SheetNote(text: self.tr("ui.groups.filter_regions_note"))
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                      alignment: .leading, spacing: 7)
            {
                ForEach(NativeGroupRegionPreset.allCases) { preset in
                    Toggle(isOn: self.toggle(preset)) {
                        HStack(spacing: 6) {
                            Text(verbatim: preset.rawValue)
                                .font(.appMono(size: MenuBarLayoutTokens.FontSize.caption))
                                .foregroundStyle(.secondary)
                                .frame(width: 18, alignment: .leading)
                                .accessibilityHidden(true)
                            Text(self.tr(preset.titleKey))
                        }
                    }
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("group-region-\(preset.rawValue)")
                }
            }
            if replacingManual {
                SheetNote(text: self.tr("ui.groups.filter_regions_manual"), tint: self.nativeWarning)
            }
            HStack {
                Spacer()
                Button(self.tr("ui.action.cancel"), action: self.onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(self.tr(self.selection.isEmpty ? "ui.groups.filter_regions_clear"
                    : replacingManual ? "ui.groups.filter_regions_replace" : "ui.groups.filter_regions_apply"))
                {
                    self.onApply(NativeGroupRegionPreset.pattern(for: self.selection) ?? "")
                }
                .appBorderedButtonStyle(prominent: true)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("group-region-apply")
                .disabled(self.selection == originalSelection)
            }
        }
        .font(.app(size: MenuBarLayoutTokens.FontSize.callout))
        .padding(12)
        .frame(width: 328)
    }

    private func toggle(_ preset: NativeGroupRegionPreset) -> Binding<Bool> {
        Binding(get: { self.selection.contains(preset) }, set: { isSelected in
            if isSelected {
                self.selection.insert(preset)
            } else {
                self.selection.remove(preset)
            }
        })
    }
}
