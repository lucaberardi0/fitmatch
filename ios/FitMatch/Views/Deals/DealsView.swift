import SwiftUI

struct DealsView: View {
    var embedded: Bool = false
    var isActiveTab: Bool = true
    var onSelectPerTe: (() -> Void)? = nil

    private let api = APIService.shared
    @ObservedObject private var followedManager = FollowedStoresManager.shared
    @ObservedObject private var prefs = UserPreferencesManager.shared

    @State private var deals: [StoreShowcaseProduct] = []
    @State private var totalMatching: Int = 0
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var hasReachedEnd = false
    @State private var loadError: String? = nil
    @State private var activeLoadTask: Task<Void, Never>? = nil
    @State private var scrollToTopToken: UUID? = nil

    private let pageSize: Int = 40
    private let maxFeedItems: Int = 240

    init(embedded: Bool = false, isActiveTab: Bool = true, onSelectPerTe: (() -> Void)? = nil) {
        self.embedded = embedded
        self.isActiveTab = isActiveTab
        self.onSelectPerTe = onSelectPerTe

        let p = UserPreferencesManager.shared.preferences
        let followed = FollowedStoresManager.shared.followedStores.map(\.store_id)
        let hidden = Array(FollowedStoresManager.shared.hiddenStoreIds)
        let key = APIService.shared.personalizedDealsCacheKey(
            shoeSize: p.preferredShoeSize,
            apparelSize: p.preferredApparelSize,
            sports: p.selectedSports,
            brands: p.favoriteBrands,
            followedStores: followed,
            hiddenStores: hidden,
            gender: p.preferredGender
        )
        if let initial = APIService.shared.cachedPersonalizedDeals(for: key) {
            self._deals = State(initialValue: initial.deals)
            self._totalMatching = State(initialValue: initial.total)
        }
    }

    // MARK: - Derived Data

    private var currentCacheKey: String {
        let p = prefs.preferences
        return api.personalizedDealsCacheKey(
            shoeSize: p.preferredShoeSize,
            apparelSize: p.preferredApparelSize,
            sports: p.selectedSports,
            brands: p.favoriteBrands,
            followedStores: followedManager.followedStores.map(\.store_id),
            hiddenStores: Array(followedManager.hiddenStoreIds),
            gender: p.preferredGender
        )
    }

    private var personalizationSignature: String {
        currentCacheKey
    }

    private var displayedDeals: [StoreShowcaseProduct] {
        deals.filter { prod in
            guard let sid = prod.store_id, !sid.isEmpty else { return true }
            return !followedManager.isStoreHidden(storeId: sid)
        }
    }

    private var headerSubtitle: String {
        let p = prefs.preferences
        var parts: [String] = []
        if !p.selectedSports.isEmpty {
            parts.append(p.selectedSports.prefix(2).joined(separator: ", "))
        }
        if !p.favoriteBrands.isEmpty {
            parts.append(p.favoriteBrands.prefix(2).joined(separator: ", "))
        }
        let shoe = p.preferredShoeSize.trimmingCharacters(in: .whitespacesAndNewlines)
        let apparel = p.preferredApparelSize.trimmingCharacters(in: .whitespacesAndNewlines)
        if !shoe.isEmpty {
            parts.append("Tg. \(shoe)")
        } else if !apparel.isEmpty {
            parts.append("Tg. \(apparel)")
        }
        if parts.isEmpty, !followedManager.followedStores.isEmpty {
            let names = followedManager.followedStores.prefix(2).map(\.store_name)
            return "Dai tuoi store e partner · \(names.joined(separator: ", "))"
        }
        if parts.isEmpty {
            return "I migliori ribassi dai negozi partner"
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Body

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                headerSection
                    .padding(.top, 6)

                Group {
                    if isLoading && displayedDeals.isEmpty {
                        ShopDealsSkeletonView(showStoreHeaders: false)
                            .shopFadeScaleTransition()
                    } else if let err = loadError, displayedDeals.isEmpty {
                        errorStateView(message: err)
                            .shopFadeScaleTransition()
                    } else if displayedDeals.isEmpty {
                        emptyStateView
                            .shopFadeScaleTransition()
                    } else {
                        dealsGridSection
                            .shopFadeScaleTransition()
                    }
                }

                Color.clear.frame(height: ShopLayout.bottomDockClearance)
            }
            .shopScrollToTopAnchor(triggerToken: scrollToTopToken, isActive: isActiveTab)
        }
        .refreshable {
            await loadInitialDeals(forceRefresh: true)
        }
        .onReceive(TabCoordinator.shared.scrollToTopPublisher) { event in
            guard event.tab == 0, isActiveTab else { return }
            scrollToTopToken = event.token
        }
        .task {
            let key = currentCacheKey
            if deals.isEmpty || !api.isPersonalizedDealsCacheFresh(for: key) {
                await loadInitialDeals(forceRefresh: !deals.isEmpty)
            }
        }
        .onChange(of: personalizationSignature) { _, _ in
            activeLoadTask?.cancel()
            activeLoadTask = Task {
                await loadInitialDeals(forceRefresh: false)
            }
        }
        .onDisappear {
            activeLoadTask?.cancel()
        }
    }

    // MARK: - Minimal Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Offerte per te")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundColor(.shopDark)

            Text(headerSubtitle)
                .font(.system(size: 13, weight: .regular))
                .foregroundColor(.shopTextMuted)
                .lineLimit(1)
        }
        .padding(.horizontal, ShopLayout.screenPadding)
    }

    // MARK: - Personalized Deals Grid

    private var dealsGridSection: some View {
        let items = displayedDeals
        let total = max(totalMatching, items.count)
        let hasMore = !hasReachedEnd && deals.count < total && deals.count < maxFeedItems
        let triggerIndex = max(0, items.count - 6)

        return VStack(alignment: .leading, spacing: 14) {
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 12),
                    GridItem(.flexible(), spacing: 12)
                ],
                spacing: 16
            ) {
                ForEach(Array(items.enumerated()), id: \.element.id) { idx, prod in
                    let matched = prod.toMatchedProduct(
                        storeId: prod.store_id ?? "",
                        storeName: prod.store_name ?? "Store Partner"
                    )
                    ShopDealGridCard(
                        product: prod,
                        matchedProduct: matched,
                        showStorePill: true,
                        imageBackground: .white
                    )
                    .onAppear {
                        if hasMore && !isLoadingMore && idx >= triggerIndex {
                            loadMoreDeals()
                        }
                    }
                }
            }
            .padding(.horizontal, ShopLayout.screenPadding)

            if hasMore || isLoadingMore {
                HStack {
                    Spacer()
                    ProgressView()
                        .tint(.shopTextMuted)
                        .padding(.vertical, 12)
                    Spacer()
                }
                .onAppear {
                    if hasMore && !isLoadingMore {
                        loadMoreDeals()
                    }
                }
            }
        }
    }

    // MARK: - Error & Empty States

    private func errorStateView(message: String) -> some View {
        FitMatchEmptyStateView(
            icon: "wifi.exclamationmark",
            accentColor: .shopRed,
            title: "Impossibile caricare le offerte",
            subtitle: message,
            primaryTitle: "Riprova",
            primaryIcon: "arrow.clockwise",
            onPrimaryTap: {
                Task {
                    await loadInitialDeals(forceRefresh: true)
                }
            }
        )
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var emptyStateView: some View {
        FitMatchEmptyStateView(
            icon: "tag",
            title: "Nessuna offerta disponibile",
            subtitle: "Al momento non abbiamo nuovi ribassi dai negozi partner.",
            primaryTitle: "Ricarica",
            primaryIcon: "arrow.clockwise",
            onPrimaryTap: {
                Task {
                    await loadInitialDeals(forceRefresh: true)
                }
            }
        )
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Data Loading

    private func loadInitialDeals(forceRefresh: Bool) async {
        let p = prefs.preferences
        let followed = followedManager.followedStores.map(\.store_id)
        let hidden = Array(followedManager.hiddenStoreIds)
        let targetSignature = currentCacheKey

        if !forceRefresh, let cached = api.cachedPersonalizedDeals(for: targetSignature), !cached.deals.isEmpty {
            await MainActor.run {
                self.loadError = nil
                self.deals = cached.deals
                self.totalMatching = cached.total
                self.hasReachedEnd = cached.deals.count < pageSize
            }
            if api.isPersonalizedDealsCacheFresh(for: targetSignature) {
                return
            }
        }

        await MainActor.run {
            self.isLoading = true
            self.loadError = nil
        }
        defer {
            Task { @MainActor in
                self.isLoading = false
            }
        }

        do {
            let result = try await api.getPersonalizedDealsFeed(
                shoeSize: p.preferredShoeSize,
                apparelSize: p.preferredApparelSize,
                sports: p.selectedSports,
                brands: p.favoriteBrands,
                followedStores: followed,
                hiddenStores: hidden,
                gender: p.preferredGender,
                limit: pageSize,
                offset: 0,
                forceRefresh: forceRefresh
            )
            if Task.isCancelled { return }
            let prefetchUrls = result.deals.prefix(16).compactMap { URL(string: $0.image_url ?? "") }
            ImageCacheManager.shared.prefetch(urls: prefetchUrls)

            await MainActor.run {
                guard self.currentCacheKey == targetSignature else { return }
                self.loadError = nil
                self.hasReachedEnd = result.deals.count < pageSize
                withAnimation(ShopMotion.gridReflow) {
                    self.deals = result.deals
                    self.totalMatching = result.totalMatching
                }
            }
        } catch is CancellationError {
            // Ignored when preferences update mid-flight
        } catch {
            print("DealsView loadInitialDeals error: \(error)")
            await MainActor.run {
                guard self.currentCacheKey == targetSignature else { return }
                // Never clobber already-loaded deals if a background refresh fails
                if self.deals.isEmpty {
                    self.loadError = "Verifica la connessione di rete e riprova."
                }
            }
        }
    }

    private func loadMoreDeals() {
        guard !isLoadingMore, !hasReachedEnd, deals.count < maxFeedItems else { return }
        isLoadingMore = true
        let nextOffset = deals.count
        let p = prefs.preferences
        let followed = followedManager.followedStores.map(\.store_id)
        let hidden = Array(followedManager.hiddenStoreIds)
        let targetSignature = currentCacheKey

        Task {
            defer {
                Task { @MainActor in
                    self.isLoadingMore = false
                }
            }
            do {
                let res = try await api.getPersonalizedDealsFeed(
                    shoeSize: p.preferredShoeSize,
                    apparelSize: p.preferredApparelSize,
                    sports: p.selectedSports,
                    brands: p.favoriteBrands,
                    followedStores: followed,
                    hiddenStores: hidden,
                    gender: p.preferredGender,
                    limit: pageSize,
                    offset: nextOffset,
                    forceRefresh: true
                )
                let newUrls = res.deals.prefix(16).compactMap { URL(string: $0.image_url ?? "") }
                ImageCacheManager.shared.prefetch(urls: newUrls)

                await MainActor.run {
                    guard self.currentCacheKey == targetSignature else { return }
                    var seenIds = Set(self.deals.map(\.id))
                    let uniqueNew = res.deals.filter { seenIds.insert($0.id).inserted }
                    if uniqueNew.isEmpty || res.deals.count < pageSize {
                        self.hasReachedEnd = true
                    }
                    if !uniqueNew.isEmpty {
                        self.deals.append(contentsOf: uniqueNew)
                    }
                    self.totalMatching = max(self.totalMatching, res.totalMatching)
                }
            } catch {
                print("DealsView loadMoreDeals error: \(error)")
            }
        }
    }
}

// MARK: - Minimal Product Grid Card (Cohesive with HomeView & StoreDetailView)

struct ShopDealGridCard: View {
    let product: StoreShowcaseProduct
    let matchedProduct: MatchedProduct
    var showStorePill: Bool = false
    var imageBackground: Color = .white
    var highlightedSize: String? = nil

    @ObservedObject private var prefs = UserPreferencesManager.shared
    @Environment(\.shopZoomNamespace) private var zoomNamespace

    private var cardBadge: ShopProductCardBadge? {
        if let disc = product.discountBadge {
            return .discount(disc)
        }
        if product.isVerifiedAllTimeLow {
            return .allTimeLow
        }
        return nil
    }

    private var matchedPreferredSize: String? {
        if let active = highlightedSize?.trimmingCharacters(in: .whitespacesAndNewlines),
           !active.isEmpty,
           prefs.isSizeAvailable(active, in: product.available_sizes) {
            return active
        }
        let shoePref = prefs.preferences.preferredShoeSize.trimmingCharacters(in: .whitespacesAndNewlines)
        if !shoePref.isEmpty && prefs.isSizeAvailable(shoePref, in: product.available_sizes) {
            return shoePref
        }
        let appPref = prefs.preferences.preferredApparelSize.trimmingCharacters(in: .whitespacesAndNewlines)
        if !appPref.isEmpty && prefs.isSizeAvailable(appPref, in: product.available_sizes) {
            return appPref
        }
        return nil
    }

    private var subtitleText: String? {
        let brand = product.effectiveBrand.trimmingCharacters(in: .whitespacesAndNewlines)
        if let stores = product.multi_store_count, stores > 1 {
            return brand.isEmpty ? "\(stores) negozi" : "\(brand) · \(stores) negozi"
        }
        if showStorePill, let store = product.store_name?.trimmingCharacters(in: .whitespacesAndNewlines), !store.isEmpty {
            if !brand.isEmpty && brand.caseInsensitiveCompare(store) != .orderedSame {
                return "\(brand) · \(store)"
            }
            return store
        }
        if !brand.isEmpty { return brand }
        return product.store_name
    }

    var body: some View {
        let zoomId = "deals_\(showStorePill ? "top" : "store")_\(product.id)"

        return NavigationLink(destination:
            ShopLazyView(ProductDetailView(product: matchedProduct))
                .shopZoomNavigationTransition(sourceID: zoomId, in: zoomNamespace)
        ) {
            ShopProductCardShell(
                imageUrl: product.image_url,
                maxPixelSize: 520,
                imageHeight: 168,
                surface: imageBackground,
                badge: cardBadge,
                subtitle: subtitleText,
                title: product.titleWithoutLeadingBrand,
                titleLines: 2,
                currentPrice: product.current_price,
                originalPrice: product.original_price,
                zoomId: zoomId,
                zoomNamespace: zoomNamespace,
                trailingImageAction: {
                    ShopWishlistHeartButton(product: matchedProduct, style: .whiteRing)
                },
                footer: {
                    Group {
                        if let matchedSize = matchedPreferredSize {
                            Text("✓ Tg. \(matchedSize)")
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .foregroundColor(.shopPurple)
                                .lineLimit(1)
                        } else if product.effectiveFreeShipping {
                            Text("Sped. gratis")
                                .font(.system(size: 11, weight: .medium, design: .rounded))
                                .foregroundColor(.shopGreen)
                                .lineLimit(1)
                        } else {
                            Color.clear
                        }
                    }
                    .frame(height: 15, alignment: .leading)
                }
            )
        }
        .buttonStyle(ShopCardPressStyle.card)
        .contextMenu {
            let isSaved = WishlistManager.shared.isFavorite(matchedProduct.canonical_name)
            Button(action: {
                WishlistManager.shared.toggleFavorite(product: matchedProduct)
            }) {
                Label(
                    isSaved ? "Rimuovi dai preferiti" : "Salva nei preferiti",
                    systemImage: isSaved ? "heart.slash" : "heart.fill"
                )
            }

            if !product.product_url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button(action: {
                    let outboundUrl = APIService.shared.outboundRedirectURL(
                        targetUrl: product.product_url,
                        storeId: product.store_id,
                        offerId: product.id,
                        source: "deals_context_menu"
                    )
                    UIApplication.shared.open(outboundUrl)
                }) {
                    Label("Apri offerta sullo store", systemImage: "arrow.up.right.square")
                }
            }
        }
    }
}
