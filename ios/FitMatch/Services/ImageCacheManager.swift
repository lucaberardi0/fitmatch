import SwiftUI
import Combine
import ImageIO
import CryptoKit

// MARK: - Production-Grade Ultra-Fast Two-Tier Image Cache (Memory + Disk + Off-Thread Decoding)

private actor PrefetchLimiter {
    private let maxConcurrent: Int
    private var running: Int = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(maxConcurrent: Int = 4) {
        self.maxConcurrent = maxConcurrent
    }

    func acquire() async {
        if running < maxConcurrent {
            running += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            running = max(0, running - 1)
        }
    }
}

public final class ImageCacheManager {
    public static let shared = ImageCacheManager()

    // L1: In-Memory Fast Cache
    private let memoryCache = NSCache<NSString, UIImage>()
    private let keyCache = NSCache<NSString, NSString>()
    private let prefetchLimiter = PrefetchLimiter(maxConcurrent: 4)

    // L2: Persistent Disk Cache Directory
    private let diskCacheURL: URL

    // Request De-duplication & Synchronization
    private let lock = NSLock()
    private var inFlightTasks: [String: Task<UIImage?, Never>] = [:]

    // Custom Dedicated URLSession for Images with HTTP/2 and Aggressive Keep-Alive
    private let session: URLSession

    private init() {
        // Configure Memory Cache Limits (160 MB, up to 600 images)
        memoryCache.totalCostLimit = 160 * 1024 * 1024
        memoryCache.countLimit = 600
        keyCache.countLimit = 2000

        // Configure Disk Cache Path
        let fileManager = FileManager.default
        let cachesDirectory = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        diskCacheURL = cachesDirectory.appendingPathComponent("FitMatchImageCache", isDirectory: true)

        try? fileManager.createDirectory(at: diskCacheURL, withIntermediateDirectories: true, attributes: nil)

        // Optimized URLSession configuration
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpMaximumConnectionsPerHost = 8
        session = URLSession(configuration: config)

        // Evict memory on OS low memory warnings
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(clearMemoryCache),
            name: UIApplication.didReceiveMemoryWarningNotification,
            object: nil
        )
    }

    private func sizeBucket(for maxPixelSize: CGFloat) -> String {
        if maxPixelSize <= 360 { return "sm" }
        if maxPixelSize <= 800 { return "md" }
        return "lg"
    }

    private func bucketTargetPixels(for bucket: String, requested: CGFloat) -> CGFloat {
        switch bucket {
        case "sm": return min(max(requested, 240), 360)
        case "md": return max(requested, 520)
        default: return max(requested, 1200)
        }
    }

    @objc public func clearMemoryCache() {
        memoryCache.removeAllObjects()
    }

    /// Clears both L1 in-memory image cache and L2 persistent disk image cache.
    public func clearAllCaches() {
        memoryCache.removeAllObjects()
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: diskCacheURL, includingPropertiesForKeys: nil) {
            for file in files {
                try? fm.removeItem(at: file)
            }
        }
        URLCache.shared.removeAllCachedResponses()
    }

    /// Computes total disk footprint (in bytes) of the L2 image cache plus URLCache disk usage.
    public func totalDiskCacheBytes() -> Int64 {
        let fm = FileManager.default
        var total: Int64 = Int64(URLCache.shared.currentDiskUsage)
        if let enumerator = fm.enumerator(
            at: diskCacheURL,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let fileURL as URL in enumerator {
                if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    total += Int64(size)
                }
            }
        }
        return total
    }

    public func formattedDiskCacheSize() -> String {
        let bytes = totalDiskCacheBytes()
        if bytes < 1024 * 100 {
            return "0 MB"
        }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useKB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    // MARK: - Fast Synchronous L1 Lookup (0ms overhead)

    public func cachedImage(for url: URL?, maxPixelSize: CGFloat = 800) -> UIImage? {
        guard let url = url else { return nil }
        let baseKey = cacheKey(for: url)
        let bucket = sizeBucket(for: maxPixelSize)
        if let exact = memoryCache.object(forKey: "\(baseKey)_\(bucket)" as NSString) {
            return exact
        }
        // Fallback to already-decoded higher-resolution buckets in L1 so thumbnails render in 0ms
        if bucket == "sm" {
            if let md = memoryCache.object(forKey: "\(baseKey)_md" as NSString) { return md }
            if let lg = memoryCache.object(forKey: "\(baseKey)_lg" as NSString) { return lg }
        } else if bucket == "md" {
            if let lg = memoryCache.object(forKey: "\(baseKey)_lg" as NSString) { return lg }
        }
        return nil
    }

    public func cachedPreviewImage(for url: URL?, maxPixelSize: CGFloat = 800) -> (image: UIImage, isExactOrHigher: Bool)? {
        guard let url = url else { return nil }
        if let exact = cachedImage(for: url, maxPixelSize: maxPixelSize) {
            return (exact, true)
        }
        let baseKey = cacheKey(for: url)
        let bucket = sizeBucket(for: maxPixelSize)
        if bucket == "lg" {
            if let md = memoryCache.object(forKey: "\(baseKey)_md" as NSString) {
                return (md, false)
            }
            if let sm = memoryCache.object(forKey: "\(baseKey)_sm" as NSString) {
                return (sm, false)
            }
        } else if bucket == "md" {
            if let sm = memoryCache.object(forKey: "\(baseKey)_sm" as NSString) {
                return (sm, false)
            }
        }
        return nil
    }

    // MARK: - Asynchronous Load (Memory -> Disk -> Network with Background Decompression)

    public func loadImage(for url: URL?, maxPixelSize: CGFloat = 800) async -> UIImage? {
        guard let url = url else { return nil }
        let baseKey = cacheKey(for: url)
        let bucket = sizeBucket(for: maxPixelSize)
        let memKey = "\(baseKey)_\(bucket)"
        let keyNs = memKey as NSString

        // 1. Check L1 Memory Cache (including higher-res buckets)
        if let memoryHit = cachedImage(for: url, maxPixelSize: maxPixelSize) {
            return memoryHit
        }

        // 2. Check Deduplication Queue
        lock.lock()
        if let existingTask = inFlightTasks[memKey] {
            lock.unlock()
            return await existingTask.value
        }

        let targetPixels = bucketTargetPixels(for: bucket, requested: maxPixelSize)
        let diskPath = self.diskCacheURL.appendingPathComponent(baseKey)

        // 3. Create Off-Main-Actor Fetch & Decode Task
        let task = Task.detached(priority: .userInitiated) { [weak self] () -> UIImage? in
            guard let self = self else { return nil }

            // Check L2 Disk Cache (stores raw untouched image bytes so high-res zoom decodes locally)
            if let data = try? Data(contentsOf: diskPath),
               let image = self.decodeAndDecompress(data: data, maxPixelSize: targetPixels) {
                let cost = Int(image.size.width * image.size.height * 4)
                self.memoryCache.setObject(image, forKey: keyNs, cost: cost)
                return image
            }

            // Fetch from Network
            do {
                var request = URLRequest(url: url)
                request.addValue("image/*", forHTTPHeaderField: "Accept")

                let (data, response) = try await self.session.data(for: request)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    return nil
                }

                // Off-Thread Decode, Thumbnail Generation & GPU Preparation (Zero Main-Thread Hitching!)
                guard let decodedImage = self.decodeAndDecompress(data: data, maxPixelSize: targetPixels) else {
                    return nil
                }

                // Store into L1 Memory Cache
                let cost = Int(decodedImage.size.width * decodedImage.size.height * 4)
                self.memoryCache.setObject(decodedImage, forKey: keyNs, cost: cost)

                // Store into L2 Disk Cache (Asynchronously in background)
                Task.detached(priority: .background) {
                    try? data.write(to: diskPath, options: .atomic)
                }

                return decodedImage
            } catch {
                return nil
            }
        }

        inFlightTasks[memKey] = task
        lock.unlock()

        let result = await task.value

        lock.lock()
        inFlightTasks.removeValue(forKey: memKey)
        lock.unlock()

        return result
    }

    // MARK: - Proactive Batch Prefetching (Concurrency-Bounded)

    public func prefetch(urls: [URL?], maxPixelSize: CGFloat = 800) {
        let validUrls = urls.compactMap { $0 }
        guard !validUrls.isEmpty else { return }
        for url in validUrls {
            if cachedImage(for: url, maxPixelSize: maxPixelSize) == nil {
                Task.detached(priority: .utility) { [weak self] in
                    guard let self = self else { return }
                    await self.prefetchLimiter.acquire()
                    defer {
                        Task { await self.prefetchLimiter.release() }
                    }
                    _ = await self.loadImage(for: url, maxPixelSize: maxPixelSize)
                }
            }
        }
    }

    // MARK: - Off-Thread Decompression, Downsampling & GPU Upload Helper

    private func decodeAndDecompress(data: Data, maxPixelSize: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            guard let fallback = UIImage(data: data) else { return nil }
            return fallback.preparingForDisplay() ?? fallback
        }

        let options: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]

        if let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            let uiImage = UIImage(cgImage: cgThumb)
            return uiImage.preparingForDisplay() ?? uiImage
        }

        guard let fallback = UIImage(data: data) else { return nil }
        return fallback.preparingForDisplay() ?? fallback
    }

    // MARK: - Safe Deterministic Cache Key (SHA256 + L1 Key Memoization)

    private func cacheKey(for url: URL) -> String {
        let raw = url.absoluteString as NSString
        if let memoized = keyCache.object(forKey: raw) {
            return memoized as String
        }
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let hashed = digest.map { String(format: "%02x", $0) }.joined()
        keyCache.setObject(hashed as NSString, forKey: raw)
        return hashed
    }
}

// MARK: - Fast SwiftUI Cached Image Component with Silky-Smooth Transitions

public struct ShopAsyncImage<Content: View, Placeholder: View>: View {
    private let url: URL?
    private let maxPixelSize: CGFloat
    private let content: (Image) -> Content
    private let placeholder: () -> Placeholder

    @State private var uiImage: UIImage?
    @State private var loadedURL: URL?
    @State private var hasFailed: Bool = false

    public init(
        url: URL?,
        maxPixelSize: CGFloat = 800,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.url = url
        self.maxPixelSize = maxPixelSize
        self.content = content
        self.placeholder = placeholder

        // Synchronous L1 cache hit: if already loaded in memory, render IMMEDIATELY with 0ms delay!
        if let cached = ImageCacheManager.shared.cachedImage(for: url, maxPixelSize: maxPixelSize) {
            _uiImage = State(initialValue: cached)
            _loadedURL = State(initialValue: url)
        }
    }

    public var body: some View {
        ZStack {
            if let image = uiImage {
                content(Image(uiImage: image))
                    .transition(.opacity)
            } else if hasFailed {
                placeholder()
                    .transition(.opacity)
            } else {
                placeholder()
                    .transition(.opacity)
            }
        }
        .task(id: url) {
            guard let url = url else {
                uiImage = nil
                loadedURL = nil
                hasFailed = false
                return
            }
            if loadedURL == url, uiImage != nil { return }

            if let cached = ImageCacheManager.shared.cachedImage(for: url, maxPixelSize: maxPixelSize) {
                self.uiImage = cached
                self.loadedURL = url
                self.hasFailed = false
                return
            }

            if let loaded = await ImageCacheManager.shared.loadImage(for: url, maxPixelSize: maxPixelSize) {
                guard !Task.isCancelled else { return }
                withAnimation(ShopMotion.imageFade) {
                    self.uiImage = loaded
                    self.loadedURL = url
                    self.hasFailed = false
                }
            } else {
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.16)) {
                    self.hasFailed = true
                }
            }
        }
    }
}

// MARK: - Drop-in Compatibility Component with SwiftUI AsyncImage Phase API

public struct ShopCachedAsyncImage<Content: View>: View {
    private let url: URL?
    private let maxPixelSize: CGFloat
    private let content: (AsyncImagePhase) -> Content

    @State private var phase: AsyncImagePhase
    @State private var loadedURL: URL?
    @State private var needsHighResUpgrade: Bool

    public init(
        url: URL?,
        maxPixelSize: CGFloat = 800,
        @ViewBuilder content: @escaping (AsyncImagePhase) -> Content
    ) {
        self.url = url
        self.maxPixelSize = maxPixelSize
        self.content = content

        // Instant synchronous hit check (including lower-res L1 preview to prevent skeleton flash)
        if let hit = ImageCacheManager.shared.cachedPreviewImage(for: url, maxPixelSize: maxPixelSize) {
            _phase = State(initialValue: .success(Image(uiImage: hit.image)))
            _loadedURL = State(initialValue: url)
            _needsHighResUpgrade = State(initialValue: !hit.isExactOrHigher)
        } else {
            _phase = State(initialValue: .empty)
            _loadedURL = State(initialValue: nil)
            _needsHighResUpgrade = State(initialValue: false)
        }
    }

    public var body: some View {
        content(phase)
            .task(id: url) {
                guard let url = url else {
                    phase = .empty
                    loadedURL = nil
                    needsHighResUpgrade = false
                    return
                }
                if loadedURL == url, case .success = phase, !needsHighResUpgrade { return }

                // Instant 0ms L1 check on URL updates (e.g. reused views or variant switches)
                if let cached = ImageCacheManager.shared.cachedImage(for: url, maxPixelSize: maxPixelSize) {
                    self.phase = .success(Image(uiImage: cached))
                    self.loadedURL = url
                    self.needsHighResUpgrade = false
                    return
                }

                if loadedURL != url {
                    if let previewHit = ImageCacheManager.shared.cachedPreviewImage(for: url, maxPixelSize: maxPixelSize) {
                        self.phase = .success(Image(uiImage: previewHit.image))
                        self.loadedURL = url
                        self.needsHighResUpgrade = !previewHit.isExactOrHigher
                    } else {
                        self.phase = .empty
                        self.needsHighResUpgrade = false
                    }
                }

                let wasShowingPreview: Bool = {
                    if loadedURL == url, case .success = phase { return true }
                    return false
                }()

                if let img = await ImageCacheManager.shared.loadImage(for: url, maxPixelSize: maxPixelSize) {
                    guard !Task.isCancelled else { return }
                    if wasShowingPreview {
                        self.phase = .success(Image(uiImage: img))
                        self.loadedURL = url
                        self.needsHighResUpgrade = false
                    } else {
                        withAnimation(ShopMotion.imageFade) {
                            self.phase = .success(Image(uiImage: img))
                            self.loadedURL = url
                            self.needsHighResUpgrade = false
                        }
                    }
                } else {
                    guard !Task.isCancelled else { return }
                    if !wasShowingPreview {
                        withAnimation(.easeOut(duration: 0.16)) {
                            self.phase = .failure(URLError(.cannotDecodeContentData))
                            self.loadedURL = url
                            self.needsHighResUpgrade = false
                        }
                    } else {
                        self.needsHighResUpgrade = false
                    }
                }
            }
    }
}
