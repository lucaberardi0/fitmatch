import Foundation

// MARK: - Shared Date & Formatting Helpers

public enum AdminFormatters {
    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoStandard: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "it_IT")
        f.dateFormat = "d MMM, HH:mm"
        return f
    }()

    private static let dayOnlyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "it_IT")
        f.dateFormat = "d MMM"
        return f
    }()

    private static let ymdParser: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "it_IT")
        f.unitsStyle = .abbreviated
        return f
    }()

    private static let numberFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "it_IT")
        f.numberStyle = .decimal
        return f
    }()

    public static func parseISO(_ raw: String?) -> Date? {
        guard let raw = raw, !raw.isEmpty else { return nil }
        if let d = isoFractional.date(from: raw) { return d }
        if let d = isoStandard.date(from: raw) { return d }
        // Normalize Postgres space separator or timezone offset without colon (e.g. "+00")
        var normalized = raw.replacingOccurrences(of: " ", with: "T")
        if normalized.hasSuffix("+00") {
            normalized += ":00"
        }
        if let d = isoFractional.date(from: normalized) { return d }
        if let d = isoStandard.date(from: normalized) { return d }
        return nil
    }

    public static func parseYMD(_ raw: String) -> Date? {
        ymdParser.date(from: raw)
    }

    public static func relativeString(from raw: String?) -> String {
        guard let date = parseISO(raw) else { return "—" }
        return relativeFormatter.localizedString(for: date, relativeTo: Date())
    }

    public static func relativeString(from date: Date?) -> String {
        guard let date = date else { return "—" }
        return relativeFormatter.localizedString(for: date, relativeTo: Date())
    }

    public static func shortDateString(from raw: String?) -> String {
        guard let raw = raw else { return "—" }
        if let date = parseISO(raw) {
            return shortDateFormatter.string(from: date)
        }
        if raw.count >= 16 {
            return String(raw.prefix(16).replacingOccurrences(of: "T", with: " "))
        }
        return raw
    }

    public static func dayLabel(from ymd: String) -> String {
        guard let d = parseYMD(ymd) else { return String(ymd.suffix(5)) }
        return dayOnlyFormatter.string(from: d)
    }

    public static func formatInt(_ value: Int) -> String {
        numberFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    public static func formatCompact(_ value: Int) -> String {
        if value >= 1_000_000 {
            return String(format: "%.1fM", Double(value) / 1_000_000.0)
        }
        if value >= 10_000 {
            return String(format: "%.1fk", Double(value) / 1_000.0)
        }
        return formatInt(value)
    }

    public static func formatCurrency(_ value: Double?) -> String {
        guard let value = value else { return "—" }
        return String(format: "€%.2f", value)
    }

    public static func storeFallbackName(for storeId: String) -> String {
        storeId
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .capitalized
    }
}

// MARK: - Sync Session Model

public struct SyncSessionItem: Identifiable, Codable, Equatable {
    public let id: String
    public let sessionType: String
    public let triggerSource: String?
    public let status: String
    public let startedAt: String?
    public let completedAt: String?
    public let durationSeconds: Double?
    public let totalItemsProcessed: Int?
    public let totalItemsUpdated: Int?
    public let totalPriceDrops: Int?
    public let errorMessage: String?
    public let storeStats: [String: AnyCodableValue]?

    enum CodingKeys: String, CodingKey {
        case id
        case sessionType = "session_type"
        case triggerSource = "trigger_source"
        case status
        case startedAt = "started_at"
        case completedAt = "completed_at"
        case durationSeconds = "duration_seconds"
        case totalItemsProcessed = "total_items_processed"
        case totalItemsUpdated = "total_items_updated"
        case totalPriceDrops = "total_price_drops"
        case errorMessage = "error_message"
        case storeStats = "store_stats"
    }

    public var isCompleted: Bool { status.lowercased() == "completed" }
    public var isRunning: Bool { status.lowercased() == "running" }
    public var isFailed: Bool { status.lowercased() == "failed" }

    public var startedDate: Date? {
        AdminFormatters.parseISO(startedAt)
    }

    public var displayTitle: String {
        switch sessionType.lowercased() {
        case "discovery": return "Scoperta Catalogo"
        case "price_refresh": return "Monitor Prezzi"
        case "size_enrichment": return "Arricchimento Taglie"
        case "stale_sweep", "matrix_sweep": return "Sweep Catalogo"
        case "coupons", "coupon_sync": return "Sync Coupon"
        case "manual_crawl": return "Crawl Manuale"
        case "embedding_sync": return "Embedding Vettoriali"
        default: return sessionType.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    public var triggerBadgeLabel: String {
        let src = (triggerSource ?? "").lowercased()
        if src.contains("github_actions_matrix") || src.contains("matrix") {
            return "GHA Matrix"
        }
        if src.contains("github_actions_refresh") || src.contains("price_sync") {
            return "GHA Price Refresh"
        }
        if src.contains("github_actions_sweep") || src.contains("sweep") {
            return "GHA Sweep"
        }
        if src.contains("github") {
            return "GitHub Actions"
        }
        if src.contains("manual") {
            return "Manuale"
        }
        if src.contains("scheduler") || src.contains("cron") {
            return "Scheduler"
        }
        return src.isEmpty ? "Sistema" : src.replacingOccurrences(of: "_", with: " ").capitalized
    }

    public var iconName: String {
        switch sessionType.lowercased() {
        case "discovery": return "sparkles"
        case "price_refresh": return "tag.fill"
        case "size_enrichment": return "ruler"
        case "stale_sweep", "matrix_sweep": return "arrow.clockwise.circle.fill"
        case "coupons", "coupon_sync": return "ticket.fill"
        case "manual_crawl": return "arrow.triangle.2.circlepath"
        case "embedding_sync": return "brain.head.profile"
        default: return "gearshape.2.fill"
        }
    }

    public var displayDuration: String {
        guard let dur = durationSeconds, dur > 0 else { return "—" }
        if dur < 60 {
            return String(format: "%.1fs", dur)
        }
        if dur < 3600 {
            let mins = Int(dur) / 60
            let secs = Int(dur) % 60
            return "\(mins)m \(secs)s"
        }
        let hrs = Int(dur) / 3600
        let mins = (Int(dur) % 3600) / 60
        return "\(hrs)h \(mins)m"
    }

    public var displayStartedAt: String {
        AdminFormatters.shortDateString(from: startedAt)
    }

    public var relativeStartedAt: String {
        AdminFormatters.relativeString(from: startedAt)
    }
}

// MARK: - Store Health Metric

public struct StoreHealthMetric: Identifiable, Codable, Equatable {
    public var id: String { storeId }
    public let storeId: String
    public let totalOffers: Int
    public let withSizes: Int
    public let sizeCoveragePct: Double?
    public let avgPrice: Double?
    public let avgDiscount: Double?
    public let lastCheckedAt: String?

    enum CodingKeys: String, CodingKey {
        case storeId = "store_id"
        case totalOffers = "total_offers"
        case withSizes = "with_sizes"
        case sizeCoveragePct = "size_coverage_pct"
        case avgPrice = "avg_price"
        case avgDiscount = "avg_discount"
        case lastCheckedAt = "last_checked_at"
    }

    public var coveragePercentage: Double {
        if let pct = sizeCoveragePct { return pct }
        guard totalOffers > 0 else { return 0.0 }
        return Double(withSizes) / Double(totalOffers) * 100.0
    }

    public var displayName: String {
        AdminFormatters.storeFallbackName(for: storeId)
    }
}

// MARK: - Admin Store Directory & Enriched Store View Model

public struct AdminStoreDirectoryItem: Identifiable, Codable, Equatable {
    public let id: String
    public let name: String
    public let rating: Double?
    public let reviewCount: Int?
    public let logoUrl: String?
    public let baseUrl: String?
    public let standardShippingCost: Double?
    public let freeShippingThreshold: Double?
    public let courier: String?
    public let awinMerchantId: String?
    public let isVerified: Bool?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case rating
        case reviewCount = "review_count"
        case logoUrl = "logo_url"
        case baseUrl = "base_url"
        case standardShippingCost = "standard_shipping_cost"
        case freeShippingThreshold = "free_shipping_threshold"
        case courier
        case awinMerchantId = "awin_merchant_id"
        case isVerified = "is_verified"
    }

    public var isAwin: Bool {
        guard let merchant = awinMerchantId else { return false }
        return !merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

public struct AdminEnrichedStore: Identifiable, Equatable {
    public let id: String
    public let directory: AdminStoreDirectoryItem?
    public let health: StoreHealthMetric?
    public let activeCouponsCount: Int
    public let realClicksCount: Int

    public var displayName: String {
        if let name = directory?.name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        return AdminFormatters.storeFallbackName(for: id)
    }

    public var isAwin: Bool { directory?.isAwin ?? false }
    public var totalOffers: Int { health?.totalOffers ?? 0 }
    public var withSizes: Int { health?.withSizes ?? 0 }
    public var sizeCoveragePct: Double { health?.coveragePercentage ?? 0 }
    public var avgPrice: Double? { health?.avgPrice }
    public var avgDiscount: Double? { health?.avgDiscount }
    public var lastCheckedAt: String? { health?.lastCheckedAt }
    public var lastCheckedDate: Date? { AdminFormatters.parseISO(health?.lastCheckedAt) }

    public var hoursSinceLastCheck: Double? {
        guard let date = lastCheckedDate else { return nil }
        return max(0, Date().timeIntervalSince(date) / 3600.0)
    }

    public var isFresh24h: Bool {
        guard let h = hoursSinceLastCheck else { return false }
        return h <= 24.0
    }

    public var isStale48h: Bool {
        guard let h = hoursSinceLastCheck else { return true }
        return h > 48.0
    }

    public var isStale72h: Bool {
        guard let h = hoursSinceLastCheck else { return true }
        return h > 72.0
    }
}

// MARK: - Project Telemetry Snapshot Models (get_admin_project_snapshot_v1)

public struct AdminTableStorageItem: Identifiable, Codable, Equatable {
    public var id: String { tableName }
    public let tableName: String
    public let kind: String
    public let sizeMb: Double
    public let approxRows: Int

    enum CodingKeys: String, CodingKey {
        case tableName = "table_name"
        case kind
        case sizeMb = "size_mb"
        case approxRows = "approx_rows"
    }

    public var isMaterializedView: Bool { kind.lowercased() == "mv" }
}

public struct AdminDatabaseSnapshot: Codable, Equatable {
    public let dbSizeMb: Double
    public let limitMb: Double
    public let topTables: [AdminTableStorageItem]

    enum CodingKeys: String, CodingKey {
        case dbSizeMb = "db_size_mb"
        case limitMb = "limit_mb"
        case topTables = "top_tables"
    }

    public var usageFraction: Double {
        guard limitMb > 0 else { return 0 }
        return dbSizeMb / limitMb
    }

    public var usagePercent: Double {
        usageFraction * 100.0
    }
}

public struct AdminCatalogSnapshot: Codable, Equatable {
    public let totalProducts: Int
    public let activeProducts: Int
    public let multiStoreProducts: Int
    public let avgOffersPerProduct: Double
    public let productsWithEmbedding: Int
    public let productsMissingImage: Int
    public let totalOffers: Int
    public let offersInStock: Int
    public let offersOutOfStock: Int
    public let offersWithSizes: Int
    public let offersChecked24h: Int
    public let offersChecked7d: Int
    public let offersStale7d: Int
    public let latestOfferCheckAt: String?
    public let priceHistoryPoints: Int
    public let totalStores: Int
    public let awinStoresCount: Int
    public let activeCouponsCount: Int
    public let couponsWithCodeCount: Int
    public let expiringCoupons48h: Int

    enum CodingKeys: String, CodingKey {
        case totalProducts = "total_products"
        case activeProducts = "active_products"
        case multiStoreProducts = "multi_store_products"
        case avgOffersPerProduct = "avg_offers_per_product"
        case productsWithEmbedding = "products_with_embedding"
        case productsMissingImage = "products_missing_image"
        case totalOffers = "total_offers"
        case offersInStock = "offers_in_stock"
        case offersOutOfStock = "offers_out_of_stock"
        case offersWithSizes = "offers_with_sizes"
        case offersChecked24h = "offers_checked_24h"
        case offersChecked7d = "offers_checked_7d"
        case offersStale7d = "offers_stale_7d"
        case latestOfferCheckAt = "latest_offer_check_at"
        case priceHistoryPoints = "price_history_points"
        case totalStores = "total_stores"
        case awinStoresCount = "awin_stores_count"
        case activeCouponsCount = "active_coupons_count"
        case couponsWithCodeCount = "coupons_with_code_count"
        case expiringCoupons48h = "expiring_coupons_48h"
    }

    public var freshness24hPct: Double {
        guard totalOffers > 0 else { return 0 }
        return Double(offersChecked24h) / Double(totalOffers) * 100.0
    }

    public var freshness7dPct: Double {
        guard totalOffers > 0 else { return 0 }
        return Double(offersChecked7d) / Double(totalOffers) * 100.0
    }

    public var sizeCoveragePct: Double {
        guard totalOffers > 0 else { return 0 }
        return Double(offersWithSizes) / Double(totalOffers) * 100.0
    }

    public var embeddingCoveragePct: Double {
        guard totalProducts > 0 else { return 0 }
        return Double(productsWithEmbedding) / Double(totalProducts) * 100.0
    }

    public var multiStorePct: Double {
        guard activeProducts > 0 else { return 0 }
        return Double(multiStoreProducts) / Double(activeProducts) * 100.0
    }
}

public struct AdminEngagementSnapshot: Codable, Equatable {
    public let totalUsers: Int
    public let activeUsers7d: Int
    public let activeUsers30d: Int
    public let deviceTokensCount: Int
    public let wishlistsCount: Int
    public let activePriceAlerts: Int
    public let collectionsCount: Int
    public let followedStoresCount: Int
    public let chatSessionsTotal: Int
    public let chatSessions7d: Int
    public let chatSessions24h: Int
    public let chatMessagesTotal: Int
    public let searchCacheEntries: Int
    public let notificationsTotal: Int
    public let notifications7d: Int
    public let recentActivity7d: Int
    public let feedbackTotal: Int
    public let feedbackPositive: Int
    public let feedbackNegative: Int
    public let storeReportsTotal: Int
    public let storeReports7d: Int
    public let storeReviewsTotal: Int

    enum CodingKeys: String, CodingKey {
        case totalUsers = "total_users"
        case activeUsers7d = "active_users_7d"
        case activeUsers30d = "active_users_30d"
        case deviceTokensCount = "device_tokens_count"
        case wishlistsCount = "wishlists_count"
        case activePriceAlerts = "active_price_alerts"
        case collectionsCount = "collections_count"
        case followedStoresCount = "followed_stores_count"
        case chatSessionsTotal = "chat_sessions_total"
        case chatSessions7d = "chat_sessions_7d"
        case chatSessions24h = "chat_sessions_24h"
        case chatMessagesTotal = "chat_messages_total"
        case searchCacheEntries = "search_cache_entries"
        case notificationsTotal = "notifications_total"
        case notifications7d = "notifications_7d"
        case recentActivity7d = "recent_activity_7d"
        case feedbackTotal = "feedback_total"
        case feedbackPositive = "feedback_positive"
        case feedbackNegative = "feedback_negative"
        case storeReportsTotal = "store_reports_total"
        case storeReports7d = "store_reports_7d"
        case storeReviewsTotal = "store_reviews_total"
    }
}

public struct AdminDailyClicksPoint: Identifiable, Codable, Equatable {
    public var id: String { day }
    public let day: String
    public let realClicks: Int
    public let totalClicks: Int

    enum CodingKeys: String, CodingKey {
        case day
        case realClicks = "real_clicks"
        case totalClicks = "total_clicks"
    }

    public var date: Date { AdminFormatters.parseYMD(day) ?? Date() }
    public var shortLabel: String { AdminFormatters.dayLabel(from: day) }
}

public struct AdminDailyChatsPoint: Identifiable, Codable, Equatable {
    public var id: String { day }
    public let day: String
    public let sessions: Int

    public var date: Date { AdminFormatters.parseYMD(day) ?? Date() }
    public var shortLabel: String { AdminFormatters.dayLabel(from: day) }
}

public struct AdminAffiliateSnapshot: Codable, Equatable {
    public let totalClicks: Int
    public let realClicksTotal: Int
    public let realClicks7d: Int
    public let realClicks24h: Int
    public let testClicksTotal: Int
    public let byNetwork: [String: Int]
    public let byStore: [String: Int]
    public let dailyClicks14d: [AdminDailyClicksPoint]

    enum CodingKeys: String, CodingKey {
        case totalClicks = "total_clicks"
        case realClicksTotal = "real_clicks_total"
        case realClicks7d = "real_clicks_7d"
        case realClicks24h = "real_clicks_24h"
        case testClicksTotal = "test_clicks_total"
        case byNetwork = "by_network"
        case byStore = "by_store"
        case dailyClicks14d = "daily_clicks_14d"
    }
}

public struct AdminCronJobItem: Identifiable, Codable, Equatable {
    public var id: Int { jobid }
    public let jobid: Int
    public let jobname: String
    public let schedule: String
    public let active: Bool
    public let lastStatus: String?
    public let lastStartTime: String?
    public let lastDurationSec: Double?
    public let returnMessage: String?

    enum CodingKeys: String, CodingKey {
        case jobid
        case jobname
        case schedule
        case active
        case lastStatus = "last_status"
        case lastStartTime = "last_start_time"
        case lastDurationSec = "last_duration_sec"
        case returnMessage = "return_message"
    }

    public var isSucceeded: Bool { lastStatus?.lowercased() == "succeeded" }
    public var isFailed: Bool { lastStatus?.lowercased() == "failed" }
}

public struct AdminProjectSnapshot: Codable, Equatable {
    public let capturedAt: String?
    public let database: AdminDatabaseSnapshot
    public let catalog: AdminCatalogSnapshot
    public let engagement: AdminEngagementSnapshot
    public let affiliate: AdminAffiliateSnapshot
    public let dailyChats14d: [AdminDailyChatsPoint]
    public let cronJobs: [AdminCronJobItem]

    enum CodingKeys: String, CodingKey {
        case capturedAt = "captured_at"
        case database
        case catalog
        case engagement
        case affiliate
        case dailyChats14d = "daily_chats_14d"
        case cronJobs = "cron_jobs"
    }
}

// MARK: - Coupons, Affiliate Clicks, Reports & Reviews

public struct AdminCouponItem: Identifiable, Codable, Equatable {
    public let id: String
    public let storeId: String?
    public let storeName: String?
    public let code: String?
    public let title: String
    public let description: String?
    public let discountType: String?
    public let discountValue: Double?
    public let minSpend: Double?
    public let endsAt: String?
    public let isActive: Bool?
    public let isVerified: Bool?
    public let lastSyncedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case storeId = "store_id"
        case storeName = "store_name"
        case code
        case title
        case description
        case discountType = "discount_type"
        case discountValue = "discount_value"
        case minSpend = "min_spend"
        case endsAt = "ends_at"
        case isActive = "is_active"
        case isVerified = "is_verified"
        case lastSyncedAt = "last_synced_at"
    }

    public var hasCode: Bool {
        guard let c = code else { return false }
        return !c.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var endsDate: Date? { AdminFormatters.parseISO(endsAt) }

    public var isExpiringSoon: Bool {
        guard let end = endsDate else { return false }
        let hours = end.timeIntervalSinceNow / 3600.0
        return hours > 0 && hours <= 48.0
    }

    public var isExpired: Bool {
        guard let end = endsDate else { return false }
        return end < Date()
    }

    public var formattedDiscount: String {
        switch (discountType ?? "").lowercased() {
        case "percent":
            if let v = discountValue {
                return v.rounded() == v ? "-\(Int(v))%" : String(format: "-%.1f%%", v)
            }
            return "Sconto %"
        case "fixed", "amount":
            if let v = discountValue {
                return String(format: "-€%.0f", v)
            }
            return "Sconto €"
        case "free_shipping":
            return "Sped. Gratis"
        default:
            return "Promo"
        }
    }
}

public struct AffiliateClickItem: Identifiable, Codable, Equatable {
    public let id: String
    public let storeId: String?
    public let offerId: String?
    public let targetUrl: String?
    public let monetizedUrl: String?
    public let source: String?
    public let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case storeId = "store_id"
        case offerId = "offer_id"
        case targetUrl = "target_url"
        case monetizedUrl = "monetized_url"
        case source
        case createdAt = "created_at"
    }

    public var isTestClick: Bool {
        let s = (source ?? "").lowercased()
        return s == "unit_test" || s == "test_runner" || s == "verify"
    }

    public var networkLabel: String {
        let m = (monetizedUrl ?? "").lowercased()
        if m.contains("awin1.com") || m.contains("zenaps") { return "Awin" }
        if m.contains("viglink") || m.contains("sovrn") { return "Sovrn" }
        return "Direct"
    }
}

public struct AdminStoreReportItem: Identifiable, Codable, Equatable {
    public let id: String
    public let storeId: String?
    public let storeName: String?
    public let reason: String?
    public let details: String?
    public let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case storeId = "store_id"
        case storeName = "store_name"
        case reason
        case details
        case createdAt = "created_at"
    }
}

public struct AdminStoreReviewItem: Identifiable, Codable, Equatable {
    public let id: String
    public let storeId: String?
    public let authorName: String?
    public let rating: Int?
    public let reviewText: String?
    public let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case storeId = "store_id"
        case authorName = "author_name"
        case rating
        case reviewText = "review_text"
        case createdAt = "created_at"
    }
}

public struct AdminModerationFeed: Codable, Equatable {
    public let feedbacks: [SearchFeedbackItem]
    public let storeReports: [AdminStoreReportItem]
    public let storeReviews: [AdminStoreReviewItem]

    enum CodingKeys: String, CodingKey {
        case feedbacks
        case storeReports = "store_reports"
        case storeReviews = "store_reviews"
    }
}

public struct AdminEdgeFunctionStatus: Identifiable, Equatable {
    public let id: String
    public let name: String
    public let description: String
    public var isReachable: Bool?
    public var statusCode: Int?
    public var latencyMs: Int?
    public var checkedAt: Date?

    public static let defaults: [AdminEdgeFunctionStatus] = [
        AdminEdgeFunctionStatus(id: "smart-search", name: "smart-search", description: "Motore di ricerca AI & agenti", isReachable: nil, statusCode: nil, latencyMs: nil, checkedAt: nil),
        AdminEdgeFunctionStatus(id: "live-offer-verify", name: "live-offer-verify", description: "Verifica live prezzi e taglie", isReachable: nil, statusCode: nil, latencyMs: nil, checkedAt: nil),
        AdminEdgeFunctionStatus(id: "visual-search", name: "visual-search", description: "Ricerca visiva da immagine", isReachable: nil, statusCode: nil, latencyMs: nil, checkedAt: nil),
        AdminEdgeFunctionStatus(id: "delete-account", name: "delete-account", description: "Cancellazione account GDPR", isReachable: nil, statusCode: nil, latencyMs: nil, checkedAt: nil)
    ]
}

// MARK: - AnyCodableValue Helper

public enum AnyCodableValue: Codable, Equatable {
    case int(Int)
    case double(Double)
    case string(String)
    case bool(Bool)

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let val = try? container.decode(Int.self) {
            self = .int(val)
        } else if let val = try? container.decode(Double.self) {
            self = .double(val)
        } else if let val = try? container.decode(Bool.self) {
            self = .bool(val)
        } else if let val = try? container.decode(String.self) {
            self = .string(val)
        } else {
            self = .string("—")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .int(let v): try container.encode(v)
        case .double(let v): try container.encode(v)
        case .string(let v): try container.encode(v)
        case .bool(let v): try container.encode(v)
        }
    }

    public var stringValue: String {
        switch self {
        case .int(let v): return "\(v)"
        case .double(let v): return String(format: "%.1f", v)
        case .string(let v): return v
        case .bool(let v): return v ? "Sì" : "No"
        }
    }

    public var numericSortValue: Double {
        switch self {
        case .int(let v): return Double(v)
        case .double(let v): return v
        case .string(let v): return Double(v) ?? -1
        case .bool(let v): return v ? 1 : 0
        }
    }
}

// MARK: - Search Feedback Models

public struct ProductEvaluationItem: Codable, Equatable, Identifiable {
    public var id: String { productId ?? productName ?? UUID().uuidString }
    public let productId: String?
    public let productName: String?
    public let thumb: String?

    enum CodingKeys: String, CodingKey {
        case productId = "product_id"
        case productName = "product_name"
        case thumb
    }

    public var isThumbUp: Bool {
        thumb?.lowercased() == "up"
    }
}

public struct SearchFeedbackItem: Identifiable, Codable, Equatable {
    public let id: String
    public let deviceId: String?
    public let userId: String?
    public let query: String
    public let feedbackType: String
    public let comment: String?
    public let productEvaluations: [ProductEvaluationItem]?
    public let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case deviceId = "device_id"
        case userId = "user_id"
        case query
        case feedbackType = "feedback_type"
        case comment
        case productEvaluations = "product_evaluations"
        case createdAt = "created_at"
    }

    public var isPositive: Bool {
        feedbackType.lowercased() == "positive"
    }

    public var hasComment: Bool {
        guard let comment = comment else { return false }
        return !comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var displayCreatedAt: String {
        AdminFormatters.shortDateString(from: createdAt)
    }
}

// MARK: - Embedding Coverage & Job Models

public struct EmbeddingCategoryCoverage: Identifiable, Codable, Equatable {
    public var id: String { category }
    public let category: String
    public let activeCount: Int
    public let embeddedCount: Int
    public let missingCount: Int
    public let coveragePct: Double?

    enum CodingKeys: String, CodingKey {
        case category
        case activeCount = "active_count"
        case embeddedCount = "embedded_count"
        case missingCount = "missing_count"
        case coveragePct = "coverage_pct"
    }

    public var effectiveCoveragePct: Double {
        if let pct = coveragePct { return pct }
        guard activeCount > 0 else { return 100.0 }
        return Double(embeddedCount) / Double(activeCount) * 100.0
    }

    public var displayName: String {
        switch category.lowercased() {
        case "running_shoes": return "Scarpe Running"
        case "trail_running": return "Trail Running"
        case "football_boots": return "Scarpini Calcio"
        case "swim": return "Nuoto & Piscina"
        case "gps_watch": return "Smartwatch GPS"
        case "cycling": return "Ciclismo"
        case "padel": return "Padel & Tennis"
        case "fitness": return "Fitness & Palestra"
        case "shoes": return "Scarpe Generiche"
        case "top": return "Maglie & Top"
        case "pants": return "Pantaloni & Shorts"
        case "jacket": return "Giacche"
        case "socks": return "Calze"
        case "gear": return "Accessori & Gear"
        case "outdoor": return "Outdoor & Trekking"
        case "hydration": return "Idratazione"
        case "pack": return "Zaini & Marsupi"
        case "eyewear": return "Occhiali Sportivi"
        case "nutrition": return "Nutrizione"
        case "mount": return "Supporti & Attacchi"
        case "strap": return "Cinturini"
        case "case": return "Custodie"
        case "sensor": return "Sensori"
        default: return category.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

public struct EmbeddingJobStatus: Codable, Equatable {
    public let isRunning: Bool
    public let category: String?
    public let batchSize: Int
    public let limit: Int?
    public let processedCount: Int
    public let startedAt: String?
    public let lastFinishedAt: String?
    public let lastStatus: String?
    public let lastError: String?
    public let stopRequested: Bool?

    enum CodingKeys: String, CodingKey {
        case isRunning = "is_running"
        case category
        case batchSize = "batch_size"
        case limit
        case processedCount = "processed_count"
        case startedAt = "started_at"
        case lastFinishedAt = "last_finished_at"
        case lastStatus = "last_status"
        case lastError = "last_error"
        case stopRequested = "stop_requested"
    }

    public static let idle = EmbeddingJobStatus(
        isRunning: false,
        category: nil,
        batchSize: 25,
        limit: nil,
        processedCount: 0,
        startedAt: nil,
        lastFinishedAt: nil,
        lastStatus: "idle",
        lastError: nil,
        stopRequested: false
    )
}

public struct EmbeddingCoverageSummary: Codable, Equatable {
    public let totalActive: Int
    public let totalEmbedded: Int
    public let totalMissing: Int
    public let coveragePct: Double
    public let byCategory: [EmbeddingCategoryCoverage]

    enum CodingKeys: String, CodingKey {
        case totalActive = "total_active"
        case totalEmbedded = "total_embedded"
        case totalMissing = "total_missing"
        case coveragePct = "coverage_pct"
        case byCategory = "by_category"
    }
}

public struct EmbeddingAdminStatusResponse: Codable, Equatable {
    public let job: EmbeddingJobStatus
    public let coverage: EmbeddingCoverageSummary
}
