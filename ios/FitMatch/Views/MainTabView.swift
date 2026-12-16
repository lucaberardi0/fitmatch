import SwiftUI
import Combine

// MARK: - Tab Bar Visibility Manager

@MainActor
final class TabBarVisibilityManager: ObservableObject {
    static let shared = TabBarVisibilityManager()
    @Published var isHidden: Bool = false
    private var activeReasons = Set<String>()

    func setHidden(_ hidden: Bool, for reason: String = "default") {
        if hidden {
            activeReasons.insert(reason)
        } else {
            activeReasons.remove(reason)
        }
        let shouldHide = !activeReasons.isEmpty
        if isHidden != shouldHide {
            isHidden = shouldHide
        }
    }

    func hide(for reason: String = "default") {
        setHidden(true, for: reason)
    }

    func show(for reason: String = "default") {
        setHidden(false, for: reason)
    }

    func reset() {
        activeReasons.removeAll()
        isHidden = false
    }
}

// MARK: - Tab Coordinator (Preserves tab state and manages seamless cross-tab navigation)

struct TabScrollEvent: Equatable {
    let tab: Int
    let token: UUID = UUID()
}

@MainActor
final class TabCoordinator: ObservableObject {
    static let shared = TabCoordinator()

    @Published var selectedTab: Int = 0
    @Published var previousTab: Int? = nil
    @Published var searchSource: String? = nil
    let scrollToTopPublisher = PassthroughSubject<TabScrollEvent, Never>()
    @Published var pendingFocusSearch: Bool = false
    @Published var pendingOpenVisualSearch: Bool = false
    @Published var pendingQuickSearchQuery: String? = nil

    func triggerScrollToTop(for tab: Int) {
        ShopHaptics.tap()
        scrollToTopPublisher.send(TabScrollEvent(tab: tab))
    }

    func selectTab(_ index: Int, focusSearch: Bool = false, fromSource: String? = nil, haptic: Bool = true) {
        if selectedTab != index {
            previousTab = selectedTab
            searchSource = fromSource
            if haptic {
                ShopHaptics.tap()
            }
            withAnimation(ShopMotion.tabSwitch) {
                selectedTab = index
            }
        } else {
            triggerScrollToTop(for: index)
        }
        if index == 1 && focusSearch {
            pendingFocusSearch = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                NotificationCenter.default.post(name: NSNotification.Name("FitMatchFocusSearch"), object: nil)
            }
        }
    }

    func openVisualSearch(fromSource: String = "home") {
        pendingFocusSearch = false
        pendingOpenVisualSearch = true
        selectTab(1, focusSearch: false, fromSource: fromSource)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            NotificationCenter.default.post(name: NSNotification.Name("FitMatchOpenVisualSearch"), object: nil)
        }
    }

    func openSearchWithQuery(_ query: String, fromSource: String = "home") {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            selectTab(1, focusSearch: true, fromSource: fromSource)
            return
        }
        pendingQuickSearchQuery = clean
        selectTab(1, focusSearch: false, fromSource: fromSource)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            NotificationCenter.default.post(
                name: NSNotification.Name("FitMatchRunQuickSearch"),
                object: nil,
                userInfo: ["query": clean]
            )
        }
    }

    func returnToPreviousTab() {
        let target = previousTab ?? 0
        ShopHaptics.tap()
        withAnimation(ShopMotion.tabSwitch) {
            selectedTab = target
        }
        previousTab = nil
        searchSource = nil
    }
}

struct MainTabView: View {
    @ObservedObject private var coordinator = TabCoordinator.shared
    @ObservedObject private var notifManager = NotificationManager.shared
    @ObservedObject private var prefsManager = UserPreferencesManager.shared

    @State private var mountedTabs: Set<Int>
    private let skipOnboarding: Bool

    init(initialTab: Int = 0, skipOnboarding: Bool = false) {
        self.skipOnboarding = skipOnboarding
        self._mountedTabs = State(initialValue: [initialTab])
        TabCoordinator.shared.selectedTab = initialTab
    }

    private var shouldShowOnboarding: Bool {
        !skipOnboarding && !prefsManager.hasCompletedOnboarding
    }

    var body: some View {
        Group {
            if shouldShowOnboarding {
                OnboardingView()
                    .transition(.opacity)
            } else {
                mainContent
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: shouldShowOnboarding)
        .task {
            await UserPreferencesManager.shared.fetchActiveStores(apiService: APIService.shared)
        }
    }

    private var mainContent: some View {
        ZStack(alignment: .bottom) {
            // Main Tab Screens (Lazily mounted on first visit & kept alive so navigation stack & scroll position are never destroyed)
            ZStack {
                if mountedTabs.contains(0) {
                    HomeView(selectedTab: $coordinator.selectedTab)
                        .opacity(coordinator.selectedTab == 0 ? 1 : 0)
                        .scaleEffect(coordinator.selectedTab == 0 ? 1.0 : 0.992)
                        .allowsHitTesting(coordinator.selectedTab == 0)
                        .accessibilityHidden(coordinator.selectedTab != 0)
                }

                if mountedTabs.contains(1) {
                    SearchView()
                        .opacity(coordinator.selectedTab == 1 ? 1 : 0)
                        .scaleEffect(coordinator.selectedTab == 1 ? 1.0 : 0.992)
                        .allowsHitTesting(coordinator.selectedTab == 1)
                        .accessibilityHidden(coordinator.selectedTab != 1)
                }

                if mountedTabs.contains(2) {
                    WishlistView(selectedTab: $coordinator.selectedTab)
                        .opacity(coordinator.selectedTab == 2 ? 1 : 0)
                        .scaleEffect(coordinator.selectedTab == 2 ? 1.0 : 0.992)
                        .allowsHitTesting(coordinator.selectedTab == 2)
                        .accessibilityHidden(coordinator.selectedTab != 2)
                }
            }
            .animation(ShopMotion.tabSwitch, value: coordinator.selectedTab)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: coordinator.selectedTab) { _, newTab in
                if !mountedTabs.contains(newTab) {
                    mountedTabs.insert(newTab)
                }
            }

            // Floating Island Dock (Hidden when entering Detail pages or when typing in search)
            ShopFloatingDockOverlay(selectedTab: $coordinator.selectedTab)
        }
        .sheet(item: $notifManager.deepLinkProduct) { prod in
            ProductDetailView(product: prod)
                .shopSheetStyle()
        }
        .sheet(item: $notifManager.deepLinkStore) { store in
            NavigationStack {
                StoreDetailView(storeId: store.id, initialStoreName: store.name)
            }
            .shopSheetStyle()
        }
        .ignoresSafeArea(.keyboard)
    }
}

private struct ShopFloatingDockOverlay: View {
    @Binding var selectedTab: Int
    @ObservedObject private var tabVisibility = TabBarVisibilityManager.shared

    var body: some View {
        Group {
            if !tabVisibility.isHidden {
                ShopFloatingIslandDock(selectedTab: $selectedTab)
                    .padding(.bottom, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: tabVisibility.isHidden)
    }
}

// MARK: - Floating Island Dock Component (Native iOS 26 Liquid Glass Pill Tab Bar)

struct ShopFloatingIslandDock: View {
    @Binding var selectedTab: Int
    @ObservedObject private var wishlist = WishlistManager.shared
    @Namespace private var dockNamespace
    @State private var dockWidth: CGFloat = 0

    var body: some View {
        dockShell
            .coordinateSpace(name: "dockSpace")
            .simultaneousGesture(
                DragGesture(minimumDistance: 12, coordinateSpace: .named("dockSpace"))
                    .onChanged { value in
                        guard abs(value.translation.width) > abs(value.translation.height) * 1.1,
                              dockWidth > 0 else { return }
                        let raw = Int((value.location.x / dockWidth) * 3.0)
                        let hoveredIndex = min(2, max(0, raw))
                        if hoveredIndex != selectedTab {
                            ShopHaptics.tick()
                            withAnimation(ShopMotion.pillSlide) {
                                TabCoordinator.shared.selectTab(
                                    hoveredIndex,
                                    focusSearch: false,
                                    fromSource: "dock_scrub",
                                    haptic: false
                                )
                            }
                        }
                    }
            )
    }

    @ViewBuilder
    private var dockShell: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 12) {
                dockTabsRow
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            .frame(height: 60)
            .background(widthReader)
            .contentShape(Capsule())
            .glassEffect(.regular, in: .capsule)
            .shadow(color: Color.black.opacity(0.08), radius: 16, x: 0, y: 6)
        } else {
            dockTabsRow
                .padding(.horizontal, 7)
                .padding(.vertical, 6)
                .frame(height: 60)
                .background(widthReader)
                .contentShape(Capsule())
                .shopGlassPill(interactive: false)
                .shadow(color: Color.black.opacity(0.08), radius: 18, x: 0, y: 8)
        }
    }

    private var widthReader: some View {
        GeometryReader { geo in
            Color.clear
                .onAppear { dockWidth = geo.size.width }
                .onChange(of: geo.size.width) { _, w in dockWidth = w }
        }
    }

    private var dockTabsRow: some View {
        HStack(spacing: 4) {
            dockButton(index: 0, label: "Home") {
                Image(systemName: selectedTab == 0 ? "house.fill" : "house")
                    .font(.system(size: 18.5, weight: .semibold))
                    .symbolEffect(.bounce.up.byLayer, value: selectedTab == 0)
            }

            dockButton(index: 1, label: "Cerca") {
                ZStack {
                    Image(systemName: selectedTab == 1 ? "bubble.left.fill" : "bubble.left")
                        .font(.system(size: 18.5, weight: .semibold))

                    Image(systemName: "sparkle")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundColor(selectedTab == 1 ? .white : Color.shopPurple)
                        .offset(x: -1, y: -1)
                }
                .symbolEffect(.bounce.up.byLayer, value: selectedTab == 1)
            }

            dockButton(index: 2, label: "Salvati") {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: selectedTab == 2 ? "heart.fill" : "heart")
                        .font(.system(size: 18.5, weight: .semibold))
                        .symbolEffect(.bounce.up.byLayer, value: selectedTab == 2)

                    if wishlist.items.count > 0 {
                        Circle()
                            .fill(Color.shopPurple)
                            .frame(width: 6.5, height: 6.5)
                            .offset(x: 3.5, y: -2)
                    }
                }
            }
        }
    }

    private func dockButton<Icon: View>(index: Int, label: String, @ViewBuilder icon: () -> Icon) -> some View {
        let isSelected = (selectedTab == index)
        return Button(action: {
            let isSwitchingToSearch = (index == 1 && selectedTab != 1)
            TabCoordinator.shared.selectTab(index, focusSearch: isSwitchingToSearch, fromSource: "dock")
            if index != 1 {
                TabCoordinator.shared.previousTab = nil
            }
        }) {
            VStack(spacing: 2) {
                icon()
                Text(label)
                    .font(.system(size: 10, weight: isSelected ? .bold : .semibold, design: .rounded))
                    .lineLimit(1)
            }
            .foregroundColor(isSelected ? Color.shopPurple : Color.shopDark.opacity(0.58))
            .frame(minWidth: 80, maxHeight: .infinity)
            .frame(height: 48)
            .background {
                if isSelected {
                    Capsule()
                        .fill(Color.shopPurple.opacity(0.12))
                        .matchedGeometryEffect(id: "dock_active_pill", in: dockNamespace)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(ShopCardPressStyle(scale: 0.92, pressedOpacity: 0.88))
    }
}
