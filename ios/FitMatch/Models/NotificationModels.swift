import Foundation
import SwiftUI

enum NotificationType: String, Codable, CaseIterable {
    case priceDrop = "price_drop"
    case backInStock = "back_in_stock"
    case storeDrop = "store_drop"
    case promo = "promo"

    var title: String {
        switch self {
        case .priceDrop: return "Calo Prezzo"
        case .backInStock: return "Taglia Disponibile"
        case .storeDrop: return "Nuovo Drop"
        case .promo: return "Offerta Speciale"
        }
    }

    var shortTitle: String {
        switch self {
        case .priceDrop: return "Calo prezzo"
        case .backInStock: return "Taglia"
        case .storeDrop: return "Novità"
        case .promo: return "Promo"
        }
    }

    var iconName: String {
        switch self {
        case .priceDrop: return "arrow.down.right"
        case .backInStock: return "checkmark.circle.fill"
        case .storeDrop: return "sparkles"
        case .promo: return "tag.fill"
        }
    }

    var badgeColor: Color {
        switch self {
        case .priceDrop: return .shopGreen
        case .backInStock: return .shopPurple
        case .storeDrop: return .shopPurple
        case .promo: return .shopOrange
        }
    }

    var softBackgroundColor: Color {
        switch self {
        case .priceDrop: return .shopGreenLight
        case .backInStock: return .shopPurpleLight
        case .storeDrop: return .shopPurpleLight
        case .promo: return Color.shopOrange.opacity(0.12)
        }
    }
}

struct AppNotification: Identifiable, Codable, Hashable {
    let id: String
    let type: NotificationType
    let title: String
    let subtitle: String?
    let body: String
    let timestamp: Date
    var isRead: Bool

    // Rich Product / Store Metadata
    var productCanonicalName: String?
    var productId: String?
    var storeId: String?
    var storeName: String?
    var imageUrl: String?
    var oldPrice: Double?
    var newPrice: Double?
    var discountPct: Double?
    var actionUrl: String?

    var timeAgo: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        formatter.locale = Locale(identifier: "it_IT")
        return formatter.localizedString(for: timestamp, relativeTo: Date())
    }

    var savingsAmount: Double? {
        guard let old = oldPrice, let current = newPrice, old > current else { return nil }
        return old - current
    }

    var displayTitle: String {
        if let canonical = productCanonicalName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !canonical.isEmpty {
            return canonical
        }
        let prefixes: [String] = ["🔥", "🏷️", "🏷", "✅", "✨"]
        var cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var stripped = true
        while stripped {
            stripped = false
            for prefix in prefixes where cleaned.hasPrefix(prefix) {
                cleaned = String(cleaned.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                stripped = true
            }
        }
        return cleaned.isEmpty ? title : cleaned
    }

    var displaySubtitle: String? {
        if type == .priceDrop && newPrice != nil {
            return nil
        }
        if let sub = subtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !sub.isEmpty {
            return sub
        }
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedBody.isEmpty ? nil : trimmedBody
    }

    var formattedNewPrice: String? {
        guard let curr = newPrice else { return nil }
        return Self.formatItalianEuro(curr)
    }

    var formattedOldPrice: String? {
        guard let old = oldPrice, old > (newPrice ?? 0) else { return nil }
        return Self.formatItalianEuro(old)
    }

    var formattedSavingsBadge: String? {
        if let savings = savingsAmount, savings >= 1 {
            return "-\(Int(savings.rounded())) €"
        }
        if let pct = discountPct, pct >= 5 {
            return "-\(Int(pct.rounded()))%"
        }
        return nil
    }

    private static func formatItalianEuro(_ value: Double) -> String {
        String(format: "%.2f €", value).replacingOccurrences(of: ".", with: ",")
    }

    init(
        id: String = UUID().uuidString,
        type: NotificationType,
        title: String,
        subtitle: String? = nil,
        body: String,
        timestamp: Date = Date(),
        isRead: Bool = false,
        productCanonicalName: String? = nil,
        productId: String? = nil,
        storeId: String? = nil,
        storeName: String? = nil,
        imageUrl: String? = nil,
        oldPrice: Double? = nil,
        newPrice: Double? = nil,
        discountPct: Double? = nil,
        actionUrl: String? = nil
    ) {
        self.id = id
        self.type = type
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.timestamp = timestamp
        self.isRead = isRead
        self.productCanonicalName = productCanonicalName
        self.productId = productId
        self.storeId = storeId
        self.storeName = storeName
        self.imageUrl = imageUrl
        self.oldPrice = oldPrice
        self.newPrice = newPrice
        self.discountPct = discountPct
        self.actionUrl = actionUrl
    }

    func toMatchedProduct() -> MatchedProduct? {
        guard let name = productCanonicalName, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let price = newPrice ?? oldPrice ?? 0.0
        let orig = oldPrice ?? price
        let savings = (orig > price) ? (orig - price) : nil
        let disc = discountPct ?? ((orig > price && orig > 0) ? ((orig - price) / orig * 100.0) : nil)

        let sId = (storeId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? storeId! : "store"
        let sName = (storeName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? storeName! : "Negozio Partner"

        let brandCandidate = name.split(separator: " ").first.map(String.init) ?? "Scarpe"

        let offer = Offer(
            store_id: sId,
            store_name: sName,
            product_id: productId,
            title: name,
            brand: brandCandidate,
            price: price,
            original_price: orig,
            discount_pct: disc,
            savings: savings,
            url: actionUrl ?? "",
            image_url: imageUrl,
            gallery_images: imageUrl != nil ? [imageUrl!] : nil,
            available_sizes: nil,
            in_stock: true,
            shipping_cost: 0.0,
            total_price: price,
            is_free_shipping: true,
            shipping_label: "Spedizione partner",
            free_shipping_threshold: nil,
            courier: nil
        )

        return MatchedProduct(
            id_val: productId ?? id,
            canonical_name: name,
            brand: brandCandidate,
            image_url: imageUrl,
            gallery_images: imageUrl != nil ? [imageUrl!] : nil,
            gender: nil,
            offers: [offer],
            best_price: price,
            highest_price: orig,
            cross_store_savings: savings
        )
    }
}

struct StoreDeepLink: Identifiable, Hashable {
    let id: String
    let name: String
}
