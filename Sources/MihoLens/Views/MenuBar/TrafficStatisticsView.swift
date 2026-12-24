import AppKit
import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct TrafficStatisticsView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var range = TrafficStatisticsRange.day
    @State private var filter = TrafficOutboundFilter.all
    @State private var dimension = TrafficRankingDimension.apps
    @State private var search = ""
    @State private var expandedName: String?
    @State private var loaded: LoadedReport?
    @State private var error: String?
    @State private var refreshID = 0
    @State private var isLoading = true
    @State private var isClearing = false
    @State private var confirmClear = false

    init(range: TrafficStatisticsRange = .day, dimension: TrafficRankingDimension = .apps, expandedName: String? = nil) {
        self._range = State(initialValue: range)
        self._dimension = State(initialValue: dimension)
        self._expandedName = State(initialValue: expandedName)
    }

    private struct Query: Equatable {
        let targetID: String
        let range: TrafficStatisticsRange
        let filter: TrafficOutboundFilter
        let dimension: TrafficRankingDimension
        let refreshID: Int
    }

    private struct LoadedReport {
        let query: Query
        let now: Date
        let report: TrafficStatisticsReport
    }

    private var currentReport: LoadedReport? {
        guard let loaded = self.loaded, loaded.query.targetID == self.appViewModel.currentTrafficStatsTargetID,
              loaded.query.range == self.range, loaded.query.filter == self.filter else { return nil }
        return loaded
    }

    private var processNote: String? {
        guard self.dimension == .apps else { return nil }
        var mode = self.appViewModel.runtimeFindProcessMode
        if mode == nil, !self.appViewModel.isRemoteTarget, let document = self.appViewModel.nativeRuleDocument,
           (try? ApplicationRuleService.processMode(in: document.originalData)) == "off" {
            mode = "off"
        }
        if mode == "off" { return self.tr("ui.traffic_stats.lookup_off") }
        if mode == nil, self.currentReport?.report.topApps.map(\.appName) == [""] {
            return self.tr("ui.traffic_stats.lookup_unknown")
        }
        return nil
    }

    var body: some View {
        let query = Query(targetID: self.appViewModel.currentTrafficStatsTargetID, range: self.range,
                          filter: self.filter, dimension: self.dimension, refreshID: self.refreshID)
        ModalSheetContainer(title: self.tr("ui.traffic_stats.title"), subtitle: self.targetName,
                            symbol: "chart.bar.xaxis", width: T.Sheet.wideWidth, height: T.Sheet.tallHeight) {
            VStack(alignment: .leading, spacing: T.sectionSpacing) {
                self.controlCard
                if let error = self.error {
                    SheetNote(text: error, tint: .secondary, symbol: "exclamationmark.circle")
                        .appSectionCard()
                }
                if let loaded = self.currentReport {
                    TrafficStatisticsChart(series: loaded.report.series, range: self.range)
                    self.rankingCard(loaded)
                }
            }
        } footer: {
            HStack(spacing: T.space8) {
                Button(self.tr("ui.action.refresh")) { self.refreshID += 1 }
                    .appBorderedButtonStyle()
                    .disabled(self.isLoading || self.isClearing)
                Button(self.tr("ui.traffic_stats.clear"), role: .destructive) { self.confirmClear = true }
                    .appBorderedButtonStyle()
                    .disabled(self.isLoading || self.isClearing)
                if self.isLoading || self.isClearing { ProgressView().controlSize(.small) }
                Spacer()
                Button(self.tr("ui.action.close")) { self.dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .appBorderedButtonStyle()
            }
        }
        .task(id: query) { await self.load(query) }
        .onChange(of: self.range) { _ in self.expandedName = nil }
        .onChange(of: self.filter) { _ in self.expandedName = nil }
        .onChange(of: self.dimension) { _ in
            self.expandedName = nil
            self.search = ""
        }
        .alert(self.tr("ui.traffic_stats.clear_title"), isPresented: self.$confirmClear) {
            Button(self.tr("ui.action.cancel"), role: .cancel) {}
            Button(self.tr("ui.traffic_stats.clear"), role: .destructive) {
                Task { await self.clear(targetID: query.targetID) }
            }
        } message: {
            Text(self.tr("ui.traffic_stats.clear_message", self.targetName))
        }
    }

    private var targetName: String {
        switch self.appViewModel.remoteMachineStore.activeTarget {
        case .local: self.tr("ui.machine.local_label")
        case let .remote(machine): machine.name
        }
    }

    private var controlCard: some View {
        VStack(alignment: .leading, spacing: T.space8) {
            Picker(self.tr("ui.traffic_stats.range"), selection: self.$range) {
                ForEach(TrafficStatisticsRange.allCases, id: \.self) { range in
                    Text(self.tr("ui.traffic_stats.range.\(range.rawValue)")).tag(range)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            HStack(spacing: T.space6) {
                ForEach(TrafficOutboundFilter.allCases, id: \.self) { filter in
                    self.filterChip(title: self.tr("ui.traffic_stats.filter.\(filter.rawValue)"), selected: self.filter == filter) {
                        self.filter = filter
                    }
                    .accessibilityAddTraits(self.filter == filter ? .isSelected : [])
                }
            }
            if let report = self.currentReport?.report {
                Divider().opacity(0.4)
                HStack(alignment: .top, spacing: T.space8) {
                    self.metric(self.tr("ui.traffic_stats.total"), bytes: report.totalUpload + report.totalDownload, prominent: true)
                    self.metric(self.tr("ui.traffic.upload"), bytes: report.totalUpload)
                    self.metric(self.tr("ui.traffic.download"), bytes: report.totalDownload)
                }
                self.outboundShare(report)
            }
        }
        .appSectionCard()
    }

    private func metric(_ label: String, bytes: Int64, prominent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: T.space4) {
            Text(label).font(.app(size: T.FontSize.caption)).foregroundStyle(.secondary)
            Text(self.trafficAmount(bytes))
                .font(.appMono(size: T.FontSize.title3, weight: prominent ? .semibold : .medium))
                .lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func outboundShare(_ report: TrafficStatisticsReport) -> some View {
        let total = report.proxyTotal + report.directTotal
        let proxyShare = total > 0 ? Double(report.proxyTotal) / Double(total) : 0
        let directShare = total > 0 ? 1 - proxyShare : 0
        let locale = Locale(identifier: self.appViewModel.uiLanguage.localeIdentifier)
        return VStack(alignment: .leading, spacing: T.space6) {
            HStack {
                self.shareLabel(self.tr("ui.traffic_stats.proxy"), tint: self.nativeInfo, bytes: report.proxyTotal,
                                percent: proxyShare.formatted(.percent.precision(.fractionLength(0)).locale(locale)))
                Spacer(minLength: T.space4)
                self.shareLabel(self.tr("ui.traffic_stats.direct"), tint: self.nativePositive, bytes: report.directTotal,
                                percent: directShare.formatted(.percent.precision(.fractionLength(0)).locale(locale)))
            }
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    self.nativeInfo.frame(width: geometry.size.width * proxyShare)
                    self.nativePositive.frame(width: geometry.size.width * directShare)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.07))
                .clipShape(Capsule())
            }
            .frame(height: T.space6)
            .accessibilityHidden(true)
        }
    }

    private func shareLabel(_ label: String, tint: Color, bytes: Int64, percent: String) -> some View {
        HStack(spacing: T.space4) {
            Circle().fill(tint).frame(width: T.space6, height: T.space6).accessibilityHidden(true)
            Text(label).foregroundStyle(.secondary)
            Text(self.trafficAmount(bytes))
            Text(percent).foregroundStyle(.secondary)
        }
        .font(.app(size: T.FontSize.caption, weight: .medium))
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private func rankingCard(_ loaded: LoadedReport) -> some View {
        let rows = self.rankings(loaded.report)
        let total = loaded.report.totalUpload + loaded.report.totalDownload
        let query = loaded.query
        let dimension = self.dimension
        return VStack(alignment: .leading, spacing: T.space8) {
            Picker(self.tr("ui.traffic_stats.ranking"), selection: self.$dimension) {
                ForEach(TrafficRankingDimension.allCases, id: \.self) { dimension in
                    Text(self.tr("ui.traffic_stats.ranking.\(dimension.rawValue)")).tag(dimension)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            self.filterTextField(self.tr("ui.traffic_stats.search.\(dimension.rawValue)"), text: self.$search)
            if dimension == .policies {
                SheetNote(text: tr("ui.traffic_stats.policy_note"))
            }
            if let note = self.processNote {
                SheetNote(text: note, symbol: "info.circle")
            }
            if rows.isEmpty {
                SheetNote(text: self.tr(self.search.trimmed.isEmpty ? "ui.traffic_stats.empty" : "ui.traffic_stats.no_match"))
                    .padding(.vertical, T.space4)
            } else {
                SeparatedForEach(data: rows, id: \.entry.name, separator: self.nativeSeparator.opacity(0.4)) { row in
                    let expanded = self.expandedName == row.entry.name
                    VStack(alignment: .leading, spacing: T.space4) {
                        self.rankingRow(row.entry, rank: row.rank, share: total > 0 ? Double(row.entry.totalBytes) / Double(total) : 0,
                                        expanded: expanded)
                        if expanded {
                            TrafficStatisticsDrilldown(name: row.entry.name, dimension: dimension, targetID: query.targetID,
                                range: query.range, filter: query.filter, now: loaded.now)
                                .id(loaded.now)
                                .padding(.leading, T.space16 + T.space8)
                        }
                    }
                }
            }
        }
        .appSectionCard()
    }

    private struct RankedEntry: Equatable {
        let rank: Int
        let entry: TrafficDrilldownEntry
    }

    private func rankings(_ report: TrafficStatisticsReport) -> [RankedEntry] {
        let entries = switch self.dimension {
        case .policies: report.topPolicies
        case .apps: report.topApps.map {
            TrafficDrilldownEntry(name: $0.appName, path: $0.appPath, upload: $0.upload, download: $0.download,
                                  proxyBytes: $0.proxyBytes, directBytes: $0.directBytes)
        }
        case .domains: report.topDomains.map {
            TrafficDrilldownEntry(name: $0.domain, path: "", upload: $0.upload, download: $0.download,
                                  proxyBytes: $0.proxyBytes, directBytes: $0.directBytes)
        }
        }
        let search = self.search.trimmed
        return entries.enumerated().compactMap { index, entry in
            let name = self.trafficLabel(entry.name, dimension: self.dimension)
            guard search.isEmpty || name.localizedCaseInsensitiveContains(search) else { return nil }
            return RankedEntry(rank: index + 1, entry: entry)
        }
    }

    private func rankingRow(_ entry: TrafficDrilldownEntry, rank: Int, share: Double, expanded: Bool) -> some View {
        let name = self.trafficLabel(entry.name, dimension: self.dimension)
        return Button {
            self.expandedName = expanded ? nil : entry.name
        } label: {
            HStack(spacing: T.space8) {
                Text("\(rank)").font(.appMono(size: T.FontSize.caption)).foregroundStyle(.secondary)
                    .frame(width: T.space16, alignment: .trailing)
                self.trafficIcon(entry, dimension: self.dimension)
                VStack(alignment: .leading, spacing: T.space4) {
                    Text(verbatim: name).font(.app(size: T.FontSize.subheadline, weight: .medium))
                        .lineLimit(1).truncationMode(.middle)
                    ProgressView(value: share)
                        .tint(self.nativeInfo)
                        .controlSize(.mini)
                        .accessibilityLabel(self.tr("ui.traffic_stats.share"))
                }
                Spacer(minLength: T.space4)
                self.trafficBytes(entry)
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.app(size: T.FontSize.caption, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, T.space6)
            .padding(.horizontal, T.space4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(self.tr(expanded ? "ui.traffic_stats.expanded" : "ui.traffic_stats.collapsed"))
        .help(name)
    }

    private func load(_ query: Query) async {
        self.isLoading = true
        self.error = nil
        let now = Date()
        defer { if !Task.isCancelled { self.isLoading = false } }
        do {
            let report = try await self.appViewModel.trafficStatisticsCollector.queryReport(
                targetID: query.targetID, range: query.range, filter: query.filter, now: now)
            guard !Task.isCancelled else { return }
            self.loaded = LoadedReport(query: query, now: now, report: report)
        } catch {
            guard !Task.isCancelled else { return }
            self.error = self.tr("ui.traffic_stats.load_failed", error.localizedDescription)
        }
    }

    private func clear(targetID: String) async {
        guard !self.isClearing, targetID == self.appViewModel.currentTrafficStatsTargetID else { return }
        self.isClearing = true
        defer { self.isClearing = false }
        do {
            try await self.appViewModel.trafficStatisticsCollector.clear(targetID: targetID)
            self.loaded = nil
            self.expandedName = nil
            self.refreshID += 1
        } catch {
            self.error = self.tr("ui.traffic_stats.clear_failed", error.localizedDescription)
        }
    }
}

private struct TrafficStatisticsDrilldown: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    let name: String
    let dimension: TrafficRankingDimension
    let targetID: String
    let range: TrafficStatisticsRange
    let filter: TrafficOutboundFilter
    let now: Date
    @State private var policyApps = false
    @State private var rows: [TrafficDrilldownEntry]?
    @State private var error: String?

    var body: some View {
        let detailDimension: TrafficRankingDimension = dimension == .domains || policyApps ? .apps : .domains
        VStack(alignment: .leading, spacing: T.space6) {
            if dimension == .policies {
                Picker(tr("ui.traffic_stats.ranking"), selection: $policyApps) {
                    Text(tr("ui.traffic_stats.ranking.domains")).tag(false)
                    Text(tr("ui.traffic_stats.ranking.apps")).tag(true)
                }.pickerStyle(.segmented).labelsHidden()
            }
            AppSectionHeader(self.tr("ui.traffic_stats.detail.\(detailDimension.rawValue)"))
            if let error = self.error {
                SheetNote(text: error, symbol: "exclamationmark.circle")
            } else if let rows = self.rows {
                if rows.isEmpty { SheetNote(text: self.tr("ui.traffic_stats.empty")) }
                ForEach(rows, id: \.name) { row in
                    HStack(spacing: T.space6) {
                        self.trafficIcon(row, dimension: detailDimension)
                        Text(verbatim: self.trafficLabel(row.name, dimension: detailDimension))
                            .font(.app(size: T.FontSize.subheadline)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: T.space4)
                        self.trafficBytes(row)
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .padding(T.space8)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: T.cornerRadius))
        .task(id: policyApps) {
            rows = nil
            error = nil
            do {
                let rows = try await self.appViewModel.trafficStatisticsCollector.queryDrilldown(
                    targetID: self.targetID, dimension: self.dimension, name: self.name, range: self.range, policyApps: policyApps, filter: self.filter, now: self.now)
                if !Task.isCancelled { self.rows = rows }
            } catch {
                if !Task.isCancelled { self.error = self.tr("ui.traffic_stats.load_failed", error.localizedDescription) }
            }
        }
    }
}

private struct TrafficStatisticsChart: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    let series: [TrafficTimeBucket]
    let range: TrafficStatisticsRange
    @State private var hovered: Date?

    var body: some View {
        let maximum = self.series.map { $0.proxyBytes + $0.directBytes }.max() ?? 0
        VStack(alignment: .leading, spacing: T.space6) {
            AppSectionHeader(self.tr("ui.traffic_stats.trend"), symbol: "chart.bar.xaxis") {
                Text(self.trafficAmount(maximum))
                    .font(.appMono(size: T.FontSize.caption))
            }
            HStack(spacing: T.space2) {
                ForEach(self.series, id: \.timestamp) { bucket in
                    self.bar(bucket, maximum: max(1, maximum))
                }
            }
            .frame(height: 94)
            .background(alignment: .bottom) { Rectangle().fill(self.nativeSeparator).frame(height: 1) }
            HStack {
                if let first = self.series.first, let last = self.series.last {
                    Text(self.label(first.timestamp))
                    Spacer()
                    Text(self.label(self.series[self.series.count / 2].timestamp))
                    Spacer()
                    Text(self.label(last.timestamp))
                }
            }
            .font(.appMono(size: T.FontSize.caption))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
        .appSectionCard()
        .onChange(of: self.range) { _ in self.hovered = nil }
    }

    private func bar(_ bucket: TrafficTimeBucket, maximum: Int64) -> some View {
        let active = self.hovered == bucket.timestamp
        let locale = Locale(identifier: self.appViewModel.uiLanguage.localeIdentifier)
        let detail = self.tr("ui.traffic_stats.bucket_detail", self.label(bucket.timestamp, detailed: true),
                             bucket.upload.formatted(.number.locale(locale)), bucket.download.formatted(.number.locale(locale)))
        return GeometryReader { geometry in
            VStack(spacing: 0) {
                self.nativeInfo.frame(height: geometry.size.height * Double(bucket.proxyBytes) / Double(maximum))
                self.nativePositive.frame(height: geometry.size.height * Double(bucket.directBytes) / Double(maximum))
            }
            .clipShape(RoundedRectangle(cornerRadius: 2))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .background(active ? self.nativeInfo.opacity(0.12) : .clear)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { self.hovered = bucket.timestamp }
                else if active { self.hovered = nil }
            }
        }
        .help(detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(detail)
    }

    private func label(_ date: Date, detailed: Bool = false) -> String {
        let locale = Locale(identifier: self.appViewModel.uiLanguage.localeIdentifier)
        if self.range == .day {
            if detailed { return date.formatted(.dateTime.month().day().hour().minute().timeZone(.iso8601(.short)).locale(locale)) }
            return date.formatted(.dateTime.hour().minute().locale(locale))
        }
        return date.formatted(.dateTime.month(.defaultDigits).day().locale(locale))
    }
}

private extension TranslatingView {
    func trafficAmount(_ bytes: Int64) -> String {
        bytes < 1024 ? "\(bytes) B" : ValueFormatter.bytesCompact(bytes)
    }

    func trafficLabel(_ name: String, dimension: TrafficRankingDimension) -> String {
        guard name.isEmpty else { return name }
        if dimension == .policies { return tr("ui.traffic_stats.unknown_policy") }
        return tr(dimension == .apps ? "ui.traffic_stats.unknown_app" : "ui.traffic_stats.unknown_domain")
    }

    @ViewBuilder
    func trafficIcon(_ entry: TrafficDrilldownEntry, dimension: TrafficRankingDimension) -> some View {
        if dimension == .apps, !self.appViewModel.isRemoteTarget, entry.path.hasPrefix("/"),
           FileManager.default.fileExists(atPath: entry.path), let icon = FileIconThumbnailCache.icon(forFile: entry.path) {
            Image(nsImage: icon)
                .resizable().frame(width: 24, height: 24).accessibilityHidden(true)
        } else {
            IconBadge(symbol: dimension == .apps ? "app" : dimension == .policies ? "point.3.connected.trianglepath.dotted" : "globe", tint: self.nativeInfo)
        }
    }

    func trafficBytes(_ entry: TrafficDrilldownEntry) -> some View {
        VStack(alignment: .trailing, spacing: T.space2) {
            Text(self.trafficAmount(entry.totalBytes))
                .font(.appMono(size: T.FontSize.subheadline, weight: .semibold))
            Text("↑ \(self.trafficAmount(entry.upload))  ↓ \(self.trafficAmount(entry.download))")
                .font(.appMono(size: T.FontSize.caption))
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
    }
}
