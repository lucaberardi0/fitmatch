import SwiftUI
import Charts

// MARK: - Store Rating & Review Statistics Helper

struct StoreRatingHelper {
    private static let italianCountFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "it_IT")
        return f
    }()

    static func rating(for storeName: String, storeId: String? = nil) -> String {
        if let item = DynamicCatalogRegistry.shared.storeItem(for: storeId ?? storeName)
            ?? DynamicCatalogRegistry.shared.storeItem(for: storeName),
           let r = item.rating, r > 0 {
            return String(format: "%.1f", r).replacingOccurrences(of: ".", with: ",")
        }
        let s = storeName.lowercased()
        if s.contains("top4") { return "4,8" }
        if s.contains("mister tennis") || s.contains("mistertennis") { return "4,9" }
        if s.contains("mister") { return "4,9" }
        if s.contains("cisalfa") { return "2,6" }
        if s.contains("maxi") { return "3,9" }
        if s.contains("nencini") { return "4,8" }
        if s.contains("running") || s.contains("warehouse") { return "3,5" }
        if s.contains("deporvillage") { return "4,5" }
        if s.contains("alltricks") { return "4,2" }
        if s.contains("decathlon") { return "1,5" }
        if s.contains("sportler") { return "3,6" }
        if s.contains("df sport") || s.contains("sportspecialist") { return "4,6" }
        if s.contains("tradeinn") { return "3,3" }
        if s.contains("sportit") { return "4,8" }
        if s.contains("tennis") { return "4,1" }
        if s.contains("basketball") { return "4,9" }
        if s.contains("nonsolosport") { return "4,5" }
        if s.contains("intersport") { return "4,3" }
        if s.contains("bshopzone") { return "4,5" }
        if s.contains("oliun") { return "4,6" }
        if s.contains("athletic") { return "4,8" }
        if s.contains("anima sportiva") || s.contains("animasportiva") { return "4,9" }
        if s.contains("pennente") { return "4,7" }
        if s.contains("space23") { return "4,7" }
        if s.contains("pro-m") || s.contains("promstore") { return "4,6" }
        if s.contains("padelproshop") { return "4,6" }
        if s.contains("nike") { return "1,5" }
        if s.contains("adidas") { return "1,5" }
        if s.contains("puma") { return "1,5" }
        return "4,5"
    }

    static func reviewCount(for storeName: String, storeId: String? = nil) -> String {
        if let item = DynamicCatalogRegistry.shared.storeItem(for: storeId ?? storeName)
            ?? DynamicCatalogRegistry.shared.storeItem(for: storeName) {
            if let formatted = item.formatted_review_count, !formatted.isEmpty {
                return formatted
            }
            if let count = item.review_count, count > 0 {
                return italianCountFormatter.string(from: NSNumber(value: count)) ?? "\(count)"
            }
        }
        let s = storeName.lowercased()
        if s.contains("top4") { return "7,9K" }
        if s.contains("mister tennis") || s.contains("mistertennis") { return "25K" }
        if s.contains("mister") { return "37,3K" }
        if s.contains("oliun") { return "4,2K" }
        if s.contains("athletic") { return "850" }
        if s.contains("anima sportiva") || s.contains("animasportiva") { return "12K" }
        if s.contains("pennente") { return "620" }
        if s.contains("space23") { return "5,4K" }
        if s.contains("pro-m") || s.contains("promstore") { return "1,5K" }
        if s.contains("padelproshop") { return "8,5K" }
        if s.contains("cisalfa") { return "1,9K" }
        if s.contains("maxi") { return "1,5K" }
        if s.contains("nencini") { return "170K" }
        if s.contains("running") || s.contains("warehouse") { return "32" }
        if s.contains("deporvillage") { return "486K" }
        if s.contains("alltricks") { return "1,3K" }
        if s.contains("decathlon") { return "2,7K" }
        if s.contains("nike") { return "13,2K" }
        if s.contains("adidas") { return "603" }
        if s.contains("puma") { return "3,2K" }
        return "1,2K"
    }

    struct TrustDisplay {
        let isOfficial: Bool
        let badgeText: String
        let ratingText: String?
        let reviewsText: String?
    }

    /// Presents official brand stores / major trusted chains cleanly without misleading skewed Trustpilot scores (< 3.0).
    static func trustDisplay(for storeName: String, storeId: String? = nil) -> TrustDisplay {
        let low = "\(storeId ?? "") \(storeName)".lowercased()
        let officialMonoBrands = ["nike", "adidas", "puma"]
        if officialMonoBrands.contains(where: { low.contains($0) }) {
            return TrustDisplay(isOfficial: true, badgeText: "Sito Ufficiale", ratingText: nil, reviewsText: nil)
        }

        let item = DynamicCatalogRegistry.shared.storeItem(for: storeId ?? storeName)
            ?? DynamicCatalogRegistry.shared.storeItem(for: storeName)
        let numericRating: Double = {
            if let r = item?.rating, r > 0 { return r }
            let fallbackStr = rating(for: storeName, storeId: storeId).replacingOccurrences(of: ",", with: ".")
            return Double(fallbackStr) ?? 4.5
        }()

        let majorRetailers = ["decathlon", "cisalfa"]
        if numericRating < 3.0 || majorRetailers.contains(where: { low.contains($0) }) {
            return TrustDisplay(isOfficial: true, badgeText: "Rivenditore Ufficiale", ratingText: nil, reviewsText: nil)
        }

        return TrustDisplay(
            isOfficial: false,
            badgeText: "Store Partner Verificato",
            ratingText: rating(for: storeName, storeId: storeId),
            reviewsText: reviewCount(for: storeName, storeId: storeId)
        )
    }
}

private struct TitlePassedKey: PreferenceKey {
    static var defaultValue: Bool = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

// MARK: - Precomputed Derived State for Zero-Lag Rendering

private struct ProductDetailVariantOption: Identifiable {
    let id: String
    let label: String?
    let previewImage: String?
    let bestOfferIndex: Int
    let minPrice: Double
    let offerIndices: [Int]
    let hasKnownSizes: Bool
    let availableSizeCount: Int
    let hasSelectedSize: Bool
}

private struct ProductDetailSizeAlternative: Identifiable {
    var id: String { option.id }
    let option: ProductDetailVariantOption
    let offerIndex: Int
    let price: Double
}

private struct ProductDetailSizeOption: Identifiable {
    var id: String { size }
    let size: String
    let isAvailableInActiveVariant: Bool
    let bestOfferIndexInActiveVariant: Int?
    let bestPriceInActiveVariant: Double?
    let storeCountInActiveVariant: Int
    let alternativeVariantOptions: [ProductDetailSizeAlternative]
    let isPreferred: Bool
}

private enum LiveVerifyBadgeState: Equatable {
    case idle
    case checking
    case verifiedNow
    case updatedLive
    case soldOut
}

private struct ProductDetailCheaperOffer: Equatable {
    let index: Int
    let offer: Offer
    let savings: Double
}

private struct ProductDetailDerivedState {
    let cleanTitle: String
    let displayedImages: [String]
    let currentOffer: Offer?
    let distinctStoreCount: Int
    let allSizes: [String]
    let availableVariantOptions: [ProductDetailVariantOption]
    let hasMultipleDistinctOfferImages: Bool
    let activeVariantOption: ProductDetailVariantOption?
    let sameVariantOfferIndices: Set<Int>
    let sizeOptions: [ProductDetailSizeOption]
    let activeVariantHasKnownSizes: Bool
    let availableSizeCountInActiveVariant: Int
    let pricesVaryBySizeInActiveVariant: Bool
    let colorwaysWithSelectedSizeCount: Int
    let activeVariantSizes: [String]
    let sortedOffers: [(index: Int, offer: Offer, hasSize: Bool)]
    let bestMarketOffer: Offer?
    let isCurrentOfferBestOverall: Bool
    let cheaperSameVariantOffer: ProductDetailCheaperOffer?
    let cheaperOtherVariantOffer: ProductDetailCheaperOffer?
    let isCurrentOfferBestForVariant: Bool
    let hasVerifiedPriceHistoryChart: Bool
    let wishlistProductSnapshot: MatchedProduct

    static func build(
        product: MatchedProduct,
        selectedOfferIndex: Int,
        selectedSize: String?,
        userPreferredSize: String?,
        priceHistory: PriceHistoryResponse?
    ) -> ProductDetailDerivedState {
        let cleanTitle = product.cleanTitle

        // Precompute normalized and raw sizes once per offer to avoid O(sizes * offers) re-parsing on MainActor
        let offerNormalizedSizes: [[String]] = product.offers.map { $0.normalizedSizes() }
        let offerRawSizes: [[String]] = product.offers.map { $0.available_sizes ?? [] }
        let offerHasKnownSizes: [Bool] = offerRawSizes.map { !$0.isEmpty }
        func offerHasSize(_ idx: Int, _ target: String?) -> Bool {
            guard let target, !target.isEmpty else { return true }
            guard offerRawSizes.indices.contains(idx) else { return false }
            return Offer.matchesSize(target, in: offerNormalizedSizes[idx], rawSizes: offerRawSizes[idx])
        }
        func offerSizeMatchStatus(_ idx: Int, _ target: String?) -> SizeMatchStatus {
            guard let target, !target.isEmpty else { return .available }
            guard offerHasKnownSizes.indices.contains(idx), offerHasKnownSizes[idx] else { return .unknown }
            return offerHasSize(idx, target) ? .available : .unavailable
        }

        let currentOffer: Offer? = {
            if product.offers.indices.contains(selectedOfferIndex) {
                return product.offers[selectedOfferIndex]
            }
            if let sz = selectedSize, let bestForSize = product.bestOffer(for: sz) {
                return bestForSize
            }
            return product.bestOffer
        }()

        let displayedImages: [String] = {
            if let offer = currentOffer {
                let offerImgs = offer.allImages
                if !offerImgs.isEmpty {
                    return offerImgs
                }
            }
            if let primary = product.image_url?.trimmingCharacters(in: .whitespacesAndNewlines), !primary.isEmpty {
                return [primary]
            }
            return product.allImages
        }()

        let wishlistProductSnapshot: MatchedProduct = {
            guard let active = currentOffer else { return product }
            let activeImg = active.allImages.first ?? product.image_url
            var reorderedOffers = product.offers
            if let idx = reorderedOffers.firstIndex(where: { $0.id == active.id }), idx != 0 {
                let chosen = reorderedOffers.remove(at: idx)
                reorderedOffers.insert(chosen, at: 0)
            }
            return MatchedProduct(
                id_val: product.id_val,
                canonical_name: product.canonical_name,
                brand: product.brand,
                category: product.category,
                image_url: activeImg,
                gallery_images: active.allImages.isEmpty ? product.gallery_images : active.allImages,
                gender: product.gender,
                offers: reorderedOffers,
                best_price: active.price,
                highest_price: product.highest_price,
                cross_store_savings: product.cross_store_savings
            )
        }()

        let distinctStoreCount = max(1, Set(product.offers.map { $0.store_id.lowercased() }).count)

        let allSizes: [String] = {
            var set = Set<String>()
            for norm in offerNormalizedSizes {
                for s in norm where !s.isEmpty {
                    set.insert(s)
                }
            }
            if !set.isEmpty {
                let apparelOrder: [String: Int] = [
                    "XXXS": 1, "XXS": 2, "2XS": 2, "XS": 3, "XS/S": 4,
                    "S": 5, "S/M": 6, "M": 7, "M/L": 8,
                    "L": 9, "L/XL": 10, "XL": 11, "XXL": 12, "2XL": 12,
                    "XXXL": 13, "3XL": 13, "4XL": 14, "OS": 99, "ONE SIZE": 99, "UNICA": 99
                ]
                return set.sorted { s1, s2 in
                    if let d1 = Double(s1), let d2 = Double(s2) {
                        return d1 < d2
                    }
                    let r1 = apparelOrder[s1.uppercased()]
                    let r2 = apparelOrder[s2.uppercased()]
                    if let r1, let r2 { return r1 < r2 }
                    if r1 != nil { return true }
                    if r2 != nil { return false }
                    return s1.localizedStandardCompare(s2) == .orderedAscending
                }
            }
            if let offerSizes = currentOffer?.available_sizes, !offerSizes.isEmpty {
                return currentOffer?.normalizedSizes() ?? offerSizes
            }
            return []
        }()

        let distinctOfferImages = Set(
            product.offers.compactMap { $0.image_url?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
        let hasMultipleDistinctOfferImages = distinctOfferImages.count > 1

        let availableVariantOptions: [ProductDetailVariantOption] = {
            let hasAnyTextVariant = product.offers.contains {
                ($0.displayVariant?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            }
            guard hasAnyTextVariant || hasMultipleDistinctOfferImages else { return [] }

            var order: [String] = []
            var grouped: [String: (label: String?, previewImage: String?, indices: [Int])] = [:]

            for (idx, off) in product.offers.enumerated() {
                let textVar = off.displayVariant?.trimmingCharacters(in: .whitespacesAndNewlines)
                let imgKey = off.image_url?.trimmingCharacters(in: .whitespacesAndNewlines)

                let groupKey: String
                let label: String?
                if let v = textVar, !v.isEmpty {
                    groupKey = "v:\(v.lowercased())"
                    label = v
                } else if let img = imgKey, !img.isEmpty {
                    groupKey = "img:\(img)"
                    label = nil
                } else {
                    groupKey = "offer:\(idx)"
                    label = nil
                }

                if grouped[groupKey] == nil {
                    order.append(groupKey)
                    grouped[groupKey] = (label: label, previewImage: imgKey, indices: [idx])
                } else {
                    grouped[groupKey]?.indices.append(idx)
                    if grouped[groupKey]?.previewImage == nil, let img = imgKey, !img.isEmpty {
                        grouped[groupKey]?.previewImage = img
                    }
                }
            }

            let options: [ProductDetailVariantOption] = order.compactMap { key in
                guard let entry = grouped[key] else { return nil }
                let bestIdx: Int = {
                    if let sz = selectedSize {
                        let matchingSize = entry.indices.filter { offerHasSize($0, sz) }
                        if let cheapestWithSize = matchingSize.min(by: { product.offers[$0].calculatedTotalPrice < product.offers[$1].calculatedTotalPrice }) {
                            return cheapestWithSize
                        }
                    }
                    return entry.indices.min(by: { product.offers[$0].calculatedTotalPrice < product.offers[$1].calculatedTotalPrice }) ?? entry.indices[0]
                }()
                let previewImg = product.offers[bestIdx].image_url
                    ?? entry.previewImage
                    ?? entry.indices.compactMap({ product.offers[$0].image_url }).first
                let minP = entry.indices.map { product.offers[$0].price }.min() ?? product.offers[bestIdx].price
                let hasKnown = entry.indices.contains { offerHasKnownSizes[$0] }
                let distinctSizes = Set(entry.indices.flatMap { offerNormalizedSizes[$0] })
                let hasSelSize: Bool = {
                    guard let sz = selectedSize, !sz.isEmpty else { return true }
                    if !hasKnown { return true }
                    return entry.indices.contains { offerHasSize($0, sz) }
                }()

                return ProductDetailVariantOption(
                    id: key,
                    label: entry.label,
                    previewImage: previewImg,
                    bestOfferIndex: bestIdx,
                    minPrice: minP,
                    offerIndices: entry.indices,
                    hasKnownSizes: hasKnown,
                    availableSizeCount: distinctSizes.count,
                    hasSelectedSize: hasSelSize
                )
            }

            return options.count > 1 ? options : []
        }()

        let sortedOffers: [(index: Int, offer: Offer, hasSize: Bool)] = {
            var list: [(index: Int, offer: Offer, hasSize: Bool)] = []
            list.reserveCapacity(product.offers.count)
            for (idx, off) in product.offers.enumerated() {
                let has = offerHasSize(idx, selectedSize)
                list.append((index: idx, offer: off, hasSize: has))
            }
            if selectedSize != nil {
                return list.sorted {
                    let s0 = offerSizeMatchStatus($0.index, selectedSize)
                    let s1 = offerSizeMatchStatus($1.index, selectedSize)
                    if s0 != s1 {
                        return s0 > s1
                    }
                    if abs($0.offer.calculatedTotalPrice - $1.offer.calculatedTotalPrice) > 0.01 {
                        return $0.offer.calculatedTotalPrice < $1.offer.calculatedTotalPrice
                    }
                    return $0.offer.price < $1.offer.price
                }
            }
            return list.sorted {
                if abs($0.offer.calculatedTotalPrice - $1.offer.calculatedTotalPrice) > 0.01 {
                    return $0.offer.calculatedTotalPrice < $1.offer.calculatedTotalPrice
                }
                return $0.offer.price < $1.offer.price
            }
        }()

        let bestMarketOffer: Offer? = {
            if selectedSize != nil {
                if let firstWithSize = sortedOffers.first(where: { $0.hasSize })?.offer {
                    return firstWithSize
                }
            }
            return sortedOffers.first?.offer
        }()

        let resolvedSelectedIndex: Int = {
            if product.offers.indices.contains(selectedOfferIndex) {
                return selectedOfferIndex
            }
            if let cur = currentOffer, let idx = product.offers.firstIndex(where: { $0.id == cur.id }) {
                return idx
            }
            return 0
        }()

        let activeVariantOption: ProductDetailVariantOption? = {
            if let exact = availableVariantOptions.first(where: { $0.offerIndices.contains(resolvedSelectedIndex) }) {
                return exact
            }
            if let curVar = currentOffer?.displayVariant?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !curVar.isEmpty {
                return availableVariantOptions.first(where: { $0.label?.lowercased() == curVar })
            }
            return nil
        }()

        let sameVariantOfferIndices: Set<Int> = {
            if let opt = activeVariantOption {
                return Set(opt.offerIndices)
            }
            if hasMultipleDistinctOfferImages,
               let curImg = currentOffer?.image_url?.trimmingCharacters(in: .whitespacesAndNewlines),
               !curImg.isEmpty {
                var matched = Set<Int>()
                for (idx, off) in product.offers.enumerated() {
                    if off.image_url?.trimmingCharacters(in: .whitespacesAndNewlines) == curImg {
                        matched.insert(idx)
                    }
                }
                if !matched.isEmpty { return matched }
            }
            return Set(product.offers.indices)
        }()

        let activeVariantHasKnownSizes = sameVariantOfferIndices.contains { offerHasKnownSizes[$0] }

        let sizeOptions: [ProductDetailSizeOption] = allSizes.map { sz in
            let activeMatching = sameVariantOfferIndices.filter { offerHasSize($0, sz) }
            let bestActiveIdx = activeMatching.min(by: {
                product.offers[$0].calculatedTotalPrice < product.offers[$1].calculatedTotalPrice
            })
            let bestActivePrice = bestActiveIdx.map { product.offers[$0].price }
            let storeCount = Set(activeMatching.map { product.offers[$0].store_id.lowercased() }).count

            var alternatives: [ProductDetailSizeAlternative] = []
            for opt in availableVariantOptions where opt.id != activeVariantOption?.id {
                let matching = opt.offerIndices.filter { offerHasSize($0, sz) }
                if let bestAltIdx = matching.min(by: {
                    product.offers[$0].calculatedTotalPrice < product.offers[$1].calculatedTotalPrice
                }) {
                    alternatives.append(
                        ProductDetailSizeAlternative(
                            option: opt,
                            offerIndex: bestAltIdx,
                            price: product.offers[bestAltIdx].price
                        )
                    )
                }
            }
            alternatives.sort {
                product.offers[$0.offerIndex].calculatedTotalPrice < product.offers[$1.offerIndex].calculatedTotalPrice
            }

            return ProductDetailSizeOption(
                size: sz,
                isAvailableInActiveVariant: !activeMatching.isEmpty,
                bestOfferIndexInActiveVariant: bestActiveIdx,
                bestPriceInActiveVariant: bestActivePrice,
                storeCountInActiveVariant: storeCount,
                alternativeVariantOptions: alternatives,
                isPreferred: userPreferredSize == sz
            )
        }

        let availableSizeCountInActiveVariant = sizeOptions.filter(\.isAvailableInActiveVariant).count

        let pricesVaryBySizeInActiveVariant: Bool = {
            let prices = sizeOptions.compactMap { $0.isAvailableInActiveVariant ? $0.bestPriceInActiveVariant : nil }
            guard let minP = prices.min(), let maxP = prices.max() else { return false }
            return (maxP - minP) >= 1.0
        }()

        let colorwaysWithSelectedSizeCount = availableVariantOptions.filter(\.hasSelectedSize).count

        let activeVariantSizes: [String] = {
            if activeVariantHasKnownSizes {
                return sizeOptions.filter(\.isAvailableInActiveVariant).map(\.size)
            }
            return allSizes
        }()

        let isCurrentOfferBestOverall: Bool = {
            guard let cur = currentOffer, let best = bestMarketOffer else { return true }
            return cur.id == best.id || (cur.calculatedTotalPrice - best.calculatedTotalPrice) <= 0.50
        }()

        let cheaperSameVariantOffer: ProductDetailCheaperOffer? = {
            guard let cur = currentOffer else { return nil }
            let sameCandidates = sortedOffers.filter {
                sameVariantOfferIndices.contains($0.index) && $0.offer.id != cur.id
            }
            let sizeFiltered: [(index: Int, offer: Offer, hasSize: Bool)]
            if selectedSize != nil {
                let matching = sameCandidates.filter { $0.hasSize }
                sizeFiltered = matching.isEmpty ? sameCandidates : matching
            } else {
                sizeFiltered = sameCandidates
            }
            guard let bestSame = sizeFiltered.first else { return nil }
            let diff = cur.calculatedTotalPrice - bestSame.offer.calculatedTotalPrice
            guard diff > 0.50 else { return nil }
            return ProductDetailCheaperOffer(index: bestSame.index, offer: bestSame.offer, savings: diff)
        }()

        let cheaperOtherVariantOffer: ProductDetailCheaperOffer? = {
            guard let cur = currentOffer, sameVariantOfferIndices.count < product.offers.count else { return nil }
            let otherCandidates = sortedOffers.filter {
                !sameVariantOfferIndices.contains($0.index) && $0.offer.id != cur.id
            }
            let sizeFiltered: [(index: Int, offer: Offer, hasSize: Bool)]
            if selectedSize != nil {
                let matching = otherCandidates.filter { $0.hasSize }
                sizeFiltered = matching.isEmpty ? otherCandidates : matching
            } else {
                sizeFiltered = otherCandidates
            }
            guard let bestOther = sizeFiltered.first else { return nil }
            let referenceTotal = cheaperSameVariantOffer?.offer.calculatedTotalPrice ?? cur.calculatedTotalPrice
            guard referenceTotal - bestOther.offer.calculatedTotalPrice > 0.50 else { return nil }
            let savingsFromCurrent = cur.calculatedTotalPrice - bestOther.offer.calculatedTotalPrice
            guard savingsFromCurrent > 0.50 else { return nil }
            return ProductDetailCheaperOffer(index: bestOther.index, offer: bestOther.offer, savings: savingsFromCurrent)
        }()

        let isCurrentOfferBestForVariant: Bool = {
            cheaperSameVariantOffer == nil
                && (availableVariantOptions.count > 1 || hasMultipleDistinctOfferImages)
                && cheaperOtherVariantOffer != nil
        }()

        let hasVerifiedPriceHistoryChart: Bool = {
            guard let h = priceHistory else { return false }
            var days = Set<String>()
            for pt in h.history_points {
                days.insert(FastDateFormatters.utcDayKey(for: pt.parsedDate))
                if days.count >= 2 { return true }
            }
            return false
        }()

        return ProductDetailDerivedState(
            cleanTitle: cleanTitle,
            displayedImages: displayedImages,
            currentOffer: currentOffer,
            distinctStoreCount: distinctStoreCount,
            allSizes: allSizes,
            availableVariantOptions: availableVariantOptions,
            hasMultipleDistinctOfferImages: hasMultipleDistinctOfferImages,
            activeVariantOption: activeVariantOption,
            sameVariantOfferIndices: sameVariantOfferIndices,
            sizeOptions: sizeOptions,
            activeVariantHasKnownSizes: activeVariantHasKnownSizes,
            availableSizeCountInActiveVariant: availableSizeCountInActiveVariant,
            pricesVaryBySizeInActiveVariant: pricesVaryBySizeInActiveVariant,
            colorwaysWithSelectedSizeCount: colorwaysWithSelectedSizeCount,
            activeVariantSizes: activeVariantSizes,
            sortedOffers: sortedOffers,
            bestMarketOffer: bestMarketOffer,
            isCurrentOfferBestOverall: isCurrentOfferBestOverall,
            cheaperSameVariantOffer: cheaperSameVariantOffer,
            cheaperOtherVariantOffer: cheaperOtherVariantOffer,
            isCurrentOfferBestForVariant: isCurrentOfferBestForVariant,
            hasVerifiedPriceHistoryChart: hasVerifiedPriceHistoryChart,
            wishlistProductSnapshot: wishlistProductSnapshot
        )
    }
}

// MARK: - Isolated Menu & Heart Leaves (prevents WishlistManager updates from re-rendering ProductDetailView)

private struct ProductDetailHeaderHeartButton: View {
    let product: MatchedProduct
    let selectedSize: String?
    let onToggled: (Bool) -> Void

    @ObservedObject private var wishlist = WishlistManager.shared

    private var isFavorite: Bool {
        wishlist.isFavorite(product.canonical_name)
    }

    var body: some View {
        Button(action: {
            let willFavorite = !isFavorite
            withAnimation(ShopMotion.heartPop) {
                wishlist.toggleFavorite(product: product, selectedSize: selectedSize)
            }
            onToggled(willFavorite)
        }) {
            Image(systemName: isFavorite ? "heart.fill" : "heart")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(isFavorite ? Color(red: 235/255, green: 40/255, blue: 60/255) : .shopDark)
                .scaleEffect(isFavorite ? 1.12 : 1.0)
                .symbolEffect(.bounce, value: isFavorite)
                .frame(width: ShopLayout.navButtonSize, height: ShopLayout.navButtonSize)
                .shopGlassCircle(interactive: true)
        }
        .buttonStyle(ShopCardPressStyle.icon)
        .accessibilityLabel(isFavorite ? "Rimuovi dai preferiti" : "Salva nei preferiti")
    }
}

private struct ProductDetailMoreMenu: View {
    let storeName: String
    let canonicalName: String
    let onVisitStore: () -> Void
    let onPriceAlert: () -> Void
    let onMoveToCollection: () -> Void
    let onShare: () -> Void
    let onReturnPolicy: () -> Void
    let onShippingInfo: () -> Void

    @ObservedObject private var wishlist = WishlistManager.shared

    var body: some View {
        Menu {
            Button(action: onShare) {
                Label("Condividi prodotto", systemImage: "square.and.arrow.up")
            }

            Button(action: onPriceAlert) {
                Label("Avvisami quando il prezzo scende", systemImage: "bell.badge")
            }

            if wishlist.getItem(canonicalName) != nil {
                Button(action: onMoveToCollection) {
                    Label("Organizza in collezione", systemImage: "folder")
                }
            }

            Button(action: onVisitStore) {
                Label("Visita \(storeName)", systemImage: "storefront")
            }

            Button(action: onReturnPolicy) {
                Label("Politica di reso", systemImage: "arrow.uturn.backward")
            }

            Button(action: onShippingInfo) {
                Label("Informativa spedizioni", systemImage: "box.truck")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(.shopDark)
                .frame(width: ShopLayout.navButtonSize, height: ShopLayout.navButtonSize)
                .shopGlassCircle(interactive: true)
        }
        .buttonStyle(ShopCardPressStyle.icon)
    }
}

// MARK: - Main Product Detail View

struct ProductDetailView: View {
    @State private var product: MatchedProduct
    var openedFromSearch: Bool = false
    private let userPreferredSize: String?
    private let initialTappedOffer: Offer?
    private let initialTappedOfferURL: String?
    private let initialTappedStoreId: String?

    @State private var selectedOfferIndex: Int = 0
    @State private var userHasManuallySelectedOffer: Bool = false
    @State private var isHydratingOffers: Bool = false
    @State private var hasHydratedOffers: Bool = false
    @State private var liveVerifyState: LiveVerifyBadgeState = .idle
    @State private var selectedSize: String? = nil
    @State private var selectedVariant: String? = nil
    @State private var selectedImageIndex: Int = 0
    @State private var scrolledImageIndex: Int? = 0
    @State private var showingFullScreenGallery: Bool = false
    @State private var inlineZoomScale: CGFloat = 1.0
    @State private var inlineZoomAnchor: UnitPoint = .center

    // Collapsible Accordion, Size Inquiry & Offer List States
    @State private var isExpandedSizes: Bool = false
    @State private var isExpandedOffers: Bool = false
    @State private var userSelectedOffersFilter: Bool? = nil
    @State private var unavailableSizeInquiry: String? = nil
    @State private var isDescriptionExpanded: Bool = false
    @State private var isDeliveryExpanded: Bool = false
    @State private var showCompactHeaderTitle: Bool = false
    @State private var scrollToTopToken: UUID? = nil

    // Sheets & Navigation
    @State private var showingAlertSheet: Bool = false
    @State private var showingMoveToCollection: Bool = false
    @State private var showingShareSheet: Bool = false
    @State private var showingReturnPolicySheet: Bool = false
    @State private var showingShippingInfoSheet: Bool = false
    @State private var navigateToStore: Bool = false

    // Data Loading
    @State private var priceHistory: PriceHistoryResponse? = nil
    @State private var isLoadingPriceHistory: Bool = false
    @State private var relatedProducts: [MatchedProduct] = []
    @State private var isLoadingRelated: Bool = false

    // Precomputed Derived View State
    @State private var derived: ProductDetailDerivedState
    @State private var tabBarVisibilityToken: String = "product_detail_\(UUID().uuidString)"

    // Eligible Store Coupons
    @ObservedObject private var couponManager = CouponManager.shared
    @State private var copiedCouponId: String? = nil
    @State private var showAllCoupons: Bool = false
    @State private var expandedCouponTermsId: String? = nil

    // In-App Toast & Offer-Switch Undo Banner
    @State private var showCartToast: Bool = false
    @State private var cartToastMessage: String = ""
    @State private var switchBannerMessage: String? = nil
    @State private var switchBannerUndoIndex: Int? = nil
    @State private var switchBannerUndoSize: String? = nil
    @State private var switchBannerTask: Task<Void, Never>? = nil

    @Environment(\.dismiss) private var dismiss

    init(
        product: MatchedProduct,
        initialSize: String? = nil,
        openedFromSearch: Bool = false,
        initialOfferUrl: String? = nil
    ) {
        self.openedFromSearch = openedFromSearch

        let tappedIdxRaw: Int = {
            if let initialOfferUrl,
               let match = product.offers.firstIndex(where: { Offer.urlsMatch($0.url, initialOfferUrl) }) {
                return match
            }
            return 0
        }()
        let tappedOffer = product.offers.indices.contains(tappedIdxRaw) ? product.offers[tappedIdxRaw] : product.offers.first
        let tappedUrl = tappedOffer?.url ?? initialOfferUrl
        let tappedStoreId = tappedOffer?.store_id
        self.initialTappedOffer = tappedOffer
        self.initialTappedOfferURL = tappedUrl
        self.initialTappedStoreId = tappedStoreId

        // Synchronous in-memory cache check for 0ms instant open with zero layout shift
        let candidatePid = tappedOffer?.product_id ?? product.offers.first?.product_id ?? product.id_val
        let cachedHydrated = SupabaseManager.shared.cachedHydratedProduct(
            productId: candidatePid,
            offerUrl: tappedUrl
        )
        let workingProduct: MatchedProduct
        let workingTappedIdx: Int
        if let cached = cachedHydrated {
            var mergedOffers = cached.offers
            if let tapped = tappedOffer,
               !mergedOffers.contains(where: { Offer.urlsMatch($0.url, tapped.url) }) {
                mergedOffers.append(tapped)
                mergedOffers.sort { $0.calculatedTotalPrice < $1.calculatedTotalPrice }
            }
            let resolvedIdx: Int = {
                if let exact = mergedOffers.firstIndex(where: { Offer.urlsMatch($0.url, tappedUrl) }) {
                    return exact
                }
                if let sid = tappedStoreId?.lowercased(), !sid.isEmpty,
                   let storeIdx = mergedOffers.firstIndex(where: { $0.store_id.lowercased() == sid }) {
                    return storeIdx
                }
                return 0
            }()
            let targetOff = mergedOffers.indices.contains(resolvedIdx) ? mergedOffers[resolvedIdx] : mergedOffers.first
            let minP = mergedOffers.map(\.price).min() ?? cached.best_price
            let maxP = mergedOffers.map(\.price).max() ?? cached.highest_price
            let storeCount = Set(mergedOffers.map { $0.store_id.lowercased() }).count
            let savings: Double? = {
                if let mn = minP, let mx = maxP, storeCount > 1, mx - mn > 1.0 { return mx - mn }
                return cached.cross_store_savings
            }()
            workingProduct = MatchedProduct(
                id_val: cached.id_val,
                canonical_name: cached.canonical_name,
                brand: cached.brand,
                category: cached.category ?? product.category,
                image_url: targetOff?.allImages.first ?? cached.image_url,
                gallery_images: cached.gallery_images,
                gender: cached.gender,
                offers: mergedOffers,
                best_price: minP,
                highest_price: maxP,
                cross_store_savings: savings
            )
            workingTappedIdx = resolvedIdx
            self._hasHydratedOffers = State(initialValue: true)
        } else {
            workingProduct = product
            workingTappedIdx = tappedIdxRaw
            self._hasHydratedOffers = State(initialValue: false)
        }

        let resolvedPidForCache = workingProduct.offers.first?.product_id ?? workingProduct.id_val
        let cachedHistory = SupabaseManager.shared.cachedPriceHistory(
            productId: resolvedPidForCache,
            canonicalName: workingProduct.canonical_name
        )
        let cachedRelated = SupabaseManager.shared.cachedRelatedProducts(
            productId: resolvedPidForCache,
            canonicalName: workingProduct.canonical_name
        ) ?? []

        self._product = State(initialValue: workingProduct)
        self._priceHistory = State(initialValue: cachedHistory)
        self._relatedProducts = State(initialValue: cachedRelated)

        let workingTappedOffer = workingProduct.offers.indices.contains(workingTappedIdx) ? workingProduct.offers[workingTappedIdx] : workingProduct.offers.first
        self._selectedVariant = State(initialValue: workingTappedOffer?.displayVariant)

        let prefs = UserPreferencesManager.shared.preferences
        let prefSize = workingProduct.isComparable ? prefs.preferredShoeSize : prefs.preferredApparelSize
        let normPref = prefSize.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        let resolvedPref = normPref.isEmpty ? nil : normPref
        self.userPreferredSize = resolvedPref

        var initialIdx = workingTappedIdx
        let resolvedInitialSize: String?
        if let explicit = initialSize, !explicit.isEmpty {
            resolvedInitialSize = explicit
            if workingTappedOffer?.hasSize(explicit) != true {
                let tappedImg = workingTappedOffer?.image_url?.trimmingCharacters(in: .whitespacesAndNewlines)
                let sameColorBest = workingProduct.offers.indices.compactMap { idx -> Int? in
                    let off = workingProduct.offers[idx]
                    guard off.hasSize(explicit) else { return nil }
                    if let tImg = tappedImg, !tImg.isEmpty,
                       off.image_url?.trimmingCharacters(in: .whitespacesAndNewlines) == tImg {
                        return idx
                    }
                    return nil
                }.min(by: { workingProduct.offers[$0].calculatedTotalPrice < workingProduct.offers[$1].calculatedTotalPrice })

                if let sameColorBest {
                    initialIdx = sameColorBest
                } else if let bestForExplicit = workingProduct.bestOffer(for: explicit),
                          bestForExplicit.hasSize(explicit),
                          let idx = workingProduct.offers.firstIndex(where: { $0.id == bestForExplicit.id }) {
                    initialIdx = idx
                }
            }
        } else if !normPref.isEmpty, workingTappedOffer?.hasSize(normPref) == true {
            // Only auto-select preferred size if the tapped/initial offer itself has it,
            // so opening a card never hijacks the user to a different store or colorway.
            resolvedInitialSize = normPref
        } else {
            resolvedInitialSize = nil
        }
        self._selectedSize = State(initialValue: resolvedInitialSize)
        self._selectedOfferIndex = State(initialValue: initialIdx)
        self._derived = State(initialValue: ProductDetailDerivedState.build(
            product: workingProduct,
            selectedOfferIndex: initialIdx,
            selectedSize: resolvedInitialSize,
            userPreferredSize: resolvedPref,
            priceHistory: cachedHistory
        ))
    }

    private func refreshDerivedState() {
        derived = ProductDetailDerivedState.build(
            product: product,
            selectedOfferIndex: selectedOfferIndex,
            selectedSize: selectedSize,
            userPreferredSize: userPreferredSize,
            priceHistory: priceHistory
        )
    }

    // MARK: - Cached Derived Accessors

    private var displayedImages: [String] { derived.displayedImages }
    var currentOffer: Offer? { derived.currentOffer }
    private var wishlistProductSnapshot: MatchedProduct { derived.wishlistProductSnapshot }
    private var distinctStoreCount: Int { derived.distinctStoreCount }
    private var allSizes: [String] { derived.allSizes }
    private var availableVariantOptions: [ProductDetailVariantOption] { derived.availableVariantOptions }
    private var hasMultipleDistinctOfferImages: Bool { derived.hasMultipleDistinctOfferImages }
    private var sortedOffers: [(index: Int, offer: Offer, hasSize: Bool)] { derived.sortedOffers }
    private var bestMarketOffer: Offer? { derived.bestMarketOffer }

    private var canFilterOffersByColor: Bool {
        (availableVariantOptions.count > 1 || hasMultipleDistinctOfferImages)
            && !derived.sameVariantOfferIndices.isEmpty
            && derived.sameVariantOfferIndices.count < sortedOffers.count
    }

    private var effectiveFilterToCurrentColor: Bool {
        guard canFilterOffersByColor else { return false }
        if let explicit = userSelectedOffersFilter {
            return explicit
        }
        return availableVariantOptions.count > 1 && derived.sameVariantOfferIndices.count >= 2
    }

    private var filteredSortedOffers: [(index: Int, offer: Offer, hasSize: Bool)] {
        if effectiveFilterToCurrentColor {
            return sortedOffers.filter { derived.sameVariantOfferIndices.contains($0.index) }
        }
        return sortedOffers
    }

    private var visibleSortedOffers: [(index: Int, offer: Offer, hasSize: Bool)] {
        let all = filteredSortedOffers
        let collapseLimit = 5
        if isExpandedOffers || all.count <= collapseLimit {
            return all
        }
        var top = Array(all.prefix(collapseLimit))
        // Keep the user's currently selected offer visible even if it ranks below position 5
        if let activeEntry = all.first(where: { $0.index == selectedOfferIndex }),
           !top.contains(where: { $0.offer.id == activeEntry.offer.id }) {
            top.append(activeEntry)
        }
        return top
    }

    private var hasVerifiedPriceHistoryChart: Bool { derived.hasVerifiedPriceHistoryChart }

    private var shareAffiliateURL: URL {
        if let offer = currentOffer {
            return APIService.shared.affiliateShareURL(
                targetUrl: offer.url,
                storeId: offer.store_id,
                offerId: nil
            )
        } else if let first = product.offers.first {
            return APIService.shared.affiliateShareURL(
                targetUrl: first.url,
                storeId: first.store_id,
                offerId: nil
            )
        }
        return URL(string: "https://fitmatch.it")!
    }

    // MARK: - Body View

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollViewReader { scrollProxy in
                VStack(spacing: 0) {
                    // Top Fixed Navigation Bar (minimal back + wishlist + more, morphing compact title on scroll)
                    topNavigationBar(onScrollToTop: {
                        ShopHaptics.tap()
                        scrollToTopToken = UUID()
                    })
                    .shopHeaderBarPadding()
                    .background(Color.white)

                    if showCompactHeaderTitle {
                        Divider()
                            .background(Color.shopBorder)
                    }

                    // Main Scrollable Page (Clean Product-First Architecture)
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            // 1. Hero Product Image Showcase Card
                            heroImageCard
                                .padding(.horizontal, ShopLayout.screenPadding)
                                .padding(.top, 4)
                                .padding(.bottom, ShopLayout.cardSpacing)

                            // 2. Consolidated Product Header, Price, Active Store & Savings
                            productHeaderSection(onJumpToOffers: {
                                withAnimation(ShopMotion.gallerySpring) {
                                    scrollProxy.scrollTo("partner_offers_section", anchor: .top)
                                }
                            })
                            .padding(.horizontal, ShopLayout.screenPadding)
                            .padding(.bottom, ShopLayout.sectionSpacing)

                            // 2B. Eligible Partner Coupons for Active Store Offer
                            if !eligibleCoupons.isEmpty {
                                eligibleCouponsSection
                                    .padding(.horizontal, ShopLayout.screenPadding)
                                    .padding(.bottom, ShopLayout.sectionSpacing)
                            }

                            // 3. Unified Visual Colorway Selector
                            if availableVariantOptions.count > 1 {
                                colorSelectionSection
                                    .padding(.horizontal, ShopLayout.screenPadding)
                                    .padding(.bottom, ShopLayout.sectionSpacing)
                            }

                            // 4. Colorway-Aware Size Selection Grid
                            if !allSizes.isEmpty {
                                sizeSelectionSection
                                    .padding(.horizontal, ShopLayout.screenPadding)
                                    .padding(.bottom, ShopLayout.sectionSpacing)
                            }

                            Divider()
                                .background(Color.shopBorder)
                                .padding(.horizontal, ShopLayout.screenPadding)

                            // 5. Partner Store Comparison & Price History (Lazy below-the-fold)
                            LazyVStack(alignment: .leading, spacing: 0) {
                                partnerOffersSection
                                    .id("partner_offers_section")
                                    .padding(.horizontal, ShopLayout.screenPadding)

                                // 6. Accordion: Consegna e resi (collapsed by default)
                                deliveryAccordion
                                    .padding(.horizontal, ShopLayout.screenPadding)

                                // 7. Accordion: Dettagli prodotto (collapsed by default)
                                descriptionAccordion
                                    .padding(.horizontal, ShopLayout.screenPadding)

                                // 8. Section: Potrebbe piacerti anche
                                recommendationsSection
                                    .padding(.top, ShopLayout.sectionSpacing)
                                    .padding(.bottom, ShopLayout.bottomDetailClearance + 88)
                            }
                        }
                        .shopScrollToTopAnchor(triggerToken: scrollToTopToken, isActive: true)
                    }
                    .coordinateSpace(name: "productDetailScroll")
                    .onPreferenceChange(TitlePassedKey.self) { passed in
                        if passed != showCompactHeaderTitle {
                            withAnimation(ShopMotion.stickyChrome) {
                                showCompactHeaderTitle = passed
                            }
                        }
                    }
                }
            }

            // Persistent Bottom Purchase Bar
            if let offer = currentOffer {
                persistentBottomBar(offer: offer)
            }

            // Floating Cart Success Toast
            if showCartToast {
                VStack {
                    Spacer()
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(.white)

                        Text(cartToastMessage)
                            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)

                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(Color.shopDark)
                    .clipShape(Capsule())
                    .shadow(color: Color.black.opacity(0.20), radius: 10, x: 0, y: 4)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 86)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            } else if let bannerMsg = switchBannerMessage {
                VStack {
                    Spacer()
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundColor(.white.opacity(0.9))

                        Text(bannerMsg)
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)
                            .lineLimit(2)

                        Spacer(minLength: 6)

                        if switchBannerUndoIndex != nil || switchBannerUndoSize != nil {
                            Button("Annulla") {
                                undoOfferSwitch()
                            }
                            .font(.system(size: 12.5, weight: .bold, design: .rounded))
                            .foregroundColor(.shopDark)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.white)
                            .clipShape(Capsule())
                        }
                    }
                    .padding(.leading, 15)
                    .padding(.trailing, 10)
                    .padding(.vertical, 10)
                    .background(Color.shopDark)
                    .clipShape(Capsule())
                    .shadow(color: Color.black.opacity(0.20), radius: 10, x: 0, y: 4)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 86)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .background(Color.white.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(isPresented: $navigateToStore) {
            if let offer = currentOffer {
                ShopLazyView(StoreDetailView(storeId: offer.store_id, initialStoreName: offer.store_name))
            }
        }
        .sheet(isPresented: $showingAlertSheet) {
            PriceAlertSheet(product: wishlistProductSnapshot)
                .shopSheetStyle()
        }
        .sheet(isPresented: $showingMoveToCollection) {
            if let item = WishlistManager.shared.getItem(product.canonical_name) {
                MoveToCollectionSheet(item: item)
                    .shopSheetStyle()
            }
        }
        .sheet(isPresented: $showingShareSheet) {
            let shareUrl = shareAffiliateURL
            let priceText = currentOffer?.formattedPrice ?? product.formattedBestPrice
            ShareSheet(items: [
                "Guarda \(derived.cleanTitle) su FitMatch a \(priceText):",
                shareUrl
            ])
            .shopSheetStyle()
        }
        .sheet(isPresented: $showingReturnPolicySheet) {
            ReturnPolicySheetView(
                storeId: currentOffer?.store_id,
                storeName: currentOffer?.store_name ?? "Partner Store"
            )
            .shopSheetStyle()
        }
        .sheet(isPresented: $showingShippingInfoSheet) {
            ShippingInfoSheetView(
                storeId: currentOffer?.store_id,
                storeName: currentOffer?.store_name ?? "Partner Store",
                offer: currentOffer
            )
            .shopSheetStyle()
        }
        .fullScreenCover(isPresented: $showingFullScreenGallery) {
            FullScreenProductGalleryView(
                images: displayedImages,
                selectedIndex: $selectedImageIndex,
                productTitle: derived.cleanTitle
            )
            .presentationBackground(.clear)
        }
        .onAppear {
            TabBarVisibilityManager.shared.hide(for: tabBarVisibilityToken)
        }
        .onDisappear {
            switchBannerTask?.cancel()
            TabBarVisibilityManager.shared.show(for: tabBarVisibilityToken)
        }
        .onChange(of: displayedImages) { _, newImages in
            selectedImageIndex = 0
            scrolledImageIndex = 0
            inlineZoomScale = 1.0
            let urls = newImages.compactMap { URL(string: $0) }
            ImageCacheManager.shared.prefetch(urls: urls, maxPixelSize: 1200)
        }
        .onChange(of: currentOffer?.id) { _, _ in
            selectedVariant = currentOffer?.displayVariant
        }
        .task {
            couponManager.ensureLoaded()
            let transitionDeadline = ContinuousClock.now + .milliseconds(260)
            let needsHydration = shouldHydrateOffers()
            let needsHistory = (priceHistory == nil)
            let needsRelated = relatedProducts.isEmpty

            // Start independent tasks immediately (off MainActor)
            async let hydratedTask: MatchedProduct? = needsHydration ? fetchHydratedProductOffMain() : nil
            async let relatedTask: Void = needsRelated ? loadRelatedProducts() : ()

            if needsHydration {
                // Only show spinners if loading continues past the transition window
                let spinnerTask = Task {
                    try? await Task.sleep(until: transitionDeadline, clock: .continuous)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        if !self.hasHydratedOffers {
                            self.isHydratingOffers = true
                        }
                        if self.priceHistory == nil {
                            self.isLoadingPriceHistory = true
                        }
                    }
                }

                let hydrated = await hydratedTask
                await waitForTransitionSettle(until: transitionDeadline)
                spinnerTask.cancel()

                guard !Task.isCancelled else { return }
                applyHydratedProductResult(hydrated)
            }

            // Now hydrated (or already cached): run history (reusing preloaded offer snapshots!), live verify, and recent view in parallel
            async let historyTask: PriceHistoryResponse? = needsHistory ? fetchPriceHistoryOffMain() : nil
            async let liveVerifyTask: Void = performLiveVerificationIfNeeded(force: false)

            // Defer off-screen gallery & partner thumbnail prefetching until after transition settles
            let offscreenGallery = displayedImages.dropFirst().compactMap { URL(string: $0) }
            if !offscreenGallery.isEmpty {
                ImageCacheManager.shared.prefetch(urls: offscreenGallery, maxPixelSize: 1200)
            }
            let partnerThumbs = product.offers.prefix(15).compactMap { $0.image_url.flatMap(URL.init) }
            if !partnerThumbs.isEmpty {
                ImageCacheManager.shared.prefetch(urls: partnerThumbs, maxPixelSize: 400)
            }

            if needsHistory {
                if let historyRes = await historyTask, !Task.isCancelled {
                    await MainActor.run {
                        self.priceHistory = historyRes
                        self.isLoadingPriceHistory = false
                        self.refreshDerivedState()
                    }
                } else if !Task.isCancelled {
                    await MainActor.run {
                        self.isLoadingPriceHistory = false
                    }
                }
            }

            async let recentTask: Void = {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    RecentActivityManager.shared.recordProductView(self.derived.wishlistProductSnapshot)
                }
            }()
            _ = await (relatedTask, liveVerifyTask, recentTask)
        }
    }

    // MARK: - 1. Minimal Top Navigation Bar (Back, Collapsing Title, Wishlist Heart, More)

    private func topNavigationBar(onScrollToTop: @escaping () -> Void) -> some View {
        let storeName = currentOffer?.store_name ?? "Partner Store"

        return HStack(spacing: 10) {
            Button(action: {
                ShopHaptics.tap()
                dismiss()
            }) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.shopDark)
                    .frame(width: ShopLayout.navButtonSize, height: ShopLayout.navButtonSize)
                    .shopGlassCircle(interactive: true)
            }
            .buttonStyle(ShopCardPressStyle.icon)

            if showCompactHeaderTitle {
                Button(action: onScrollToTop) {
                    VStack(spacing: 1) {
                        Text(derived.cleanTitle)
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                            .foregroundColor(.shopDark)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Text(currentOffer?.formattedPrice ?? product.formattedBestPrice)
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .foregroundColor(.shopPurple)
                            .contentTransition(.numericText())
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: ShopLayout.navButtonSize)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ShopCardPressStyle.row)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else {
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                ProductDetailHeaderHeartButton(
                    product: wishlistProductSnapshot,
                    selectedSize: selectedSize,
                    onToggled: { willFavorite in
                        cartToastMessage = willFavorite ? "Salvato nei tuoi preferiti" : "Rimosso dai preferiti"
                        withAnimation(ShopMotion.stickyChrome) {
                            showCartToast = true
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                            withAnimation(ShopMotion.stickyChrome) { showCartToast = false }
                        }
                    }
                )

                ProductDetailMoreMenu(
                    storeName: storeName,
                    canonicalName: product.canonical_name,
                    onVisitStore: { navigateToStore = true },
                    onPriceAlert: { showingAlertSheet = true },
                    onMoveToCollection: { showingMoveToCollection = true },
                    onShare: { showingShareSheet = true },
                    onReturnPolicy: { showingReturnPolicySheet = true },
                    onShippingInfo: { showingShippingInfoSheet = true }
                )
            }
        }
    }

    // MARK: - 2. Clean Hero Product Image Gallery

    private var heroImageCard: some View {
        ZStack(alignment: .bottom) {
            Color(red: 246/255, green: 246/255, blue: 248/255) // #F6F6F8 clean studio canvas

            if !displayedImages.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 0) {
                        ForEach(Array(displayedImages.enumerated()), id: \.offset) { index, imgUrl in
                            Group {
                                if let url = URL(string: imgUrl) {
                                    ShopCachedAsyncImage(url: url, maxPixelSize: 1200) { phase in
                                        if let image = phase.image {
                                            image
                                                .resizable()
                                                .scaledToFit()
                                                .frame(height: 274)
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 18)
                                                .padding(.horizontal, 16)
                                                .scaleEffect(index == selectedImageIndex ? inlineZoomScale : 1.0, anchor: inlineZoomAnchor)
                                        } else {
                                            ShopSkeletonBlock(cornerRadius: 24, height: 274)
                                                .frame(maxWidth: .infinity)
                                        }
                                    }
                                } else {
                                    Color.clear
                                }
                            }
                            .frame(height: 310)
                            .containerRelativeFrame(.horizontal)
                            .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                content
                                    .scaleEffect(phase.isIdentity ? 1.0 : 0.92)
                                    .opacity(phase.isIdentity ? 1.0 : 0.65)
                            }
                            .id(index)
                        }
                    }
                    .scrollTargetLayout()
                }
                .frame(height: 310)
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: $scrolledImageIndex)
                .scrollDisabled(displayedImages.count <= 1 || inlineZoomScale > 1.02)
                .id(displayedImages.joined(separator: "|"))
                .onChange(of: scrolledImageIndex) { _, newValue in
                    if let idx = newValue, idx != selectedImageIndex {
                        withAnimation(ShopMotion.gallerySpring) {
                            selectedImageIndex = idx
                        }
                    }
                }
                .onChange(of: selectedImageIndex) { _, newValue in
                    if scrolledImageIndex != newValue {
                        withAnimation(ShopMotion.gallerySpring) {
                            scrolledImageIndex = newValue
                        }
                    }
                }

                // Top-Leading Minimal Status Pill (only Out of Stock or All-Time Low)
                VStack {
                    HStack {
                        if let current = currentOffer, current.in_stock == false {
                            HStack(spacing: 4) {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 10.5, weight: .bold))
                                Text("Esaurito")
                                    .font(.system(size: 11, weight: .bold, design: .rounded))
                            }
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.shopRed)
                            .clipShape(Capsule())
                        } else if hasVerifiedPriceHistoryChart, priceHistory?.is_all_time_low == true {
                            HStack(spacing: 4) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10, weight: .bold))
                                Text("Minimo storico")
                                    .font(.system(size: 11, weight: .bold, design: .rounded))
                            }
                            .foregroundColor(.shopPurple)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.92))
                            .clipShape(Capsule())
                            .overlay(Capsule().stroke(Color.shopPurple.opacity(0.18), lineWidth: 0.8))
                            .shadow(color: Color.black.opacity(0.04), radius: 3, x: 0, y: 1)
                        }
                        Spacer()
                    }
                    .padding(12)
                    Spacer()
                }
                .allowsHitTesting(false)
                .opacity(inlineZoomScale > 1.04 ? 0 : 1)

                // Bottom Overlay: Minimal Pager Dots + Subtle Expand Button
                ZStack {
                    if displayedImages.count > 1 {
                        HStack(spacing: 5) {
                            ForEach(0..<min(displayedImages.count, 7), id: \.self) { idx in
                                Capsule()
                                    .fill(selectedImageIndex == idx ? Color.shopDark : Color.black.opacity(0.18))
                                    .frame(width: selectedImageIndex == idx ? 16 : 6, height: 6)
                                    .animation(ShopMotion.pillSlide, value: selectedImageIndex)
                            }
                            if displayedImages.count > 7 {
                                Text("+\(displayedImages.count - 7)")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.88))
                        .clipShape(Capsule())
                        .shadow(color: Color.black.opacity(0.04), radius: 3, x: 0, y: 1)
                    }

                    HStack {
                        Spacer()
                        Button(action: {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            showingFullScreenGallery = true
                        }) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(.shopDark)
                                .frame(width: 30, height: 30)
                                .background(Color.white.opacity(0.9))
                                .clipShape(Circle())
                                .shadow(color: Color.black.opacity(0.06), radius: 3, x: 0, y: 1)
                        }
                        .buttonStyle(ShopCardPressStyle(scale: 0.90))
                    }
                    .padding(.horizontal, 12)
                }
                .padding(.bottom, 12)
                .opacity(inlineZoomScale > 1.04 ? 0 : 1)
                .animation(.easeOut(duration: 0.16), value: inlineZoomScale > 1.04)
            } else {
                Rectangle()
                    .fill(Color(red: 246/255, green: 246/255, blue: 248/255))
                    .frame(height: 310)
                    .frame(maxWidth: .infinity)
            }

            if inlineZoomScale > 1.04 {
                VStack {
                    HStack {
                        Spacer()
                        Text(String(format: "%.1fx", inlineZoomScale))
                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.shopDark.opacity(0.82))
                            .clipShape(Capsule())
                            .padding(12)
                    }
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .frame(height: 310)
        .cornerRadius(24)
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(Color(red: 236/255, green: 237/255, blue: 240/255), lineWidth: 0.8)
        )
        .contentShape(Rectangle())
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { value in
                    guard !displayedImages.isEmpty || product.image_url != nil else { return }
                    inlineZoomAnchor = value.startAnchor
                    let raw = value.magnification
                    inlineZoomScale = raw > 2.8 ? 2.8 + (raw - 2.8) * 0.25 : max(0.96, raw)
                }
                .onEnded { _ in
                    withAnimation(ShopMotion.gallerySpring) {
                        inlineZoomScale = 1.0
                        inlineZoomAnchor = .center
                    }
                }
        )
        .onTapGesture {
            guard !displayedImages.isEmpty || product.image_url != nil else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showingFullScreenGallery = true
        }
        .contextMenu {
            let isSaved = WishlistManager.shared.isFavorite(product.canonical_name)
            Button(action: {
                let gen = UIImpactFeedbackGenerator(style: .medium)
                gen.impactOccurred()
                WishlistManager.shared.toggleFavorite(product: wishlistProductSnapshot, selectedSize: selectedSize)
            }) {
                Label(
                    isSaved ? "Rimuovi dai preferiti" : "Salva nei preferiti",
                    systemImage: isSaved ? "heart.slash" : "heart.fill"
                )
            }

            Button(action: { showingFullScreenGallery = true }) {
                Label("Espandi galleria immagini", systemImage: "arrow.up.left.and.arrow.down.right")
            }

            Button(action: { showingShareSheet = true }) {
                Label("Condividi prodotto", systemImage: "square.and.arrow.up")
            }
        }
    }

    // MARK: - 3. Consolidated Product Header, Price & Active Store Summary

    private func productHeaderSection(onJumpToOffers: @escaping () -> Void) -> some View {
        let brandText = product.effectiveBrand.trimmingCharacters(in: .whitespacesAndNewlines)
        let genderText = product.gender?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let eyebrowParts = [brandText, genderText].filter { !$0.isEmpty }.map { $0.uppercased() }

        return VStack(alignment: .leading, spacing: 8) {
            // Eyebrow Row: Brand · Gender + Quick Compare Link
            if !eyebrowParts.isEmpty || distinctStoreCount > 1 {
                HStack(spacing: 8) {
                    if !eyebrowParts.isEmpty {
                        Text(eyebrowParts.joined(separator: " · "))
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .tracking(0.6)
                            .foregroundColor(.shopTextMuted)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if distinctStoreCount > 1 {
                        Button(action: {
                            ShopHaptics.tap()
                            onJumpToOffers()
                        }) {
                            HStack(spacing: 3) {
                                Text("Confronta \(distinctStoreCount) negozi")
                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            .foregroundColor(.shopPurple)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Product Title (tracked for collapsing compact header)
            Text(derived.cleanTitle)
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundColor(.shopDark)
                .lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: TitlePassedKey.self,
                            value: geo.frame(in: .named("productDetailScroll")).maxY < 12
                        )
                    }
                )

            // Price Row
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(currentOffer?.formattedPrice ?? product.formattedBestPrice)
                    .font(.system(size: 28, weight: .heavy, design: .rounded))
                    .foregroundColor(.shopDark)
                    .contentTransition(.numericText())

                if let current = currentOffer, let orig = current.formattedOriginalPrice {
                    Text(orig)
                        .font(.system(size: 15))
                        .strikethrough()
                        .foregroundColor(.shopTextMuted)
                        .contentTransition(.numericText())
                }

                if let current = currentOffer, let badge = current.discountBadge {
                    DiscountBadge(discountText: badge)
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                }

                if distinctStoreCount > 1 && derived.isCurrentOfferBestOverall {
                    HStack(spacing: 3.5) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("Miglior prezzo")
                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    }
                    .foregroundColor(.shopGreen)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.shopGreenLight)
                    .clipShape(Capsule())
                }
            }
            .animation(ShopMotion.pillSlide, value: currentOffer?.id ?? "")

            // Single-line Active Store & Shipping Row (tappable to open StoreDetailView)
            if let offer = currentOffer {
                Button(action: {
                    ShopHaptics.tap()
                    navigateToStore = true
                }) {
                    HStack(spacing: 6) {
                        ShopStoreLogo(
                            storeName: offer.store_name,
                            showVerified: false,
                            showLabel: false,
                            size: 20
                        )

                        Text("da \(offer.store_name)")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.shopDark)
                            .lineLimit(1)

                        Text("·")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.shopTextMuted)

                        Text(offer.isFreeShipping ? "Spedizione gratuita" : offer.formattedShipping)
                            .font(.system(size: 13, weight: offer.isFreeShipping ? .semibold : .regular))
                            .foregroundColor(offer.isFreeShipping ? .shopGreen : .shopTextMuted)
                            .lineLimit(1)

                        Image(systemName: "chevron.right")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(.shopTextMuted.opacity(0.7))
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            // Optional Single-Row Same-Color Savings Nudge
            if let cheaperSame = derived.cheaperSameVariantOffer {
                cheaperSameVariantBanner(cheaperSame)
            }
        }
    }

    private func cheaperSameVariantBanner(_ cheaper: ProductDetailCheaperOffer) -> some View {
        let priceDiff = (currentOffer?.price ?? cheaper.offer.price) - cheaper.offer.price
        let titleText: String = {
            if priceDiff >= 1.0 {
                return "Stesso colore a \(cheaper.offer.formattedPrice) su \(cheaper.offer.store_name)"
            }
            return "Stesso colore con sped. gratis su \(cheaper.offer.store_name)"
        }()

        return HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(.shopGreen)

            Text(titleText)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(.shopDark)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button(action: {
                ShopHaptics.tap()
                switchToOffer(
                    index: cheaper.index,
                    reason: "Passato a \(cheaper.offer.store_name) (\(cheaper.offer.formattedPrice))"
                )
            }) {
                Text("Passa")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5.5)
                    .background(Color.shopGreen)
                    .clipShape(Capsule())
            }
            .buttonStyle(ShopCardPressStyle.pill)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(Color.shopGreenLight.opacity(0.72))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.shopGreen.opacity(0.24), lineWidth: 1)
        )
        .padding(.top, 2)
    }

    // MARK: - 3B. Eligible Partner Coupons Section

    private var eligibleCoupons: [CouponEligibilityResult] {
        guard let offer = currentOffer else { return [] }
        return couponManager.eligibleCoupons(forOffer: offer, product: product)
    }

    private var eligibleCouponsSection: some View {
        let items = showAllCoupons ? eligibleCoupons : Array(eligibleCoupons.prefix(2))
        let offer = currentOffer

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "ticket.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.shopPurple)
                Text(eligibleCoupons.count == 1 ? "Coupon compatibile" : "Coupon compatibili (\(eligibleCoupons.count))")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundColor(.shopDark)
                Spacer()
                if let storeName = offer?.store_name {
                    Text(storeName)
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundColor(.shopTextMuted)
                }
            }

            ForEach(items) { res in
                eligibleCouponCard(res, offer: offer)
            }

            if eligibleCoupons.count > 2 {
                Button(action: {
                    withAnimation(ShopMotion.pillSlide) {
                        showAllCoupons.toggle()
                    }
                }) {
                    Text(showAllCoupons ? "Mostra meno coupon" : "Vedi altri \(eligibleCoupons.count - 2) coupon")
                        .font(.system(size: 12.5, weight: .bold, design: .rounded))
                        .foregroundColor(.shopPurple)
                        .padding(.top, 2)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func eligibleCouponCard(_ res: CouponEligibilityResult, offer: Offer?) -> some View {
        let coupon = res.coupon
        let isCopied = copiedCouponId == coupon.id
        let isTermsExpanded = expandedCouponTermsId == coupon.id

        let logoUrl = offer.flatMap { off in
            DynamicCatalogRegistry.shared.storeItem(for: off.store_id)?.logo_url
                ?? DynamicCatalogRegistry.shared.storeItem(for: off.store_name)?.logo_url
        }

        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                ShopStoreLogo(
                    storeName: coupon.store_name,
                    showVerified: false,
                    showLabel: false,
                    size: 24,
                    logoURL: logoUrl
                )

                Text(coupon.formattedDiscountBadge)
                    .font(.system(size: 11.5, weight: .heavy, design: .rounded))
                    .foregroundColor(.shopPurple)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Color.shopPurpleLight)
                    .clipShape(Capsule())

                Text(res.eligibilityReason)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundColor(res.meetsMinSpend && !res.isConditional ? .shopGreen : .shopDark.opacity(0.78))
                    .lineLimit(1)

                Spacer(minLength: 4)

                if let validity = coupon.formattedValidityLabel {
                    Text(validity)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(coupon.isExpiringSoon ? .shopRed : .shopTextMuted)
                }
            }

            Text(coupon.title)
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundColor(.shopDark)
                .fixedSize(horizontal: false, vertical: true)

            if let estPrice = res.formattedEstimatedFinalPrice, let estSav = res.formattedEstimatedSavings {
                HStack(spacing: 6) {
                    Text("Prezzo stimato col coupon:")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.shopTextMuted)
                    Text(estPrice)
                        .font(.system(size: 13, weight: .heavy, design: .rounded))
                        .foregroundColor(.shopGreen)
                    Text("(-\(estSav))")
                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                        .foregroundColor(.shopGreen)
                }
            }

            HStack(spacing: 8) {
                if let code = coupon.cleanCode {
                    Button(action: {
                        copyProductCouponCode(code, couponId: coupon.id)
                    }) {
                        HStack(spacing: 6) {
                            Image(systemName: isCopied ? "checkmark.circle.fill" : "doc.on.doc")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(isCopied ? .shopGreen : .shopPurple)
                            Text(isCopied ? "Copiato!" : code)
                                .font(.system(size: 13, weight: .heavy, design: .monospaced))
                                .foregroundColor(.shopDark)
                        }
                        .padding(.horizontal, 11)
                        .frame(height: 36)
                        .background(isCopied ? Color.shopGreenLight : Color.shopPurpleLight.opacity(0.45))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(style: StrokeStyle(lineWidth: 1.1, dash: isCopied ? [] : [4, 3]))
                                .foregroundColor(isCopied ? Color.shopGreen.opacity(0.6) : Color.shopPurple.opacity(0.45))
                        )
                    }
                    .buttonStyle(ShopCardPressStyle.pill)
                }

                if let activeOffer = offer {
                    Button(action: {
                        if let code = coupon.cleanCode {
                            copyProductCouponCode(code, couponId: coupon.id)
                        } else {
                            ShopHaptics.tap()
                        }
                        let url = APIService.shared.outboundRedirectURL(
                            targetUrl: activeOffer.url,
                            storeId: activeOffer.store_id,
                            offerId: activeOffer.id,
                            source: "product_detail_coupon"
                        )
                        UIApplication.shared.open(url)
                    }) {
                        HStack(spacing: 4) {
                            Text(coupon.hasCode ? "Copia e vai su \(activeOffer.store_name)" : "Attiva su \(activeOffer.store_name)")
                                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                .lineLimit(1)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 10.5, weight: .bold))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .shopPrimaryPill(color: .shopPurple)
                    }
                    .buttonStyle(ShopCardPressStyle.cta)
                }
            }

            if let terms = coupon.terms?.trimmingCharacters(in: .whitespacesAndNewlines), !terms.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Button(action: {
                        withAnimation(ShopMotion.pillSlide) {
                            expandedCouponTermsId = isTermsExpanded ? nil : coupon.id
                        }
                    }) {
                        HStack(spacing: 4) {
                            Text("Termini coupon")
                                .font(.system(size: 11, weight: .semibold))
                            Image(systemName: isTermsExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                        }
                        .foregroundColor(.shopTextMuted)
                    }
                    .buttonStyle(.plain)

                    if isTermsExpanded {
                        Text(terms)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundColor(.shopTextMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(13)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.shopPurple.opacity(0.24), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.025), radius: 6, x: 0, y: 2)
    }

    private func copyProductCouponCode(_ code: String, couponId: String) {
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

    // MARK: - 4. Colorway-Aware Size Selection Grid

    private var visibleSizeOptions: [ProductDetailSizeOption] {
        let options = derived.sizeOptions
        if isExpandedSizes || options.count <= 15 {
            return options
        }
        var slice = Array(options.prefix(15))
        let prioritySizes = [selectedSize, unavailableSizeInquiry, userPreferredSize].compactMap { $0 }
        for target in prioritySizes {
            if let match = options.first(where: { $0.size == target }),
               !slice.contains(where: { $0.id == match.id }) {
                slice[slice.count - 1] = match
                break
            }
        }
        return slice
    }

    private var sizeSelectionSection: some View {
        let options = derived.sizeOptions
        let selectedOption = selectedSize.flatMap { sz in options.first(where: { $0.size == sz }) }
        let preferredOption = userPreferredSize.flatMap { pref in
            options.first(where: { $0.size == pref && $0.isAvailableInActiveVariant })
        }
        let hasWideSizeLabel = visibleSizeOptions.contains { $0.size.count > 5 }
        let columnCount = hasWideSizeLabel ? 4 : 5
        let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: columnCount)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Taglia")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.shopDark)

                if let sz = selectedSize {
                    let sizeLabel = sz.first?.isNumber == true ? "EU \(sz)" : sz
                    Text("· \(sizeLabel)")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.shopPurple)
                }

                Spacer(minLength: 6)

                if currentOffer?.in_stock == false || liveVerifyState == .soldOut {
                    HStack(spacing: 4) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11, weight: .bold))
                        Text("Esaurito")
                            .font(.system(size: 12, weight: .bold))
                    }
                    .foregroundColor(.red)
                } else if !derived.activeVariantHasKnownSizes {
                    Text("Da verificare")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.shopTextMuted)
                } else if let selOpt = selectedOption, selOpt.isAvailableInActiveVariant {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .bold))
                        Text(selOpt.storeCountInActiveVariant > 1 ? "In \(selOpt.storeCountInActiveVariant) negozi" : "Disponibile")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(.shopGreen)
                } else if let prefOpt = preferredOption {
                    Button(action: {
                        ShopHaptics.tick()
                        selectSizeOption(prefOpt)
                    }) {
                        Text("La tua: \(prefOpt.size)")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.shopPurple)
                    }
                    .buttonStyle(.plain)
                } else if derived.availableSizeCountInActiveVariant == 1 {
                    Text("Solo 1 disponibile")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.shopOrange)
                } else if derived.availableSizeCountInActiveVariant < options.count {
                    Text("\(derived.availableSizeCountInActiveVariant) di \(options.count) disp.")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.shopTextMuted)
                } else {
                    Text("\(derived.availableSizeCountInActiveVariant) disponibili")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.shopGreen)
                }

                liveVerificationPill
            }

            if currentOffer?.in_stock == false {
                soldOutOfferBanner
            }

            if derived.activeVariantHasKnownSizes {
                LazyVGrid(columns: gridColumns, spacing: 8) {
                    ForEach(visibleSizeOptions) { opt in
                        let isSel = (selectedSize == opt.size)
                        let isInquired = (unavailableSizeInquiry == opt.size)
                        let showPrices = derived.pricesVaryBySizeInActiveVariant
                        let tileHeight: CGFloat = showPrices ? 50 : 42

                        Button(action: {
                            ShopHaptics.tick()
                            selectSizeOption(opt)
                        }) {
                            ZStack(alignment: .topTrailing) {
                                VStack(spacing: 1) {
                                    Text(opt.size)
                                        .font(.system(size: 13.5, weight: isSel ? .bold : .semibold, design: .rounded))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)

                                    if showPrices, opt.isAvailableInActiveVariant, let price = opt.bestPriceInActiveVariant {
                                        Text("€\(Int(price.rounded()))")
                                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                                            .foregroundColor(isSel ? .white.opacity(0.86) : .shopTextMuted)
                                            .lineLimit(1)
                                    }
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .padding(.horizontal, 4)

                                if opt.isPreferred && !isSel && opt.isAvailableInActiveVariant {
                                    Circle()
                                        .fill(Color.shopPurple)
                                        .frame(width: 5, height: 5)
                                        .padding(6)
                                }
                            }
                            .foregroundColor(
                                isSel ? .white : (opt.isAvailableInActiveVariant ? .shopDark : Color.shopTextMuted.opacity(0.45))
                            )
                            .frame(maxWidth: .infinity)
                            .frame(height: tileHeight)
                            .background(
                                isSel ? Color.shopPurple : (opt.isAvailableInActiveVariant ? Color.white : Color(red: 244/255, green: 244/255, blue: 246/255))
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay {
                                if !opt.isAvailableInActiveVariant {
                                    GeometryReader { geo in
                                        Path { path in
                                            path.move(to: CGPoint(x: 5, y: geo.size.height - 5))
                                            path.addLine(to: CGPoint(x: geo.size.width - 5, y: 5))
                                        }
                                        .stroke(Color.shopTextMuted.opacity(0.28), lineWidth: 1)
                                    }
                                    .allowsHitTesting(false)
                                }
                            }
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(
                                        isSel ? Color.shopPurple :
                                            (isInquired ? Color.shopDark.opacity(0.35) :
                                                (opt.isPreferred && opt.isAvailableInActiveVariant ? Color.shopPurple.opacity(0.55) :
                                                    (opt.isAvailableInActiveVariant ? Color.shopBorder : Color.shopBorder.opacity(0.6)))),
                                        lineWidth: (isSel || isInquired) ? 1.5 : 1.1
                                    )
                            )
                        }
                        .buttonStyle(ShopCardPressStyle.pill)
                    }

                    if options.count > 15 {
                        let toggleHeight: CGFloat = derived.pricesVaryBySizeInActiveVariant ? 50 : 42
                        Button(action: {
                            ShopHaptics.tap()
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.78)) {
                                isExpandedSizes.toggle()
                            }
                        }) {
                            Text(isExpandedSizes ? "Meno" : "+\(options.count - 15)")
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .foregroundColor(.shopDark)
                                .frame(maxWidth: .infinity)
                                .frame(height: toggleHeight)
                                .background(Color.shopSurface)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(Color.shopBorder, lineWidth: 1)
                                )
                        }
                        .buttonStyle(ShopCardPressStyle.pill)
                    }
                }

                if let inq = unavailableSizeInquiry,
                   let opt = options.first(where: { $0.size == inq }),
                   !opt.isAvailableInActiveVariant {
                    unavailableSizeCallout(size: inq, option: opt)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                } else if derived.availableSizeCountInActiveVariant < options.count {
                    Text("Le taglie barrate non sono disponibili in questo colore. Tocca per vedere altri colori.")
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundColor(.shopTextMuted)
                }
            } else {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.shopTextMuted)
                        .padding(.top, 1)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Taglie per questo colore da verificare su \(currentOffer?.store_name ?? "sito partner").")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(.shopDark)

                        if availableVariantOptions.contains(where: { $0.hasKnownSizes }) {
                            Text("Seleziona un altro colore sopra per vedere le taglie verificate.")
                                .font(.system(size: 11.5))
                                .foregroundColor(.shopTextMuted)
                        }
                    }

                    Spacer(minLength: 0)
                }
                .padding(12)
                .background(Color.shopSurface)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.shopBorder, lineWidth: 1)
                )
            }
        }
    }

    private func unavailableSizeCallout(size: String, option: ProductDetailSizeOption) -> some View {
        let alts = option.alternativeVariantOptions

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Taglia \(size) non disponibile in questo colore")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundColor(.shopDark)
                    .lineLimit(2)

                Spacer(minLength: 4)

                Button(action: {
                    ShopHaptics.tap()
                    withAnimation(ShopMotion.pillSlide) {
                        unavailableSizeInquiry = nil
                    }
                }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.shopTextMuted)
                        .frame(width: 24, height: 24)
                        .background(Color.white)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }

            if !alts.isEmpty {
                Text(alts.count == 1 ? "Disponibile in un altro colore:" : "Disponibile in \(alts.count) altri colori:")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.shopTextMuted)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(alts.enumerated()), id: \.element.id) { idx, alt in
                            Button(action: {
                                ShopHaptics.tick()
                                withAnimation(ShopMotion.pillSlide) {
                                    userHasManuallySelectedOffer = true
                                    selectedOfferIndex = alt.offerIndex
                                    selectedVariant = alt.option.label
                                    selectedSize = size
                                    unavailableSizeInquiry = nil
                                    refreshDerivedState()
                                }
                            }) {
                                HStack(spacing: 7) {
                                    if let imgStr = alt.option.previewImage, let url = URL(string: imgStr) {
                                        ShopCachedAsyncImage(url: url, maxPixelSize: 120) { phase in
                                            if let img = phase.image {
                                                img
                                                    .resizable()
                                                    .scaledToFit()
                                                    .padding(2)
                                            } else {
                                                Color.shopSurface
                                            }
                                        }
                                        .frame(width: 28, height: 28)
                                        .background(Color.shopSurface)
                                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    }

                                    Text(alt.option.label ?? "Colore \(idx + 1)")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundColor(.shopDark)
                                        .lineLimit(1)

                                    Text("€\(Int(alt.price.rounded()))")
                                        .font(.system(size: 12, weight: .bold, design: .rounded))
                                        .foregroundColor(.shopPurple)
                                }
                                .padding(.leading, alt.option.previewImage != nil ? 6 : 11)
                                .padding(.trailing, 11)
                                .frame(height: 40)
                                .background(Color.white)
                                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .stroke(Color.shopBorder, lineWidth: 1)
                                )
                            }
                            .buttonStyle(ShopCardPressStyle.pill)
                        }
                    }
                }
            } else {
                Button(action: {
                    ShopHaptics.tap()
                    showingAlertSheet = true
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "bell.badge.fill")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundColor(.shopPurple)
                        Text("Esaurita in tutte le colorazioni · Imposta un avviso prezzo")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.shopPurple)
                            .lineLimit(2)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(Color.shopSurface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.shopBorder, lineWidth: 1)
        )
    }

    private func switchToOffer(index: Int, reason: String, restoreSize: String? = nil) {
        guard product.offers.indices.contains(index) else { return }
        let previousIndex = selectedOfferIndex
        switchBannerTask?.cancel()
        withAnimation(ShopMotion.pillSlide) {
            showCartToast = false
            userHasManuallySelectedOffer = true
            selectedOfferIndex = index
            refreshDerivedState()
            switchBannerUndoIndex = (previousIndex != index) ? previousIndex : nil
            switchBannerUndoSize = restoreSize
            switchBannerMessage = reason
        }
        switchBannerTask = Task {
            try? await Task.sleep(for: .seconds(4.5))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(ShopMotion.stickyChrome) {
                    self.switchBannerMessage = nil
                    self.switchBannerUndoIndex = nil
                    self.switchBannerUndoSize = nil
                }
            }
        }
    }

    private func undoOfferSwitch() {
        ShopHaptics.tap()
        switchBannerTask?.cancel()
        withAnimation(ShopMotion.pillSlide) {
            if let prevIdx = switchBannerUndoIndex, product.offers.indices.contains(prevIdx) {
                selectedOfferIndex = prevIdx
            }
            if let prevSize = switchBannerUndoSize {
                selectedSize = prevSize.isEmpty ? nil : prevSize
            }
            unavailableSizeInquiry = nil
            switchBannerMessage = nil
            switchBannerUndoIndex = nil
            switchBannerUndoSize = nil
            refreshDerivedState()
        }
    }

    private func selectSizeOption(_ opt: ProductDetailSizeOption) {
        if !opt.isAvailableInActiveVariant {
            withAnimation(ShopMotion.pillSlide) {
                unavailableSizeInquiry = (unavailableSizeInquiry == opt.size) ? nil : opt.size
            }
            return
        }

        let prevSize = selectedSize
        if selectedSize == opt.size {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.78)) {
                selectedSize = nil
                unavailableSizeInquiry = nil
                refreshDerivedState()
            }
            return
        }

        let currentHasSize = product.offers.indices.contains(selectedOfferIndex)
            && product.offers[selectedOfferIndex].hasSize(opt.size)
        if currentHasSize {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.78)) {
                selectedSize = opt.size
                unavailableSizeInquiry = nil
                refreshDerivedState()
            }
            return
        }

        if let bestIdx = opt.bestOfferIndexInActiveVariant, product.offers.indices.contains(bestIdx) {
            let newOffer = product.offers[bestIdx]
            let storeChanged = newOffer.store_id.lowercased() != currentOffer?.store_id.lowercased()
            withAnimation(.spring(response: 0.25, dampingFraction: 0.78)) {
                selectedSize = opt.size
                unavailableSizeInquiry = nil
            }
            if storeChanged {
                switchToOffer(
                    index: bestIdx,
                    reason: "Tg. \(opt.size) su \(newOffer.store_name) (\(newOffer.formattedPrice))",
                    restoreSize: prevSize ?? ""
                )
            } else {
                withAnimation(ShopMotion.pillSlide) {
                    selectedOfferIndex = bestIdx
                    refreshDerivedState()
                }
            }
            return
        }

        withAnimation(.spring(response: 0.25, dampingFraction: 0.78)) {
            selectedSize = opt.size
            unavailableSizeInquiry = nil
            refreshDerivedState()
        }
    }

    // MARK: - 5. Unified Visual Colorway Selector

    private var colorSelectionSection: some View {
        let options = availableVariantOptions
        let activeOption = derived.activeVariantOption
            ?? options.first(where: { $0.offerIndices.contains(selectedOfferIndex) })
            ?? options.first(where: {
                guard let lbl = $0.label?.lowercased(),
                      let cur = (currentOffer?.displayVariant ?? selectedVariant)?.lowercased() else { return false }
                return lbl == cur
            })

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Colore")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.shopDark)

                if let activeLabel = activeOption?.label {
                    Text("· \(activeLabel)")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundColor(.shopTextMuted)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                if let sz = selectedSize {
                    Text("\(derived.colorwaysWithSelectedSizeCount)/\(options.count) con tg. \(sz)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.shopTextMuted)
                } else {
                    Text("\(options.count) colori")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.shopTextMuted)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(options) { opt in
                        let isSel = (activeOption?.id == opt.id)
                        let isMissingSelectedSize = (selectedSize != nil && !opt.hasSelectedSize)

                        Button(action: {
                            ShopHaptics.tick()
                            selectVariantOption(opt)
                        }) {
                            if let imgStr = opt.previewImage, let url = URL(string: imgStr) {
                                VStack(spacing: 5) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .fill(Color(red: 246/255, green: 246/255, blue: 248/255))

                                        ShopCachedAsyncImage(url: url, maxPixelSize: 200) { phase in
                                            if let img = phase.image {
                                                img
                                                    .resizable()
                                                    .scaledToFit()
                                                    .padding(6)
                                                    .opacity(isMissingSelectedSize ? 0.42 : 1.0)
                                            } else {
                                                ShopSkeletonBlock(cornerRadius: 14)
                                            }
                                        }

                                        if isMissingSelectedSize {
                                            GeometryReader { geo in
                                                Path { path in
                                                    path.move(to: CGPoint(x: 8, y: geo.size.height - 8))
                                                    path.addLine(to: CGPoint(x: geo.size.width - 8, y: 8))
                                                }
                                                .stroke(Color.shopTextMuted.opacity(0.45), lineWidth: 1.3)
                                            }
                                            .allowsHitTesting(false)
                                        }
                                    }
                                    .frame(width: 66, height: 66)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .stroke(
                                                isSel ? Color.shopPurple : Color.shopBorder,
                                                lineWidth: isSel ? 2 : 1
                                            )
                                    )

                                    Text(String(format: "€%.0f", opt.minPrice))
                                        .font(.system(size: 11.5, weight: isSel ? .bold : .semibold, design: .rounded))
                                        .foregroundColor(isSel ? .shopPurple : (isMissingSelectedSize ? Color.shopTextMuted.opacity(0.6) : .shopTextMuted))
                                }
                                .frame(width: 66)
                            } else {
                                VStack(spacing: 5) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .fill(isSel ? Color.shopPurple.opacity(0.08) : Color(red: 246/255, green: 246/255, blue: 248/255))

                                        Text(opt.label ?? "Variante")
                                            .font(.system(size: 12, weight: isSel ? .bold : .semibold))
                                            .foregroundColor(isSel ? .shopPurple : (isMissingSelectedSize ? Color.shopTextMuted.opacity(0.55) : .shopDark))
                                            .multilineTextAlignment(.center)
                                            .lineLimit(2)
                                            .padding(.horizontal, 10)
                                    }
                                    .frame(minWidth: 82, maxWidth: 122)
                                    .frame(height: 66)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .stroke(isSel ? Color.shopPurple : Color.shopBorder, lineWidth: isSel ? 2 : 1)
                                    )

                                    Text(String(format: "€%.0f", opt.minPrice))
                                        .font(.system(size: 11.5, weight: isSel ? .bold : .semibold, design: .rounded))
                                        .foregroundColor(isSel ? .shopPurple : (isMissingSelectedSize ? Color.shopTextMuted.opacity(0.6) : .shopTextMuted))
                                }
                            }
                        }
                        .buttonStyle(ShopCardPressStyle.pill)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func selectVariantOption(_ opt: ProductDetailVariantOption) {
        withAnimation(ShopMotion.pillSlide) {
            userHasManuallySelectedOffer = true
            selectedVariant = opt.label
            selectedOfferIndex = opt.bestOfferIndex
            if let curSize = selectedSize {
                if !opt.hasSelectedSize {
                    selectedSize = nil
                    unavailableSizeInquiry = curSize
                } else {
                    unavailableSizeInquiry = nil
                }
            } else {
                unavailableSizeInquiry = nil
            }
            refreshDerivedState()
        }
    }

    // MARK: - 6. Persistent Bottom Purchase Bar

    private func persistentBottomBar(offer: Offer) -> some View {
        let hasSize = (selectedSize == nil) || offer.hasSize(selectedSize)
        let hasKnownSizes = offer.hasKnownSizes
        let outboundUrl = APIService.shared.outboundRedirectURL(
            targetUrl: offer.url,
            storeId: offer.store_id,
            offerId: offer.id,
            source: "product_detail_bottom"
        )

        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(offer.formattedPrice)
                        .font(.system(size: 20, weight: .heavy, design: .rounded))
                        .foregroundColor(.shopDark)
                        .contentTransition(.numericText())

                    if !offer.isFreeShipping {
                        Text("Tot. \(offer.formattedTotalPrice)")
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundColor(.shopTextMuted)
                            .lineLimit(1)
                    }
                }

                Text("\(offer.store_name) · \(offer.isFreeShipping ? "Sped. gratis" : offer.formattedShipping)")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(offer.isFreeShipping ? .shopGreen : .shopTextMuted)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Button(action: {
                ShopHaptics.tap()
                showingAlertSheet = true
            }) {
                Image(systemName: "bell.badge")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.shopDark)
                    .frame(width: 44, height: 44)
                    .shopGlassCircle(interactive: true)
            }
            .buttonStyle(ShopCardPressStyle.icon)
            .accessibilityLabel("Avviso prezzo")

            if currentOffer?.in_stock == false {
                if let altOffer = product.offers.first(where: { $0.in_stock != false && $0.id != offer.id }) {
                    Button(action: {
                        ShopHaptics.tap()
                        if let idx = product.offers.firstIndex(where: { $0.id == altOffer.id }) {
                            withAnimation(ShopMotion.pillSlide) {
                                userHasManuallySelectedOffer = true
                                selectedOfferIndex = idx
                                selectedVariant = altOffer.displayVariant
                                unavailableSizeInquiry = nil
                                refreshDerivedState()
                            }
                        }
                    }) {
                        Text("Passa a \(altOffer.store_name)")
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 16)
                            .frame(height: 46)
                            .shopPrimaryPill(color: .shopPurple)
                    }
                    .buttonStyle(ShopCardPressStyle.cta)
                    .layoutPriority(2)
                } else {
                    Text("Esaurito")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundColor(.shopTextMuted)
                        .padding(.horizontal, 18)
                        .frame(height: 46)
                        .background(Color.shopSurfaceElevated)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(Color.shopBorder, lineWidth: 1))
                }
            } else if hasSize {
                Link(destination: outboundUrl) {
                    HStack(spacing: 5) {
                        Text(selectedSize != nil ? "Acquista · \(selectedSize!)" : "Acquista")
                            .font(.system(size: 14.5, weight: .bold, design: .rounded))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11.5, weight: .bold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 18)
                    .frame(height: 46)
                    .shopPrimaryPill(color: .shopPurple)
                }
                .buttonStyle(ShopCardPressStyle.cta)
                .layoutPriority(2)
            } else if let sz = selectedSize, !hasKnownSizes {
                Link(destination: outboundUrl) {
                    HStack(spacing: 5) {
                        Text("Verifica tg. \(sz)")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11.5, weight: .bold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .frame(height: 46)
                    .shopPrimaryPill(color: .shopPurple)
                }
                .buttonStyle(ShopCardPressStyle.cta)
                .layoutPriority(2)
            } else if let sz = selectedSize, let altOffer = product.bestOffer(for: sz), altOffer.hasSize(sz) {
                Button(action: {
                    ShopHaptics.tap()
                    if let idx = product.offers.firstIndex(where: { $0.id == altOffer.id }) {
                        withAnimation(ShopMotion.pillSlide) {
                            userHasManuallySelectedOffer = true
                            selectedOfferIndex = idx
                            selectedVariant = altOffer.displayVariant
                            unavailableSizeInquiry = nil
                            refreshDerivedState()
                        }
                    }
                }) {
                    Text("Vedi su \(altOffer.store_name)")
                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 16)
                        .frame(height: 46)
                        .shopPrimaryPill(color: .shopPurple)
                }
                .buttonStyle(ShopCardPressStyle.cta)
                .layoutPriority(1)
            } else {
                Text("Esaurita")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundColor(.shopTextMuted)
                    .padding(.horizontal, 18)
                    .frame(height: 46)
                    .background(Color.shopSurfaceElevated)
                    .clipShape(Capsule())
                    .layoutPriority(2)
            }
        }
        .padding(.horizontal, ShopLayout.screenPadding)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(Color.white)
        .overlay(alignment: .top) {
            Divider().background(Color.shopBorder)
        }
    }

    // MARK: - 10. Dettagli prodotto Accordion

    private var descriptionAccordion: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: {
                ShopHaptics.tap()
                withAnimation(ShopMotion.gallerySpring) {
                    isDescriptionExpanded.toggle()
                }
            }) {
                HStack {
                    Text("Dettagli prodotto")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(.shopDark)

                    Spacer()

                    Image(systemName: isDescriptionExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.shopDark)
                }
                .padding(.vertical, 18)
                .contentShape(Rectangle())
            }
            .buttonStyle(ShopCardPressStyle.row)

            if isDescriptionExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    if !product.effectiveBrand.isEmpty {
                        HStack(spacing: 6) {
                            Text("Brand:")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundColor(.shopDark)
                            Text(product.effectiveBrand)
                                .font(.system(size: 13.5))
                                .foregroundColor(.shopTextMuted)
                        }
                    }

                    if let cat = product.category, !cat.isEmpty, cat.lowercased() != "gear" {
                        HStack(spacing: 6) {
                            Text("Categoria:")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundColor(.shopDark)
                            Text(cat.replacingOccurrences(of: "_", with: " ").capitalized)
                                .font(.system(size: 13.5))
                                .foregroundColor(.shopTextMuted)
                        }
                    }

                    if let gender = product.gender, !gender.isEmpty {
                        HStack(spacing: 6) {
                            Text("Genere:")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundColor(.shopDark)
                            Text(gender.capitalized)
                                .font(.system(size: 13.5))
                                .foregroundColor(.shopTextMuted)
                        }
                    }

                    if let current = currentOffer {
                        HStack(spacing: 6) {
                            Text("Store attivo:")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundColor(.shopDark)
                            Text(current.store_name)
                                .font(.system(size: 13.5))
                                .foregroundColor(.shopTextMuted)
                        }

                        if let freshness = current.freshnessLabel {
                            HStack(spacing: 6) {
                                Text("Ultimo controllo:")
                                    .font(.system(size: 13.5, weight: .bold))
                                    .foregroundColor(.shopDark)
                                Text(freshness)
                                    .font(.system(size: 13.5))
                                    .foregroundColor(current.isStaleOffer ? Color(red: 175/255, green: 105/255, blue: 15/255) : .shopTextMuted)
                            }
                        }

                        if !current.title.isEmpty && current.title.lowercased() != derived.cleanTitle.lowercased() {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Titolo catalogo fornitore:")
                                    .font(.system(size: 13.5, weight: .bold))
                                    .foregroundColor(.shopDark)
                                Text(current.title)
                                    .font(.system(size: 13))
                                    .foregroundColor(.shopTextMuted)
                            }
                        }
                    }

                    if !derived.activeVariantSizes.isEmpty {
                        HStack(alignment: .top, spacing: 6) {
                            Text(availableVariantOptions.count > 1 ? "Taglie disponibili (questo colore):" : "Taglie disponibili:")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundColor(.shopDark)
                            Text(derived.activeVariantSizes.joined(separator: ", "))
                                .font(.system(size: 13))
                                .foregroundColor(.shopTextMuted)
                                .lineLimit(2)
                        }
                    }
                }
                .padding(.bottom, 18)
            }

            Divider()
                .background(Color(red: 235/255, green: 236/255, blue: 240/255))
        }
    }

    // MARK: - 11. Consegna e resi Accordion (Real Store Policies from Supabase)

    private var deliveryAccordion: some View {
        let storeMeta = currentOffer.flatMap {
            DynamicCatalogRegistry.shared.storeItem(for: $0.store_id)
                ?? DynamicCatalogRegistry.shared.storeItem(for: $0.store_name)
        }
        let refundSummary = storeMeta?.refund_policy?.trimmingCharacters(in: .whitespacesAndNewlines)
        let shippingPolicy = storeMeta?.shipping_policy?.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 0) {
            Button(action: {
                ShopHaptics.tap()
                withAnimation(ShopMotion.gallerySpring) {
                    isDeliveryExpanded.toggle()
                }
            }) {
                HStack {
                    Text("Consegna e resi")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(.shopDark)

                    Spacer()

                    if !isDeliveryExpanded, let offer = currentOffer {
                        Text(offer.isFreeShipping ? "Sped. gratis" : offer.formattedShipping)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(offer.isFreeShipping ? .shopGreen : .shopTextMuted)
                            .padding(.trailing, 4)
                    }

                    Image(systemName: isDeliveryExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.shopDark)
                }
                .padding(.vertical, 18)
                .contentShape(Rectangle())
            }
            .buttonStyle(ShopCardPressStyle.row)

            if isDeliveryExpanded {
                VStack(alignment: .leading, spacing: 16) {
                    // Truck: Real Shipping Summary & Policy
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "box.truck.fill")
                            .font(.system(size: 16))
                            .foregroundColor(currentOffer?.isFreeShipping == true ? .shopGreen : .shopDark)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(currentOffer?.shippingSummaryLine ?? "Spedizione calcolata al check-out")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.shopDark)

                            if let policy = shippingPolicy, !policy.isEmpty {
                                Text(policy)
                                    .font(.system(size: 12.5))
                                    .foregroundColor(.shopTextMuted)
                            }
                        }
                    }

                    // Return Box: Real Store Refund Policy
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "arrow.uturn.backward.circle.fill")
                            .font(.system(size: 18))
                            .foregroundColor(.shopDark)

                        VStack(alignment: .leading, spacing: 3) {
                            Text("Reso e rimborso")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.shopDark)
                            Text(
                                (refundSummary != nil && !refundSummary!.isEmpty)
                                    ? refundSummary!
                                    : "Gestito direttamente da \(currentOffer?.store_name ?? "store partner") secondo i termini del rivenditore."
                            )
                            .font(.system(size: 12.5))
                            .foregroundColor(.shopTextMuted)
                        }
                    }

                    // Clean Grouped Action Links (zero pills)
                    VStack(spacing: 0) {
                        Button(action: { showingReturnPolicySheet = true }) {
                            HStack(spacing: 10) {
                                Image(systemName: "arrow.uturn.backward")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.shopTextMuted)
                                Text("Politica di reso")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundColor(.shopDark)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundColor(.shopTextMuted.opacity(0.75))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.leading, 14)

                        Button(action: { showingShippingInfoSheet = true }) {
                            HStack(spacing: 10) {
                                Image(systemName: "box.truck")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.shopTextMuted)
                                Text("Info spedizioni")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundColor(.shopDark)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundColor(.shopTextMuted.opacity(0.75))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if let offer = currentOffer {
                            Divider().padding(.leading, 14)

                            Button(action: {
                                navigateToStore = true
                            }) {
                                HStack(spacing: 10) {
                                    Image(systemName: "storefront")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundColor(.shopPurple)
                                    Text("Visita vetrina \(offer.store_name)")
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundColor(.shopPurple)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundColor(.shopPurple.opacity(0.75))
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .background(Color.shopSurface)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color.shopBorder.opacity(0.75), lineWidth: 1)
                    )
                }
                .padding(.bottom, 18)
            }

            Divider()
                .background(Color(red: 235/255, green: 236/255, blue: 240/255))
        }
    }

    // MARK: - 7. Streamlined Partner Comparison & Price History

    private var partnerOffersSection: some View {
        let bestId = bestMarketOffer?.id
        let filteredOffers = filteredSortedOffers
        let totalOfferCount = filteredOffers.count
        let displayedList = visibleSortedOffers

        return VStack(alignment: .leading, spacing: 14) {
            // Section Header
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(sortedOffers.count > 1 ? "Confronta prezzi" : "Offerta verificata")
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundColor(.shopDark)

                    if isHydratingOffers {
                        ProgressView()
                            .scaleEffect(0.7)
                            .tint(.shopPurple)
                    }

                    Spacer()

                    if let sz = selectedSize {
                        Text("Tg. \(sz)")
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .foregroundColor(.shopPurple)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.shopPurpleLight)
                            .clipShape(Capsule())
                    }
                }

                if distinctStoreCount > 1, let savings = product.cross_store_savings, savings > 1.0 {
                    Text("\(distinctStoreCount) negozi · Risparmi fino a \(ShopPriceFormat.formatCompact(savings))")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.shopGreen)
                } else {
                    Text("\(distinctStoreCount) \(distinctStoreCount == 1 ? "negozio" : "negozi") · Ordinate per prezzo totale")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.shopTextMuted)
                }
            }
            .padding(.top, 16)

            // Colorway Offer Filter Pills
            if canFilterOffersByColor {
                let isColorFiltered = effectiveFilterToCurrentColor
                HStack(spacing: 8) {
                    Button(action: {
                        ShopHaptics.tick()
                        withAnimation(ShopMotion.pillSlide) {
                            userSelectedOffersFilter = true
                        }
                    }) {
                        Text("Questo colore (\(derived.sameVariantOfferIndices.count))")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundColor(isColorFiltered ? .white : .shopDark.opacity(0.78))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(isColorFiltered ? Color.shopPurple : Color.shopSurfaceElevated)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button(action: {
                        ShopHaptics.tick()
                        withAnimation(ShopMotion.pillSlide) {
                            userSelectedOffersFilter = false
                        }
                    }) {
                        Text("Tutti i colori (\(sortedOffers.count))")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundColor(!isColorFiltered ? .white : .shopDark.opacity(0.78))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(!isColorFiltered ? Color.shopPurple : Color.shopSurfaceElevated)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Spacer()
                }
            }

            // Compact Comparison Rows
            VStack(spacing: 10) {
                ForEach(displayedList, id: \.offer.id) { item in
                    let index = item.index
                    let offer = item.offer
                    let hasSize = item.hasSize
                    let isSelected = (index == selectedOfferIndex)
                    let isBest = (offer.id == bestId)
                    let trust = StoreRatingHelper.trustDisplay(for: offer.store_name, storeId: offer.store_id)
                    let outboundUrl = APIService.shared.outboundRedirectURL(
                        targetUrl: offer.url,
                        storeId: offer.store_id,
                        offerId: offer.id,
                        source: "partner_offers_list"
                    )

                    HStack(alignment: .center, spacing: 11) {
                        // Store Logo or Colorway Thumbnail when showing all colors
                        if !effectiveFilterToCurrentColor && hasMultipleDistinctOfferImages,
                           let imgStr = offer.image_url?.trimmingCharacters(in: .whitespacesAndNewlines),
                           let thumbUrl = URL(string: imgStr) {
                            ShopCachedAsyncImage(url: thumbUrl, maxPixelSize: 180) { phase in
                                if let img = phase.image {
                                    img
                                        .resizable()
                                        .scaledToFit()
                                        .padding(4)
                                } else {
                                    ShopSkeletonBlock(cornerRadius: 10)
                                }
                            }
                            .frame(width: 42, height: 42)
                            .background(Color.shopSurface)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(isSelected ? Color.shopPurple : Color.shopBorder, lineWidth: isSelected ? 1.5 : 0.8)
                            )
                        } else {
                            ShopStoreLogo(storeName: offer.store_name, showVerified: false, showLabel: false, size: 36)
                        }

                        // Store Name, Size/Color Status & Shipping/Trust
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Text(offer.store_name)
                                    .font(.system(size: 14.5, weight: .bold, design: .rounded))
                                    .foregroundColor(.shopDark)
                                    .lineLimit(1)

                                Image(systemName: "checkmark.seal.fill")
                                    .font(.system(size: 11))
                                    .foregroundColor(.shopPurple)

                                if isBest && sortedOffers.count > 1 {
                                    Text("Migliore")
                                        .font(.system(size: 10, weight: .bold, design: .rounded))
                                        .foregroundColor(.shopGreen)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.shopGreenLight)
                                        .clipShape(Capsule())
                                }
                            }

                            if offer.in_stock == false {
                                Text("Esaurito")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundColor(.shopRed)
                                    .lineLimit(1)
                            } else if let sz = selectedSize {
                                if hasSize {
                                    Text("Tg. \(sz) disp.")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundColor(.shopGreen)
                                        .lineLimit(1)
                                } else if !offer.hasKnownSizes {
                                    Text("Tg. \(sz) da verificare")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundColor(Color(red: 168/255, green: 102/255, blue: 18/255))
                                        .lineLimit(1)
                                } else {
                                    Text("Tg. \(sz) esaurita")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundColor(.shopTextMuted)
                                        .lineLimit(1)
                                }
                            } else if !effectiveFilterToCurrentColor, let v = offer.displayVariant, !v.isEmpty {
                                Text(v)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(.shopTextMuted)
                                    .lineLimit(1)
                            } else if offer.hasKnownSizes {
                                Text("\(offer.normalizedSizes().count) taglie disp.")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(.shopTextMuted)
                                    .lineLimit(1)
                            } else {
                                Text("Taglie da verificare")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(.shopTextMuted)
                                    .lineLimit(1)
                            }

                            HStack(spacing: 4) {
                                Text(offer.isFreeShipping ? "Sped. gratis" : offer.formattedShipping)
                                    .font(.system(size: 11.5, weight: offer.isFreeShipping ? .semibold : .regular))
                                    .foregroundColor(offer.isFreeShipping ? .shopGreen : .shopTextMuted)
                                    .lineLimit(1)

                                Text("·")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.shopTextMuted)

                                if let ratingText = trust.ratingText {
                                    HStack(spacing: 2) {
                                        Image(systemName: "star.fill")
                                            .font(.system(size: 9))
                                            .foregroundColor(.shopOrange)
                                        Text(ratingText)
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundColor(.shopDark)
                                    }
                                } else {
                                    Text(trust.badgeText)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundColor(.shopTextMuted)
                                        .lineLimit(1)
                                }
                            }
                        }

                        Spacer(minLength: 4)

                        // Price + Compact "Vai ↗" Action Capsule
                        VStack(alignment: .trailing, spacing: 5) {
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                if let orig = offer.formattedOriginalPrice {
                                    Text(orig)
                                        .font(.system(size: 11))
                                        .strikethrough()
                                        .foregroundColor(.shopTextMuted)
                                }

                                Text(offer.formattedPrice)
                                    .font(.system(size: 16.5, weight: .heavy, design: .rounded))
                                    .foregroundColor(.shopDark)
                            }

                            Link(destination: outboundUrl) {
                                HStack(spacing: 3) {
                                    Text("Vai")
                                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 9.5, weight: .bold))
                                }
                                .foregroundColor((isBest && hasSize) ? .white : .shopDark)
                                .padding(.horizontal, 12)
                                .frame(height: 28)
                                .background((isBest && hasSize) ? Color.shopPurple : Color.shopSurfaceElevated)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(ShopCardPressStyle.pill)
                        }
                    }
                    .padding(12)
                    .background(isSelected ? Color.shopPurpleLight.opacity(0.22) : Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(isSelected ? Color.shopPurple : Color.shopBorder, lineWidth: isSelected ? 1.5 : 1)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        ShopHaptics.tick()
                        withAnimation(ShopMotion.pillSlide) {
                            userHasManuallySelectedOffer = true
                            selectedOfferIndex = index
                            selectedVariant = offer.displayVariant
                            if let sz = selectedSize, !offer.hasSize(sz) && offer.hasKnownSizes {
                                selectedSize = nil
                                unavailableSizeInquiry = sz
                            } else {
                                unavailableSizeInquiry = nil
                            }
                            refreshDerivedState()
                        }
                    }
                }

                // Subtle 2-row skeleton placeholder while fetching additional partner stores
                if isHydratingOffers && sortedOffers.count <= 1 {
                    ForEach(0..<2, id: \.self) { _ in
                        HStack(spacing: 11) {
                            ShopSkeletonBlock(cornerRadius: 10, width: 36, height: 36)
                            VStack(alignment: .leading, spacing: 6) {
                                ShopSkeletonBlock(cornerRadius: 6, width: 120, height: 13)
                                ShopSkeletonBlock(cornerRadius: 6, width: 85, height: 10)
                            }
                            Spacer()
                            ShopSkeletonBlock(cornerRadius: 8, width: 58, height: 20)
                        }
                        .padding(12)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(Color.shopBorder.opacity(0.75), lineWidth: 1)
                        )
                    }
                }

                // Expand / Collapse Button for large multi-variant clusters (> 5 offers)
                if totalOfferCount > 5 {
                    Button(action: {
                        ShopHaptics.tap()
                        withAnimation(ShopMotion.gallerySpring) {
                            isExpandedOffers.toggle()
                        }
                    }) {
                        HStack(spacing: 6) {
                            Text(
                                isExpandedOffers
                                    ? "Mostra meno offerte"
                                    : "Mostra tutte le \(totalOfferCount) offerte (+\(totalOfferCount - displayedList.count))"
                            )
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                            Image(systemName: isExpandedOffers ? "chevron.up" : "chevron.down")
                                .font(.system(size: 11.5, weight: .bold))
                        }
                        .foregroundColor(.shopPurple)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(Color.shopPurpleLight.opacity(0.65))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(ShopCardPressStyle.pill)
                }
            }
            .padding(.bottom, 4)

            // Price History Card (only rendered when >=2 real daily observations exist)
            if let history = priceHistory, PriceHistorySectionView.hasChartData(for: history) {
                PriceHistorySectionView(history: history, onRequestPriceAlert: {
                    showingAlertSheet = true
                })
            } else if isLoadingPriceHistory {
                HStack(spacing: 8) {
                    ProgressView()
                        .scaleEffect(0.75)
                        .tint(.shopPurple)
                    Text("Caricamento storico prezzi...")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.shopTextMuted)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .background(Color.shopSurface)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.shopBorder.opacity(0.8), lineWidth: 1)
                )
            }

            Divider()
                .background(Color(red: 235/255, green: 236/255, blue: 240/255))
                .padding(.top, 8)
        }
    }

    // MARK: - 12. Recommendations Section ("Potrebbe piacerti anche")

    @ViewBuilder
    private var recommendationsSection: some View {
        if !relatedProducts.isEmpty || isLoadingRelated {
            VStack(alignment: .leading, spacing: 16) {
                Text("Potrebbe piacerti anche")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(.shopDark)
                    .padding(.horizontal, 16)

                if isLoadingRelated && relatedProducts.isEmpty {
                    HStack(spacing: 14) {
                        ShopSkeletonBlock(cornerRadius: 18, height: 210)
                        ShopSkeletonBlock(cornerRadius: 18, height: 210)
                    }
                    .padding(.horizontal, 16)
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 18) {
                        ForEach(relatedProducts) { item in
                            NavigationLink(destination: ShopLazyView(ProductDetailView(product: item))) {
                                ShopRelatedProductCard(product: item)
                            }
                            .buttonStyle(ShopCardPressStyle.card)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    // MARK: - Data Fetching

    private func waitForTransitionSettle(until deadline: ContinuousClock.Instant) async {
        let now = ContinuousClock.now
        if now < deadline {
            try? await Task.sleep(until: deadline, clock: .continuous)
        }
    }

    private func shouldHydrateOffers() -> Bool {
        guard !hasHydratedOffers else { return false }
        let candidateProductId = initialTappedOffer?.product_id ?? product.offers.first?.product_id ?? product.id_val
        let hasPid = candidateProductId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let hasUrl = initialTappedOfferURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        return hasPid || hasUrl
    }

    private func fetchHydratedProductOffMain() async -> MatchedProduct? {
        let candidateProductId = initialTappedOffer?.product_id ?? product.offers.first?.product_id ?? product.id_val ?? ""
        let pid = candidateProductId.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasUrl = initialTappedOfferURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        guard !pid.isEmpty || hasUrl else {
            return nil
        }
        return await SupabaseManager.shared.fetchHydratedProductDirect(
            productId: pid,
            preferredOfferUrl: initialTappedOfferURL,
            preferredStoreId: initialTappedStoreId
        )
    }

    @ViewBuilder
    private var liveVerificationPill: some View {
        switch liveVerifyState {
        case .checking:
            HStack(spacing: 4) {
                ProgressView()
                    .scaleEffect(0.6)
                    .tint(.shopPurple)
                Text("Live")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundColor(.shopPurple)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.shopPurpleLight)
            .clipShape(Capsule())
        case .verifiedNow, .updatedLive:
            Button(action: {
                ShopHaptics.tap()
                Task { await performLiveVerificationIfNeeded(force: true) }
            }) {
                HStack(spacing: 3) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 10, weight: .bold))
                    Text(liveVerifyState == .updatedLive ? "Aggiornato" : "Live OK")
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                }
                .foregroundColor(.shopGreen)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.shopGreen.opacity(0.12))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Verifica nuovamente disponibilità live")
        case .soldOut:
            EmptyView()
        case .idle:
            Button(action: {
                ShopHaptics.tap()
                Task { await performLiveVerificationIfNeeded(force: true) }
            }) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.shopTextMuted)
                    .frame(width: 24, height: 24)
                    .background(Color.shopSurface)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Aggiorna taglie e prezzo live")
        }
    }

    @ViewBuilder
    private var soldOutOfferBanner: some View {
        let storeName = currentOffer?.store_name ?? "questo negozio"
        let altOffer = product.offers.first(where: { $0.in_stock != false && $0.id != currentOffer?.id })
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.orange)

            VStack(alignment: .leading, spacing: 2) {
                Text("Offerta esaurita su \(storeName)")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundColor(.shopDark)
                if let alt = altOffer {
                    Text("Disponibile su \(alt.store_name) a \(alt.formattedPrice)")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.shopTextMuted)
                } else {
                    Text("Verifica su un altro rivenditore o salva per monitorare il riassortimento.")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.shopTextMuted)
                }
            }

            Spacer(minLength: 4)

            if let alt = altOffer {
                Button(action: {
                    ShopHaptics.tap()
                    if let idx = product.offers.firstIndex(where: { $0.id == alt.id }) {
                        withAnimation(ShopMotion.pillSlide) {
                            selectedOfferIndex = idx
                            selectedVariant = alt.displayVariant
                            unavailableSizeInquiry = nil
                            refreshDerivedState()
                        }
                    }
                }) {
                    Text("Passa")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color.shopPurple)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(11)
        .background(Color.orange.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.orange.opacity(0.28), lineWidth: 1)
        )
    }

    private func offerNeedsLiveCheck(_ offer: Offer?) -> Bool {
        guard let offer else { return false }
        if (offer.available_sizes ?? []).count <= 1 { return true }
        guard let checkedRaw = offer.last_checked_at?.trimmingCharacters(in: .whitespacesAndNewlines),
              !checkedRaw.isEmpty,
              let checkedDate = FastDateFormatters.parseISO(checkedRaw) else {
            return true
        }
        return Date().timeIntervalSince(checkedDate) > 15 * 60
    }

    private func performLiveVerificationIfNeeded(force: Bool) async {
        let activeOffer = await MainActor.run { currentOffer ?? product.offers.first }
        guard let targetOffer = activeOffer else { return }
        if !force && !offerNeedsLiveCheck(targetOffer) {
            await MainActor.run {
                if self.liveVerifyState == .idle {
                    self.liveVerifyState = targetOffer.in_stock == false ? .soldOut : .verifiedNow
                }
            }
            return
        }

        let indicatorTask = Task {
            if !force {
                try? await Task.sleep(for: .milliseconds(350))
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.liveVerifyState = .checking
            }
        }

        let resp = await APIService.shared.verifyOfferLive(
            productId: targetOffer.product_id ?? product.id_val,
            storeId: targetOffer.store_id,
            offerUrl: targetOffer.url,
            force: force,
            maxAgeMinutes: 15
        )
        indicatorTask.cancel()
        guard !Task.isCancelled else { return }

        await MainActor.run {
            if let liveCoupons = resp?.coupons, !liveCoupons.isEmpty {
                self.couponManager.mergeLiveCoupons(liveCoupons)
            }
            guard let resp, resp.verified else {
                self.liveVerifyState = .idle
                return
            }

            // If DB data was already fresh, don't overwrite sanitized offers or reset user selection
            guard resp.refreshed, let verifiedOffer = resp.offer else {
                self.liveVerifyState = (self.currentOffer?.in_stock == false) ? .soldOut : .verifiedNow
                return
            }

            let activeUrlNow = self.currentOffer?.url
            let targetIsStillActive = Offer.urlsMatch(activeUrlNow, targetOffer.url)
            var updatedOffers = self.product.offers

            if let idx = updatedOffers.firstIndex(where: { Offer.urlsMatch($0.url, verifiedOffer.url) || Offer.urlsMatch($0.url, targetOffer.url) }) {
                let existing = updatedOffers[idx]
                // Merge ONLY live-verified fields, preserving sanitized title, brand, variant_name, and images
                updatedOffers[idx] = Offer(
                    store_id: existing.store_id,
                    store_name: existing.store_name,
                    product_id: verifiedOffer.product_id ?? existing.product_id,
                    title: existing.title,
                    brand: existing.brand,
                    price: verifiedOffer.price > 0 ? verifiedOffer.price : existing.price,
                    original_price: verifiedOffer.original_price,
                    discount_pct: verifiedOffer.discount_pct,
                    savings: verifiedOffer.savings,
                    url: existing.url,
                    image_url: existing.image_url,
                    gallery_images: existing.gallery_images,
                    available_sizes: verifiedOffer.in_stock == false
                        ? []
                        : ((verifiedOffer.available_sizes?.isEmpty == false) ? verifiedOffer.available_sizes : existing.available_sizes),
                    variant_name: existing.variant_name,
                    in_stock: verifiedOffer.in_stock ?? existing.in_stock,
                    shipping_cost: verifiedOffer.shipping_cost ?? existing.shipping_cost,
                    total_price: verifiedOffer.total_price ?? existing.total_price,
                    is_free_shipping: verifiedOffer.is_free_shipping ?? existing.is_free_shipping,
                    shipping_label: verifiedOffer.shipping_label ?? existing.shipping_label,
                    free_shipping_threshold: verifiedOffer.free_shipping_threshold ?? existing.free_shipping_threshold,
                    courier: verifiedOffer.courier ?? existing.courier,
                    last_checked_at: verifiedOffer.last_checked_at ?? resp.checked_at ?? existing.last_checked_at
                )
            } else {
                updatedOffers.insert(verifiedOffer, at: 0)
            }

            updatedOffers.sort { $0.calculatedTotalPrice < $1.calculatedTotalPrice }

            // Preserve whatever offer is CURRENTLY active on screen (never undo a user switch made during fetch)
            let preserveUrl = activeUrlNow ?? targetOffer.url
            let newIdx = updatedOffers.firstIndex(where: { Offer.urlsMatch($0.url, preserveUrl) })
                ?? (self.product.offers.indices.contains(self.selectedOfferIndex) ? min(self.selectedOfferIndex, max(0, updatedOffers.count - 1)) : 0)
            let newCurrent = updatedOffers.indices.contains(newIdx) ? updatedOffers[newIdx] : updatedOffers.first

            let activePrices = updatedOffers.filter { $0.in_stock != false && $0.price > 0 }.map(\.price)
            let minP = activePrices.min() ?? self.product.best_price
            let maxP = activePrices.max() ?? self.product.highest_price
            let storeCount = Set(updatedOffers.filter { $0.in_stock != false }.map { $0.store_id.lowercased() }).count
            let savings: Double? = {
                if let mn = minP, let mx = maxP, storeCount > 1, mx - mn > 1.0 { return mx - mn }
                return nil
            }()

            let refreshedProduct = MatchedProduct(
                id_val: self.product.id_val,
                canonical_name: self.product.canonical_name,
                brand: self.product.brand,
                category: self.product.category,
                image_url: self.product.image_url,
                gallery_images: self.product.gallery_images,
                gender: self.product.gender,
                offers: updatedOffers,
                best_price: minP,
                highest_price: maxP,
                cross_store_savings: savings
            )

            SupabaseManager.shared.updateCachedHydratedProduct(refreshedProduct)

            withAnimation(ShopMotion.pillSlide) {
                self.product = refreshedProduct
                self.selectedOfferIndex = newIdx
                if targetIsStillActive {
                    if let sel = self.selectedSize,
                       let nc = newCurrent,
                       nc.hasKnownSizes,
                       !nc.hasSize(sel) {
                        self.selectedSize = nil
                    }
                    if newCurrent?.in_stock == false {
                        self.liveVerifyState = .soldOut
                    } else {
                        self.liveVerifyState = .updatedLive
                    }
                } else {
                    self.liveVerifyState = (newCurrent?.in_stock == false) ? .soldOut : .verifiedNow
                }
                self.refreshDerivedState()
            }
        }
    }

    @MainActor
    private func applyHydratedProductResult(_ hydrated: MatchedProduct?) {
        guard let hydrated else {
            self.isHydratingOffers = false
            self.hasHydratedOffers = true
            return
        }

        // Capture user's active selection before merging in case they switched colorway/store during hydration
        let userActiveUrl = userHasManuallySelectedOffer ? currentOffer?.url : nil

        // Ensure the exact offer tapped by the user is NEVER dropped (even if the cluster has >80 offers)
        var mergedOffers = hydrated.offers
        if let tapped = initialTappedOffer,
           !mergedOffers.contains(where: { Offer.urlsMatch($0.url, tapped.url) }) {
            mergedOffers.append(tapped)
            mergedOffers.sort { $0.calculatedTotalPrice < $1.calculatedTotalPrice }
        }

        // Preserve user's manual switch if made during hydration; otherwise lock onto the tapped store/offer
        let anchorUrl = userActiveUrl ?? initialTappedOfferURL
        let tappedStoreLow = initialTappedStoreId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let tappedImgNorm = initialTappedOffer?.image_url?.trimmingCharacters(in: .whitespacesAndNewlines)
        var targetIdx = 0
        if let anchorUrl,
           let exactIdx = mergedOffers.firstIndex(where: { Offer.urlsMatch($0.url, anchorUrl) }) {
            targetIdx = exactIdx
        } else if let tappedStoreLow, !tappedStoreLow.isEmpty,
                  let tappedImgNorm, !tappedImgNorm.isEmpty,
                  let storeImgIdx = mergedOffers.firstIndex(where: {
                      $0.store_id.lowercased() == tappedStoreLow
                          && $0.image_url?.trimmingCharacters(in: .whitespacesAndNewlines) == tappedImgNorm
                  }) {
            targetIdx = storeImgIdx
        } else if let tappedStoreLow, !tappedStoreLow.isEmpty,
                  let tappedPrice = initialTappedOffer?.price,
                  let storePriceIdx = mergedOffers.firstIndex(where: {
                      $0.store_id.lowercased() == tappedStoreLow && abs($0.price - tappedPrice) <= 0.50
                  }) {
            targetIdx = storePriceIdx
        } else if let tappedStoreLow, !tappedStoreLow.isEmpty,
                  let storeIdx = mergedOffers.firstIndex(where: { $0.store_id.lowercased() == tappedStoreLow }) {
            targetIdx = storeIdx
        }

        let targetOffer = mergedOffers.indices.contains(targetIdx) ? mergedOffers[targetIdx] : mergedOffers.first
        let minPrice = mergedOffers.map(\.price).min() ?? hydrated.best_price
        let maxPrice = mergedOffers.map(\.price).max() ?? hydrated.highest_price
        let distinctStoreCount = Set(mergedOffers.map { $0.store_id.lowercased() }).count
        let crossSavings: Double? = {
            if let mn = minPrice, let mx = maxPrice, distinctStoreCount > 1, mx - mn > 1.0 {
                return mx - mn
            }
            return hydrated.cross_store_savings
        }()

        let finalProduct = MatchedProduct(
            id_val: hydrated.id_val,
            canonical_name: hydrated.canonical_name,
            brand: hydrated.brand,
            category: hydrated.category ?? product.category,
            image_url: targetOffer?.allImages.first ?? hydrated.image_url,
            gallery_images: hydrated.gallery_images,
            gender: hydrated.gender,
            offers: mergedOffers,
            best_price: minPrice,
            highest_price: maxPrice,
            cross_store_savings: crossSavings
        )

        self.product = finalProduct
        self.selectedOfferIndex = targetIdx
        self.selectedVariant = targetOffer?.displayVariant
        if self.selectedSize == nil, let pref = self.userPreferredSize,
           targetOffer?.hasSize(pref) == true {
            self.selectedSize = pref
        }
        self.isHydratingOffers = false
        self.hasHydratedOffers = true
        self.refreshDerivedState()
    }

    private func fetchPriceHistoryOffMain() async -> PriceHistoryResponse? {
        let resolvedPid = product.offers.first?.product_id ?? product.id_val
        let preloaded = SupabaseManager.shared.cachedHydratedOfferSnapshots(productId: resolvedPid)
        return try? await SupabaseManager.shared.fetchPriceHistoryDirect(
            canonicalName: product.canonical_name,
            productId: resolvedPid,
            preloadedOffers: preloaded
        )
    }

    private func loadRelatedProducts() async {
        guard relatedProducts.isEmpty else { return }
        let resolvedPid = product.offers.first?.product_id ?? product.id_val
        if let cached = SupabaseManager.shared.cachedRelatedProducts(productId: resolvedPid, canonicalName: product.canonical_name), !cached.isEmpty {
            await MainActor.run {
                self.relatedProducts = Array(cached.prefix(8))
                self.isLoadingRelated = false
            }
            return
        }
        await MainActor.run { isLoadingRelated = true }

        let refPrice = currentOffer?.price ?? product.best_price
        let fetched = await SupabaseManager.shared.fetchRelatedProductsDirect(
            excludingProductId: resolvedPid,
            excludingCanonicalName: product.canonical_name,
            category: product.category,
            brand: product.effectiveBrand,
            gender: product.gender,
            referencePrice: refPrice,
            limit: 8
        )

        let limited = Array(fetched.prefix(8))
        let prefetchUrls = limited.compactMap { URL(string: $0.cardImageUrl ?? "") }
        ImageCacheManager.shared.prefetch(urls: prefetchUrls, maxPixelSize: 400)
        await MainActor.run {
            self.relatedProducts = limited
            self.isLoadingRelated = false
        }
    }
}

// MARK: - Recommended Product Card (Screenshot 4)

struct ShopRelatedProductCard: View {
    let product: MatchedProduct

    private var displayOffer: Offer? {
        product.primaryOffer
    }

    private var badge: ShopProductCardBadge? {
        guard (displayOffer?.discount_pct ?? 0) >= 5,
              let badgeText = displayOffer?.discountBadge else {
            return nil
        }
        return .discount(badgeText)
    }

    var body: some View {
        ShopProductCardShell(
            imageUrl: product.cardImageUrl,
            maxPixelSize: 500,
            imageHeight: 164,
            surface: .shopSurface,
            badge: badge,
            subtitle: displayOffer?.store_name,
            title: product.cleanTitle,
            titleLines: 2,
            currentPrice: displayOffer?.price ?? product.best_price ?? 0,
            originalPrice: displayOffer?.original_price,
            trailingImageAction: {
                ShopWishlistHeartButton(product: product, style: .whiteRing)
            }
        )
    }
}

// MARK: - Price History & Market Intelligence Chart Card

struct PriceHistorySectionView: View {
    let history: PriceHistoryResponse
    var onRequestPriceAlert: (() -> Void)? = nil

    let realDailyTrendPoints: [PriceHistoryPoint]
    private let hasRealChartData: Bool
    private let chartMinPrice: Double
    private let chartMaxPrice: Double

    @State private var selectedChartDate: Date? = nil

    private static let scrubDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "it_IT")
        f.dateFormat = "d MMM yyyy"
        return f
    }()

    static func hasChartData(for history: PriceHistoryResponse) -> Bool {
        var seenDays = Set<String>()
        for pt in history.history_points {
            seenDays.insert(FastDateFormatters.utcDayKey(for: pt.parsedDate))
            if seenDays.count >= 2 { return true }
        }
        return false
    }

    init(history: PriceHistoryResponse, onRequestPriceAlert: (() -> Void)? = nil) {
        self.history = history
        self.onRequestPriceAlert = onRequestPriceAlert

        var byDay: [String: PriceHistoryPoint] = [:]
        for pt in history.history_points {
            let dayKey = FastDateFormatters.utcDayKey(for: pt.parsedDate)
            if let existing = byDay[dayKey] {
                if pt.price < existing.price {
                    byDay[dayKey] = pt
                }
            } else {
                byDay[dayKey] = pt
            }
        }
        let sortedPoints = byDay.values.sorted(by: { $0.parsedDate < $1.parsedDate })
        self.realDailyTrendPoints = sortedPoints
        self.hasRealChartData = sortedPoints.count >= 2

        let prices = sortedPoints.map(\.price)
        let minP = prices.min() ?? history.lowest_price
        let maxP = prices.max() ?? history.highest_price
        let cMin = max(0, minP * 0.92)
        self.chartMinPrice = cMin
        self.chartMaxPrice = max(maxP * 1.06, cMin + 1.0)
    }

    private var activeScrubPoint: PriceHistoryPoint? {
        guard let target = selectedChartDate else { return nil }
        return realDailyTrendPoints.min {
            abs($0.parsedDate.timeIntervalSince(target)) < abs($1.parsedDate.timeIntervalSince(target))
        }
    }

    private func formattedScrubDate(_ date: Date) -> String {
        Self.scrubDateFormatter.string(from: date)
    }

    var body: some View {
        if !hasRealChartData {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 16) {
                // 1. Top Header: Title, Lowest Price & Badges
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("Storico prezzi")
                                .font(.system(size: 15.5, weight: .bold, design: .rounded))
                                .foregroundColor(.shopDark)

                            if history.is_all_time_low {
                                HStack(spacing: 3) {
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 9.5, weight: .bold))
                                    Text("Minimo storico")
                                        .font(.system(size: 11, weight: .bold))
                                }
                                .foregroundColor(.shopPurple)
                            }
                        }

                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(activeScrubPoint?.formattedPrice ?? history.formattedLowestPrice)
                                .font(.system(size: 24, weight: .heavy, design: .rounded))
                                .foregroundColor(activeScrubPoint != nil ? .shopPurple : .shopDark)
                                .contentTransition(.numericText(value: activeScrubPoint?.price ?? history.lowest_price))
                                .animation(ShopMotion.stickyChrome, value: activeScrubPoint?.id)

                            Text(
                                activeScrubPoint.map {
                                    "\(formattedScrubDate($0.parsedDate)) · \($0.store_name)"
                                } ?? "\(realDailyTrendPoints.count) rilevazioni reali"
                            )
                            .font(.system(size: 12, weight: activeScrubPoint != nil ? .semibold : .medium))
                            .foregroundColor(activeScrubPoint != nil ? .shopDark : .shopTextMuted)
                            .lineLimit(1)
                        }
                    }

                    Spacer()

                    if let dropPct = history.price_drop_percentage, dropPct > 1 {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 10, weight: .bold))
                            Text("-\(Int(dropPct.rounded()))%")
                                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                        }
                        .foregroundColor(.shopGreen)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.shopGreenLight)
                        .clipShape(Capsule())
                    }
                }

                // 2. Metrics Bar: Minimo | Media | Massimo
                HStack(spacing: 8) {
                    metricPill(
                        label: "Minimo",
                        value: history.formattedLowestPrice,
                        icon: "arrow.down.right",
                        iconColor: .shopGreen,
                        bgColor: Color.shopGreenLight.opacity(0.4)
                    )

                    metricPill(
                        label: "Media",
                        value: history.formattedAveragePrice,
                        icon: "chart.bar.fill",
                        iconColor: .shopPurple,
                        bgColor: Color(red: 246/255, green: 247/255, blue: 250/255)
                    )

                    metricPill(
                        label: "Massimo",
                        value: history.formattedHighestPrice,
                        icon: "arrow.up.right",
                        iconColor: .shopTextMuted,
                        bgColor: Color(red: 246/255, green: 247/255, blue: 250/255)
                    )
                }

                // 3. Swift Chart (real multi-day history)
                VStack(spacing: 0) {
                    Chart {
                        ForEach(realDailyTrendPoints) { point in
                            AreaMark(
                                x: .value("Data", point.parsedDate),
                                y: .value("Prezzo", point.price)
                            )
                            .interpolationMethod(.monotone)
                            .foregroundStyle(
                                LinearGradient(
                                    colors: [
                                        Color.shopPurple.opacity(0.24),
                                        Color.shopPurple.opacity(0.06),
                                        Color.shopPurple.opacity(0.0)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )

                            LineMark(
                                x: .value("Data", point.parsedDate),
                                y: .value("Prezzo", point.price)
                            )
                            .interpolationMethod(.monotone)
                            .lineStyle(StrokeStyle(lineWidth: 2.6))
                            .foregroundStyle(Color.shopPurple)

                            PointMark(
                                x: .value("Data", point.parsedDate),
                                y: .value("Prezzo", point.price)
                            )
                            .foregroundStyle(Color.shopPurple)
                            .symbolSize(CGSize(width: 5, height: 5))
                        }

                        RuleMark(y: .value("Media", history.average_price))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            .foregroundStyle(Color.secondary.opacity(0.35))
                            .annotation(position: .top, alignment: .trailing) {
                                Text("Media \(history.formattedAveragePrice)")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundColor(.secondary)
                                    .padding(.trailing, 4)
                            }

                        if let active = activeScrubPoint {
                            RuleMark(x: .value("Data", active.parsedDate))
                                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                                .foregroundStyle(Color.shopPurple.opacity(0.65))

                            PointMark(
                                x: .value("Data", active.parsedDate),
                                y: .value("Prezzo", active.price)
                            )
                            .foregroundStyle(Color.shopPurple.opacity(0.22))
                            .symbolSize(160)

                            PointMark(
                                x: .value("Data", active.parsedDate),
                                y: .value("Prezzo", active.price)
                            )
                            .foregroundStyle(Color.shopPurple)
                            .symbolSize(64)
                        }
                    }
                    .chartXSelection(value: $selectedChartDate)
                    .onChange(of: activeScrubPoint?.id) { _, newId in
                        if newId != nil {
                            ShopHaptics.tick()
                        }
                    }
                    .chartYScale(domain: chartMinPrice...chartMaxPrice)
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
                                .foregroundStyle(Color.black.opacity(0.04))
                            AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(Color.shopTextMuted)
                        }
                    }
                    .chartYAxis {
                        AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                                .foregroundStyle(Color.black.opacity(0.04))
                            AxisValueLabel {
                                if let dbl = value.as(Double.self) {
                                    Text("€\(Int(dbl))")
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(Color.shopTextMuted)
                                }
                            }
                        }
                    }
                    .frame(height: 155)
                    .padding(.top, 4)
                }

                // 4. Market Advice Insight + Quick Price Alert Action
                HStack(spacing: 8) {
                    Image(systemName: history.is_all_time_low ? "sparkles" : "shield.checkmark.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(history.is_all_time_low ? .shopPurple : .shopGreen)

                    Text(history.is_all_time_low ?
                         "Minimo storico registrato tra i partner monitorati." :
                         (history.formattedSavingsVsAverage != nil ? "Prezzo attuale \(history.formattedSavingsVsAverage!)." : "Andamento monitorato tra i rivenditori partner.")
                    )
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.shopDark.opacity(0.85))
                    .lineLimit(2)

                    Spacer(minLength: 4)

                    if let onAlert = onRequestPriceAlert {
                        Button(action: {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onAlert()
                        }) {
                            Image(systemName: "bell.badge.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.shopPurple)
                                .frame(width: 30, height: 30)
                                .background(Color.white)
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Imposta avviso di prezzo")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(history.is_all_time_low ? Color.shopPurpleLight.opacity(0.6) : Color(red: 246/255, green: 247/255, blue: 250/255))
                .cornerRadius(12)
            }
            .padding(16)
            .background(Color.white)
            .cornerRadius(20)
            .overlay(
                RoundedRectangle(cornerRadius: 20)
                    .stroke(Color(red: 232/255, green: 233/255, blue: 238/255), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.03), radius: 6, x: 0, y: 2)
        }
    }

    private func metricPill(label: String, value: String, icon: String, iconColor: Color, bgColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                Text(label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(.shopTextMuted)
                Spacer()
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundColor(iconColor)
            }

            Text(value)
                .font(.system(size: 14.5, weight: .bold, design: .rounded))
                .foregroundColor(.shopDark)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bgColor)
        .cornerRadius(12)
    }
}

// MARK: - Helper Sheets

struct ReturnPolicySheetView: View {
    let storeId: String?
    let storeName: String
    @Environment(\.dismiss) private var dismiss

    private var storeMeta: ActiveStoreItem? {
        DynamicCatalogRegistry.shared.storeItem(for: storeId ?? storeName)
            ?? DynamicCatalogRegistry.shared.storeItem(for: storeName)
    }

    var body: some View {
        let realPolicy = storeMeta?.refund_policy?.trimmingCharacters(in: .whitespacesAndNewlines)

        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.uturn.backward.circle.fill")
                            .font(.system(size: 32))
                            .foregroundColor(.shopPurple)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Politica di reso")
                                .font(.system(size: 18, weight: .bold))
                            Text(storeName)
                                .font(.system(size: 13))
                                .foregroundColor(.shopTextMuted)
                        }
                    }
                    .padding(.top, 8)

                    Divider()

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Condizioni di \(storeName)")
                            .font(.system(size: 15, weight: .bold))

                        if let policy = realPolicy, !policy.isEmpty {
                            Text(policy)
                                .font(.system(size: 14.5, weight: .medium))
                                .foregroundColor(.shopDark)
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.shopSurface)
                                .cornerRadius(14)
                        }

                        Text("• Il prodotto deve essere restituito integro, non utilizzato e con confezione e cartellini originali.")
                            .font(.system(size: 14))
                            .foregroundColor(.shopTextMuted)

                        Text("• Il reso e il rimborso vengono gestiti direttamente da \(storeName) secondo i termini indicati sul sito ufficiale.")
                            .font(.system(size: 14))
                            .foregroundColor(.shopTextMuted)
                    }

                    Spacer()
                }
                .padding(20)
            }
            .navigationTitle("Politica di Reso")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Chiudi") { dismiss() }
                        .foregroundColor(.shopDark)
                }
            }
        }
    }
}

struct ShippingInfoSheetView: View {
    let storeId: String?
    let storeName: String
    let offer: Offer?
    @Environment(\.dismiss) private var dismiss

    private var storeMeta: ActiveStoreItem? {
        DynamicCatalogRegistry.shared.storeItem(for: storeId ?? offer?.store_id ?? storeName)
            ?? DynamicCatalogRegistry.shared.storeItem(for: storeName)
    }

    var body: some View {
        let realPolicy = storeMeta?.shipping_policy?.trimmingCharacters(in: .whitespacesAndNewlines)
        let courier = offer?.effectiveCourier ?? storeMeta?.courier
        let freeThreshold = offer?.effectiveFreeShippingThreshold ?? storeMeta?.free_shipping_threshold

        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        Image(systemName: "box.truck.fill")
                            .font(.system(size: 32))
                            .foregroundColor(.shopPurple)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Informativa Spedizioni")
                                .font(.system(size: 18, weight: .bold))
                            Text(storeName)
                                .font(.system(size: 13))
                                .foregroundColor(.shopTextMuted)
                        }
                    }
                    .padding(.top, 8)

                    Divider()

                    VStack(alignment: .leading, spacing: 14) {
                        if let off = offer {
                            HStack {
                                Text("Per questa offerta:")
                                    .font(.system(size: 14, weight: .bold))
                                Spacer()
                                Text(off.isFreeShipping ? "Gratuita" : off.formattedShipping)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(off.isFreeShipping ? .shopGreen : .shopDark)
                            }

                            HStack {
                                Text("Totale stimato:")
                                    .font(.system(size: 14, weight: .bold))
                                Spacer()
                                Text(off.formattedTotalPrice)
                                    .font(.system(size: 14.5, weight: .heavy, design: .rounded))
                                    .foregroundColor(.shopDark)
                            }
                            Divider()
                        }

                        if let policy = realPolicy, !policy.isEmpty {
                            Text("Condizioni di spedizione")
                                .font(.system(size: 15, weight: .bold))

                            Text(policy)
                                .font(.system(size: 14.5, weight: .medium))
                                .foregroundColor(.shopDark)
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.shopSurface)
                                .cornerRadius(14)
                        }

                        if let courier, !courier.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "shippingbox.fill")
                                    .foregroundColor(.shopPurple)
                                Text("Corriere: \(courier)")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(.shopDark)
                            }
                        }

                        if let thresh = freeThreshold, thresh > 0 {
                            let tStr = thresh.truncatingRemainder(dividingBy: 1) == 0
                                ? "€\(Int(thresh))"
                                : String(format: "€%.2f", thresh)
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundColor(.shopGreen)
                                Text("Spedizione gratuita per ordini da \(tStr)")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(.shopDark)
                            }
                        }

                        Text("Tempi e tariffe definitive vengono sempre confermati al checkout sul sito ufficiale di \(storeName).")
                            .font(.system(size: 13))
                            .foregroundColor(.shopTextMuted)
                    }

                    Spacer()
                }
                .padding(20)
            }
            .navigationTitle("Spedizioni")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Chiudi") { dismiss() }
                        .foregroundColor(.shopDark)
                }
            }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Fullscreen Interactive Product Gallery (Native UIScrollView Pinch/Pan, Anchor Double-Tap, Drag-to-Dismiss)

private struct FullScreenProductGalleryView: View {
    let images: [String]
    @Binding var selectedIndex: Int
    let productTitle: String

    @Environment(\.dismiss) private var dismiss
    @State private var scrolledIndex: Int?
    @State private var dragOffset: CGSize = .zero
    @State private var activeZoomScale: CGFloat = 1.0
    @State private var resetZoomTrigger: UUID = UUID()
    @State private var showChrome: Bool = true
    @Namespace private var fsThumbNamespace

    private var isZoomed: Bool {
        activeZoomScale > 1.03
    }

    var body: some View {
        let dragProgress = min(abs(dragOffset.height) / 260.0, 1.0)

        ZStack {
            // Translucent blurred dark backdrop so ProductDetailView peeks smoothly during vertical drag-to-dismiss
            Color.black
                .opacity(max(0.15, 0.94 - dragProgress * 0.72))
                .background(.ultraThinMaterial.opacity(max(0.0, 1.0 - dragProgress)))
                .ignoresSafeArea()

            // Main Paging & Zoomable Stage
            Group {
                if images.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 0) {
                            ForEach(Array(images.enumerated()), id: \.offset) { idx, imgUrl in
                                ZoomableRemoteImagePage(
                                    urlString: imgUrl,
                                    isActive: idx == selectedIndex,
                                    resetToken: resetZoomTrigger,
                                    onZoomScaleChanged: { newScale in
                                        if idx == selectedIndex {
                                            activeZoomScale = newScale
                                        }
                                    },
                                    onSingleTap: {
                                        withAnimation(.easeOut(duration: 0.2)) {
                                            showChrome.toggle()
                                        }
                                    }
                                )
                                .containerRelativeFrame(.horizontal)
                                .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                    content
                                        .scaleEffect(phase.isIdentity ? 1.0 : 0.92)
                                        .opacity(phase.isIdentity ? 1.0 : 0.55)
                                }
                                .id(idx)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.paging)
                    .scrollPosition(id: $scrolledIndex)
                    .scrollDisabled(isZoomed)
                } else if let first = images.first {
                    ZoomableRemoteImagePage(
                        urlString: first,
                        isActive: true,
                        resetToken: resetZoomTrigger,
                        onZoomScaleChanged: { newScale in
                            activeZoomScale = newScale
                        },
                        onSingleTap: {
                            withAnimation(.easeOut(duration: 0.2)) {
                                showChrome.toggle()
                            }
                        }
                    )
                }
            }
            .offset(y: dragOffset.height)
            .scaleEffect(max(0.84, 1.0 - dragProgress * 0.14))

            // Top & Bottom Floating Chrome
            if showChrome {
                VStack(spacing: 0) {
                    // Header bar
                    HStack(spacing: 10) {
                        Text(productTitle)
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundColor(.white.opacity(0.95))
                            .lineLimit(1)

                        Spacer()

                        if images.count > 1 {
                            Text("\(min(selectedIndex + 1, images.count)) / \(images.count)")
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .foregroundColor(.white)
                                .contentTransition(.numericText())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.white.opacity(0.16))
                                .clipShape(Capsule())
                        }

                        Button(action: { dismiss() }) {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 36, height: 36)
                                .background(Color.white.opacity(0.20))
                                .clipShape(Circle())
                        }
                        .buttonStyle(ShopCardPressStyle(scale: 0.90))
                    }
                    .padding(.horizontal, ShopLayout.screenPadding)
                    .padding(.vertical, 12)

                    Spacer()

                    // Zoom scale pill / Gesture hint
                    VStack(spacing: 12) {
                        if isZoomed {
                            Button(action: {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                resetZoomTrigger = UUID()
                            }) {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                                        .font(.system(size: 11, weight: .bold))
                                    Text(String(format: "%.1fx • Reimposta", activeZoomScale))
                                        .font(.system(size: 12, weight: .bold, design: .rounded))
                                }
                                .foregroundColor(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(Color.black.opacity(0.65))
                                .overlay(Capsule().stroke(Color.white.opacity(0.2), lineWidth: 1))
                                .clipShape(Capsule())
                            }
                            .buttonStyle(ShopCardPressStyle(scale: 0.94))
                            .transition(.scale(scale: 0.9).combined(with: .opacity))
                        } else {
                            Text("Pizzica o fai doppio tap per zoomare")
                                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                .foregroundColor(.white.opacity(0.75))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(Color.black.opacity(0.4))
                                .clipShape(Capsule())
                                .transition(.opacity)
                        }

                        // Fullscreen Bottom Thumbnail Strip
                        if images.count > 1 {
                            ScrollViewReader { proxy in
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(Array(images.enumerated()), id: \.offset) { idx, imgUrl in
                                            let isSelected = selectedIndex == idx
                                            Button(action: {
                                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                                withAnimation(ShopMotion.gallerySpring) {
                                                    resetZoomTrigger = UUID()
                                                    selectedIndex = idx
                                                    scrolledIndex = idx
                                                }
                                            }) {
                                                ZStack {
                                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                        .fill(Color.white)

                                                    if let url = URL(string: imgUrl) {
                                                        ShopCachedAsyncImage(url: url, maxPixelSize: 280) { phase in
                                                            if let image = phase.image {
                                                                image
                                                                    .resizable()
                                                                    .scaledToFit()
                                                                    .padding(4)
                                                            }
                                                        }
                                                    }
                                                }
                                                .frame(width: 48, height: 48)
                                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                                .overlay {
                                                    if isSelected {
                                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                            .stroke(Color.shopPurple, lineWidth: 2.5)
                                                            .matchedGeometryEffect(id: "fs_thumb_ring", in: fsThumbNamespace)
                                                    }
                                                }
                                                .opacity(isSelected ? 1.0 : 0.65)
                                                .scaleEffect(isSelected ? 1.04 : 0.95)
                                            }
                                            .buttonStyle(ShopCardPressStyle(scale: 0.92))
                                            .id(idx)
                                        }
                                    }
                                    .padding(.horizontal, ShopLayout.screenPadding)
                                    .padding(.vertical, 4)
                                }
                                .onChange(of: selectedIndex) { _, newIndex in
                                    withAnimation(ShopMotion.gallerySpring) {
                                        proxy.scrollTo(newIndex, anchor: .center)
                                    }
                                }
                                .onAppear {
                                    proxy.scrollTo(selectedIndex, anchor: .center)
                                }
                            }
                        }
                    }
                    .padding(.bottom, 20)
                }
                .opacity(1.0 - dragProgress)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: showChrome)
        .animation(ShopMotion.pillSlide, value: isZoomed)
        .simultaneousGesture(
            DragGesture(minimumDistance: 20)
                .onChanged { value in
                    guard !isZoomed else { return }
                    if abs(value.translation.height) > abs(value.translation.width) * 1.2 {
                        dragOffset = value.translation
                    }
                }
                .onEnded { value in
                    guard !isZoomed else { return }
                    if abs(value.translation.height) > 120 || abs(value.predictedEndTranslation.height) > 320 {
                        dismiss()
                    } else {
                        withAnimation(ShopMotion.gallerySpring) {
                            dragOffset = .zero
                        }
                    }
                }
        )
        .onAppear {
            scrolledIndex = selectedIndex
            let hiResUrls = images.compactMap { URL(string: $0) }
            ImageCacheManager.shared.prefetch(urls: hiResUrls, maxPixelSize: 2400)
        }
        .onChange(of: scrolledIndex) { _, newValue in
            if let idx = newValue, idx != selectedIndex {
                withAnimation(ShopMotion.gallerySpring) {
                    selectedIndex = idx
                    activeZoomScale = 1.0
                    resetZoomTrigger = UUID()
                }
            }
        }
    }
}

/// Loads up to 2400px image from cache/network (showing cached preview immediately) and renders inside a native zoomable UIScrollView.
private struct ZoomableRemoteImagePage: View {
    let urlString: String
    let isActive: Bool
    let resetToken: UUID
    let onZoomScaleChanged: (CGFloat) -> Void
    let onSingleTap: () -> Void

    @State private var uiImage: UIImage?

    var body: some View {
        let url = URL(string: urlString)

        ZStack {
            if let image = uiImage {
                NativeZoomableImageView(
                    image: image,
                    isActive: isActive,
                    resetToken: resetToken,
                    onZoomScaleChanged: onZoomScaleChanged,
                    onSingleTap: onSingleTap
                )
                .ignoresSafeArea()
            } else {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.2)
            }
        }
        .task(id: urlString) {
            guard let url else { return }
            if let hiRes = ImageCacheManager.shared.cachedImage(for: url, maxPixelSize: 2400) {
                uiImage = hiRes
                return
            }
            if let preview = ImageCacheManager.shared.cachedImage(for: url, maxPixelSize: 1200) {
                uiImage = preview
            }
            if let fullImg = await ImageCacheManager.shared.loadImage(for: url, maxPixelSize: 2400) {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.uiImage = fullImg
                }
            }
        }
    }
}

/// UIKit UIScrollView subclass ensuring image bounds re-center immediately on first layout & size changes.
private final class CenteringZoomScrollView: UIScrollView {
    var onLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

/// UIKit UIScrollView wrapper delivering native pinch-to-zoom, focal-point double-tap zoom, rubber-banding, and momentum panning.
private struct NativeZoomableImageView: UIViewRepresentable {
    let image: UIImage
    let isActive: Bool
    let resetToken: UUID
    let onZoomScaleChanged: (CGFloat) -> Void
    let onSingleTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onZoomScaleChanged: onZoomScaleChanged, onSingleTap: onSingleTap)
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = CenteringZoomScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 4.5
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.backgroundColor = .clear
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.decelerationRate = .fast

        // Clean bright showcase card container inside zoom canvas for transparent/studio product shots
        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .white
        imageView.layer.cornerRadius = 20
        imageView.layer.cornerCurve = .continuous
        imageView.clipsToBounds = true
        scrollView.addSubview(imageView)

        context.coordinator.scrollView = scrollView
        context.coordinator.imageView = imageView
        context.coordinator.lastResetToken = resetToken
        scrollView.onLayout = { [weak coordinator = context.coordinator] in
            coordinator?.layoutImageIfNeeded()
        }

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)

        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.onZoomScaleChanged = onZoomScaleChanged
        context.coordinator.onSingleTap = onSingleTap

        if let imageView = context.coordinator.imageView {
            if imageView.image !== image {
                imageView.image = image
            }
            context.coordinator.layoutImageIfNeeded()
        }

        if context.coordinator.lastResetToken != resetToken {
            context.coordinator.lastResetToken = resetToken
            if scrollView.zoomScale > 1.01 {
                scrollView.setZoomScale(1.0, animated: true)
            }
        }

        if !isActive && scrollView.zoomScale > 1.01 {
            scrollView.setZoomScale(1.0, animated: false)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var scrollView: UIScrollView?
        weak var imageView: UIImageView?
        var onZoomScaleChanged: (CGFloat) -> Void
        var onSingleTap: () -> Void
        var lastResetToken: UUID = UUID()
        private var lastBoundsSize: CGSize = .zero

        init(onZoomScaleChanged: @escaping (CGFloat) -> Void, onSingleTap: @escaping () -> Void) {
            self.onZoomScaleChanged = onZoomScaleChanged
            self.onSingleTap = onSingleTap
        }

        func layoutImageIfNeeded() {
            guard let scrollView, let imageView, let img = imageView.image else { return }
            let boundsSize = scrollView.bounds.size
            guard boundsSize.width > 0, boundsSize.height > 0 else { return }

            if boundsSize != lastBoundsSize || imageView.frame.size == .zero {
                lastBoundsSize = boundsSize
                let maxWidth = max(boundsSize.width - 28, 100)
                let maxHeight = max(boundsSize.height * 0.68, 200)
                let aspect = img.size.width / max(img.size.height, 1)

                var fitWidth = maxWidth
                var fitHeight = fitWidth / max(aspect, 0.2)
                if fitHeight > maxHeight {
                    fitHeight = maxHeight
                    fitWidth = fitHeight * aspect
                }

                // Ensure a minimum clean stage for square/wide product photography
                fitWidth = max(fitWidth, min(maxWidth, boundsSize.width - 32))
                fitHeight = max(fitHeight, min(maxHeight, 360))

                scrollView.zoomScale = 1.0
                imageView.frame = CGRect(x: 0, y: 0, width: fitWidth, height: fitHeight)
                scrollView.contentSize = imageView.frame.size
                centerImage()
            }
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            centerImage()
            onZoomScaleChanged(scrollView.zoomScale)
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            centerImage()
            onZoomScaleChanged(scale)
        }

        private func centerImage() {
            guard let scrollView, let imageView else { return }
            let boundsSize = scrollView.bounds.size
            var frameToCenter = imageView.frame

            if frameToCenter.size.width < boundsSize.width {
                frameToCenter.origin.x = (boundsSize.width - frameToCenter.size.width) * 0.5
            } else {
                frameToCenter.origin.x = 0
            }

            if frameToCenter.size.height < boundsSize.height {
                frameToCenter.origin.y = (boundsSize.height - frameToCenter.size.height) * 0.5
            } else {
                frameToCenter.origin.y = 0
            }

            imageView.frame = frameToCenter
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView, let imageView else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()

            if scrollView.zoomScale > 1.2 {
                scrollView.setZoomScale(1.0, animated: true)
            } else {
                let targetScale: CGFloat = 2.6
                let point = gesture.location(in: imageView)
                let width = scrollView.bounds.size.width / targetScale
                let height = scrollView.bounds.size.height / targetScale
                let zoomRect = CGRect(
                    x: point.x - width * 0.5,
                    y: point.y - height * 0.5,
                    width: width,
                    height: height
                )
                scrollView.zoom(to: zoomRect, animated: true)
            }
        }

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            onSingleTap()
        }
    }
}
