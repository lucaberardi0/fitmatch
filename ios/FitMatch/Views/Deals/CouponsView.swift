import SwiftUI

private enum CouponStatusTab: String, CaseIterable, Identifiable {
    case active = "active"
    case expiringSoon = "expiring"
    case upcoming = "upcoming"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .active: return "Attivi"
        case .expiringSoon: return "In scadenza"
        case .upcoming: return "In arrivo"
        }
    }
}

struct CouponsView: View {
    var embedded: Bool = false
    var isActiveTab: Bool = true
    var onSelectPerTe: (() -> Void)? = nil

    @ObservedObject private var couponManager = CouponManager.shared
    @ObservedObject private var followedManager = FollowedStoresManager.shared

    @State private var selectedStatusTab: CouponStatusTab = .active
    @State private var selectedStoreId: String? = nil
    @State private var onlyWithCode: Bool = false
    @State private var copiedCouponId: String? = nil
    @State private var expandedTermsIds: Set<String> = []
    @State private var scrollToTopToken: UUID? = nil

    private var visibleCouponsBase: [StoreCoupon] {
        couponManager.coupons.filter { coupon in
            !followedManager.isStoreHidden(storeId: coupon.store_id) && !coupon.isExpired
        }
    }

    private var availableStores: [(id: String, name: String, count: Int)] {
        var counts: [String: (name: String, count: Int)] = [:]
        for c in visibleCouponsBase {
            let sid = c.store_id.lowercased()
            let cur = counts[sid]
            counts[sid] = (name: cur?.name ?? c.store_name, count: (cur?.count ?? 0) + 1)
        }
        return counts.map { (id: $0.key, name: $0.value.name, count: $0.value.count) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }

    private var activeCount: Int {
        visibleCouponsBase.filter(\.isActiveNow).count
    }

    private var expiringCount: Int {
        visibleCouponsBase.filter(\.isExpiringSoon).count
    }

    private var upcomingCount: Int {
        visibleCouponsBase.filter(\.isUpcoming).count
    }

    private var filteredCoupons: [StoreCoupon] {
        visibleCouponsBase.filter { c in
            switch selectedStatusTab {
            case .active:
                guard c.isActiveNow else { return false }
            case .expiringSoon:
                guard c.isExpiringSoon else { return false }
            case .upcoming:
                guard c.isUpcoming else { return false }
            }
            if let sid = selectedStoreId, c.store_id.lowercased() != sid {
                return false
            }
            if onlyWithCode && !c.hasCode {
                return false
            }
            return true
        }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                headerSection
                    .padding(.top, 6)

                statusAndFiltersSection

                if couponManager.isLoading && visibleCouponsBase.isEmpty {
                    skeletonSection
                } else if filteredCoupons.isEmpty {
                    emptyStateSection
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(filteredCoupons) { coupon in
                            couponCard(coupon)
                        }
                    }
                    .padding(.horizontal, ShopLayout.screenPadding)
                }

                Color.clear.frame(height: ShopLayout.bottomDockClearance)
            }
            .shopScrollToTopAnchor(triggerToken: scrollToTopToken, isActive: isActiveTab)
        }
        .refreshable {
            await couponManager.refresh(force: true)
        }
        .onReceive(TabCoordinator.shared.scrollToTopPublisher) { event in
            guard event.tab == 0, isActiveTab else { return }
            scrollToTopToken = event.token
        }
        .task {
            await couponManager.refresh(force: false)
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                Text("Coupon Partner")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundColor(.shopDark)

                if activeCount > 0 {
                    Text("\(activeCount) attivi")
                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                        .foregroundColor(.shopPurple)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(Color.shopPurpleLight)
                        .clipShape(Capsule())
                }
            }

            Text("Codici sconto e promozioni verificati sui negozi partner Awin & Sovrn")
                .font(.system(size: 13, weight: .regular))
                .foregroundColor(.shopTextMuted)
                .lineLimit(2)
        }
        .padding(.horizontal, ShopLayout.screenPadding)
    }

    // MARK: - Status Tabs & Store Filters

    private var statusAndFiltersSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(CouponStatusTab.allCases) { tab in
                        let isSel = selectedStatusTab == tab
                        let count: Int = {
                            switch tab {
                            case .active: return activeCount
                            case .expiringSoon: return expiringCount
                            case .upcoming: return upcomingCount
                            }
                        }()
                        Button(action: {
                            ShopHaptics.tap()
                            withAnimation(ShopMotion.pillSlide) {
                                selectedStatusTab = tab
                            }
                        }) {
                            HStack(spacing: 5) {
                                Text(tab.title)
                                    .font(.system(size: 13, weight: isSel ? .bold : .semibold, design: .rounded))
                                if count > 0 {
                                    Text("\(count)")
                                        .font(.system(size: 11, weight: .bold, design: .rounded))
                                        .opacity(0.8)
                                }
                            }
                            .foregroundColor(isSel ? .white : .shopDark)
                            .padding(.horizontal, 13)
                            .frame(height: 34)
                            .background(isSel ? Color.shopDark : Color.white)
                            .clipShape(Capsule())
                            .overlay(
                                Capsule()
                                    .stroke(isSel ? Color.clear : Color.shopBorder, lineWidth: 1)
                            )
                        }
                        .buttonStyle(ShopCardPressStyle.pill)
                    }

                    Button(action: {
                        ShopHaptics.tap()
                        withAnimation(ShopMotion.pillSlide) {
                            onlyWithCode.toggle()
                        }
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: onlyWithCode ? "checkmark.circle.fill" : "number.square")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text("Solo con codice")
                                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        }
                        .foregroundColor(onlyWithCode ? .shopPurple : .shopTextMuted)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(onlyWithCode ? Color.shopPurpleLight : Color.white)
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .stroke(onlyWithCode ? Color.shopPurple.opacity(0.3) : Color.shopBorder, lineWidth: 1)
                        )
                    }
                    .buttonStyle(ShopCardPressStyle.pill)
                }
                .padding(.horizontal, ShopLayout.screenPadding)
            }

            if availableStores.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        storeFilterChip(title: "Tutti gli store", storeId: nil)
                        ForEach(availableStores, id: \.id) { st in
                            storeFilterChip(title: st.name, storeId: st.id)
                        }
                    }
                    .padding(.horizontal, ShopLayout.screenPadding)
                }
            }
        }
    }

    private func storeFilterChip(title: String, storeId: String?) -> some View {
        let isSel = selectedStoreId == storeId
        return Button(action: {
            ShopHaptics.tap()
            withAnimation(ShopMotion.pillSlide) {
                selectedStoreId = storeId
            }
        }) {
            Text(title)
                .font(.system(size: 12.5, weight: isSel ? .bold : .medium, design: .rounded))
                .foregroundColor(isSel ? .shopPurple : .shopDark.opacity(0.85))
                .padding(.horizontal, 12)
                .frame(height: 31)
                .background(isSel ? Color.shopPurpleLight : Color.shopSurfaceElevated)
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(isSel ? Color.shopPurple.opacity(0.35) : Color.shopBorder.opacity(0.8), lineWidth: 1)
                )
        }
        .buttonStyle(ShopCardPressStyle.pill)
    }

    // MARK: - Coupon Card

    private func couponCard(_ coupon: StoreCoupon) -> some View {
        let isCopied = copiedCouponId == coupon.id
        let isExpanded = expandedTermsIds.contains(coupon.id)
        let tags = coupon.restrictionTags

        return VStack(alignment: .leading, spacing: 11) {
            // Top badges row: Store | Discount | Validity
            HStack(spacing: 8) {
                Text(coupon.store_name)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundColor(.shopDark)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.shopSurfaceElevated)
                    .clipShape(Capsule())

                Text(coupon.formattedDiscountBadge)
                    .font(.system(size: 11.5, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(coupon.isUpcoming ? Color.shopDark.opacity(0.72) : Color.shopPurple)
                    .clipShape(Capsule())

                Spacer(minLength: 4)

                if let valLabel = coupon.formattedValidityLabel {
                    Text(valLabel)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundColor(coupon.isExpiringSoon ? .shopRed : .shopTextMuted)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(coupon.isExpiringSoon ? Color.shopRed.opacity(0.10) : Color.shopSurface)
                        .clipShape(Capsule())
                }
            }

            // Title + description
            VStack(alignment: .leading, spacing: 4) {
                Text(coupon.title)
                    .font(.system(size: 15.5, weight: .bold, design: .rounded))
                    .foregroundColor(.shopDark)
                    .fixedSize(horizontal: false, vertical: true)

                if let desc = coupon.description?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !desc.isEmpty,
                   desc.lowercased() != coupon.title.lowercased() {
                    Text(desc)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundColor(.shopTextMuted)
                        .lineLimit(3)
                }
            }

            // Eligibility pills (Solo saldi / Brand / Min. spend)
            if !tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(tags, id: \.self) { tag in
                            Text(tag)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .foregroundColor(.shopDark.opacity(0.82))
                                .padding(.horizontal, 8.5)
                                .padding(.vertical, 4)
                                .background(Color.shopSurface)
                                .clipShape(Capsule())
                                .overlay(
                                    Capsule()
                                        .stroke(Color.shopBorder, lineWidth: 0.8)
                                )
                        }
                    }
                }
            }

            // Copyable Code Strip
            if let code = coupon.cleanCode {
                Button(action: {
                    copyCode(code, couponId: coupon.id)
                }) {
                    HStack(spacing: 10) {
                        Image(systemName: isCopied ? "checkmark.circle.fill" : "ticket.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(isCopied ? .shopGreen : .shopPurple)

                        Text(code)
                            .font(.system(size: 14.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(.shopDark)
                            .tracking(0.8)

                        Spacer()

                        Text(isCopied ? "Copiato!" : "Tocca per copiare")
                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                            .foregroundColor(isCopied ? .shopGreen : .shopPurple)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(isCopied ? Color.shopGreenLight.opacity(0.75) : Color.shopPurpleLight.opacity(0.55))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                style: StrokeStyle(lineWidth: 1.2, dash: isCopied ? [] : [5, 3])
                            )
                            .foregroundColor(isCopied ? Color.shopGreen.opacity(0.6) : Color.shopPurple.opacity(0.45))
                    )
                }
                .buttonStyle(ShopCardPressStyle.pill)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.shopGreen)
                    Text("Nessun codice richiesto · Sconto applicato sullo store")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.shopTextMuted)
                }
                .padding(.vertical, 2)
            }

            // Action Buttons: Store Link + Compatible Catalog Products
            HStack(spacing: 8) {
                Button(action: {
                    if let code = coupon.cleanCode {
                        copyCode(code, couponId: coupon.id)
                    } else {
                        ShopHaptics.tap()
                    }
                    if let rawDest = coupon.destinationTargetUrl {
                        let url = APIService.shared.outboundRedirectURL(
                            targetUrl: rawDest,
                            storeId: coupon.store_id,
                            offerId: coupon.id,
                            source: "coupons_hub"
                        )
                        UIApplication.shared.open(url)
                    }
                }) {
                    HStack(spacing: 5) {
                        Text(coupon.hasCode ? "Copia e vai allo store" : "Vai a \(coupon.store_name)")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .lineLimit(1)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .shopPrimaryPill(color: .shopPurple)
                }
                .buttonStyle(ShopCardPressStyle.cta)

                NavigationLink(
                    destination: ShopLazyView(
                        StoreDetailView(
                            storeId: coupon.store_id,
                            initialStoreName: coupon.store_name,
                            initialBrand: coupon.primaryBrandForStoreNavigation,
                            initialOnlyDiscounted: coupon.only_sale_items
                        )
                    )
                ) {
                    HStack(spacing: 5) {
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("Prodotti")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                    }
                    .foregroundColor(.shopDark)
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                    .shopSecondaryPill()
                }
                .buttonStyle(ShopCardPressStyle.pill)
            }

            if let terms = coupon.terms?.trimmingCharacters(in: .whitespacesAndNewlines), !terms.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Button(action: {
                        withAnimation(ShopMotion.pillSlide) {
                            if isExpanded {
                                expandedTermsIds.remove(coupon.id)
                            } else {
                                expandedTermsIds.insert(coupon.id)
                            }
                        }
                    }) {
                        HStack(spacing: 4) {
                            Text("Termini e condizioni")
                                .font(.system(size: 11.5, weight: .semibold))
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9.5, weight: .bold))
                        }
                        .foregroundColor(.shopTextMuted)
                    }
                    .buttonStyle(.plain)

                    if isExpanded {
                        Text(terms)
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundColor(.shopTextMuted)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 2)
                    }
                }
            }
        }
        .padding(14)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.shopBorder, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.03), radius: 8, x: 0, y: 3)
    }

    private func copyCode(_ code: String, couponId: String) {
        UIPasteboard.general.string = code
        ShopHaptics.success()
        withAnimation(ShopMotion.pillSlide) {
            copiedCouponId = couponId
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            if copiedCouponId == couponId {
                withAnimation(ShopMotion.pillSlide) {
                    copiedCouponId = nil
                }
            }
        }
    }

    // MARK: - Skeleton & Empty States

    private var skeletonSection: some View {
        VStack(spacing: 12) {
            ForEach(0..<3, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white)
                    .frame(height: 158)
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(Color.shopBorder, lineWidth: 1)
                    )
                    .shimmering()
            }
        }
        .padding(.horizontal, ShopLayout.screenPadding)
    }

    private var emptyStateSection: some View {
        let subtitle: String = {
            if !visibleCouponsBase.isEmpty {
                return "Nessun coupon corrisponde ai filtri selezionati in questa sezione."
            }
            return "Al momento non ci sono codici coupon partner attivi. Riprova tra poco o esplora le offerte già ribassate."
        }()

        return FitMatchEmptyStateView(
            icon: "ticket",
            accentColor: .shopPurple,
            title: visibleCouponsBase.isEmpty ? "Nessun coupon attivo al momento" : "Nessun risultato",
            subtitle: subtitle,
            primaryTitle: selectedStoreId != nil || onlyWithCode || selectedStatusTab != .active ? "Mostra tutti" : "Aggiorna",
            primaryIcon: "arrow.clockwise",
            onPrimaryTap: {
                if selectedStoreId != nil || onlyWithCode || selectedStatusTab != .active {
                    selectedStoreId = nil
                    onlyWithCode = false
                    selectedStatusTab = .active
                } else {
                    Task { await couponManager.refresh(force: true) }
                }
            }
        )
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}
