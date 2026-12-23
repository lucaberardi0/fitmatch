import SwiftUI
import Charts

// MARK: - Shared Admin Design Constants

enum AdminPalette {
    static let background = Color(red: 245/255, green: 246/255, blue: 250/255)
    static let cardBackground = Color.white
    static let border = Color.black.opacity(0.05)
    static let accent = Color.indigo
}

struct AdminAlertBanner: Identifiable {
    let id: String
    let icon: String
    let title: String
    let subtitle: String
    let color: Color
    let targetTab: Int
    var targetSubTab: Int? = nil
}

struct AdminRootView: View {
    @StateObject private var net = AdminNetworkService.shared

    // Core data loaded from Supabase Cloud (and optionally FastAPI backend)
    @State private var snapshot: AdminProjectSnapshot?
    @State private var storesDirectory: [AdminStoreDirectoryItem] = []
    @State private var storeHealth: [StoreHealthMetric] = []
    @State private var coupons: [AdminCouponItem] = []
    @State private var sessions: [SyncSessionItem] = []
    @State private var recentClicks: [AffiliateClickItem] = []
    @State private var reviews: [AdminStoreReviewItem] = []
    @State private var feedbacks: [SearchFeedbackItem] = []
    @State private var storeReports: [AdminStoreReportItem] = []
    @State private var moderationError: String?
    @State private var embeddingStatus: EmbeddingAdminStatusResponse?
    @State private var affiliateBackendStats: [String: Any]?

    // Navigation & UI state
    @State private var selectedTab: Int = 0
    @State private var storesSubTab: Int = 0
    @State private var pipelineSubTab: Int = 0
    @State private var businessSubTab: Int = 0
    @State private var selectedTrendMetric: Int = 0 // 0 = Chat AI, 1 = Click Reali
    @State private var showEmbeddingDetails: Bool = false
    @State private var selectedEmbeddingCategory: String = "all"
    @State private var selectedEmbeddingLimit: Int = 500
    @State private var isLoading: Bool = false
    @State private var isRunningAction: Bool = false
    @State private var statusToast: String?
    @State private var selectedSession: SyncSessionItem?
    @State private var lastLoadedAt: Date?

    // Derived enriched stores (all 35 stores dynamically)
    private var enrichedStores: [AdminEnrichedStore] {
        let dirMap = Dictionary(uniqueKeysWithValues: storesDirectory.map { ($0.id.lowercased(), $0) })
        let healthMap = Dictionary(uniqueKeysWithValues: storeHealth.map { ($0.storeId.lowercased(), $0) })
        let allIds = Set(dirMap.keys).union(healthMap.keys)

        var couponCounts: [String: Int] = [:]
        for c in coupons where (c.isActive ?? true) && !c.isExpired {
            if let sid = c.storeId?.lowercased(), !sid.isEmpty {
                couponCounts[sid, default: 0] += 1
            }
        }

        let clicksMap = snapshot?.affiliate.byStore ?? [:]
        var normalizedClicks: [String: Int] = [:]
        for (k, v) in clicksMap {
            normalizedClicks[k.lowercased(), default: 0] += v
        }

        return allIds.map { key in
            let dir = dirMap[key]
            let health = healthMap[key]
            let realId = dir?.id ?? health?.storeId ?? key
            return AdminEnrichedStore(
                id: realId,
                directory: dir,
                health: health,
                activeCouponsCount: couponCounts[key] ?? 0,
                realClicksCount: normalizedClicks[key] ?? 0
            )
        }
        .sorted {
            if $0.totalOffers != $1.totalOffers { return $0.totalOffers > $1.totalOffers }
            return $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
    }

    private var storeNameMap: [String: String] {
        var map: [String: String] = [:]
        for s in enrichedStores {
            map[s.id.lowercased()] = s.displayName
        }
        return map
    }

    private var staleStores48hCount: Int {
        enrichedStores.filter { $0.isStale48h }.count
    }

    private var failedSessionsCount: Int {
        sessions.filter { $0.isFailed }.count
    }

    private var failedCronCount: Int {
        (snapshot?.cronJobs ?? []).filter { $0.isFailed }.count
    }

    private var activeCouponsCount: Int {
        snapshot?.catalog.activeCouponsCount ?? coupons.filter { ($0.isActive ?? true) && !$0.isExpired }.count
    }

    private var operationalAlerts: [AdminAlertBanner] {
        var alerts: [AdminAlertBanner] = []

        if let db = snapshot?.database, db.usageFraction >= 0.85 {
            let isOver = db.usageFraction >= 1.0
            alerts.append(AdminAlertBanner(
                id: "db_storage",
                icon: isOver ? "externaldrive.fill.badge.exclamationmark" : "externaldrive.badge.exclamationmark",
                title: isOver
                    ? "Storage DB oltre la soglia (\(String(format: "%.0f", db.dbSizeMb)) / \(String(format: "%.0f", db.limitMb)) MB)"
                    : "Storage DB al \(String(format: "%.0f", db.usagePercent))% (\(String(format: "%.0f", db.dbSizeMb)) / \(String(format: "%.0f", db.limitMb)) MB)",
                subtitle: "Apri Sistema per vedere tabelle e Materialized Views più pesanti",
                color: isOver ? .red : .orange,
                targetTab: 4
            ))
        }

        if failedCronCount > 0 {
            alerts.append(AdminAlertBanner(
                id: "cron_failed",
                icon: "clock.badge.exclamationmark.fill",
                title: "\(failedCronCount) job pg_cron fallit\(failedCronCount == 1 ? "o" : "i") nell'ultimo ciclo",
                subtitle: "Verifica stato ed errori nella sezione Automazioni & Cron",
                color: .red,
                targetTab: 2,
                targetSubTab: 1
            ))
        }

        if failedSessionsCount > 0 {
            alerts.append(AdminAlertBanner(
                id: "sync_failed",
                icon: "exclamationmark.triangle.fill",
                title: "\(failedSessionsCount) session\(failedSessionsCount == 1 ? "e" : "i") pipeline fallit\(failedSessionsCount == 1 ? "a" : "e")",
                subtitle: "Controlla i log o pulisci lo storico errori",
                color: .orange,
                targetTab: 2,
                targetSubTab: 0
            ))
        }

        if staleStores48hCount > 0 {
            alerts.append(AdminAlertBanner(
                id: "stale_stores",
                icon: "storefront.fill",
                title: "\(staleStores48hCount) negozi non aggiornati da oltre 48h",
                subtitle: "Apri Negozi per filtrare e ispezionare gli ultimi crawl",
                color: .orange,
                targetTab: 1,
                targetSubTab: 0
            ))
        }

        if let exp = snapshot?.catalog.expiringCoupons48h, exp > 0 {
            alerts.append(AdminAlertBanner(
                id: "expiring_coupons",
                icon: "ticket.fill",
                title: "\(exp) coupon in scadenza entro 48h",
                subtitle: "Controlla le promozioni attive prima della scadenza",
                color: .purple,
                targetTab: 1,
                targetSubTab: 1
            ))
        }

        let reportCount = snapshot?.engagement.storeReportsTotal ?? storeReports.count
        let negCount = snapshot?.engagement.feedbackNegative ?? feedbacks.filter { !$0.isPositive }.count
        if reportCount > 0 || negCount > 0 {
            alerts.append(AdminAlertBanner(
                id: "moderation",
                icon: "bubble.left.and.exclamationmark.bubble.right.fill",
                title: "\(reportCount) segnalazion\(reportCount == 1 ? "e" : "i") negozi • \(negCount) feedback negativi",
                subtitle: net.hasAdminSecret ? "Apri Feedback & Report per i dettagli" : "Configura la chiave admin per leggere i dettagli",
                color: .indigo,
                targetTab: 3,
                targetSubTab: 2
            ))
        }

        return alerts
    }

    private var overallSystemStatus: (label: String, detail: String, color: Color, icon: String) {
        if !net.isSupabaseOnline && snapshot == nil {
            return ("OFFLINE", "Impossibile contattare Supabase Cloud", .red, "xmark.shield.fill")
        }
        let hasCritical = (snapshot?.database.usageFraction ?? 0) >= 1.0 || failedCronCount > 0
        if hasCritical {
            return ("CRITICO", "Richiede verifica su storage o cron job", .red, "exclamationmark.octagon.fill")
        }
        let hasWarning = (snapshot?.database.usageFraction ?? 0) >= 0.85 || failedSessionsCount > 0 || staleStores48hCount > 0
        if hasWarning {
            return ("ATTENZIONE", "Servizi attivi con \(operationalAlerts.count) avvis\(operationalAlerts.count == 1 ? "o" : "i")", .orange, "exclamationmark.triangle.fill")
        }
        return ("OPERATIVO", "Tutti i sistemi cloud sono stabili", .green, "checkmark.shield.fill")
    }

    var body: some View {
        NavigationStack {
            TabView(selection: $selectedTab) {
                overviewTab
                    .tabItem { Label("Panoramica", systemImage: "chart.bar.doc.horizontal.fill") }
                    .tag(0)

                AdminStoresAndCouponsView(
                    stores: enrichedStores,
                    coupons: coupons,
                    storeReports: storeReports,
                    selectedSubTab: $storesSubTab,
                    onRefresh: { await loadData() },
                    onToast: { showToast($0) }
                )
                .tabItem { Label("Negozi", systemImage: "storefront.fill") }
                .tag(1)

                AdminPipelineView(
                    sessions: sessions,
                    cronJobs: snapshot?.cronJobs ?? [],
                    enrichedStores: enrichedStores,
                    storeNameMap: storeNameMap,
                    selectedSubTab: $pipelineSubTab,
                    onRefresh: { await loadData() },
                    onToast: { showToast($0) }
                )
                .tabItem { Label("Pipeline", systemImage: "bolt.horizontal.circle.fill") }
                .tag(2)

                AdminBusinessAndModerationView(
                    snapshot: snapshot,
                    recentClicks: recentClicks,
                    feedbacks: feedbacks,
                    storeReports: storeReports,
                    reviews: reviews,
                    moderationError: moderationError,
                    affiliateBackendStats: affiliateBackendStats,
                    storeNameMap: storeNameMap,
                    selectedSubTab: $businessSubTab,
                    onNavigateToSystem: { selectedTab = 4 },
                    onRefresh: { await loadData() },
                    onToast: { showToast($0) }
                )
                .tabItem { Label("Business", systemImage: "chart.line.uptrend.xyaxis") }
                .tag(3)

                AdminSystemView(
                    snapshot: snapshot,
                    onRefreshAll: { await loadData() },
                    onToast: { showToast($0) }
                )
                .tabItem { Label("Sistema", systemImage: "server.rack") }
                .tag(4)
            }
            .tint(AdminPalette.accent)
            .navigationTitle(currentNavigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(net.isSupabaseOnline ? Color.green : Color.red)
                            .frame(width: 8, height: 8)
                        Text(net.isSupabaseOnline ? "Cloud Live" : "Offline")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(net.isSupabaseOnline ? .green : .red)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background((net.isSupabaseOnline ? Color.green : Color.red).opacity(0.1))
                    .clipShape(Capsule())
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: { Task { await loadData() } }) {
                        if isLoading {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 14, weight: .bold))
                        }
                    }
                }
            }
            .task {
                await loadData()
            }
            .overlay(alignment: .bottom) {
                if let toast = statusToast {
                    Text(toast)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.black.opacity(0.86))
                        .clipShape(Capsule())
                        .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
                        .padding(.bottom, 64)
                        .padding(.horizontal, 20)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .onTapGesture {
                            withAnimation { statusToast = nil }
                        }
                }
            }
            .sheet(item: $selectedSession) { session in
                AdminSessionDetailSheet(
                    session: session,
                    storeNameMap: storeNameMap,
                    onDelete: {
                        Task { await loadData() }
                    }
                )
            }
        }
    }

    private var currentNavigationTitle: String {
        switch selectedTab {
        case 0: return "FitMatch Control Center"
        case 1: return "Negozi & Coupon"
        case 2: return "Pipeline & Automazioni"
        case 3: return "Business & Utenti"
        case 4: return "Sistema & Diagnostica"
        default: return "FitMatch Admin"
        }
    }

    // MARK: - Tab 0: Overview (Control Center)

    private var overviewTab: some View {
        ScrollView {
            VStack(spacing: 16) {
                heroLiveStatusCard

                if !operationalAlerts.isEmpty {
                    alertsSection
                }

                catalogKpiGrid

                if let db = snapshot?.database {
                    databaseStoragePreviewCard(db: db)
                }

                if snapshot != nil {
                    trendChartCard
                }

                if let eng = snapshot?.engagement {
                    usersAndAppSummaryCard(eng: eng)
                }

                embeddingControlCard

                quickActionsSection

                recentSessionsPreviewSection

                Spacer().frame(height: 24)
            }
            .padding(16)
        }
        .background(AdminPalette.background)
        .refreshable {
            await loadData()
        }
    }

    // MARK: - Hero Live Status Card

    private var heroLiveStatusCard: some View {
        let status = overallSystemStatus
        let efOnline = net.edgeFunctionStatuses.filter { $0.isReachable == true }.count
        let efTotal = net.edgeFunctionStatuses.count
        let lastSuccess = sessions.first(where: { $0.isCompleted })

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(status.color.opacity(0.14))
                            .frame(width: 40, height: 40)
                        Image(systemName: status.icon)
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(status.color)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Stato Progetto")
                                .font(.system(size: 15, weight: .bold))
                            Text(status.label)
                                .font(.system(size: 9.5, weight: .black))
                                .foregroundColor(status.color)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(status.color.opacity(0.14))
                                .clipShape(Capsule())
                        }
                        Text(status.detail)
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                if let lastLoadedAt = lastLoadedAt {
                    Text(AdminFormatters.relativeString(from: lastLoadedAt))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.secondary)
                }
            }

            Divider()

            HStack(spacing: 8) {
                serviceStatusPill(
                    title: "Supabase",
                    value: net.isSupabaseOnline ? (net.supabaseLatencyMs.map { "\($0) ms" } ?? "Online") : "Offline",
                    color: net.isSupabaseOnline ? .green : .red
                )
                serviceStatusPill(
                    title: "Edge Fn",
                    value: "\(efOnline)/\(efTotal)",
                    color: efOnline == efTotal ? .green : (efOnline > 0 ? .orange : .gray)
                )
                serviceStatusPill(
                    title: "Backend API",
                    value: net.isBackendOnline ? "Online" : "Standby",
                    color: net.isBackendOnline ? .green : .orange
                )
            }

            if let last = lastSuccess {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    Text("Ultimo sync completato: **\(last.displayTitle)** (\(last.triggerBadgeLabel)) • \(last.relativeStartedAt)")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(14)
        .background(AdminPalette.cardBackground)
        .cornerRadius(18)
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(status.color.opacity(0.22), lineWidth: 1)
        )
    }

    private func serviceStatusPill(title: String, value: String, color: Color) -> some View {
        VStack(spacing: 3) {
            Text(title)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundColor(.secondary)
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(value)
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundColor(.primary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.03))
        .cornerRadius(10)
    }

    // MARK: - Operational Alerts

    private var alertsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Attenzione Richiesta (\(operationalAlerts.count))")
                .font(.system(size: 13.5, weight: .bold))
                .padding(.horizontal, 2)

            ForEach(operationalAlerts) { alert in
                Button {
                    selectedTab = alert.targetTab
                    if let sub = alert.targetSubTab {
                        switch alert.targetTab {
                        case 1: storesSubTab = sub
                        case 2: pipelineSubTab = sub
                        case 3: businessSubTab = sub
                        default: break
                        }
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: alert.icon)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(alert.color)
                            .frame(width: 30, height: 30)
                            .background(alert.color.opacity(0.12))
                            .cornerRadius(9)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(alert.title)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(.primary)
                                .multilineTextAlignment(.leading)
                            Text(alert.subtitle)
                                .font(.system(size: 10.5))
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.secondary.opacity(0.6))
                    }
                    .padding(11)
                    .background(AdminPalette.cardBackground)
                    .cornerRadius(14)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(alert.color.opacity(0.22), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Dynamic Catalog KPI Grid (6 Cards)

    private var catalogKpiGrid: some View {
        let cat = snapshot?.catalog
        let totalOffers = cat?.totalOffers ?? storeHealth.reduce(0) { $0 + $1.totalOffers }
        let inStockOffers = cat?.offersInStock ?? totalOffers
        let oosOffers = cat?.offersOutOfStock ?? 0
        let totalProducts = cat?.totalProducts ?? 0
        let multiStore = cat?.multiStoreProducts ?? 0
        let totalStores = cat?.totalStores ?? enrichedStores.count
        let awinStores = cat?.awinStoresCount ?? enrichedStores.filter { $0.isAwin }.count
        let fresh24Pct = cat?.freshness24hPct ?? 0
        let fresh7Pct = cat?.freshness7dPct ?? 0
        let stale7d = cat?.offersStale7d ?? 0
        let sizePct = cat?.sizeCoveragePct ?? avgStoreSizeCoverage
        let withSizes = cat?.offersWithSizes ?? storeHealth.reduce(0) { $0 + $1.withSizes }
        let historyPts = cat?.priceHistoryPoints ?? 0
        let missingImg = cat?.productsMissingImage ?? 0

        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            kpiCard(
                title: "Prodotti Unici",
                value: totalProducts > 0 ? AdminFormatters.formatInt(totalProducts) : "—",
                subtitle: multiStore > 0 ? "\(AdminFormatters.formatInt(multiStore)) multi-store (\(String(format: "%.1f", cat?.multiStorePct ?? 0))%)" : "\(missingImg) senza immagine",
                icon: "square.stack.3d.up.fill",
                color: .indigo
            )
            kpiCard(
                title: "Offerte Attive",
                value: AdminFormatters.formatInt(inStockOffers),
                subtitle: oosOffers > 0 ? "\(AdminFormatters.formatInt(oosOffers)) OOS • \(AdminFormatters.formatInt(totalOffers)) tot" : "\(AdminFormatters.formatInt(totalOffers)) totali",
                icon: "tag.fill",
                color: .blue
            )
            kpiCard(
                title: "Negozi Partner",
                value: "\(totalStores)",
                subtitle: "\(awinStores) Awin • \(max(0, totalStores - awinStores)) Sovrn/Direct",
                icon: "storefront.fill",
                color: .teal
            )
            kpiCard(
                title: "Freschezza Catalogo",
                value: snapshot != nil ? String(format: "%.0f%%", fresh24Pct) : "—",
                subtitle: snapshot != nil ? "24h • \(String(format: "%.0f%%", fresh7Pct)) 7g • \(AdminFormatters.formatCompact(stale7d)) stale" : "In caricamento...",
                icon: "clock.badge.checkmark.fill",
                color: fresh24Pct >= 45 ? .green : .orange
            )
            kpiCard(
                title: "Copertura Taglie",
                value: String(format: "%.1f%%", sizePct),
                subtitle: "\(AdminFormatters.formatCompact(withSizes)) offerte con taglie",
                icon: "ruler.fill",
                color: sizePct >= 65 ? .green : .orange
            )
            kpiCard(
                title: "Storico & Coupon",
                value: AdminFormatters.formatCompact(historyPts),
                subtitle: "\(activeCouponsCount) coupon attivi • \(cat?.couponsWithCodeCount ?? 0) codici",
                icon: "chart.xyaxis.line",
                color: .purple
            )
        }
    }

    private var avgStoreSizeCoverage: Double {
        guard !storeHealth.isEmpty else { return 0 }
        let total = storeHealth.reduce(0) { $0 + $1.totalOffers }
        let sizes = storeHealth.reduce(0) { $0 + $1.withSizes }
        return total > 0 ? Double(sizes) / Double(total) * 100.0 : 0
    }

    private func kpiCard(title: String, value: String, subtitle: String, icon: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(color)
                    .frame(width: 28, height: 28)
                    .background(color.opacity(0.12))
                    .cornerRadius(8)
                Spacer()
            }
            Text(value)
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundColor(.primary)
                .minimumScaleFactor(0.75)
                .lineLimit(1)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.primary.opacity(0.85))
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .padding(12)
        .background(AdminPalette.cardBackground)
        .cornerRadius(16)
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(AdminPalette.border, lineWidth: 1)
        )
    }

    // MARK: - Database Storage Preview Card

    private func databaseStoragePreviewCard(db: AdminDatabaseSnapshot) -> some View {
        let color: Color = db.usageFraction >= 1.0 ? .red : (db.usageFraction >= 0.85 ? .orange : .green)

        return Button {
            selectedTab = 4
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Storage PostgreSQL", systemImage: "internaldrive.fill")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundColor(.primary)
                    Spacer()
                    Text("\(String(format: "%.1f", db.dbSizeMb)) / \(String(format: "%.0f", db.limitMb)) MB")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundColor(color)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.secondary)
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.black.opacity(0.06))
                        Capsule()
                            .fill(color)
                            .frame(width: max(8, geo.size.width * min(1.0, db.usageFraction)))
                    }
                }
                .frame(height: 8)

                HStack(spacing: 8) {
                    ForEach(db.topTables.prefix(3)) { tbl in
                        HStack(spacing: 4) {
                            Text(tbl.tableName.replacingOccurrences(of: "_v2", with: ""))
                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                            Text("\(String(format: "%.0f", tbl.sizeMb))M")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundColor(.primary)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.04))
                        .cornerRadius(6)
                    }
                    Spacer()
                }
            }
            .padding(14)
            .background(AdminPalette.cardBackground)
            .cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(color.opacity(db.usageFraction >= 0.85 ? 0.35 : 0.08), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 14-Day Swift Charts Trend Card

    private var trendChartCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Trend Ultimi 14 Giorni")
                        .font(.system(size: 14, weight: .bold))
                    Text(selectedTrendMetric == 0 ? "Sessioni Chat AI giornaliere" : "Click affiliati reali giornalieri")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                }
                Spacer()
                Picker("", selection: $selectedTrendMetric) {
                    Text("Chat AI").tag(0)
                    Text("Click").tag(1)
                }
                .pickerStyle(.segmented)
                .frame(width: 140)
            }

            if selectedTrendMetric == 0 {
                let chats = snapshot?.dailyChats14d ?? []
                Chart(chats) { point in
                    BarMark(
                        x: .value("Giorno", point.date, unit: .day),
                        y: .value("Sessioni", point.sessions)
                    )
                    .foregroundStyle(AdminPalette.accent.gradient)
                    .cornerRadius(4)
                }
                .frame(height: 140)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: 3)) { _ in
                        AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                            .font(.system(size: 9))
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading)
                }
            } else {
                let clicks = snapshot?.affiliate.dailyClicks14d ?? []
                Chart(clicks) { point in
                    BarMark(
                        x: .value("Giorno", point.date, unit: .day),
                        y: .value("Click Reali", point.realClicks)
                    )
                    .foregroundStyle(Color.green.gradient)
                    .cornerRadius(4)
                }
                .frame(height: 140)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: 3)) { _ in
                        AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                            .font(.system(size: 9))
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading)
                }
            }
        }
        .padding(14)
        .background(AdminPalette.cardBackground)
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(AdminPalette.border, lineWidth: 1))
    }

    // MARK: - Users & App Summary Card

    private func usersAndAppSummaryCard(eng: AdminEngagementSnapshot) -> some View {
        Button {
            businessSubTab = 1
            selectedTab = 3
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Utenti & Engagement", systemImage: "person.2.fill")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundColor(.primary)
                    Spacer()
                    Text("Dettagli")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(AdminPalette.accent)
                }

                HStack(spacing: 8) {
                    miniMetricPill(title: "Utenti", value: "\(eng.totalUsers)", sub: "\(eng.activeUsers7d) att. 7g")
                    miniMetricPill(title: "Chat 7g", value: "\(eng.chatSessions7d)", sub: "\(eng.chatSessionsTotal) tot")
                    miniMetricPill(title: "Push", value: "\(eng.deviceTokensCount)", sub: "\(eng.notifications7d) inv. 7g")
                    miniMetricPill(title: "Wishlist", value: "\(eng.wishlistsCount)", sub: "\(eng.searchCacheEntries) cache")
                }
            }
            .padding(14)
            .background(AdminPalette.cardBackground)
            .cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(AdminPalette.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func miniMetricPill(title: String, value: String, sub: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundColor(.primary)
            Text(title)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundColor(.secondary)
            Text(sub)
                .font(.system(size: 8.5))
                .foregroundColor(.secondary.opacity(0.8))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.03))
        .cornerRadius(10)
    }

    // MARK: - Embedding Coverage Card

    private var embeddingControlCard: some View {
        let cov = embeddingStatus?.coverage
        let job = embeddingStatus?.job
        let isJobRunning = job?.isRunning == true
        let fallbackTotal = snapshot?.catalog.totalProducts ?? 0
        let fallbackEmb = snapshot?.catalog.productsWithEmbedding ?? 0
        let pct = cov?.coveragePct ?? (fallbackTotal > 0 ? Double(fallbackEmb) / Double(fallbackTotal) * 100.0 : 0)
        let embeddedCount = cov?.totalEmbedded ?? fallbackEmb
        let activeCount = cov?.totalActive ?? fallbackTotal
        let missingCount = cov?.totalMissing ?? max(0, fallbackTotal - fallbackEmb)
        let barColor: Color = pct >= 95 ? .green : (pct >= 70 ? .indigo : .orange)

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Embedding Semantic Search", systemImage: "brain.head.profile")
                    .font(.system(size: 13.5, weight: .bold))
                Spacer()
                Text(String(format: "%.1f%%", pct))
                    .font(.system(size: 14, weight: .black, design: .rounded))
                    .foregroundColor(barColor)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.black.opacity(0.06))
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(6, geo.size.width * min(1.0, pct / 100.0)))
                }
            }
            .frame(height: 8)

            HStack {
                Text("\(AdminFormatters.formatInt(embeddedCount)) indicizzati • \(AdminFormatters.formatInt(missingCount)) mancanti su \(AdminFormatters.formatInt(activeCount))")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                Spacer()
                if let categories = cov?.byCategory, !categories.isEmpty {
                    Button(showEmbeddingDetails ? "Nascondi" : "Categorie") {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showEmbeddingDetails.toggle()
                        }
                    }
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundColor(AdminPalette.accent)
                }
            }

            if showEmbeddingDetails, let categories = cov?.byCategory {
                Divider()
                VStack(spacing: 6) {
                    ForEach(categories.prefix(10)) { cat in
                        HStack {
                            Text(cat.displayName)
                                .font(.system(size: 11, weight: .medium))
                            Spacer()
                            Text("\(cat.missingCount) manc.")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(cat.missingCount > 0 ? .orange : .green)
                            Text(String(format: "%.0f%%", cat.effectiveCoveragePct))
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .frame(width: 40, alignment: .trailing)
                        }
                    }
                }
            }

            if net.isBackendOnline {
                Divider()
                HStack(spacing: 8) {
                    Picker("Limite", selection: $selectedEmbeddingLimit) {
                        Text("200").tag(200)
                        Text("500").tag(500)
                        Text("1000").tag(1000)
                        Text("Tutti").tag(0)
                    }
                    .pickerStyle(.menu)
                    .font(.system(size: 11.5))

                    Spacer()

                    if isJobRunning {
                        Button("Ferma Job") {
                            Task { await stopEmbeddingJob() }
                        }
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(.red)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.red.opacity(0.1))
                        .cornerRadius(9)
                    } else {
                        Button("Avvia Backfill") {
                            Task { await startEmbeddingJob() }
                        }
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(AdminPalette.accent)
                        .cornerRadius(9)
                        .disabled(isRunningAction)
                    }
                }
            }
        }
        .padding(14)
        .background(AdminPalette.cardBackground)
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(AdminPalette.border, lineWidth: 1))
    }

    // MARK: - Quick Actions

    private var quickActionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Azioni Rapide")
                    .font(.system(size: 14, weight: .bold))
                Spacer()
                if !net.isBackendOnline {
                    Text("Backend Standby")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.orange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.12))
                        .clipShape(Capsule())
                }
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                actionTile(
                    title: "Aggiorna Cache Negozi",
                    subtitle: "Diretto via Supabase",
                    icon: "arrow.triangle.2.circlepath.circle.fill",
                    color: .teal,
                    enabled: !isRunningAction
                ) {
                    Task {
                        isRunningAction = true
                        do {
                            _ = try await net.refreshStoreHealthCacheDirect()
                            showToast("Cache salute negozi aggiornata!")
                            await loadData()
                        } catch {
                            showToast(error.localizedDescription)
                        }
                        isRunningAction = false
                    }
                }

                actionTile(
                    title: "Scoperta Catalogo",
                    subtitle: net.isBackendOnline ? "Backend • 200/negozio" : "Richiede Backend",
                    icon: "sparkles",
                    color: .indigo,
                    enabled: net.isBackendOnline && !isRunningAction
                ) {
                    Task {
                        await executeAction("Avvio scoperta catalogo...") {
                            try await net.triggerDiscovery(limitPerStore: 200)
                        }
                    }
                }

                actionTile(
                    title: "Refresh Prezzi",
                    subtitle: net.isBackendOnline ? "Backend • 80 offerte" : "Richiede Backend",
                    icon: "tag.circle.fill",
                    color: .blue,
                    enabled: net.isBackendOnline && !isRunningAction
                ) {
                    Task {
                        await executeAction("Avvio verifica prezzi...") {
                            try await net.triggerPriceRefresh(limit: 80)
                        }
                    }
                }

                actionTile(
                    title: "Arricchisci Taglie",
                    subtitle: net.isBackendOnline ? "Backend • 50/negozio" : "Richiede Backend",
                    icon: "ruler.fill",
                    color: .orange,
                    enabled: net.isBackendOnline && !isRunningAction
                ) {
                    Task {
                        await executeAction("Avvio arricchimento taglie...") {
                            try await net.triggerSizeEnrichment(limitPerStore: 50)
                        }
                    }
                }
            }
        }
    }

    private func actionTile(title: String, subtitle: String, icon: String, color: Color, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(enabled ? color : .gray)
                    .frame(width: 32, height: 32)
                    .background((enabled ? color : Color.gray).opacity(0.12))
                    .cornerRadius(9)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(enabled ? .primary : .secondary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 9.5))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(AdminPalette.cardBackground)
            .cornerRadius(14)
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(AdminPalette.border, lineWidth: 1))
            .opacity(enabled ? 1 : 0.65)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    // MARK: - Recent Sessions Preview (Fixed "Vedi Tutte" -> tab 2!)

    private var recentSessionsPreviewSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Ultime Sessioni Pipeline")
                    .font(.system(size: 14, weight: .bold))
                Spacer()
                Button("Vedi Tutte") {
                    pipelineSubTab = 0
                    selectedTab = 2
                }
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(AdminPalette.accent)
            }

            if sessions.isEmpty {
                Text("Nessuna sessione registrata.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(18)
                    .background(AdminPalette.cardBackground)
                    .cornerRadius(14)
            } else {
                VStack(spacing: 8) {
                    ForEach(sessions.prefix(5)) { sess in
                        Button {
                            selectedSession = sess
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: sess.iconName)
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundColor(sess.isCompleted ? .green : (sess.isRunning ? .blue : .red))
                                    .frame(width: 30, height: 30)
                                    .background((sess.isCompleted ? Color.green : (sess.isRunning ? Color.blue : Color.red)).opacity(0.12))
                                    .cornerRadius(8)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 5) {
                                        Text(sess.displayTitle)
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundColor(.primary)
                                        Text(sess.triggerBadgeLabel)
                                            .font(.system(size: 8.5, weight: .bold))
                                            .foregroundColor(.secondary)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(Color.black.opacity(0.05))
                                            .cornerRadius(4)
                                    }
                                    Text("\(sess.relativeStartedAt) • \(sess.displayDuration) • \(sess.totalItemsProcessed ?? 0) art.")
                                        .font(.system(size: 10.5))
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(.secondary.opacity(0.5))
                            }
                            .padding(11)
                            .background(AdminPalette.cardBackground)
                            .cornerRadius(14)
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(AdminPalette.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Data Loading & Actions

    private func loadData() async {
        isLoading = true

        async let snapTask = net.fetchProjectSnapshot()
        async let dirTask = net.fetchStoresDirectory()
        async let healthTask = net.fetchStoreHealthMetrics()
        async let couponsTask = net.fetchStoreCoupons(includeInactive: true)
        async let sessionsTask = net.fetchSyncSessions(limit: 60)
        async let clicksTask = net.fetchRecentAffiliateClicksDirect(limit: 80)
        async let reviewsTask = net.fetchStoreReviewsDirect(limit: 40)
        async let embTask = net.fetchEmbeddingStatus()
        async let affBackendTask = net.fetchAffiliateStats()
        async let backendHealthTask = net.checkBackendHealth()
        async let efTask = net.checkAllEdgeFunctionsHealth()

        let (snap, dir, health, cps, sess, clks, revs, emb, affBack, _, _) = await (
            snapTask, dirTask, healthTask, couponsTask, sessionsTask, clicksTask, reviewsTask, embTask, affBackendTask, backendHealthTask, efTask
        )

        self.snapshot = snap
        self.storesDirectory = dir
        self.storeHealth = health
        self.coupons = cps
        self.sessions = sess
        self.recentClicks = clks
        self.reviews = revs
        self.embeddingStatus = emb
        self.affiliateBackendStats = affBack

        if net.hasAdminSecret {
            let (feed, err) = await net.fetchModerationFeed(limit: 60)
            self.moderationError = err
            if let feed = feed {
                self.feedbacks = feed.feedbacks
                self.storeReports = feed.storeReports
                if !feed.storeReviews.isEmpty {
                    self.reviews = feed.storeReviews
                }
            }
        } else {
            self.moderationError = nil
            self.feedbacks = []
            self.storeReports = []
        }

        self.lastLoadedAt = Date()
        self.isLoading = false

        if emb?.job.isRunning == true {
            Task { await pollEmbeddingsWhileRunning() }
        }
    }

    private func showToast(_ message: String) {
        withAnimation { statusToast = message }
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if statusToast == message {
                withAnimation { statusToast = nil }
            }
        }
    }

    private func startEmbeddingJob() async {
        isRunningAction = true
        let targetCat = selectedEmbeddingCategory == "all" ? nil : selectedEmbeddingCategory
        let targetLim = selectedEmbeddingLimit > 0 ? selectedEmbeddingLimit : nil
        do {
            let res = try await net.triggerEmbeddingSync(category: targetCat, limit: targetLim, batchSize: 25)
            showToast(res.message)
            if let fresh = await net.fetchEmbeddingStatus() {
                self.embeddingStatus = fresh
            }
            if res.ok {
                Task { await pollEmbeddingsWhileRunning() }
            }
        } catch {
            showToast("Errore avvio embedding: \(error.localizedDescription)")
        }
        isRunningAction = false
    }

    private func stopEmbeddingJob() async {
        do {
            let res = try await net.stopEmbeddingSync()
            showToast(res.message)
            if let fresh = await net.fetchEmbeddingStatus() {
                self.embeddingStatus = fresh
            }
        } catch {
            showToast("Errore arresto embedding: \(error.localizedDescription)")
        }
    }

    private func pollEmbeddingsWhileRunning() async {
        for _ in 0..<80 {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard let fresh = await net.fetchEmbeddingStatus() else { break }
            self.embeddingStatus = fresh
            if !fresh.job.isRunning {
                self.sessions = await net.fetchSyncSessions(limit: 60)
                break
            }
        }
    }

    private func executeAction(_ startMsg: String, action: @escaping () async throws -> Bool) async {
        isRunningAction = true
        showToast(startMsg)
        do {
            let ok = try await action()
            if ok {
                showToast("Azione avviata con successo!")
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                await loadData()
            } else {
                showToast("Risposta non valida dal backend.")
            }
        } catch {
            showToast("Errore: \(error.localizedDescription)")
        }
        isRunningAction = false
    }
}
