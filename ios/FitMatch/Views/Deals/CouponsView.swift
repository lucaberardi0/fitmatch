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
    @Namespace private var statusNamespace

    @State private var selectedStatusTab: CouponStatusTab = .active
    @State private var selectedStoreId: String? = nil
    @State private var onlyWithCode: Bool = false
    @State private var copiedCouponId: String? = nil
    @State private var toastMessage: String? = nil
    @State private var expandedTermsIds: Set<String> = []
    @State private var scrollToTopToken: UUID? = nil

    private var visibleCouponsBase: [StoreCoupon] {
        couponManager.coupons.filter { coupon in
            !followedManager.isStoreHidden(storeId: coupon.store_id) && !coupon.isExpired
        }
    }

    private var couponsMatchingStatus: [StoreCoupon] {
        visibleCouponsBase.filter { c in
            switch selectedStatusTab {
            case .active: return c.isActiveNow
            case .expiringSoon: return c.isExpiringSoon
            case .upcoming: return c.isUpcoming
            }
        }
    }

    private var availableStores: [(id: String, name: String, count: Int)] {
        var counts: [String: (name: String, count: Int)] = [:]
        for c in visibleCouponsBase {
            let sid = c.store_id.lowercased()
            let cur = counts[sid]
            counts[sid] = (name: cur?.name ?? c.store_name, count: (cur?.count ?? 0) + 1)
        }
        return counts
            .map { (id: $0.key, name: $0.value.name, count: $0.value.count) }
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
        couponsMatchingStatus.filter { c in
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
        ZStack(alignment: .bottom) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    headerSection
                        .padding(.top, 6)

                    if !availableStores.isEmpty {
                        storeAvatarRail
                    }

                    statusTabsBar

                    if couponManager.isLoading && visibleCouponsBase.isEmpty {
                        skeletonSection
                    } else if filteredCoupons.isEmpty {
                        emptyStateSection
                    } else {
                        LazyVStack(spacing: 14) {
                            ForEach(filteredCoupons) { coupon in
                                couponTicketCard(coupon)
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

            if let toast = toastMessage {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.shopGreen)

                    Text(toast)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10.5)
                .background(Color.shopDark)
                .clipShape(Capsule())
                .shadow(color: Color.black.opacity(0.18), radius: 10, x: 0, y: 4)
                .padding(.bottom, ShopLayout.toastBottomOffset)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onReceive(TabCoordinator.shared.scrollToTopPublisher) { event in
            guard event.tab == 0, isActiveTab else { return }
            scrollToTopToken = event.token
        }
        .task {
            await couponManager.refresh(force: false)
        }
    }

    // MARK: - 1. Clean Minimal Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                Text("Coupon")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundColor(.shopDark)

                if activeCount > 0 {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Color.shopGreen)
                            .frame(width: 6, height: 6)
                        Text("\(activeCount) attivi")
                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                            .foregroundColor(.shopGreen)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Color.shopGreenLight)
                    .clipShape(Capsule())
                }

                Spacer()

                Button(action: {
                    ShopHaptics.tap()
                    withAnimation(ShopMotion.pillSlide) {
                        onlyWithCode.toggle()
                    }
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: onlyWithCode ? "number.square.fill" : "number.square")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("Solo codici")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                    }
                    .foregroundColor(onlyWithCode ? .shopPurple : .shopTextMuted)
                    .padding(.horizontal, 10.5)
                    .frame(height: 30)
                    .background(onlyWithCode ? Color.shopPurpleLight : Color.white)
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .stroke(onlyWithCode ? Color.shopPurple.opacity(0.35) : Color.shopBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(ShopCardPressStyle.pill)
            }

            Text("Codici verificati e promo extra sui negozi partner")
                .font(.system(size: 13, weight: .regular))
                .foregroundColor(.shopTextMuted)
                .lineLimit(1)
        }
        .padding(.horizontal, ShopLayout.screenPadding)
    }

    // MARK: - 2. Store Logo Avatar Filter Rail (matches FollowingView)

    private var storeAvatarRail: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                let isAllSelected = (selectedStoreId == nil)
                Button(action: {
                    ShopHaptics.tap()
                    withAnimation(ShopMotion.pillSlide) {
                        selectedStoreId = nil
                    }
                }) {
                    VStack(spacing: 6) {
                        ZStack {
                            Circle()
                                .fill(isAllSelected ? Color.shopDark : Color.white)
                                .frame(width: 50, height: 50)
                                .overlay(
                                    Circle()
                                        .stroke(isAllSelected ? Color.clear : Color.shopBorder, lineWidth: 1)
                                )
                                .shadow(color: Color.black.opacity(0.04), radius: 3, x: 0, y: 1)

                            Image(systemName: "ticket.fill")
                                .font(.system(size: 17, weight: .bold))
                                .foregroundColor(isAllSelected ? .white : .shopDark)
                        }
                        .padding(2)
                        .overlay(
                            Circle()
                                .stroke(isAllSelected ? Color.shopDark : Color.clear, lineWidth: 2)
                        )

                        Text("Tutti")
                            .font(.system(size: 11, weight: isAllSelected ? .bold : .medium, design: .rounded))
                            .foregroundColor(isAllSelected ? .shopDark : .shopTextMuted)
                            .lineLimit(1)
                            .frame(width: 56)
                    }
                }
                .buttonStyle(ShopCardPressStyle(scale: 0.94, pressedOpacity: 0.9))

                ForEach(availableStores, id: \.id) { st in
                    let isSel = selectedStoreId == st.id
                    let logoUrl = DynamicCatalogRegistry.shared.storeItem(for: st.id)?.logo_url
                        ?? DynamicCatalogRegistry.shared.storeItem(for: st.name)?.logo_url

                    Button(action: {
                        ShopHaptics.tap()
                        withAnimation(ShopMotion.pillSlide) {
                            selectedStoreId = isSel ? nil : st.id
                        }
                    }) {
                        VStack(spacing: 6) {
                            ZStack(alignment: .topTrailing) {
                                ShopStoreLogo(
                                    storeName: st.name,
                                    showVerified: false,
                                    showLabel: false,
                                    size: 50,
                                    logoURL: logoUrl
                                )
                                .padding(2)
                                .overlay(
                                    Circle()
                                        .strokeBorder(isSel ? Color.shopDark : Color.clear, lineWidth: 2)
                                )

                                Text("\(st.count)")
                                    .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                                    .foregroundColor(.white)
                                    .frame(minWidth: 16, minHeight: 16)
                                    .padding(.horizontal, 3)
                                    .background(isSel ? Color.shopPurple : Color.shopDark.opacity(0.85))
                                    .clipShape(Capsule())
                                    .overlay(
                                        Capsule()
                                            .stroke(Color.shopSurface, lineWidth: 1.5)
                                    )
                                    .offset(x: 2, y: -1)
                            }

                            Text(shortStoreLabel(st.name))
                                .font(.system(size: 11, weight: isSel ? .bold : .medium, design: .rounded))
                                .foregroundColor(isSel ? .shopDark : .shopTextMuted)
                                .lineLimit(1)
                                .frame(width: 60)
                        }
                    }
                    .buttonStyle(ShopCardPressStyle(scale: 0.94, pressedOpacity: 0.9))
                }
            }
            .padding(.horizontal, ShopLayout.screenPadding)
            .padding(.vertical, 2)
        }
    }

    private func shortStoreLabel(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= 11 { return trimmed }
        return trimmed.components(separatedBy: " ").first ?? trimmed
    }

    // MARK: - 3. Borderless Animated Status Tabs (matches StoreDetailView)

    private var statusTabsBar: some View {
        VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(CouponStatusTab.allCases) { tab in
                        let count: Int = {
                            switch tab {
                            case .active: return activeCount
                            case .expiringSoon: return expiringCount
                            case .upcoming: return upcomingCount
                            }
                        }()
                        ShopInlineFilterTab(
                            title: tab.title,
                            count: count > 0 ? count : nil,
                            isSelected: selectedStatusTab == tab,
                            accentColor: tab == .expiringSoon ? .shopRed : .shopDark,
                            namespace: statusNamespace,
                            matchedId: "coupon_status_tab"
                        ) {
                            ShopHaptics.tap()
                            withAnimation(ShopMotion.pillSlide) {
                                selectedStatusTab = tab
                            }
                        }
                    }
                }
                .padding(.horizontal, ShopLayout.screenPadding)
            }

            Rectangle()
                .fill(Color.shopBorder.opacity(0.6))
                .frame(height: 1)
                .padding(.horizontal, ShopLayout.screenPadding)
        }
    }

    // MARK: - 4. Ticket-Stub Coupon Card

    private func couponTicketCard(_ coupon: StoreCoupon) -> some View {
        let isCopied = copiedCouponId == coupon.id
        let isExpanded = expandedTermsIds.contains(coupon.id)
        let tags = coupon.restrictionTags
        let logoUrl = DynamicCatalogRegistry.shared.storeItem(for: coupon.store_id)?.logo_url
            ?? DynamicCatalogRegistry.shared.storeItem(for: coupon.store_name)?.logo_url
        let cleanDesc = sanitizedDescription(for: coupon)

        return VStack(alignment: .leading, spacing: 0) {
            // Top Section: Store Identity + Hero Discount Pill + Title
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .center, spacing: 10) {
                    NavigationLink(
                        destination: ShopLazyView(
                            StoreDetailView(
                                storeId: coupon.store_id,
                                initialStoreName: coupon.store_name
                            )
                        )
                    ) {
                        HStack(spacing: 10) {
                            ShopStoreLogo(
                                storeName: coupon.store_name,
                                showVerified: false,
                                showLabel: false,
                                size: 40,
                                logoURL: logoUrl
                            )

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Text(coupon.store_name)
                                        .font(.system(size: 14, weight: .bold, design: .rounded))
                                        .foregroundColor(.shopDark)
                                        .lineLimit(1)

                                    Image(systemName: "checkmark.seal.fill")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundColor(.shopPurple)
                                }

                                if let valLabel = coupon.formattedValidityLabel {
                                    Text(valLabel)
                                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                                        .foregroundColor(coupon.isExpiringSoon ? .shopRed : .shopTextMuted)
                                } else {
                                    Text("Offerta attiva")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(.shopTextMuted)
                                }
                            }
                        }
                    }
                    .buttonStyle(ShopCardPressStyle.row)

                    Spacer(minLength: 6)

                    discountHeroPill(for: coupon)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(coupon.title)
                        .font(.system(size: 15.5, weight: .bold, design: .rounded))
                        .foregroundColor(.shopDark)
                        .fixedSize(horizontal: false, vertical: true)

                    if let desc = cleanDesc {
                        Text(desc)
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundColor(.shopTextMuted)
                            .lineLimit(2)
                    }
                }

                if !tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(tags, id: \.self) { tag in
                                Text(tag)
                                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                                    .foregroundColor(.shopDark.opacity(0.84))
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
            }
            .padding(.horizontal, 16)
            .padding(.top, 15)
            .padding(.bottom, 13)

            // Perforated Ticket Tear Line
            ZStack {
                CouponDashedRule()
                    .stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .foregroundColor(Color.shopBorder)
                    .frame(height: 1)
                    .padding(.horizontal, 12)

                HStack {
                    Circle()
                        .fill(Color.shopSurface)
                        .frame(width: 14, height: 14)
                        .overlay(
                            Circle()
                                .stroke(Color.shopBorder, lineWidth: 1)
                        )
                        .offset(x: -7)

                    Spacer()

                    Circle()
                        .fill(Color.shopSurface)
                        .frame(width: 14, height: 14)
                        .overlay(
                            Circle()
                                .stroke(Color.shopBorder, lineWidth: 1)
                        )
                        .offset(x: 7)
                }
            }
            .frame(height: 14)

            // Bottom Stub: Copyable Code + Store CTA + Compatible Products Link
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    if let code = coupon.cleanCode {
                        Button(action: {
                            copyCode(code, couponId: coupon.id)
                        }) {
                            HStack(spacing: 7) {
                                Image(systemName: isCopied ? "checkmark.circle.fill" : "doc.on.doc")
                                    .font(.system(size: 12.5, weight: .bold))
                                    .foregroundColor(isCopied ? .shopGreen : .shopPurple)

                                Text(isCopied ? "Copiato" : code)
                                    .font(.system(size: 13.5, weight: .heavy, design: .monospaced))
                                    .foregroundColor(isCopied ? .shopGreen : .shopDark)
                                    .tracking(0.6)
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 40)
                            .background(isCopied ? Color.shopGreenLight : Color.shopPurpleLight.opacity(0.6))
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(
                                        style: StrokeStyle(lineWidth: 1.15, dash: isCopied ? [] : [4, 3])
                                    )
                                    .foregroundColor(isCopied ? Color.shopGreen.opacity(0.6) : Color.shopPurple.opacity(0.45))
                            )
                        }
                        .buttonStyle(ShopCardPressStyle.pill)
                    }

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
                            Text(coupon.hasCode ? "Usa su \(shortStoreLabel(coupon.store_name))" : "Vai su \(shortStoreLabel(coupon.store_name))")
                                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                                .lineLimit(1)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 11, weight: .bold))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .shopPrimaryPill(color: coupon.isUpcoming ? .shopDark : .shopPurple)
                    }
                    .buttonStyle(ShopCardPressStyle.cta)
                }

                // Bottom Utility Row: Catalog Products + Expandable Terms
                HStack(spacing: 10) {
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
                        HStack(spacing: 4) {
                            Image(systemName: "bag")
                                .font(.system(size: 11, weight: .semibold))
                            Text(compatibleProductsLabel(for: coupon))
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .bold))
                        }
                        .foregroundColor(.shopPurple)
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 4)

                    if let terms = coupon.terms?.trimmingCharacters(in: .whitespacesAndNewlines), !terms.isEmpty {
                        Button(action: {
                            withAnimation(ShopMotion.pillSlide) {
                                if isExpanded {
                                    expandedTermsIds.remove(coupon.id)
                                } else {
                                    expandedTermsIds.insert(coupon.id)
                                }
                            }
                        }) {
                            HStack(spacing: 3.5) {
                                Text("Termini")
                                    .font(.system(size: 11.5, weight: .semibold))
                                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            .foregroundColor(.shopTextMuted)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if isExpanded, let terms = coupon.terms?.trimmingCharacters(in: .whitespacesAndNewlines), !terms.isEmpty {
                    Text(terms)
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundColor(.shopTextMuted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.shopSurface)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 14)
        }
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.shopBorder, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.035), radius: 10, x: 0, y: 4)
    }

    @ViewBuilder
    private func discountHeroPill(for coupon: StoreCoupon) -> some View {
        let isPromo = !coupon.hasCode && coupon.discount_value == nil
        let bg: Color = {
            if coupon.isUpcoming { return Color.shopSurfaceElevated }
            if coupon.discount_type == "free_shipping" { return Color.shopGreenLight }
            if isPromo { return Color.shopPurpleLight }
            return Color.shopPurpleLight
        }()
        let fg: Color = {
            if coupon.isUpcoming { return .shopDark }
            if coupon.discount_type == "free_shipping" { return .shopGreen }
            return .shopPurple
        }()

        VStack(spacing: 1) {
            Text(coupon.formattedDiscountBadge)
                .font(.system(size: 15, weight: .black, design: .rounded))
                .foregroundColor(fg)
                .lineLimit(1)

            if coupon.isUpcoming {
                Text("IN ARRIVO")
                    .font(.system(size: 8.5, weight: .heavy, design: .rounded))
                    .foregroundColor(.shopTextMuted)
            } else if coupon.discount_type == "free_shipping" {
                Text("SPEDIZIONE")
                    .font(.system(size: 8.5, weight: .heavy, design: .rounded))
                    .foregroundColor(.shopGreen)
            } else if coupon.only_sale_items {
                Text("EXTRA SALDI")
                    .font(.system(size: 8.5, weight: .heavy, design: .rounded))
                    .foregroundColor(.shopPurple)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6.5)
        .background(bg)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func compatibleProductsLabel(for coupon: StoreCoupon) -> String {
        if let brand = coupon.primaryBrandForStoreNavigation {
            return "Prodotti \(brand)"
        }
        if coupon.only_sale_items {
            return "Articoli in saldo"
        }
        return "Catalogo \(shortStoreLabel(coupon.store_name))"
    }

    private func sanitizedDescription(for coupon: StoreCoupon) -> String? {
        guard let raw = coupon.description?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        let low = raw.lowercased()
        if low == coupon.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            return nil
        }
        // Skip raw Awin boilerplate duplicates that repeat "When: ... Code: ..."
        if low.hasPrefix(coupon.title.lowercased()) || low.contains("when:") && low.contains("code:") {
            return nil
        }
        return raw
    }

    private func copyCode(_ code: String, couponId: String) {
        UIPasteboard.general.string = code
        ShopHaptics.success()
        withAnimation(ShopMotion.pillSlide) {
            copiedCouponId = couponId
            toastMessage = "Codice \(code) copiato negli appunti"
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            withAnimation(ShopMotion.pillSlide) {
                if copiedCouponId == couponId {
                    copiedCouponId = nil
                }
                if toastMessage?.contains(code) == true {
                    toastMessage = nil
                }
            }
        }
    }

    // MARK: - Skeleton & Empty States

    private var skeletonSection: some View {
        VStack(spacing: 14) {
            ForEach(0..<3, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.white)
                    .frame(height: 176)
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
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
                return "Nessun coupon corrisponde ai filtri attivi in questa scheda."
            }
            return "Al momento non ci sono codici coupon partner attivi. Riprova tra poco o esplora le offerte."
        }()

        return FitMatchEmptyStateView(
            icon: "ticket",
            accentColor: .shopPurple,
            title: visibleCouponsBase.isEmpty ? "Nessun coupon attivo" : "Nessun risultato",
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

private struct CouponDashedRule: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}
