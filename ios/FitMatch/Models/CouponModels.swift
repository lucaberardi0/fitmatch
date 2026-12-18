import Foundation
import Combine

// MARK: - Store Coupon Model

struct StoreCoupon: Codable, Identifiable, Hashable {
    let id: String
    let source: String
    let external_id: String?
    let store_id: String
    let store_name: String
    let awin_merchant_id: String?
    let offer_type: String
    let code: String?
    let title: String
    let description: String?
    let terms: String?
    let discount_type: String?
    let discount_value: Double?
    let min_spend: Double?
    let only_sale_items: Bool
    let only_full_price: Bool
    let applies_to_brands: [String]
    let excluded_brands: [String]
    let applies_to_categories: [String]
    let match_confidence: String
    let is_verified: Bool
    let regions: [String]
    let landing_url: String?
    let affiliate_url: String?
    let starts_at: String?
    let ends_at: String?
    let status: String
    let is_active: Bool
    let last_synced_at: String?

    enum CodingKeys: String, CodingKey {
        case id, source, external_id, store_id, store_name, awin_merchant_id
        case offer_type, code, title, description, terms
        case discount_type, discount_value, min_spend
        case only_sale_items, only_full_price
        case applies_to_brands, excluded_brands, applies_to_categories
        case match_confidence, is_verified, regions
        case landing_url, affiliate_url, starts_at, ends_at, status, is_active, last_synced_at
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        source = (try? c.decode(String.self, forKey: .source)) ?? "awin"
        external_id = try? c.decode(String.self, forKey: .external_id)
        store_id = try c.decode(String.self, forKey: .store_id)
        store_name = (try? c.decode(String.self, forKey: .store_name)) ?? store_id.capitalized
        awin_merchant_id = try? c.decode(String.self, forKey: .awin_merchant_id)
        offer_type = (try? c.decode(String.self, forKey: .offer_type)) ?? "voucher"
        code = try? c.decode(String.self, forKey: .code)
        title = try c.decode(String.self, forKey: .title)
        description = try? c.decode(String.self, forKey: .description)
        terms = try? c.decode(String.self, forKey: .terms)
        discount_type = try? c.decode(String.self, forKey: .discount_type)
        discount_value = Self.decodeFlexibleDouble(from: c, forKey: .discount_value)
        min_spend = Self.decodeFlexibleDouble(from: c, forKey: .min_spend)
        only_sale_items = (try? c.decode(Bool.self, forKey: .only_sale_items)) ?? false
        only_full_price = (try? c.decode(Bool.self, forKey: .only_full_price)) ?? false
        applies_to_brands = (try? c.decode([String].self, forKey: .applies_to_brands)) ?? []
        excluded_brands = (try? c.decode([String].self, forKey: .excluded_brands)) ?? []
        applies_to_categories = (try? c.decode([String].self, forKey: .applies_to_categories)) ?? []
        match_confidence = (try? c.decode(String.self, forKey: .match_confidence)) ?? "conditional"
        is_verified = (try? c.decode(Bool.self, forKey: .is_verified)) ?? true
        regions = (try? c.decode([String].self, forKey: .regions)) ?? []
        landing_url = try? c.decode(String.self, forKey: .landing_url)
        affiliate_url = try? c.decode(String.self, forKey: .affiliate_url)
        starts_at = try? c.decode(String.self, forKey: .starts_at)
        ends_at = try? c.decode(String.self, forKey: .ends_at)
        status = (try? c.decode(String.self, forKey: .status)) ?? "active"
        is_active = (try? c.decode(Bool.self, forKey: .is_active)) ?? true
        last_synced_at = try? c.decode(String.self, forKey: .last_synced_at)
    }

    private static func decodeFlexibleDouble(from container: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) -> Double? {
        if let d = try? container.decode(Double.self, forKey: key) { return d }
        if let s = try? container.decode(String.self, forKey: key), let d = Double(s) { return d }
        return nil
    }

    var cleanCode: String? {
        guard let raw = code?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    var hasCode: Bool {
        cleanCode != nil
    }

    var parsedStartsAt: Date? {
        starts_at.flatMap { FastDateFormatters.parseISO($0) }
    }

    var parsedEndsAt: Date? {
        ends_at.flatMap { FastDateFormatters.parseISO($0) }
    }

    var isUpcoming: Bool {
        if status.lowercased() == "upcoming" { return true }
        if let s = parsedStartsAt, s > Date() { return true }
        return false
    }

    var isExpired: Bool {
        if !is_active || status.lowercased() == "expired" { return true }
        if let e = parsedEndsAt, e < Date() { return true }
        return false
    }

    var isActiveNow: Bool {
        !isExpired && !isUpcoming
    }

    var isExpiringSoon: Bool {
        guard isActiveNow, let e = parsedEndsAt else { return false }
        let hoursLeft = e.timeIntervalSinceNow / 3600.0
        return hoursLeft >= 0 && hoursLeft <= 72.0
    }

    var formattedDiscountBadge: String {
        if let val = discount_value, val > 0 {
            if discount_type == "percent" {
                let txt = val.truncatingRemainder(dividingBy: 1) == 0
                    ? "\(Int(val))%"
                    : String(format: "%.1f%%", val).replacingOccurrences(of: ".", with: ",")
                return only_sale_items ? "EXTRA -\(txt)" : "-\(txt)"
            }
            if discount_type == "fixed" {
                let txt = val.truncatingRemainder(dividingBy: 1) == 0
                    ? "\(Int(val)) €"
                    : String(format: "%.2f €", val).replacingOccurrences(of: ".", with: ",")
                return "-\(txt)"
            }
        }
        if discount_type == "free_shipping" {
            return "SPED. GRATIS"
        }
        return hasCode ? "CODICE" : "PROMO"
    }

    var formattedValidityLabel: String? {
        if isUpcoming, let s = parsedStartsAt {
            return "Dal \(Self.shortItalianDateFormatter.string(from: s))"
        }
        if let e = parsedEndsAt {
            let hours = e.timeIntervalSinceNow / 3600.0
            if hours > 0 && hours < 24 {
                return "Scade oggi"
            }
            if hours >= 24 && hours <= 48 {
                return "Scade domani"
            }
            return "Fino al \(Self.shortItalianDateFormatter.string(from: e))"
        }
        return nil
    }

    var restrictionTags: [String] {
        var tags: [String] = []
        if only_sale_items {
            tags.append("Solo saldi")
        } else if only_full_price {
            tags.append("Prezzo pieno")
        }
        if !applies_to_brands.isEmpty {
            let formatted = applies_to_brands.prefix(2).map { $0.capitalized }.joined(separator: ", ")
            tags.append("Brand: \(formatted)")
        }
        if let minSpend = min_spend, minSpend > 0 {
            let amt = minSpend.truncatingRemainder(dividingBy: 1) == 0
                ? "\(Int(minSpend)) €"
                : String(format: "%.2f €", minSpend).replacingOccurrences(of: ".", with: ",")
            tags.append("Min. \(amt)")
        }
        if !applies_to_categories.isEmpty {
            let catNames = applies_to_categories.map { cat -> String in
                switch cat.lowercased() {
                case "shoes": return "Scarpe"
                case "apparel": return "Abbigliamento"
                case "gear": return "Attrezzatura"
                default: return cat.capitalized
                }
            }
            tags.append(catNames.joined(separator: ", "))
        }
        return tags
    }

    var primaryBrandForStoreNavigation: String? {
        guard let first = applies_to_brands.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              !first.isEmpty else {
            return nil
        }
        return first.capitalized
    }

    private static let storeFallbackHomepages: [String: String] = [
        "adidas": "https://www.adidas.it",
        "bstn": "https://www.bstn.com/eu_it",
        "cisalfa": "https://www.cisalfasport.it/it-it",
        "footpatrol": "https://www.footpatrol.it",
        "nike": "https://www.nike.com/it",
        "solebox": "https://www.solebox.com/de-at",
        "alltricks": "https://www.alltricks.it",
        "decathlon": "https://www.decathlon.it",
        "deporvillage": "https://www.deporvillage.it",
        "df_sportspecialist": "https://www.df-sportspecialist.it",
        "maxisport": "https://www.maxisport.com",
        "misterrunning": "https://www.misterrunning.com",
        "nencini": "https://www.nencinisport.it",
        "puma": "https://eu.puma.com/it/it",
        "sportler": "https://www.sportler.com/it/it",
        "top4running": "https://top4running.it",
        "tradeinn": "https://www.tradeinn.com/runnerinn/it",
    ]

    var destinationTargetUrl: String? {
        if let aff = affiliate_url?.trimmingCharacters(in: .whitespacesAndNewlines), !aff.isEmpty {
            return aff
        }
        if let land = landing_url?.trimmingCharacters(in: .whitespacesAndNewlines), !land.isEmpty {
            return land
        }
        return Self.storeFallbackHomepages[store_id.lowercased()]
    }

    private static let shortItalianDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "it_IT")
        f.dateFormat = "d MMM"
        return f
    }()
}

// MARK: - Per-Offer Coupon Eligibility Result & Engine

struct CouponEligibilityResult: Identifiable, Hashable {
    let coupon: StoreCoupon
    let meetsMinSpend: Bool
    let estimatedFinalPrice: Double?
    let estimatedSavings: Double?
    let eligibilityReason: String
    let isConditional: Bool

    var id: String { coupon.id }

    var formattedEstimatedFinalPrice: String? {
        guard let p = estimatedFinalPrice else { return nil }
        return String(format: "%.2f €", p).replacingOccurrences(of: ".", with: ",")
    }

    var formattedEstimatedSavings: String? {
        guard let s = estimatedSavings else { return nil }
        return String(format: "%.2f €", s).replacingOccurrences(of: ".", with: ",")
    }
}

enum CouponEligibilityEngine {
    private static let knownBrandAliases: [(pattern: String, canonical: String)] = [
        ("adidas", "adidas"),
        ("nike", "nike"),
        ("jordan", "jordan"),
        ("new balance", "new balance"),
        ("asics", "asics"),
        ("puma", "puma"),
        ("vans", "vans"),
        ("timberland", "timberland"),
        ("salomon", "salomon"),
        ("hoka", "hoka"),
        ("brooks", "brooks"),
        ("saucony", "saucony"),
        ("mizuno", "mizuno"),
        ("on running", "on running"),
        ("converse", "converse"),
        ("reebok", "reebok"),
        ("under armour", "under armour"),
        ("north face", "the north face"),
        ("patagonia", "patagonia"),
        ("columbia", "columbia"),
        ("carhartt", "carhartt"),
        ("lacoste", "lacoste"),
        ("ralph lauren", "ralph lauren"),
        ("calvin klein", "calvin klein"),
        ("tommy hilfiger", "tommy hilfiger"),
        ("dr. martens", "dr. martens"),
        ("dr martens", "dr. martens"),
        ("birkenstock", "birkenstock"),
        ("crocs", "crocs"),
        ("oakley", "oakley"),
        ("garmin", "garmin"),
        ("polar", "polar"),
        ("suunto", "suunto"),
        ("wilson", "wilson"),
        ("babolat", "babolat"),
        ("head", "head"),
        ("yonex", "yonex"),
        ("specialized", "specialized"),
        ("cannondale", "cannondale"),
        ("scott", "scott"),
        ("castelli", "castelli"),
        ("gore", "gore"),
        ("leatt", "leatt"),
        ("ea7", "ea7"),
        ("champion", "champion"),
        ("fila", "fila"),
        ("diadora", "diadora"),
        ("kappa", "kappa"),
        ("arena", "arena"),
        ("speedo", "speedo"),
        ("new era", "new era"),
        ("ugg", "ugg"),
    ]

    private static let italianAllowedRegions: Set<String> = [
        "IT", "ITA", "ITALY", "ITALIA", "ALL", "GLOBAL", "EU", "EUROPE"
    ]

    static func canonicalBrand(_ raw: String?) -> String {
        let low = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !low.isEmpty else { return "" }
        for entry in knownBrandAliases {
            if low.contains(entry.pattern) {
                return entry.canonical
            }
        }
        return low
    }

    static func inferredBrands(productBrand: String?, title: String?) -> Set<String> {
        var result = Set<String>()
        let direct = canonicalBrand(productBrand)
        if !direct.isEmpty { result.insert(direct) }
        let titleLow = (title ?? "").lowercased()
        if !titleLow.isEmpty {
            for entry in knownBrandAliases where titleLow.contains(entry.pattern) {
                result.insert(entry.canonical)
            }
        }
        return result
    }

    static func normalizedCategoryBucket(_ rawCategory: String?) -> String? {
        let low = (rawCategory ?? "").lowercased()
        if low.isEmpty { return nil }
        if low.contains("shoe") || low.contains("scarp") || low.contains("calz") || low.contains("sneaker") {
            return "shoes"
        }
        if low.contains("apparel") || low.contains("abbig") || low.contains("cloth") {
            return "apparel"
        }
        if low.contains("gear") || low.contains("attrez") || low.contains("access") || low.contains("bike") || low.contains("bici") {
            return "gear"
        }
        return nil
    }

    static func evaluate(
        coupons: [StoreCoupon],
        forOffer offer: Offer,
        product: MatchedProduct,
        now: Date = Date()
    ) -> [CouponEligibilityResult] {
        let offerStore = offer.store_id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !offerStore.isEmpty, offer.in_stock != false, offer.price > 0 else { return [] }

        let isOnSale = ((offer.original_price ?? 0) > offer.price + 0.01) || ((offer.discount_pct ?? 0) > 0.5)
        let resolvedBrand = offer.effectiveBrand.isEmpty ? product.effectiveBrand : offer.effectiveBrand
        let brands = inferredBrands(productBrand: resolvedBrand, title: "\(offer.title) \(product.canonical_name)")
        let catBucket = normalizedCategoryBucket(product.category)

        var results: [CouponEligibilityResult] = []
        for coupon in coupons {
            let cStore = coupon.store_id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard cStore == offerStore else { continue }
            guard coupon.is_active, coupon.status.lowercased() == "active" else { continue }
            if let s = coupon.parsedStartsAt, now < s { continue }
            if let e = coupon.parsedEndsAt, now > e { continue }

            if !coupon.regions.isEmpty {
                let upper = coupon.regions.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
                if !upper.contains(where: { italianAllowedRegions.contains($0) }) {
                    continue
                }
            }

            if coupon.only_sale_items && !isOnSale { continue }
            if coupon.only_full_price && isOnSale { continue }

            let excluded = Set(coupon.excluded_brands.map { canonicalBrand($0) }.filter { !$0.isEmpty })
            if !excluded.isEmpty && !brands.isEmpty && !brands.isDisjoint(with: excluded) {
                continue
            }

            let requiredBrands = Set(coupon.applies_to_brands.map { canonicalBrand($0) }.filter { !$0.isEmpty })
            if !requiredBrands.isEmpty {
                if brands.isEmpty || brands.isDisjoint(with: requiredBrands) {
                    continue
                }
            }

            if !coupon.applies_to_categories.isEmpty, let bucket = catBucket {
                let reqCats = Set(coupon.applies_to_categories.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) })
                if !reqCats.contains(bucket) {
                    continue
                }
            }

            let minSpend = coupon.min_spend
            let meetsMin = (minSpend == nil) || (offer.price >= (minSpend ?? 0))

            var estPrice: Double? = nil
            var estSavings: Double? = nil
            if meetsMin, let dVal = coupon.discount_value, dVal > 0 {
                if coupon.discount_type == "percent", dVal < 95 {
                    let fp = (offer.price * (1.0 - dVal / 100.0) * 100.0).rounded() / 100.0
                    if fp > 0 {
                        estPrice = fp
                        estSavings = ((offer.price - fp) * 100.0).rounded() / 100.0
                    }
                } else if coupon.discount_type == "fixed", dVal < offer.price {
                    let fp = (max(0.01, offer.price - dVal) * 100.0).rounded() / 100.0
                    estPrice = fp
                    estSavings = ((offer.price - fp) * 100.0).rounded() / 100.0
                }
            }

            let reason: String
            if !meetsMin, let ms = minSpend {
                let amt = ms.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(ms)) €" : String(format: "%.2f €", ms).replacingOccurrences(of: ".", with: ",")
                reason = "Valido su ordini da \(amt)+"
            } else if coupon.match_confidence == "conditional" {
                reason = "Verifica esclusioni nei termini"
            } else if coupon.only_sale_items {
                reason = "Extra sconto su articoli in saldo"
            } else if !requiredBrands.isEmpty {
                reason = "Valido su \(requiredBrands.sorted().map { $0.capitalized }.joined(separator: ", "))"
            } else {
                reason = "Applicabile a questo articolo"
            }

            results.append(
                CouponEligibilityResult(
                    coupon: coupon,
                    meetsMinSpend: meetsMin,
                    estimatedFinalPrice: estPrice,
                    estimatedSavings: estSavings,
                    eligibilityReason: reason,
                    isConditional: coupon.match_confidence == "conditional"
                )
            )
        }

        return results.sorted { a, b in
            let aCode = a.coupon.hasCode ? 1 : 0
            let bCode = b.coupon.hasCode ? 1 : 0
            if aCode != bCode { return aCode > bCode }
            if a.meetsMinSpend != b.meetsMinSpend { return a.meetsMinSpend && !b.meetsMinSpend }
            let aExact = a.coupon.match_confidence == "exact" ? 2 : (a.coupon.match_confidence == "store_wide" ? 1 : 0)
            let bExact = b.coupon.match_confidence == "exact" ? 2 : (b.coupon.match_confidence == "store_wide" ? 1 : 0)
            if aExact != bExact { return aExact > bExact }
            let aSav = a.estimatedSavings ?? 0
            let bSav = b.estimatedSavings ?? 0
            if abs(aSav - bSav) > 0.01 { return aSav > bSav }
            return (a.coupon.ends_at ?? "9999-12-31") < (b.coupon.ends_at ?? "9999-12-31")
        }
    }
}

// MARK: - Shared Coupon Manager

@MainActor
final class CouponManager: ObservableObject {
    static let shared = CouponManager()

    @Published private(set) var coupons: [StoreCoupon] = []
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var lastLoadedAt: Date? = nil

    private var activeLoadTask: Task<Void, Never>? = nil
    private let cacheTTLSeconds: TimeInterval = 10 * 60

    private init() {}

    func ensureLoaded() {
        if let last = lastLoadedAt, Date().timeIntervalSince(last) < cacheTTLSeconds, !coupons.isEmpty {
            return
        }
        Task {
            await refresh(force: false)
        }
    }

    func refresh(force: Bool = true) async {
        if !force, let last = lastLoadedAt, Date().timeIntervalSince(last) < cacheTTLSeconds, !coupons.isEmpty {
            return
        }
        if let existing = activeLoadTask {
            await existing.value
            return
        }
        let task = Task {
            isLoading = coupons.isEmpty
            let fetched = await SupabaseManager.shared.fetchActiveStoreCoupons()
            if !fetched.isEmpty || lastLoadedAt == nil || force {
                self.coupons = fetched.filter { !$0.isExpired }
            }
            self.lastLoadedAt = Date()
            self.isLoading = false
        }
        activeLoadTask = task
        await task.value
        activeLoadTask = nil
    }

    func mergeLiveCoupons(_ incoming: [StoreCoupon]) {
        guard !incoming.isEmpty else { return }
        var byId: [String: StoreCoupon] = Dictionary(uniqueKeysWithValues: coupons.map { ($0.id, $0) })
        for c in incoming where !c.isExpired {
            byId[c.id] = c
        }
        coupons = Array(byId.values).sorted {
            ($0.ends_at ?? "9999-12-31") < ($1.ends_at ?? "9999-12-31")
        }
    }

    func coupons(forStoreId storeId: String) -> [StoreCoupon] {
        let low = storeId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return coupons.filter { $0.store_id.lowercased() == low && $0.isActiveNow }
    }

    func eligibleCoupons(forOffer offer: Offer, product: MatchedProduct) -> [CouponEligibilityResult] {
        CouponEligibilityEngine.evaluate(coupons: coupons, forOffer: offer, product: product)
    }
}
