import SwiftUI

enum AdminSessionFilter: String, CaseIterable, Identifiable {
    case all = "Tutte"
    case discovery = "Discovery"
    case priceRefresh = "Prezzi"
    case sizeEnrichment = "Taglie"
    case embedding = "Embedding"
    case failed = "Fallite"

    var id: String { rawValue }
}

struct AdminPipelineView: View {
    @StateObject private var net = AdminNetworkService.shared
    let sessions: [SyncSessionItem]
    let cronJobs: [AdminCronJobItem]
    let enrichedStores: [AdminEnrichedStore]
    let storeNameMap: [String: String]
    @Binding var selectedSubTab: Int
    let onRefresh: () async -> Void
    let onToast: (String) -> Void

    @State private var selectedFilter: AdminSessionFilter = .all
    @State private var selectedSession: SyncSessionItem?
    @State private var isClearing: Bool = false

    private var filteredSessions: [SyncSessionItem] {
        switch selectedFilter {
        case .all: return sessions
        case .discovery: return sessions.filter { $0.sessionType.lowercased() == "discovery" }
        case .priceRefresh: return sessions.filter { $0.sessionType.lowercased() == "price_refresh" }
        case .sizeEnrichment: return sessions.filter { $0.sessionType.lowercased() == "size_enrichment" }
        case .embedding: return sessions.filter { $0.sessionType.lowercased() == "embedding_sync" }
        case .failed: return sessions.filter { $0.isFailed }
        }
    }

    private var failedSessions: [SyncSessionItem] { sessions.filter { $0.isFailed } }
    private var failedCrons: [AdminCronJobItem] { cronJobs.filter { $0.isFailed } }
    private var staleStores72h: [AdminEnrichedStore] { enrichedStores.filter { $0.isStale72h } }
    private var lowSizeStores: [AdminEnrichedStore] { enrichedStores.filter { $0.totalOffers == 0 || $0.sizeCoveragePct < 30.0 } }

    private var anomalyCount: Int {
        failedSessions.count + failedCrons.count + staleStores72h.count + lowSizeStores.count
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Picker("", selection: $selectedSubTab) {
                    Text("Sessioni").tag(0)
                    Text("Automazioni").tag(1)
                    Text("Anomalie (\(anomalyCount))").tag(2)
                }
                .pickerStyle(.segmented)

                switch selectedSubTab {
                case 0: sessionsSection
                case 1: automationsSection
                default: anomaliesSection
                }

                Spacer().frame(height: 24)
            }
            .padding(16)
        }
        .background(AdminPalette.background)
        .refreshable {
            await onRefresh()
        }
        .sheet(item: $selectedSession) { session in
            AdminSessionDetailSheet(
                session: session,
                storeNameMap: storeNameMap,
                onDelete: {
                    Task { await onRefresh() }
                }
            )
        }
    }

    // MARK: - Sessions Section

    private var sessionsSection: some View {
        VStack(spacing: 12) {
            HStack {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(AdminSessionFilter.allCases) { filter in
                            let isSelected = selectedFilter == filter
                            Button {
                                selectedFilter = filter
                            } label: {
                                Text(filter.rawValue)
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(isSelected ? .white : .primary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(isSelected ? (filter == .failed ? Color.red : AdminPalette.accent) : AdminPalette.cardBackground)
                                    .clipShape(Capsule())
                                    .overlay(Capsule().stroke(isSelected ? Color.clear : AdminPalette.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !failedSessions.isEmpty {
                    Button {
                        Task {
                            isClearing = true
                            if let deleted = await net.deleteFailedSessions() {
                                onToast("Eliminate \(deleted) sessioni fallite.")
                                await onRefresh()
                            } else {
                                onToast("Configura chiave admin o avvia backend per pulire.")
                            }
                            isClearing = false
                        }
                    } label: {
                        if isClearing {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "trash.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.red)
                                .padding(8)
                                .background(Color.red.opacity(0.1))
                                .clipShape(Circle())
                        }
                    }
                    .disabled(isClearing)
                }
            }

            if filteredSessions.isEmpty {
                Text("Nessuna sessione in questa categoria.")
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary)
                    .padding(24)
                    .frame(maxWidth: .infinity)
                    .background(AdminPalette.cardBackground)
                    .cornerRadius(16)
            } else {
                LazyVStack(spacing: 9) {
                    ForEach(filteredSessions) { sess in
                        Button {
                            selectedSession = sess
                        } label: {
                            sessionRowCard(sess)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func sessionRowCard(_ sess: SyncSessionItem) -> some View {
        let statusColor: Color = sess.isCompleted ? .green : (sess.isRunning ? .blue : .red)
        let statusText: String = sess.isCompleted ? "Completata" : (sess.isRunning ? "In Corso" : "Fallita")

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: sess.iconName)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(statusColor)
                    .frame(width: 34, height: 34)
                    .background(statusColor.opacity(0.12))
                    .cornerRadius(10)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(sess.displayTitle)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.primary)
                        Text(sess.triggerBadgeLabel)
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.black.opacity(0.05))
                            .cornerRadius(4)
                    }
                    Text("\(sess.displayStartedAt) (\(sess.relativeStartedAt))")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                }

                Spacer()

                Text(statusText)
                    .font(.system(size: 9.5, weight: .black))
                    .foregroundColor(statusColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(statusColor.opacity(0.12))
                    .clipShape(Capsule())
            }

            HStack(spacing: 14) {
                Label(sess.displayDuration, systemImage: "timer")
                Label("\(sess.totalItemsProcessed ?? 0) art.", systemImage: "square.stack")
                Label("\(sess.totalItemsUpdated ?? 0) agg.", systemImage: "arrow.triangle.2.circlepath")
                if let drops = sess.totalPriceDrops, drops > 0 {
                    Label("\(drops) sconti", systemImage: "tag.fill")
                        .foregroundColor(.green)
                }
                Spacer()
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundColor(.secondary)

            if sess.isFailed, let err = sess.errorMessage, !err.isEmpty {
                Text(err)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.red)
                    .lineLimit(2)
            }
        }
        .padding(12)
        .background(AdminPalette.cardBackground)
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(sess.isFailed ? Color.red.opacity(0.25) : AdminPalette.border, lineWidth: 1))
    }

    // MARK: - Automations (GitHub Actions + pg_cron)

    private var automationsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("GitHub Actions Pipelines")
                    .font(.system(size: 14, weight: .bold))

                ghaPipelineCard(
                    name: "Catalog Matrix Sync",
                    schedule: "Ogni giorno • 02:37 UTC",
                    description: "Sync parallelo 35 negozi, taglie, gallerie, feed Awin, re-cluster ed embedding",
                    lastSession: sessions.first { ($0.triggerSource ?? "").lowercased().contains("matrix") }
                )

                ghaPipelineCard(
                    name: "Price Sync & Partner Coupons",
                    schedule: "Ogni 6 ore • :23",
                    description: "Refresh prezzi prioritari (wishlist, home, deals), cali prezzo e sync coupon Awin",
                    lastSession: sessions.first { ($0.triggerSource ?? "").lowercased().contains("refresh") || $0.sessionType.lowercased() == "price_refresh" }
                )

                ghaPipelineCard(
                    name: "Stale Catalog Sweep",
                    schedule: "Ogni giorno • 14:17 UTC",
                    description: "Audit 404/OOS e refresh offerte più vecchie dei 21 negozi non-Awin",
                    lastSession: sessions.first { ($0.triggerSource ?? "").lowercased().contains("sweep") }
                )
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Supabase pg_cron Jobs (\(cronJobs.count))")
                        .font(.system(size: 14, weight: .bold))
                    Spacer()
                    let okCount = cronJobs.filter { $0.isSucceeded }.count
                    Text("\(okCount)/\(cronJobs.count) OK")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(okCount == cronJobs.count ? .green : .orange)
                }

                if cronJobs.isEmpty {
                    Text("Nessun dato pg_cron disponibile.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .padding(16)
                        .frame(maxWidth: .infinity)
                        .background(AdminPalette.cardBackground)
                        .cornerRadius(14)
                } else {
                    VStack(spacing: 8) {
                        ForEach(cronJobs) { job in
                            cronJobCard(job)
                        }
                    }
                }
            }
        }
    }

    private func ghaPipelineCard(name: String, schedule: String, description: String, lastSession: SyncSessionItem?) -> some View {
        let color: Color = {
            guard let s = lastSession else { return .gray }
            return s.isCompleted ? .green : (s.isRunning ? .blue : .red)
        }()

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name)
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                Text(schedule)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundColor(AdminPalette.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(AdminPalette.accent.opacity(0.1))
                    .clipShape(Capsule())
            }
            Text(description)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            if let s = lastSession {
                HStack(spacing: 6) {
                    Circle().fill(color).frame(width: 6, height: 6)
                    Text("Ultimo run: \(s.relativeStartedAt) • \(s.displayDuration) • \(s.totalItemsProcessed ?? 0) art.")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(color == .red ? .red : .secondary)
                }
            } else {
                Text("Nessun run registrato di recente in sync_sessions")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary.opacity(0.8))
            }
        }
        .padding(12)
        .background(AdminPalette.cardBackground)
        .cornerRadius(14)
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(AdminPalette.border, lineWidth: 1))
    }

    private func cronJobCard(_ job: AdminCronJobItem) -> some View {
        let color: Color = job.isSucceeded ? .green : (job.isFailed ? .red : .gray)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(job.jobname)
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                Spacer()
                Text(job.schedule)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
            }
            HStack {
                Text(job.lastStatus?.capitalized ?? "Mai eseguito")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(color)
                if let start = job.lastStartTime {
                    Text("• \(AdminFormatters.relativeString(from: start))")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }
                if let dur = job.lastDurationSec {
                    Text("• \(String(format: "%.1fs", dur))")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
            if job.isFailed, let msg = job.returnMessage, !msg.isEmpty {
                Text(msg)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.red)
            }
        }
        .padding(11)
        .background(AdminPalette.cardBackground)
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(job.isFailed ? Color.red.opacity(0.3) : AdminPalette.border, lineWidth: 1))
    }

    // MARK: - Anomalies Section

    private var anomaliesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if anomalyCount == 0 {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 32))
                        .foregroundColor(.green)
                    Text("Nessuna anomalia rilevata")
                        .font(.system(size: 15, weight: .bold))
                    Text("Cron job, sessioni pipeline e freschezza negozi sono tutti in buona salute.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(28)
                .frame(maxWidth: .infinity)
                .background(AdminPalette.cardBackground)
                .cornerRadius(16)
            } else {
                if !failedCrons.isEmpty {
                    anomalyGroup(title: "Cron Job Falliti (\(failedCrons.count))", color: .red) {
                        ForEach(failedCrons) { job in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(job.jobname)
                                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                                Text(job.returnMessage ?? "Errore sconosciuto")
                                    .font(.system(size: 11))
                                    .foregroundColor(.red)
                            }
                            if job.id != failedCrons.last?.id { Divider() }
                        }
                    }
                }

                if !failedSessions.isEmpty {
                    anomalyGroup(title: "Sessioni Pipeline Fallite (\(failedSessions.count))", color: .orange) {
                        ForEach(failedSessions.prefix(10)) { s in
                            Button {
                                selectedSession = s
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(s.displayTitle) • \(s.relativeStartedAt)")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundColor(.primary)
                                        Text(s.errorMessage ?? "Sessione interrotta")
                                            .font(.system(size: 10.5))
                                            .foregroundColor(.red)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10))
                                        .foregroundColor(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            if s.id != failedSessions.prefix(10).last?.id { Divider() }
                        }
                    }
                }

                if !staleStores72h.isEmpty {
                    anomalyGroup(title: "Negozi Non Aggiornati >72h (\(staleStores72h.count))", color: .orange) {
                        ForEach(staleStores72h) { store in
                            HStack {
                                Text(store.displayName)
                                    .font(.system(size: 12, weight: .semibold))
                                Spacer()
                                Text(AdminFormatters.relativeString(from: store.lastCheckedAt))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.orange)
                            }
                            if store.id != staleStores72h.last?.id { Divider() }
                        }
                    }
                }

                if !lowSizeStores.isEmpty {
                    anomalyGroup(title: "Taglie <30% o 0 Offerte (\(lowSizeStores.count))", color: .purple) {
                        ForEach(lowSizeStores) { store in
                            HStack {
                                Text(store.displayName)
                                    .font(.system(size: 12, weight: .semibold))
                                Spacer()
                                Text("\(store.totalOffers) off • \(String(format: "%.0f%%", store.sizeCoveragePct))")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.purple)
                            }
                            if store.id != lowSizeStores.last?.id { Divider() }
                        }
                    }
                }
            }
        }
    }

    private func anomalyGroup<Content: View>(title: String, color: Color, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(color)
            VStack(alignment: .leading, spacing: 8) {
                content()
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AdminPalette.cardBackground)
            .cornerRadius(14)
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(color.opacity(0.25), lineWidth: 1))
        }
    }
}

// MARK: - Session Detail Sheet

struct AdminSessionDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var net = AdminNetworkService.shared
    let session: SyncSessionItem
    let storeNameMap: [String: String]
    var onDelete: (() -> Void)? = nil

    @State private var crawlLogs: [CrawlLogItem] = []
    @State private var isLoadingLogs: Bool = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(session.displayTitle)
                                .font(.system(size: 18, weight: .bold))
                            Spacer()
                            Text(session.status.capitalized)
                                .font(.system(size: 10.5, weight: .black))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background((session.isCompleted ? Color.green : (session.isRunning ? Color.blue : Color.red)).opacity(0.12))
                                .foregroundColor(session.isCompleted ? .green : (session.isRunning ? .blue : .red))
                                .cornerRadius(8)
                        }
                        Text("Sorgente: \(session.triggerBadgeLabel) • \(session.displayStartedAt)")
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                        Text("ID: \(session.id)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.secondary.opacity(0.8))
                    }
                    .padding(14)
                    .background(AdminPalette.cardBackground)
                    .cornerRadius(16)

                    if session.isFailed {
                        VStack(alignment: .leading, spacing: 5) {
                            Label("Dettaglio Errore", systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.red)
                            Text(session.errorMessage?.isEmpty == false ? session.errorMessage! : "Task interrotto o saltato per evitare sovrapposizioni.")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundColor(.red)
                        }
                        .padding(13)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.08))
                        .cornerRadius(14)
                    }

                    HStack(spacing: 8) {
                        statPill(title: "Durata", value: session.displayDuration)
                        statPill(title: "Articoli", value: AdminFormatters.formatInt(session.totalItemsProcessed ?? 0))
                        statPill(title: "Aggiornati", value: AdminFormatters.formatInt(session.totalItemsUpdated ?? 0))
                        statPill(title: "Sconti", value: "\(session.totalPriceDrops ?? 0)")
                    }

                    if let stats = session.storeStats, !stats.isEmpty {
                        let sortedKeys = stats.keys.sorted {
                            (stats[$0]?.numericSortValue ?? -1) > (stats[$1]?.numericSortValue ?? -1)
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Risultati per Negozio (\(stats.count))")
                                .font(.system(size: 13.5, weight: .bold))
                            VStack(spacing: 6) {
                                ForEach(sortedKeys, id: \.self) { key in
                                    HStack {
                                        Text(storeNameMap[key.lowercased()] ?? AdminFormatters.storeFallbackName(for: key))
                                            .font(.system(size: 12, weight: .semibold))
                                        Spacer()
                                        Text(stats[key]?.stringValue ?? "—")
                                            .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                            .foregroundColor(AdminPalette.accent)
                                    }
                                    if key != sortedKeys.last { Divider() }
                                }
                            }
                        }
                        .padding(14)
                        .background(AdminPalette.cardBackground)
                        .cornerRadius(16)
                    }

                    if isLoadingLogs {
                        ProgressView().frame(maxWidth: .infinity).padding()
                    } else if !crawlLogs.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Log Crawler (\(crawlLogs.count))")
                                .font(.system(size: 13.5, weight: .bold))
                            ForEach(crawlLogs) { log in
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(storeNameMap[log.storeId.lowercased()] ?? AdminFormatters.storeFallbackName(for: log.storeId))
                                            .font(.system(size: 12, weight: .semibold))
                                        Text(log.category.replacingOccurrences(of: "_", with: " ").capitalized)
                                            .font(.system(size: 10))
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Text("\(log.itemsFound) art. in \(String(format: "%.1fs", log.durationSeconds))")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }
                                if log.id != crawlLogs.last?.id { Divider() }
                            }
                        }
                        .padding(14)
                        .background(AdminPalette.cardBackground)
                        .cornerRadius(16)
                    }
                }
                .padding(16)
            }
            .background(AdminPalette.background)
            .navigationTitle("Dettaglio Sessione")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        Task {
                            if await net.deleteSyncSession(id: session.id) {
                                onDelete?()
                                dismiss()
                            }
                        }
                    } label: {
                        Image(systemName: "trash").foregroundColor(.red)
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Chiudi") { dismiss() }
                        .font(.system(size: 15, weight: .bold))
                }
            }
            .task {
                crawlLogs = await net.fetchSessionCrawlLogs(sessionId: session.id)
                isLoadingLogs = false
            }
        }
    }

    private func statPill(title: String, value: String) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                .minimumScaleFactor(0.75)
                .lineLimit(1)
            Text(title)
                .font(.system(size: 9.5))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .background(AdminPalette.cardBackground)
        .cornerRadius(12)
    }
}
