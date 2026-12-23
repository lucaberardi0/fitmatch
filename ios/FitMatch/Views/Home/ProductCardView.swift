import SwiftUI

// MARK: - Shared Minimalist Product Card Design System

enum ShopPriceFormat {
    static func format(_ price: Double) -> String {
        String(format: "%.2f €", price).replacingOccurrences(of: ".", with: ",")
    }

    static func formatCompact(_ price: Double) -> String {
        if abs(price.rounded() - price) < 0.01 {
            return "\(Int(price.rounded())) €"
        }
        return format(price)
    }
}

enum ShopProductCardBadge: Equatable {
    case discount(String)
    case savings(String)
    case priceDrop(String)
    case allTimeLow
    case targetReached
    case newArrival
    case outOfStock
}

struct ShopProductCardBadgeView: View {
    let badge: ShopProductCardBadge

    private var label: String {
        switch badge {
        case .discount(let text), .savings(let text), .priceDrop(let text):
            return text
        case .allTimeLow:
            return "Minimo"
        case .targetReached:
            return "Soglia"
        case .newArrival:
            return "Nuovo"
        case .outOfStock:
            return "Esaurito"
        }
    }

    private var foreground: Color {
        switch badge {
        case .allTimeLow:
            return .shopGreen
        case .newArrival:
            return .shopPurple
        case .discount, .savings, .priceDrop, .targetReached, .outOfStock:
            return .white
        }
    }

    private var background: Color {
        switch badge {
        case .discount:
            return .shopRed
        case .savings:
            return .shopPurple
        case .priceDrop, .targetReached:
            return .shopGreen
        case .allTimeLow:
            return .shopGreenLight
        case .newArrival:
            return .shopPurpleLight
        case .outOfStock:
            return Color.shopDark.opacity(0.72)
        }
    }

    var body: some View {
        Text(label)
            .font(.system(size: 10.5, weight: .bold, design: .rounded))
            .foregroundColor(foreground)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// Shared minimalist product card container used across Deals, Following, Salvati, Home, StoreDetail, Search, and Related items.
/// Enforces max 1 top-left badge, empty top-right/bottom-left corners, bottom-right heart action, and clean 3-line info hierarchy.
struct ShopProductCardShell<TrailingAction: View, Footer: View>: View {
    let imageUrl: String?
    var maxPixelSize: CGFloat = 460
    var imageHeight: CGFloat = 168
    var cardWidth: CGFloat? = nil
    var surface: Color = .white
    var isOutOfStock: Bool = false
    var badge: ShopProductCardBadge? = nil
    var subtitle: String? = nil
    let title: String
    var titleLines: Int = 2
    let currentPrice: Double
    var pricePrefix: String? = nil
    var originalPrice: Double? = nil
    var stackedOfferCount: Int = 0
    var zoomId: String? = nil
    var zoomNamespace: Namespace.ID? = nil
    @ViewBuilder let trailingImageAction: () -> TrailingAction
    @ViewBuilder let footer: () -> Footer

    init(
        imageUrl: String?,
        maxPixelSize: CGFloat = 460,
        imageHeight: CGFloat = 168,
        cardWidth: CGFloat? = nil,
        surface: Color = .white,
        isOutOfStock: Bool = false,
        badge: ShopProductCardBadge? = nil,
        subtitle: String? = nil,
        title: String,
        titleLines: Int = 2,
        currentPrice: Double,
        pricePrefix: String? = nil,
        originalPrice: Double? = nil,
        stackedOfferCount: Int = 0,
        zoomId: String? = nil,
        zoomNamespace: Namespace.ID? = nil,
        @ViewBuilder trailingImageAction: @escaping () -> TrailingAction,
        @ViewBuilder footer: @escaping () -> Footer
    ) {
        self.imageUrl = imageUrl
        self.maxPixelSize = maxPixelSize
        self.imageHeight = imageHeight
        self.cardWidth = cardWidth
        self.surface = surface
        self.isOutOfStock = isOutOfStock
        self.badge = badge
        self.subtitle = subtitle
        self.title = title
        self.titleLines = titleLines
        self.currentPrice = currentPrice
        self.pricePrefix = pricePrefix
        self.originalPrice = originalPrice
        self.stackedOfferCount = stackedOfferCount
        self.zoomId = zoomId
        self.zoomNamespace = zoomNamespace
        self.trailingImageAction = trailingImageAction
        self.footer = footer
    }

    init(
        imageUrl: String?,
        maxPixelSize: CGFloat = 460,
        imageHeight: CGFloat = 168,
        cardWidth: CGFloat? = nil,
        surface: Color = .white,
        isOutOfStock: Bool = false,
        badge: ShopProductCardBadge? = nil,
        subtitle: String? = nil,
        title: String,
        titleLines: Int = 2,
        currentPrice: Double,
        pricePrefix: String? = nil,
        originalPrice: Double? = nil,
        stackedOfferCount: Int = 0,
        zoomId: String? = nil,
        zoomNamespace: Namespace.ID? = nil,
        @ViewBuilder trailingImageAction: @escaping () -> TrailingAction
    ) where Footer == EmptyView {
        self.init(
            imageUrl: imageUrl,
            maxPixelSize: maxPixelSize,
            imageHeight: imageHeight,
            cardWidth: cardWidth,
            surface: surface,
            isOutOfStock: isOutOfStock,
            badge: badge,
            subtitle: subtitle,
            title: title,
            titleLines: titleLines,
            currentPrice: currentPrice,
            pricePrefix: pricePrefix,
            originalPrice: originalPrice,
            stackedOfferCount: stackedOfferCount,
            zoomId: zoomId,
            zoomNamespace: zoomNamespace,
            trailingImageAction: trailingImageAction,
            footer: { EmptyView() }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(surface)

                if let imageUrl,
                   !imageUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   let url = URL(string: imageUrl) {
                    ShopCachedAsyncImage(url: url, maxPixelSize: maxPixelSize) { phase in
                        switch phase {
                        case .success(let image):
                            image
                                .resizable()
                                .scaledToFit()
                                .padding(12)
                                .opacity(isOutOfStock ? 0.45 : 1.0)
                        case .failure:
                            fallbackIcon
                        case .empty:
                            ShopSkeletonBlock(cornerRadius: 18)
                        @unknown default:
                            fallbackIcon
                        }
                    }
                } else {
                    fallbackIcon
                }
            }
            .frame(maxWidth: cardWidth ?? .infinity)
            .frame(width: cardWidth, height: imageHeight)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(surface == .white ? Color.black.opacity(0.06) : Color.black.opacity(0.04), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(surface == .white ? 0.035 : 0.0), radius: 6, x: 0, y: 2)
            .overlay(alignment: .topLeading) {
                if let badge {
                    ShopProductCardBadgeView(badge: badge)
                        .padding(9)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                trailingImageAction()
                    .padding(9)
            }
            .background {
                if stackedOfferCount >= 3 {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(surface.opacity(0.65))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(Color.black.opacity(0.05), lineWidth: 1)
                            )
                            .padding(.horizontal, 12)
                            .offset(y: 6)

                        RoundedRectangle(cornerRadius: 17, style: .continuous)
                            .fill(surface.opacity(0.85))
                            .overlay(
                                RoundedRectangle(cornerRadius: 17, style: .continuous)
                                    .stroke(Color.black.opacity(0.06), lineWidth: 1)
                            )
                            .padding(.horizontal, 6)
                            .offset(y: 3)
                    }
                }
            }
            .padding(.bottom, stackedOfferCount >= 3 ? 6 : 0)
            .shopMatchedTransitionSource(id: zoomId ?? "", in: zoomId != nil ? zoomNamespace : nil)

            VStack(alignment: .leading, spacing: 3.5) {
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.shopTextMuted)
                        .lineLimit(1)
                }

                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(.shopDark)
                    .lineLimit(titleLines)
                    .lineSpacing(1.2)
                    .multilineTextAlignment(.leading)
                    .frame(height: titleLines == 2 ? 35 : nil, alignment: .topLeading)

                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if let pricePrefix, !pricePrefix.isEmpty {
                        Text(pricePrefix)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.shopTextMuted)
                    }

                    Text(ShopPriceFormat.format(currentPrice))
                        .font(.system(size: 15.5, weight: .bold, design: .rounded))
                        .foregroundColor(isOutOfStock ? .shopTextMuted : .shopDark)

                    if let originalPrice, originalPrice > currentPrice + 0.5 {
                        Text(ShopPriceFormat.formatCompact(originalPrice))
                            .font(.system(size: 12, weight: .regular))
                            .foregroundColor(.shopTextMuted)
                            .strikethrough()
                            .lineLimit(1)
                    }
                }

                footer()
            }
            .padding(.horizontal, 2)
        }
        .frame(maxWidth: cardWidth ?? .infinity, alignment: .leading)
        .frame(width: cardWidth, alignment: .leading)
    }

    private var fallbackIcon: some View {
        Image(systemName: "bag")
            .font(.system(size: 24, weight: .light))
            .foregroundColor(.shopTextMuted.opacity(0.32))
    }
}

struct ProductCardView: View {
    let product: MatchedProduct

    private var badge: ShopProductCardBadge? {
        if let savings = product.cross_store_savings, savings >= 10 {
            return .savings("-\(Int(savings.rounded())) €")
        }
        if let disc = product.primaryOffer?.discountBadge {
            return .discount(disc)
        }
        return nil
    }

    private var subtitle: String? {
        let brand = product.effectiveBrand.trimmingCharacters(in: .whitespacesAndNewlines)
        if product.offers.count > 1 {
            let comp = "\(product.distinctStoreCount) negozi · \(product.offers.count) off."
            return brand.isEmpty ? comp : "\(brand) · \(comp)"
        }
        if let store = product.primaryOffer?.store_name, !store.isEmpty {
            return store
        }
        return brand.isEmpty ? nil : brand
    }

    var body: some View {
        ShopProductCardShell(
            imageUrl: product.cardImageUrl,
            surface: .shopSurface,
            badge: badge,
            subtitle: subtitle,
            title: product.cleanTitle,
            currentPrice: product.primaryOffer?.price ?? product.best_price ?? 0,
            pricePrefix: product.offers.count > 1 ? "da" : nil,
            originalPrice: product.primaryOffer?.original_price,
            stackedOfferCount: product.offers.count,
            trailingImageAction: {
                ShopWishlistHeartButton(product: product, style: .whiteRing)
            }
        )
    }
}
