import AppKit

@MainActor
extension AppViewModel {
    func confirmConfigReview(_ diff: ConfigReview, name: String, restoring: Bool) -> LocalImportChoice {
        var lines = [tr("ui.review.rules", diff.rulesAdded, diff.rulesRemoved)]
        if diff.reordered { lines.append(tr("ui.review.reordered")) }
        lines += diff.changedRules
        func section(_ title: String, _ changes: ConfigReview.Changes) {
            lines.append("\n\(title)   +\(changes.added.count)   −\(changes.removed.count)   Δ\(changes.modified.count)")
            for (sign, names) in [("+", changes.added), ("−", changes.removed), ("Δ", changes.modified)] where !names.isEmpty {
                let sample = names.prefix(12).map(ConfigReview.label).joined(separator: ", ")
                lines.append("\(sign) \(sample)" + (names.count > 12 ? " …" : ""))
            }
        }
        section("proxy-groups", diff.groups)
        lines += diff.changedSettings.prefix(40)
        if diff.changedSettings.count > 40 { lines.append("…") }
        section("proxies", diff.nodes)
        section("proxy-providers", diff.providers)
        section("rule-providers", diff.ruleProviders)
        if diff.otherChanges { lines.insert(tr("ui.review.other"), at: 0) }
        if activeConfigURL == configService.selectedConfig, name == configService.selectedConfig?.lastPathComponent,
           !isRemoteTarget {
            let removed = Set(diff.nodes.removed + diff.groups.removed)
            let affected = Set(proxyGroups.compactMap(\.now)).intersection(removed)
            if !affected.isEmpty {
                lines.insert(tr("ui.review.active", affected.sorted().map(ConfigReview.label).joined(separator: ", ")), at: 0)
            }
        }
        let buttons = [tr("ui.action.cancel"), tr(restoring ? "ui.review.restore" : "ui.review.apply"),
                       tr("ui.review.save")]
        let answer = runModalAlert(style: .warning, message: tr(restoring ? "ui.review.restore_title" : "ui.review.title", name),
                                   informative: tr("ui.review.note"), buttons: buttons) { alert in
            alert.setScrollableDetails(lines.joined(separator: "\n"))
            alert.buttons[0].keyEquivalent = "\u{1b}"
            alert.buttons[1].hasDestructiveAction = true
        }
        switch answer {
        case .alertSecondButtonReturn: return .replace
        case .alertThirdButtonReturn: return .saveCopy
        default: return .cancel
        }
    }

    func showConfigHistory(named name: String) async {
        guard let file = configService.availableConfigs.first(where: { $0.lastPathComponent == name }) else { return }
        let session = controllerSessionID
        do {
            let backups = try await Task.detached(priority: .utility) { try ConfigBackup.list(for: file) }.value
            guard isCurrentControllerSession(session), configService.availableConfigs.contains(file) else { return }
            guard !backups.isEmpty else {
                runModalAlert(style: .informational, message: name, informative: tr("ui.review.empty"), buttons: [tr("ui.action.ok")])
                return
            }
            let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 390, height: 26))
            for (index, backup) in backups.enumerated() {
                let size = ByteCountFormatter.string(fromByteCount: Int64(backup.size), countStyle: .file)
                picker.addItem(withTitle: "\(index + 1) · \(ValueFormatter.dateTime(backup.modified)) · \(size)")
            }
            let answer = runModalAlert(style: .informational, message: name, informative: tr("ui.review.history_note"),
                                       buttons: [tr("ui.review.preview"), tr("ui.action.cancel")]) { $0.accessoryView = picker }
            guard answer == .alertFirstButtonReturn, isCurrentControllerSession(session),
                  backups.indices.contains(picker.indexOfSelectedItem) else { return }
            let backup = backups[picker.indexOfSelectedItem]
            let result = try await replaceNativeConfig(at: file, fromSubscription: true, review: {
                self.confirmConfigReview($0, name: name, restoring: true)
            }) {
                guard let data = try NativeConfigTransaction.original(at: backup.url) else { throw QuickRuleError.contextChanged }
                return data
            }
            if case let .copied(copy) = result {
                runModalAlert(style: .informational, message: tr("log.config.saved", copy),
                              informative: tr("ui.review.copy"), buttons: [tr("ui.action.ok")])
                return
            }
            let key = result == .applied ? "log.config.applied" : result == .saved ? "log.config.saved" : "app.config.import.unchanged"
            runModalAlert(style: .informational, message: tr("ui.review.history"),
                          informative: tr(key, name), buttons: [tr("ui.action.ok")])
        } catch is CancellationError {
            return
        } catch {
            guard isCurrentControllerSession(session) else { return }
            runModalAlert(style: .warning, message: tr("ui.review.history"),
                          informative: configErrorText(error), buttons: [tr("ui.action.ok")])
        }
    }
}
