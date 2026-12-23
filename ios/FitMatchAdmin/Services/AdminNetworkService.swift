import Foundation
import Combine

public struct CrawlLogItem: Identifiable, Codable, Equatable {
    public let id: Int
    public let storeId: String
    public let category: String
    public let itemsFound: Int
    public let durationSeconds: Double
    public let crawledAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case storeId = "store_id"
        case category
        case itemsFound = "items_found"
        case durationSeconds = "duration_seconds"
        case crawledAt = "crawled_at"
    }
}

@MainActor
public class AdminNetworkService: ObservableObject {
    public static let shared = AdminNetworkService()

    public static let defaultProductionBackendURL = "https://fitmatch-backend-klhv.onrender.com"
    public static let defaultLocalBackendURL = "http://127.0.0.1:8000"

    private static let backendURLKey = "fitmatch_admin_backend_url"
    private static let adminSecretKey = "fitmatch_admin_pipeline_secret"

    // Production Cloud Supabase instance
    public let supabaseProjectRef = "goopfdvnqhdmsoutkldp"
    public let supabaseHostURL = "https://goopfdvnqhdmsoutkldp.supabase.co"
    public let supabaseBaseURL = "https://goopfdvnqhdmsoutkldp.supabase.co/rest/v1"
    public let supabaseFunctionsURL = "https://goopfdvnqhdmsoutkldp.supabase.co/functions/v1"
    public let supabaseApiKey = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Imdvb3BmZHZucWhkbXNvdXRrbGRwIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTM1MzA3MzIsImV4cCI6MjEwOTEwNjczMn0.iXpBGsAORT0-1oFtQh-PAmgfwkGRVTyekalZoS2_Zyo"

    @Published public var backendURL: String {
        didSet {
            UserDefaults.standard.set(backendURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.backendURLKey)
        }
    }

    @Published public var adminSecret: String {
        didSet {
            UserDefaults.standard.set(adminSecret.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.adminSecretKey)
        }
    }

    public var hasAdminSecret: Bool {
        !adminSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @Published public var isBackendOnline: Bool = false
    @Published public var isSupabaseOnline: Bool = false
    @Published public var supabaseLatencyMs: Int?
    @Published public var backendLatencyMs: Int?
    @Published public var edgeFunctionStatuses: [AdminEdgeFunctionStatus] = AdminEdgeFunctionStatus.defaults

    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        self.session = URLSession(configuration: config)

        let savedBackend = UserDefaults.standard.string(forKey: Self.backendURLKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let savedBackend = savedBackend, !savedBackend.isEmpty {
            self.backendURL = savedBackend
        } else {
            #if targetEnvironment(simulator)
            self.backendURL = Self.defaultLocalBackendURL
            #else
            self.backendURL = Self.defaultProductionBackendURL
            #endif
        }

        self.adminSecret = UserDefaults.standard.string(forKey: Self.adminSecretKey) ?? ""
    }

    private func normalizedBackendURL() -> String {
        backendURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private func makeSupabaseHeaders() -> [String: String] {
        [
            "apikey": supabaseApiKey,
            "Authorization": "Bearer \(supabaseApiKey)",
            "Content-Type": "application/json",
            "Accept": "application/json"
        ]
    }

    private func supabaseRequest(path: String, method: String = "GET", body: Data? = nil, timeout: TimeInterval = 15) -> URLRequest? {
        guard let url = URL(string: "\(supabaseBaseURL)/\(path)") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.httpBody = body
        for (k, v) in makeSupabaseHeaders() {
            req.setValue(v, forHTTPHeaderField: k)
        }
        return req
    }

    // MARK: - Supabase Project Telemetry Snapshot

    public func fetchProjectSnapshot() async -> AdminProjectSnapshot? {
        guard let req = supabaseRequest(path: "rpc/get_admin_project_snapshot_v1", method: "POST", body: Data("{}".utf8), timeout: 25) else {
            return nil
        }
        let start = Date()
        do {
            let (data, resp) = try await session.data(for: req)
            let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
                self.isSupabaseOnline = false
                return nil
            }
            let decoded = try JSONDecoder().decode(AdminProjectSnapshot.self, from: data)
            self.isSupabaseOnline = true
            self.supabaseLatencyMs = elapsedMs
            return decoded
        } catch {
            print("[AdminNetwork] Error fetching project snapshot: \(error)")
            return nil
        }
    }

    // MARK: - Supabase Direct Catalog, Stores, Coupons & Telemetry

    public func fetchStoresDirectory() async -> [AdminStoreDirectoryItem] {
        let query = "stores?select=id,name,rating,review_count,logo_url,base_url,standard_shipping_cost,free_shipping_threshold,courier,awin_merchant_id,is_verified&order=name.asc"
        guard let req = supabaseRequest(path: query) else { return [] }
        do {
            let (data, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            let items = try JSONDecoder().decode([AdminStoreDirectoryItem].self, from: data)
            self.isSupabaseOnline = true
            return items
        } catch {
            print("[AdminNetwork] Error fetching stores directory: \(error)")
            return []
        }
    }

    public func fetchStoreCoupons(includeInactive: Bool = false) async -> [AdminCouponItem] {
        var query = "store_coupons?select=id,store_id,store_name,code,title,description,discount_type,discount_value,min_spend,ends_at,is_active,is_verified,last_synced_at&order=ends_at.asc.nullslast&limit=100"
        if !includeInactive {
            query += "&is_active=eq.true"
        }
        guard let req = supabaseRequest(path: query) else { return [] }
        do {
            let (data, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            return try JSONDecoder().decode([AdminCouponItem].self, from: data)
        } catch {
            print("[AdminNetwork] Error fetching coupons: \(error)")
            return []
        }
    }

    public func fetchRecentAffiliateClicksDirect(limit: Int = 80) async -> [AffiliateClickItem] {
        let query = "affiliate_clicks?select=id,store_id,offer_id,target_url,monetized_url,source,created_at&order=created_at.desc&limit=\(limit)"
        guard let req = supabaseRequest(path: query) else { return [] }
        do {
            let (data, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            return try JSONDecoder().decode([AffiliateClickItem].self, from: data)
        } catch {
            print("[AdminNetwork] Error fetching affiliate clicks: \(error)")
            return []
        }
    }

    public func fetchStoreReviewsDirect(limit: Int = 40) async -> [AdminStoreReviewItem] {
        let query = "store_reviews?select=id,store_id,author_name,rating,review_text,created_at&order=created_at.desc&limit=\(limit)"
        guard let req = supabaseRequest(path: query) else { return [] }
        do {
            let (data, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            return try JSONDecoder().decode([AdminStoreReviewItem].self, from: data)
        } catch {
            print("[AdminNetwork] Error fetching store reviews: \(error)")
            return []
        }
    }

    public func fetchSyncSessions(limit: Int = 60, sessionType: String? = nil) async -> [SyncSessionItem] {
        var path = "sync_sessions?select=*&order=started_at.desc&limit=\(limit)"
        if let type = sessionType, !type.isEmpty {
            path += "&session_type=eq.\(type)"
        }
        guard let req = supabaseRequest(path: path) else { return [] }

        do {
            let (data, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            let items = try JSONDecoder().decode([SyncSessionItem].self, from: data)
            self.isSupabaseOnline = true
            return items
        } catch {
            print("[AdminNetwork] Error fetching sessions: \(error)")
            return []
        }
    }

    public func fetchStoreHealthMetrics() async -> [StoreHealthMetric] {
        guard let req = supabaseRequest(path: "store_health_metrics?select=*&order=total_offers.desc") else { return [] }

        do {
            let (data, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            let items = try JSONDecoder().decode([StoreHealthMetric].self, from: data)
            self.isSupabaseOnline = true
            return items
        } catch {
            print("[AdminNetwork] Error fetching store health: \(error)")
            return []
        }
    }

    public func fetchSessionCrawlLogs(sessionId: String) async -> [CrawlLogItem] {
        guard let req = supabaseRequest(path: "crawl_logs?session_id=eq.\(sessionId)&select=*&order=crawled_at.asc") else { return [] }
        do {
            let (data, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            return (try? JSONDecoder().decode([CrawlLogItem].self, from: data)) ?? []
        } catch {
            return []
        }
    }

    public func fetchStoreCrawlLogs(storeId: String, limit: Int = 20) async -> [CrawlLogItem] {
        let encoded = storeId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? storeId
        guard let req = supabaseRequest(path: "crawl_logs?store_id=eq.\(encoded)&select=*&order=crawled_at.desc&limit=\(limit)") else { return [] }
        do {
            let (data, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            return (try? JSONDecoder().decode([CrawlLogItem].self, from: data)) ?? []
        } catch {
            return []
        }
    }

    // MARK: - Secret-Protected Admin RPCs

    public func fetchModerationFeed(limit: Int = 60) async -> (feed: AdminModerationFeed?, error: String?) {
        let secret = adminSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty else {
            return (nil, "Chiave admin non configurata.")
        }
        let payload: [String: Any] = ["p_secret": secret, "p_limit": limit]
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let req = supabaseRequest(path: "rpc/admin_get_moderation_feed_v1", method: "POST", body: body, timeout: 15) else {
            return (nil, "Richiesta non valida.")
        }
        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200 {
                let decoded = try JSONDecoder().decode(AdminModerationFeed.self, from: data)
                return (decoded, nil)
            }
            if let errText = String(data: data, encoding: .utf8), !errText.isEmpty {
                return (nil, code == 401 || code == 403 || errText.contains("unauthorized") ? "Chiave admin non valida." : "Errore HTTP \(code).")
            }
            return (nil, "Errore HTTP \(code).")
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    public func deleteSyncSession(id: String) async -> Bool {
        let secret = adminSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        if !secret.isEmpty,
           let body = try? JSONSerialization.data(withJSONObject: ["p_secret": secret, "p_session_id": id]),
           let req = supabaseRequest(path: "rpc/pipeline_delete_sync_session", method: "POST", body: body) {
            if let (data, resp) = try? await session.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200 {
                if let boolVal = try? JSONDecoder().decode(Bool.self, from: data), boolVal {
                    return true
                }
                return true
            }
        }

        // Backend fallback
        if let bUrl = URL(string: "\(normalizedBackendURL())/api/scheduler/sessions/\(id)") {
            var req = URLRequest(url: bUrl)
            req.httpMethod = "DELETE"
            if let (_, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse, http.statusCode >= 200 && http.statusCode < 300 {
                return true
            }
        }

        return false
    }

    public func deleteFailedSessions() async -> Int? {
        let secret = adminSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        if !secret.isEmpty,
           let body = try? JSONSerialization.data(withJSONObject: ["p_secret": secret]),
           let req = supabaseRequest(path: "rpc/admin_delete_failed_sessions_v1", method: "POST", body: body) {
            if let (data, resp) = try? await session.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let deleted = try? JSONDecoder().decode(Int.self, from: data) {
                return deleted
            }
        }

        // Backend fallback
        if let bUrl = URL(string: "\(normalizedBackendURL())/api/scheduler/sessions?status=failed") {
            var req = URLRequest(url: bUrl)
            req.httpMethod = "DELETE"
            if let (_, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse, http.statusCode >= 200 && http.statusCode < 300 {
                return 0
            }
        }

        return nil
    }

    public func refreshStoreHealthCacheDirect() async throws -> Bool {
        let secret = adminSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty else {
            throw NSError(domain: "FitMatchAdmin", code: 401, userInfo: [NSLocalizedDescriptionKey: "Configura la chiave admin nel tab Sistema."])
        }
        let body = try JSONSerialization.data(withJSONObject: ["p_secret": secret])
        guard let req = supabaseRequest(path: "rpc/admin_refresh_store_health_v1", method: "POST", body: body, timeout: 25) else {
            return false
        }
        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let msg = String(data: data, encoding: .utf8) ?? "HTTP \(status)"
            throw NSError(domain: "FitMatchAdmin", code: status, userInfo: [NSLocalizedDescriptionKey: msg.contains("unauthorized") ? "Chiave admin non valida." : "Errore HTTP \(status)"])
        }
        return true
    }

    // MARK: - Edge Functions Health Check (Zero side-effect OPTIONS ping)

    public func checkAllEdgeFunctionsHealth() async -> [AdminEdgeFunctionStatus] {
        let templates = AdminEdgeFunctionStatus.defaults
        let base = supabaseFunctionsURL
        let apiKey = supabaseApiKey

        let results = await withTaskGroup(of: AdminEdgeFunctionStatus.self) { group in
            for item in templates {
                group.addTask {
                    var updated = item
                    guard let url = URL(string: "\(base)/\(item.id)") else {
                        updated.isReachable = false
                        updated.checkedAt = Date()
                        return updated
                    }
                    var req = URLRequest(url: url)
                    req.httpMethod = "OPTIONS"
                    req.timeoutInterval = 8
                    req.setValue(apiKey, forHTTPHeaderField: "apikey")
                    req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

                    let start = Date()
                    do {
                        let (_, resp) = try await URLSession.shared.data(for: req)
                        let ms = Int(Date().timeIntervalSince(start) * 1000)
                        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                        updated.statusCode = code
                        updated.latencyMs = ms
                        updated.isReachable = (200...299).contains(code) || (400...405).contains(code)
                        updated.checkedAt = Date()
                    } catch {
                        updated.isReachable = false
                        updated.statusCode = nil
                        updated.latencyMs = nil
                        updated.checkedAt = Date()
                    }
                    return updated
                }
            }

            var collected: [AdminEdgeFunctionStatus] = []
            for await res in group {
                collected.append(res)
            }
            return collected
        }

        let order = Dictionary(uniqueKeysWithValues: templates.enumerated().map { ($0.element.id, $0.offset) })
        let sorted = results.sorted { (order[$0.id] ?? 99) < (order[$1.id] ?? 99) }
        self.edgeFunctionStatuses = sorted
        return sorted
    }

    // MARK: - FastAPI Backend Triggers & Diagnostics

    public func checkBackendHealth() async -> Bool {
        guard let url = URL(string: "\(normalizedBackendURL())/health") else {
            self.isBackendOnline = false
            self.backendLatencyMs = nil
            return false
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        let start = Date()
        do {
            let (_, resp) = try await session.data(for: req)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            let ok = (resp as? HTTPURLResponse)?.statusCode == 200
            self.isBackendOnline = ok
            self.backendLatencyMs = ok ? ms : nil
            return ok
        } catch {
            self.isBackendOnline = false
            self.backendLatencyMs = nil
            return false
        }
    }

    public func triggerDiscovery(limitPerStore: Int = 200) async throws -> Bool {
        guard let url = URL(string: "\(normalizedBackendURL())/api/scheduler/run-discovery?limit_per_store=\(limitPerStore)") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        let (_, resp) = try await session.data(for: req)
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }

    public func triggerPriceRefresh(limit: Int = 50) async throws -> Bool {
        guard let url = URL(string: "\(normalizedBackendURL())/api/scheduler/run-refresh?limit=\(limit)") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        let (_, resp) = try await session.data(for: req)
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }

    public func triggerSizeEnrichment(limitPerStore: Int = 50) async throws -> Bool {
        guard let url = URL(string: "\(normalizedBackendURL())/api/scheduler/run-enrichment?limit_per_store=\(limitPerStore)") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        let (_, resp) = try await session.data(for: req)
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }

    public func triggerRecluster() async throws -> Bool {
        guard let url = URL(string: "\(normalizedBackendURL())/api/catalog/recluster") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        let (_, resp) = try await session.data(for: req)
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }

    public func crawlStore(storeId: String, limit: Int = 150) async throws -> Bool {
        let encoded = storeId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? storeId
        guard let url = URL(string: "\(normalizedBackendURL())/api/crawl?store=\(encoded)&limit_per_store=\(limit)") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        let (_, resp) = try await session.data(for: req)
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }

    // MARK: - Affiliate Monetization Analytics (Optional Backend Metadata)

    public func fetchAffiliateStats() async -> [String: Any]? {
        guard let url = URL(string: "\(normalizedBackendURL())/api/admin/affiliate/stats") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 8
        do {
            let (data, resp) = try await session.data(for: req)
            if let http = resp as? HTTPURLResponse, http.statusCode == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return json
            }
        } catch {
            return nil
        }
        return nil
    }

    // MARK: - Vector Embeddings Coverage & Control

    public func fetchEmbeddingCoverageDirect() async -> [EmbeddingCategoryCoverage] {
        guard let req = supabaseRequest(path: "rpc/get_embedding_coverage", method: "POST", body: Data("{}".utf8), timeout: 25) else {
            return []
        }

        do {
            let (data, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            let rows = try JSONDecoder().decode([EmbeddingCategoryCoverage].self, from: data)
            self.isSupabaseOnline = true
            return rows
        } catch {
            print("[AdminNetwork] Error fetching embedding coverage from Supabase: \(error)")
            return []
        }
    }

    public func fetchEmbeddingStatus() async -> EmbeddingAdminStatusResponse? {
        if let url = URL(string: "\(normalizedBackendURL())/api/admin/embeddings/status") {
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 8
            if let (data, resp) = try? await session.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let decoded = try? JSONDecoder().decode(EmbeddingAdminStatusResponse.self, from: data) {
                self.isBackendOnline = true
                return decoded
            }
        }

        // Direct Supabase fallback when backend is sleeping or unreachable
        let rows = await fetchEmbeddingCoverageDirect()
        guard !rows.isEmpty else { return nil }
        let totalActive = rows.reduce(0) { $0 + $1.activeCount }
        let totalEmbedded = rows.reduce(0) { $0 + $1.embeddedCount }
        let totalMissing = rows.reduce(0) { $0 + $1.missingCount }
        let pct = totalActive > 0 ? (Double(totalEmbedded) / Double(totalActive) * 100.0) : 100.0
        let summary = EmbeddingCoverageSummary(
            totalActive: totalActive,
            totalEmbedded: totalEmbedded,
            totalMissing: totalMissing,
            coveragePct: (pct * 10).rounded() / 10,
            byCategory: rows
        )
        return EmbeddingAdminStatusResponse(job: .idle, coverage: summary)
    }

    public func triggerEmbeddingSync(category: String?, limit: Int?, batchSize: Int = 25) async throws -> (ok: Bool, message: String) {
        var comps = URLComponents(string: "\(normalizedBackendURL())/api/admin/embeddings/sync")
        var items = [URLQueryItem(name: "batch_size", value: "\(batchSize)")]
        if let cat = category, !cat.isEmpty, cat != "all" {
            items.append(URLQueryItem(name: "category", value: cat))
        }
        if let lim = limit, lim > 0 {
            items.append(URLQueryItem(name: "limit", value: "\(lim)"))
        }
        comps?.queryItems = items
        guard let url = comps?.url else { return (false, "URL non valido") }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status >= 200 && status < 300 else {
            return (false, "HTTP \(status) dal backend")
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let apiStatus = (json["status"] as? String) ?? ""
            let msg = (json["message"] as? String) ?? "Sync avviato"
            return (apiStatus == "accepted", msg)
        }
        return (true, "Generazione embedding avviata")
    }

    public func stopEmbeddingSync() async throws -> (ok: Bool, message: String) {
        guard let url = URL(string: "\(normalizedBackendURL())/api/admin/embeddings/stop") else {
            return (false, "URL non valido")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status >= 200 && status < 300 else {
            return (false, "HTTP \(status) dal backend")
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let msg = (json["message"] as? String) ?? "Arresto richiesto"
            return (true, msg)
        }
        return (true, "Arresto richiesto")
    }
}
