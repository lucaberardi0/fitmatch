import SwiftUI
import Charts

enum AdminFeedbackFilter: String, CaseIterable, Identifiable {
    case all = "Tutti"
    case negative = "Negativi"
    case positive = "Positivi"

    var id: String { rawValue }
}

struct AdminBusinessAndModerationView: View {
    @StateObject private var net = AdminNetworkService.shared
    let snapshot: AdminProjectSnapshot?
    let recentClicks: [AffiliateClickItem]
    let feedbacks: [SearchFeedbackItem]
    let storeReports: [AdminStoreReportItem]
    let reviews: [AdminStoreReviewItem]
    let moderationError: String?
    let affiliateBackendStats: [String: Any]?
    let storeNameMap: [String: String]
    @Binding var selectedSubTab: Int
    let onNavigateToSystem: () -> Void
    let onRefresh: () async -> Void
    let onToast: (String) -> Void

    @State private var onlyRealClicks: Bool = true
    @State private var feedbackFilter: AdminFeedbackFilter = .all

    private var filteredClicksList: [AffiliateClickItem] {
        onlyRealClicks ? recentClicks.filter { !$0.isTestClick } : recentClicks
    }

    private var filteredFeedbacks: [SearchFeedbackItem] {
        switch feedbackFilter {
        case .all: return feedbacks
        case .positive: return feedbacks.filter { $0.isPositive }
        case .negative: return feedbacks.filter { !$0.isPositive }
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Picker("", selection: $selectedSubTab) {
                    Text("Monetizzazione").tag(0)
                    Text("Utenti & App").tag(1)
                    Text("Feedback").tag(2)
                }
                .pickerStyle(.segmented)

                switch selectedSubTab {
                case 0: monetizationSection
                case 1: usersAndAppSection
                default: moderationSection
                }

                Spacer().frame(height: 24)
            }
            .padding(16)
        }
        .background(AdminPalette.background)
        .refreshable {
            await onRefresh()
        }
    }

    // MARK: - Monetization Section (Awin + Sovrn + Clicks)

    private var monetizationSection: some View {
        let aff = snapshot?.affiliate
        let awinActive = (affiliateBackendStats?["awin_active"] as? Bool) ?? ((snapshot?.catalog.awinStoresCount ?? 0) > 0)
        let sovrnActive = (affiliateBackendStats?["sovrn_active"] as? Bool) ?? ((aff?.byNetwork["sovrn"] ?? 0) > 0)
        let totalShown = onlyRealClicks ? (aff?.realClicksTotal ?? 0) : (aff?.totalClicks ?? 0)
        let awinClicks = aff?.byNetwork["awin"] ?? 0
        let sovrnClicks = aff?.byNetwork["sovrn"] ?? 0
        let directClicks = aff?.byNetwork["direct"] ?? 0

        let sortedStores = (aff?.byStore ?? [:]).sorted { $0.value > $1.value }
        let maxStoreClicks = sortedStores.first?.value ?? 1

        return VStack(spacing: 12) {
            // Filter Toggle
            HStack {
                Toggle("Solo Click Reali", isOn: $onlyRealClicks)
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                if let testCount = aff?.testClicksTotal, testCount > 0 {
                    Text("\(testCount) test esclusi")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }
            }
            .padding(12)
            .background(AdminPalette.cardBackground)
            .cornerRadius(14)

            // Network status badges
            HStack(spacing: 10) {
                networkBadgeCard(
                    name: "Awin Partner",
                    subtitle: "\(snapshot?.catalog.awinStoresCount ?? 0) negozi collegati",
                    clicks: awinClicks,
                    active: awinActive,
                    color: .purple
                )
                networkBadgeCard(
                    name: "Sovrn Commerce",
                    subtitle: "Monetizzazione fallback",
                    clicks: sovrnClicks,
                    active: sovrnActive,
                    color: .teal
                )
            }

            // KPI row
            HStack(spacing: 8) {
                metricBox(title: "Totali", value: "\(totalShown)", color: .indigo)
                metricBox(title: "Ultimi 7g", value: "\(aff?.realClicks7d ?? 0)", color: .green)
                metricBox(title: "Ultime 24h", value: "\(aff?.realClicks24h ?? 0)", color: .blue)
                metricBox(title: "Diretti", value: "\(directClicks)", color: .gray)
            }

            // 14d Clicks Chart
            if let daily = aff?.dailyClicks14d, !daily.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Andamento Click (14 giorni)")
                        .font(.system(size: 13.5, weight: .bold))
                    Chart(daily) { point in
                        BarMark(
                            x: .value("Giorno", point.date, unit: .day),
                            y: .value("Click", onlyRealClicks ? point.realClicks : point.totalClicks)
                        )
                        .foregroundStyle(Color.green.gradient)
                        .cornerRadius(4)
                    }
                    .frame(height: 135)
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .day, count: 3)) { _ in
                            AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                                .font(.system(size: 9))
                        }
                    }
                }
                .padding(14)
                .background(AdminPalette.cardBackground)
                .cornerRadius(16)
            }

            // Top Stores by Real Clicks
            if !sortedStores.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Top Negozi per Click Reali")
                        .font(.system(size: 13.5, weight: .bold))
                    ForEach(sortedStores.prefix(10), id: \.key) { item in
                        VStack(spacing: 4) {
                            HStack {
                                Text(storeNameMap[item.key.lowercased()] ?? AdminFormatters.storeFallbackName(for: item.key))
                                    .font(.system(size: 12, weight: .semibold))
                                Spacer()
                                Text("\(item.value)")
                                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                                    .foregroundColor(AdminPalette.accent)
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.black.opacity(0.05))
                                    Capsule()
                                        .fill(AdminPalette.accent)
                                        .frame(width: max(4, geo.size.width * CGFloat(item.value) / CGFloat(max(1, maxStoreClicks))))
                                }
                            }
                            .frame(height: 5)
                        }
                    }
                }
                .padding(14)
                .background(AdminPalette.cardBackground)
                .cornerRadius(16)
            }

            // Recent Outbound Clicks
            VStack(alignment: .leading, spacing: 10) {
                Text("Ultimi Click Registrati (\(filteredClicksList.count))")
                    .font(.system(size: 13.5, weight: .bold))

                if filteredClicksList.isEmpty {
                    Text("Nessun click trovato con i filtri attuali.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .padding(.vertical, 8)
                } else {
                    ForEach(filteredClicksList.prefix(20)) { click in
                        let netColor: Color = click.networkLabel == "Awin" ? .purple : (click.networkLabel == "Sovrn" ? .teal : .gray)
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(storeNameMap[(click.storeId ?? "").lowercased()] ?? AdminFormatters.storeFallbackName(for: click.storeId ?? "store"))
                                        .font(.system(size: 12, weight: .semibold))
                                    Text(click.networkLabel.uppercased())
                                        .font(.system(size: 8.5, weight: .black))
                                        .foregroundColor(netColor)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(netColor.opacity(0.12))
                                        .cornerRadius(4)
                                }
                                Text("\(click.source ?? "app") • \(AdminFormatters.relativeString(from: click.createdAt))")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            if click.isTestClick {
                                Text("TEST")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundColor(.orange)
                            }
                        }
                        if click.id != filteredClicksList.prefix(20).last?.id { Divider() }
                    }
                }
            }
            .padding(14)
            .background(AdminPalette.cardBackground)
            .cornerRadius(16)
        }
    }

    private func networkBadgeCard(name: String, subtitle: String, clicks: Int, active: Bool, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Circle().fill(active ? Color.green : Color.gray).frame(width: 7, height: 7)
                Text(name)
                    .font(.system(size: 12.5, weight: .bold))
                Spacer()
            }
            Text("\(clicks) click")
                .font(.system(size: 18, weight: .black, design: .rounded))
                .foregroundColor(color)
            Text(subtitle)
                .font(.system(size: 9.5))
                .foregroundColor(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AdminPalette.cardBackground)
        .cornerRadius(14)
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(color.opacity(0.22), lineWidth: 1))
    }

    // MARK: - Users & App Engagement Section

    private var usersAndAppSection: some View {
        let eng = snapshot?.engagement
        let chats = snapshot?.dailyChats14d ?? []

        return VStack(spacing: 12) {
            if let eng = eng {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    engagementTile(title: "Utenti Registrati", value: "\(eng.totalUsers)", sub: "\(eng.activeUsers7d) attivi 7g • \(eng.activeUsers30d) 30g", icon: "person.2.fill", color: .indigo)
                    engagementTile(title: "Sessioni Chat AI", value: "\(eng.chatSessionsTotal)", sub: "\(eng.chatSessions24h) 24h • \(eng.chatSessions7d) 7g", icon: "bubble.left.and.bubble.right.fill", color: .blue)
                    engagementTile(title: "Messaggi Chat", value: "\(eng.chatMessagesTotal)", sub: "\(eng.searchCacheEntries) query in cache", icon: "text.bubble.fill", color: .teal)
                    engagementTile(title: "Push Devices (APNs)", value: "\(eng.deviceTokensCount)", sub: "\(eng.notifications7d) inviate 7g • \(eng.notificationsTotal) tot", icon: "bell.badge.fill", color: .orange)
                    engagementTile(title: "Wishlist & Alert", value: "\(eng.wishlistsCount)", sub: "\(eng.activePriceAlerts) alert prezzo attivi", icon: "heart.fill", color: .pink)
                    engagementTile(title: "Collezioni & Follow", value: "\(eng.collectionsCount)", sub: "\(eng.followedStoresCount) negozi seguiti", icon: "folder.fill", color: .purple)
                }

                HStack(spacing: 8) {
                    metricBox(title: "Attività 7g", value: "\(eng.recentActivity7d)", color: .indigo)
                    metricBox(title: "Recensioni", value: "\(eng.storeReviewsTotal)", color: .yellow)
                    metricBox(title: "Feedback", value: "\(eng.feedbackTotal)", color: .green)
                    metricBox(title: "Report", value: "\(eng.storeReportsTotal)", color: eng.storeReportsTotal > 0 ? .red : .gray)
                }
            } else {
                Text("Telemetria utenti in caricamento...")
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary)
                    .padding(24)
            }

            if !chats.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Sessioni Chat AI (14 giorni)")
                        .font(.system(size: 13.5, weight: .bold))
                    Chart(chats) { point in
                        BarMark(
                            x: .value("Giorno", point.date, unit: .day),
                            y: .value("Chat", point.sessions)
                        )
                        .foregroundStyle(AdminPalette.accent.gradient)
                        .cornerRadius(4)
                    }
                    .frame(height: 150)
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .day, count: 3)) { _ in
                            AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                                .font(.system(size: 9))
                        }
                    }
                }
                .padding(14)
                .background(AdminPalette.cardBackground)
                .cornerRadius(16)
            }
        }
    }

    private func engagementTile(title: String, value: String, sub: String, icon: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(color)
                .frame(width: 28, height: 28)
                .background(color.opacity(0.12))
                .cornerRadius(8)
            Text(value)
                .font(.system(size: 20, weight: .bold, design: .rounded))
            Text(title)
                .font(.system(size: 11, weight: .semibold))
            Text(sub)
                .font(.system(size: 9.5))
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AdminPalette.cardBackground)
        .cornerRadius(15)
        .overlay(RoundedRectangle(cornerRadius: 15).stroke(AdminPalette.border, lineWidth: 1))
    }

    // MARK: - Moderation, Feedback & Reviews Section

    private var moderationSection: some View {
        let eng = snapshot?.engagement
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                metricBox(title: "Feedback", value: "\(eng?.feedbackTotal ?? feedbacks.count)", color: .indigo)
                metricBox(title: "Positivi", value: "\(eng?.feedbackPositive ?? feedbacks.filter { $0.isPositive }.count)", color: .green)
                metricBox(title: "Negativi", value: "\(eng?.feedbackNegative ?? feedbacks.filter { !$0.isPositive }.count)", color: .red)
                metricBox(title: "Report", value: "\(eng?.storeReportsTotal ?? storeReports.count)", color: .orange)
            }

            if !net.hasAdminSecret {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Dettagli protetti da Chiave Admin", systemImage: "lock.shield.fill")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundColor(AdminPalette.accent)
                    Text("Per leggere i commenti completi dei feedback ricerca AI e le segnalazioni negozi (`store_reports`) inserisci la chiave `PIPELINE_ADMIN_SECRET` nel tab Sistema.")
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                    Button("Configura Chiave Admin") {
                        onNavigateToSystem()
                    }
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(AdminPalette.accent)
                    .cornerRadius(10)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AdminPalette.accent.opacity(0.08))
                .cornerRadius(16)
            } else {
                if let err = moderationError {
                    Text(err)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.red)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.08))
                        .cornerRadius(12)
                }

                // Store Reports
                VStack(alignment: .leading, spacing: 8) {
                    Text("Segnalazioni Negozi (\(storeReports.count))")
                        .font(.system(size: 14, weight: .bold))
                    if storeReports.isEmpty {
                        Text("Nessuna segnalazione negozio.")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .padding(14)
                            .frame(maxWidth: .infinity)
                            .background(AdminPalette.cardBackground)
                            .cornerRadius(14)
                    } else {
                        ForEach(storeReports) { rep in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(rep.storeName ?? AdminFormatters.storeFallbackName(for: rep.storeId ?? "store"))
                                        .font(.system(size: 12.5, weight: .bold))
                                    Spacer()
                                    Text(AdminFormatters.shortDateString(from: rep.createdAt))
                                        .font(.system(size: 10))
                                        .foregroundColor(.secondary)
                                }
                                Text(rep.reason ?? "Segnalazione utente")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(.red)
                                if let d = rep.details, !d.isEmpty {
                                    Text(d)
                                        .font(.system(size: 11.5))
                                        .foregroundColor(.secondary)
                                }
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(AdminPalette.cardBackground)
                            .cornerRadius(14)
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.red.opacity(0.2), lineWidth: 1))
                        }
                    }
                }

                // Search Feedback
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Feedback Ricerca AI (\(filteredFeedbacks.count))")
                            .font(.system(size: 14, weight: .bold))
                        Spacer()
                        Picker("", selection: $feedbackFilter) {
                            ForEach(AdminFeedbackFilter.allCases) { f in
                                Text(f.rawValue).tag(f)
                            }
                        }
                        .pickerStyle(.menu)
                    }

                    if filteredFeedbacks.isEmpty {
                        Text("Nessun feedback trovato.")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .padding(14)
                            .frame(maxWidth: .infinity)
                            .background(AdminPalette.cardBackground)
                            .cornerRadius(14)
                    } else {
                        ForEach(filteredFeedbacks) { fb in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Image(systemName: fb.isPositive ? "hand.thumbsup.fill" : "hand.thumbsdown.fill")
                                        .foregroundColor(fb.isPositive ? .green : .red)
                                        .font(.system(size: 12))
                                    Text("\"\(fb.query)\"")
                                        .font(.system(size: 12.5, weight: .bold))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(fb.displayCreatedAt)
                                        .font(.system(size: 10))
                                        .foregroundColor(.secondary)
                                }
                                if let comment = fb.comment, !comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    Text(comment)
                                        .font(.system(size: 11.5))
                                        .foregroundColor(.primary.opacity(0.85))
                                }
                                if let evals = fb.productEvaluations, !evals.isEmpty {
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        HStack(spacing: 6) {
                                            ForEach(evals) { ev in
                                                HStack(spacing: 3) {
                                                    Image(systemName: ev.isThumbUp ? "hand.thumbsup.fill" : "hand.thumbsdown.fill")
                                                        .font(.system(size: 8.5))
                                                        .foregroundColor(ev.isThumbUp ? .green : .red)
                                                    Text(ev.productName ?? "Prodotto")
                                                        .font(.system(size: 9.5, weight: .medium))
                                                        .lineLimit(1)
                                                }
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 3)
                                                .background(Color.black.opacity(0.04))
                                                .clipShape(Capsule())
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(AdminPalette.cardBackground)
                            .cornerRadius(14)
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(fb.isPositive ? AdminPalette.border : Color.red.opacity(0.2), lineWidth: 1))
                        }
                    }
                }
            }

            // Store Reviews (Public RLS read)
            VStack(alignment: .leading, spacing: 8) {
                Text("Ultime Recensioni Negozi (\(reviews.count))")
                    .font(.system(size: 14, weight: .bold))
                if reviews.isEmpty {
                    Text("Nessuna recensione disponibile.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .padding(14)
                        .frame(maxWidth: .infinity)
                        .background(AdminPalette.cardBackground)
                        .cornerRadius(14)
                } else {
                    ForEach(reviews.prefix(20)) { rev in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(storeNameMap[(rev.storeId ?? "").lowercased()] ?? AdminFormatters.storeFallbackName(for: rev.storeId ?? "store"))
                                    .font(.system(size: 12, weight: .bold))
                                Spacer()
                                if let rating = rev.rating {
                                    Text(String(repeating: "★", count: max(0, min(5, rating))))
                                        .font(.system(size: 10.5))
                                        .foregroundColor(.orange)
                                }
                            }
                            if let txt = rev.reviewText, !txt.isEmpty {
                                Text(txt)
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.primary.opacity(0.85))
                            }
                            Text("\(rev.authorName ?? "Utente") • \(AdminFormatters.shortDateString(from: rev.createdAt))")
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(AdminPalette.cardBackground)
                        .cornerRadius(14)
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(AdminPalette.border, lineWidth: 1))
                    }
                }
            }
        }
    }

    private func metricBox(title: String, value: String, color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundColor(color)
            Text(title)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .background(AdminPalette.cardBackground)
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(AdminPalette.border, lineWidth: 1))
    }
}
