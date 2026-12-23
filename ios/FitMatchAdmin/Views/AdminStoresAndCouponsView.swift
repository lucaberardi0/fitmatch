import SwiftUI
import UIKit

enum AdminStoreFilter: String, CaseIterable, Identifiable {
    case all = "Tutti"
    case stale48 = "Stale >48h"
    case lowSizes = "Taglie <50%"
    case awin = "Awin"
    case sovrn = "Sovrn/Direct"

    var id: String { rawValue }
}

enum AdminStoreSort: String, CaseIterable, Identifiable {
    case offers = "Più Offerte"
    case sizes = "Taglie %"
    case discount = "Sconto Medio"
    case oldest = "Più Vecchi"
    case name = "Nome A–Z"

    var id: String { rawValue }
}

struct AdminStoresAndCouponsView: View {
    let stores: [AdminEnrichedStore]
    let coupons: [AdminCouponItem]
    let storeReports: [AdminStoreReportItem]
    @Binding var selectedSubTab: Int
    let onRefresh: () async -> Void
    let onToast: (String) -> Void

    @State private var searchText: String = ""
    @State private var selectedFilter: AdminStoreFilter = .all
    @State private var selectedSort: AdminStoreSort = .offers
    @State private var selectedStore: AdminEnrichedStore?
    @State private var onlyWithCode: Bool = false
    @State private var includeInactiveCoupons: Bool = false
    @State private var copiedCouponId: String?

    private var activeCouponsCount: Int {
        coupons.filter { ($0.isActive ?? true) && !$0.isExpired }.count
    }

    private var filteredStores: [AdminEnrichedStore] {
        var list = stores

        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            list = list.filter {
                $0.displayName.lowercased().contains(q) || $0.id.lowercased().contains(q)
            }
        }

        switch selectedFilter {
        case .all: break
        case .stale48: list = list.filter { $0.isStale48h }
        case .lowSizes: list = list.filter { $0.sizeCoveragePct < 50.0 }
        case .awin: list = list.filter { $0.isAwin }
        case .sovrn: list = list.filter { !$0.isAwin }
        }

        switch selectedSort {
        case .offers:
            list.sort { $0.totalOffers > $1.totalOffers }
        case .sizes:
            list.sort { $0.sizeCoveragePct > $1.sizeCoveragePct }
        case .discount:
            list.sort { ($0.avgDiscount ?? 0) > ($1.avgDiscount ?? 0) }
        case .oldest:
            list.sort { ($0.lastCheckedDate ?? .distantPast) < ($1.lastCheckedDate ?? .distantPast) }
        case .name:
            list.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        }

        return list
    }

    private var filteredCoupons: [AdminCouponItem] {
        coupons.filter { coupon in
            if !includeInactiveCoupons && (!((coupon.isActive ?? true)) || coupon.isExpired) {
                return false
            }
            if onlyWithCode && !coupon.hasCode {
                return false
            }
            return true
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Picker("", selection: $selectedSubTab) {
                    Text("Negozi (\(stores.count))").tag(0)
                    Text("Coupon (\(activeCouponsCount))").tag(1)
                }
                .pickerStyle(.segmented)

                if selectedSubTab == 0 {
                    storesSection
                } else {
                    couponsSection
                }

                Spacer().frame(height: 24)
            }
            .padding(16)
        }
        .background(AdminPalette.background)
        .refreshable {
            await onRefresh()
        }
        .sheet(item: $selectedStore) { store in
            let storeCoupons = coupons.filter { ($0.storeId ?? "").lowercased() == store.id.lowercased() && ($0.isActive ?? true) && !$0.isExpired }
            let reports = storeReports.filter { ($0.storeId ?? "").lowercased() == store.id.lowercased() }
            AdminStoreDetailSheet(
                store: store,
                coupons: storeCoupons,
                reports: reports,
                onToast: onToast
            )
        }
    }

    // MARK: - Stores Section

    private var storesSection: some View {
        let awinCount = stores.filter { $0.isAwin }.count
        let freshCount = stores.filter { $0.isFresh24h }.count
        let staleCount = stores.filter { $0.isStale48h }.count

        return VStack(spacing: 12) {
            HStack(spacing: 8) {
                summaryChip(title: "Totale", value: "\(stores.count)", color: .indigo)
                summaryChip(title: "Awin", value: "\(awinCount)", color: .purple)
                summaryChip(title: "Freschi <24h", value: "\(freshCount)", color: .green)
                summaryChip(title: "Stale >48h", value: "\(staleCount)", color: staleCount > 0 ? .orange : .green)
            }

            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                    TextField("Cerca negozio...", text: $searchText)
                        .font(.system(size: 13))
                        .autocorrectionDisabled()
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(AdminPalette.cardBackground)
                .cornerRadius(12)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(AdminPalette.border, lineWidth: 1))

                Menu {
                    Picker("Ordina per", selection: $selectedSort) {
                        ForEach(AdminStoreSort.allCases) { sort in
                            Text(sort.rawValue).tag(sort)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(AdminPalette.accent)
                        .frame(width: 36, height: 36)
                        .background(AdminPalette.cardBackground)
                        .cornerRadius(12)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(AdminPalette.border, lineWidth: 1))
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(AdminStoreFilter.allCases) { filter in
                        let isSelected = selectedFilter == filter
                        Button {
                            selectedFilter = filter
                        } label: {
                            Text(filter.rawValue)
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(isSelected ? .white : .primary)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(isSelected ? AdminPalette.accent : AdminPalette.cardBackground)
                                .clipShape(Capsule())
                                .overlay(Capsule().stroke(isSelected ? Color.clear : AdminPalette.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if filteredStores.isEmpty {
                Text("Nessun negozio trovato per i filtri selezionati.")
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary)
                    .padding(24)
                    .frame(maxWidth: .infinity)
                    .background(AdminPalette.cardBackground)
                    .cornerRadius(16)
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(filteredStores) { store in
                        Button {
                            selectedStore = store
                        } label: {
                            storeRowCard(store)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func summaryChip(title: String, value: String, color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundColor(color)
            Text(title)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .background(AdminPalette.cardBackground)
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(AdminPalette.border, lineWidth: 1))
    }

    private func storeRowCard(_ store: AdminEnrichedStore) -> some View {
        let freshnessColor: Color = store.isFresh24h ? .green : (store.isStale48h ? .orange : .yellow)
        let sizeColor: Color = store.sizeCoveragePct >= 75 ? .green : (store.sizeCoveragePct >= 45 ? .orange : .red)

        return VStack(spacing: 9) {
            HStack(spacing: 10) {
                storeLogo(urlString: store.directory?.logoUrl, name: store.displayName, size: 38)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(store.displayName)
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        if store.isAwin {
                            Text("AWIN")
                                .font(.system(size: 8.5, weight: .black))
                                .foregroundColor(.purple)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Color.purple.opacity(0.12))
                                .cornerRadius(4)
                        }
                        if store.activeCouponsCount > 0 {
                            Label("\(store.activeCouponsCount)", systemImage: "ticket.fill")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundColor(.teal)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Color.teal.opacity(0.12))
                                .cornerRadius(4)
                        }
                    }

                    HStack(spacing: 6) {
                        Circle().fill(freshnessColor).frame(width: 6, height: 6)
                        Text(AdminFormatters.relativeString(from: store.lastCheckedAt))
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                        Text("•")
                            .foregroundColor(.secondary.opacity(0.5))
                        Text("\(AdminFormatters.formatInt(store.totalOffers)) offerte")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text(String(format: "%.0f%%", store.sizeCoveragePct))
                        .font(.system(size: 14, weight: .black, design: .rounded))
                        .foregroundColor(sizeColor)
                    Text("taglie")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.black.opacity(0.06))
                    Capsule()
                        .fill(sizeColor)
                        .frame(width: max(4, geo.size.width * min(1.0, store.sizeCoveragePct / 100.0)))
                }
            }
            .frame(height: 5)

            HStack {
                if let avg = store.avgPrice {
                    Text("Prezzo medio \(AdminFormatters.formatCurrency(avg))")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }
                if let disc = store.avgDiscount, disc > 0 {
                    Text("• -\(String(format: "%.0f", disc))% medio")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.orange)
                }
                Spacer()
                if store.realClicksCount > 0 {
                    Label("\(store.realClicksCount) click", systemImage: "cursorarrow.click.2")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(AdminPalette.accent)
                }
            }
        }
        .padding(12)
        .background(AdminPalette.cardBackground)
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(AdminPalette.border, lineWidth: 1))
    }

    private func storeLogo(urlString: String?, name: String, size: CGFloat) -> some View {
        let initials = String(name.prefix(2)).uppercased()
        return Group {
            if let urlString = urlString, let url = URL(string: urlString) {
                AsyncImage(url: url) { phase in
                    if let img = phase.image {
                        img.resizable().scaledToFit().padding(4)
                    } else {
                        Text(initials)
                            .font(.system(size: size * 0.34, weight: .black))
                            .foregroundColor(AdminPalette.accent)
                    }
                }
            } else {
                Text(initials)
                    .font(.system(size: size * 0.34, weight: .black))
                    .foregroundColor(AdminPalette.accent)
            }
        }
        .frame(width: size, height: size)
        .background(AdminPalette.accent.opacity(0.08))
        .cornerRadius(10)
    }

    // MARK: - Coupons Section

    private var couponsSection: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Toggle("Solo con codice", isOn: $onlyWithCode)
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Toggle("Inattivi", isOn: $includeInactiveCoupons)
                    .font(.system(size: 12, weight: .semibold))
            }
            .toggleStyle(.button)
            .tint(AdminPalette.accent)

            if filteredCoupons.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "ticket")
                        .font(.system(size: 24))
                        .foregroundColor(.secondary)
                    Text("Nessun coupon trovato.")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .padding(28)
                .frame(maxWidth: .infinity)
                .background(AdminPalette.cardBackground)
                .cornerRadius(16)
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(filteredCoupons) { coupon in
                        couponCard(coupon)
                    }
                }
            }
        }
    }

    private func couponCard(_ coupon: AdminCouponItem) -> some View {
        let isActive = (coupon.isActive ?? true) && !coupon.isExpired
        let badgeColor: Color = !isActive ? .gray : (coupon.isExpiringSoon ? .orange : .teal)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(coupon.storeName ?? AdminFormatters.storeFallbackName(for: coupon.storeId ?? "store"))
                            .font(.system(size: 12.5, weight: .bold))
                        Text(coupon.formattedDiscount)
                            .font(.system(size: 9.5, weight: .black))
                            .foregroundColor(badgeColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(badgeColor.opacity(0.12))
                            .clipShape(Capsule())
                        if coupon.isExpiringSoon {
                            Text("SCADE <48H")
                                .font(.system(size: 8.5, weight: .black))
                                .foregroundColor(.orange)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.14))
                                .clipShape(Capsule())
                        }
                    }
                    Text(coupon.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.primary)
                }
                Spacer()
                if !isActive {
                    Text("Scaduto")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(.secondary)
                }
            }

            if let code = coupon.code, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HStack {
                    Text(code)
                        .font(.system(size: 13, weight: .black, design: .monospaced))
                        .foregroundColor(AdminPalette.accent)
                    Spacer()
                    Button {
                        UIPasteboard.general.string = code
                        copiedCouponId = coupon.id
                        onToast("Codice '\(code)' copiato!")
                        Task {
                            try? await Task.sleep(nanoseconds: 2_000_000_000)
                            if copiedCouponId == coupon.id { copiedCouponId = nil }
                        }
                    } label: {
                        Label(copiedCouponId == coupon.id ? "Copiato" : "Copia", systemImage: copiedCouponId == coupon.id ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(copiedCouponId == coupon.id ? Color.green : AdminPalette.accent)
                            .cornerRadius(8)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(AdminPalette.accent.opacity(0.06))
                .cornerRadius(10)
            }

            HStack {
                if let min = coupon.minSpend, min > 0 {
                    Text("Spesa min. \(AdminFormatters.formatCurrency(min))")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }
                if let end = coupon.endsAt {
                    Text("• Scade \(AdminFormatters.shortDateString(from: end))")
                        .font(.system(size: 10))
                        .foregroundColor(coupon.isExpiringSoon ? .orange : .secondary)
                }
                Spacer()
                if let sync = coupon.lastSyncedAt {
                    Text("Sync \(AdminFormatters.relativeString(from: sync))")
                        .font(.system(size: 9.5))
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(12)
        .background(AdminPalette.cardBackground)
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(coupon.isExpiringSoon ? Color.orange.opacity(0.35) : AdminPalette.border, lineWidth: 1))
        .opacity(isActive ? 1 : 0.65)
    }
}

// MARK: - Store Detail Sheet

struct AdminStoreDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var net = AdminNetworkService.shared
    let store: AdminEnrichedStore
    let coupons: [AdminCouponItem]
    let reports: [AdminStoreReportItem]
    let onToast: (String) -> Void

    @State private var crawlLogs: [CrawlLogItem] = []
    @State private var isLoadingLogs: Bool = true
    @State private var isCrawling: Bool = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Header
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(store.displayName)
                                    .font(.system(size: 19, weight: .bold))
                                Text("ID: \(store.id)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            if store.isAwin {
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text("AWIN")
                                        .font(.system(size: 10, weight: .black))
                                        .foregroundColor(.purple)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Color.purple.opacity(0.12))
                                        .clipShape(Capsule())
                                    if let mid = store.directory?.awinMerchantId {
                                        Text("#\(mid)")
                                            .font(.system(size: 9.5, design: .monospaced))
                                            .foregroundColor(.secondary)
                                    }
                                }
                            }
                        }

                        if let url = store.directory?.baseUrl, !url.isEmpty {
                            Text(url)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(14)
                    .background(AdminPalette.cardBackground)
                    .cornerRadius(16)

                    // Stats grid
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        detailPill(title: "Offerte", value: AdminFormatters.formatInt(store.totalOffers))
                        detailPill(title: "Taglie %", value: String(format: "%.1f%%", store.sizeCoveragePct))
                        detailPill(title: "Sconto", value: store.avgDiscount.map { String(format: "-%.0f%%", $0) } ?? "—")
                        detailPill(title: "Prezzo Med.", value: AdminFormatters.formatCurrency(store.avgPrice))
                        detailPill(title: "Rating", value: store.directory?.rating.map { String(format: "%.1f★", $0) } ?? "—")
                        detailPill(title: "Click Reali", value: "\(store.realClicksCount)")
                    }

                    // Shipping Info
                    if let dir = store.directory {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Spedizione & Logistica")
                                .font(.system(size: 13.5, weight: .bold))
                            HStack {
                                Text("Costo standard")
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                                Spacer()
                                Text(AdminFormatters.formatCurrency(dir.standardShippingCost))
                                    .font(.system(size: 12, weight: .bold))
                            }
                            HStack {
                                Text("Soglia gratuita")
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                                Spacer()
                                Text(AdminFormatters.formatCurrency(dir.freeShippingThreshold))
                                    .font(.system(size: 12, weight: .bold))
                            }
                            if let courier = dir.courier, !courier.isEmpty {
                                HStack {
                                    Text("Corriere")
                                        .font(.system(size: 12))
                                        .foregroundColor(.secondary)
                                    Spacer()
                                    Text(courier)
                                        .font(.system(size: 12, weight: .bold))
                                }
                            }
                            HStack {
                                Text("Ultimo controllo")
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                                Spacer()
                                Text(AdminFormatters.relativeString(from: store.lastCheckedAt))
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(store.isStale48h ? .orange : .green)
                            }
                        }
                        .padding(14)
                        .background(AdminPalette.cardBackground)
                        .cornerRadius(16)
                    }

                    // Active coupons
                    if !coupons.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Coupon Attivi (\(coupons.count))")
                                .font(.system(size: 13.5, weight: .bold))
                            ForEach(coupons) { c in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(c.title)
                                            .font(.system(size: 12, weight: .semibold))
                                        if let code = c.code, !code.isEmpty {
                                            Text(code)
                                                .font(.system(size: 11, weight: .black, design: .monospaced))
                                                .foregroundColor(AdminPalette.accent)
                                        }
                                    }
                                    Spacer()
                                    Text(c.formattedDiscount)
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundColor(.teal)
                                }
                                if c.id != coupons.last?.id { Divider() }
                            }
                        }
                        .padding(14)
                        .background(AdminPalette.cardBackground)
                        .cornerRadius(16)
                    }

                    // User reports if any
                    if !reports.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Segnalazioni Utenti (\(reports.count))")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundColor(.red)
                            ForEach(reports) { r in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(r.reason ?? "Segnalazione")
                                        .font(.system(size: 12, weight: .semibold))
                                    if let d = r.details, !d.isEmpty {
                                        Text(d)
                                            .font(.system(size: 11))
                                            .foregroundColor(.secondary)
                                    }
                                    Text(AdminFormatters.shortDateString(from: r.createdAt))
                                        .font(.system(size: 10))
                                        .foregroundColor(.secondary)
                                }
                                if r.id != reports.last?.id { Divider() }
                            }
                        }
                        .padding(14)
                        .background(Color.red.opacity(0.06))
                        .cornerRadius(16)
                    }

                    // Crawl Logs
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Ultimi Crawl Log")
                            .font(.system(size: 13.5, weight: .bold))
                        if isLoadingLogs {
                            ProgressView().frame(maxWidth: .infinity).padding()
                        } else if crawlLogs.isEmpty {
                            Text("Nessun log recente trovato per questo negozio.")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(crawlLogs) { log in
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(log.category.replacingOccurrences(of: "_", with: " ").capitalized)
                                            .font(.system(size: 12, weight: .semibold))
                                        Text(AdminFormatters.relativeString(from: log.crawledAt))
                                            .font(.system(size: 10))
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Text("\(log.itemsFound) art. • \(String(format: "%.1fs", log.durationSeconds))")
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundColor(AdminPalette.accent)
                                }
                                if log.id != crawlLogs.last?.id { Divider() }
                            }
                        }
                    }
                    .padding(14)
                    .background(AdminPalette.cardBackground)
                    .cornerRadius(16)

                    // Trigger Crawl via Backend
                    Button {
                        Task {
                            isCrawling = true
                            do {
                                let ok = try await net.crawlStore(storeId: store.id, limit: 150)
                                onToast(ok ? "Crawl di \(store.displayName) avviato!" : "Errore avvio crawl.")
                            } catch {
                                onToast("Errore: \(error.localizedDescription)")
                            }
                            isCrawling = false
                        }
                    } label: {
                        HStack {
                            if isCrawling { ProgressView().tint(.white).controlSize(.small) }
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text(net.isBackendOnline ? "Avvia Crawl Negozio (Backend)" : "Backend in Standby")
                        }
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(net.isBackendOnline ? AdminPalette.accent : Color.gray)
                        .cornerRadius(14)
                    }
                    .disabled(!net.isBackendOnline || isCrawling)
                }
                .padding(16)
            }
            .background(AdminPalette.background)
            .navigationTitle(store.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Chiudi") { dismiss() }
                        .font(.system(size: 15, weight: .bold))
                }
            }
            .task {
                crawlLogs = await net.fetchStoreCrawlLogs(storeId: store.id, limit: 20)
                isLoadingLogs = false
            }
        }
    }

    private func detailPill(title: String, value: String) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .minimumScaleFactor(0.8)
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
