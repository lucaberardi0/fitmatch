import SwiftUI

enum NotificationFilter: String, CaseIterable, Identifiable {
    case all = "Tutte"
    case priceDrop = "Cali prezzo"
    case backInStock = "Taglie"
    case promo = "Promozioni"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .all: return "bell"
        case .priceDrop: return "arrow.down.right.circle"
        case .backInStock: return "checkmark.circle"
        case .promo: return "tag"
        }
    }
}

private struct NotificationTimeGroup: Identifiable {
    let id: String
    let title: String
    let items: [AppNotification]
}

struct NotificationsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var notifManager = NotificationManager.shared
    @ObservedObject private var prefs = UserPreferencesManager.shared

    @State private var selectedFilter: NotificationFilter = .all
    @State private var selectedProduct: MatchedProduct? = nil
    @State private var navigatingStoreId: String? = nil
    @State private var navigatingStoreName: String? = nil
    @Namespace private var notifFilterNamespace

    private var filteredNotifications: [AppNotification] {
        switch selectedFilter {
        case .all:
            return notifManager.notifications
        case .priceDrop:
            return notifManager.notifications.filter { $0.type == .priceDrop }
        case .backInStock:
            return notifManager.notifications.filter { $0.type == .backInStock }
        case .promo:
            return notifManager.notifications.filter { $0.type == .promo }
        }
    }

    private var groupedNotifications: [NotificationTimeGroup] {
        let calendar = Calendar.current
        let sevenDaysAgo = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: Date()))
            ?? Date().addingTimeInterval(-7 * 86_400)

        var today: [AppNotification] = []
        var thisWeek: [AppNotification] = []
        var earlier: [AppNotification] = []

        for notif in filteredNotifications {
            if calendar.isDateInToday(notif.timestamp) {
                today.append(notif)
            } else if notif.timestamp >= sevenDaysAgo {
                thisWeek.append(notif)
            } else {
                earlier.append(notif)
            }
        }

        var groups: [NotificationTimeGroup] = []
        if !today.isEmpty {
            groups.append(NotificationTimeGroup(id: "today", title: "Oggi", items: today))
        }
        if !thisWeek.isEmpty {
            groups.append(NotificationTimeGroup(id: "this_week", title: "Questa settimana", items: thisWeek))
        }
        if !earlier.isEmpty {
            groups.append(NotificationTimeGroup(id: "earlier", title: "Precedenti", items: earlier))
        }
        return groups
    }

    private var shouldShowPushBanner: Bool {
        !notifManager.isAuthorized || !prefs.preferences.isPushNotificationEnabled
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // MARK: - 1. Centered Modal Header Bar
                headerBar
                    .shopHeaderBarPadding()

                // MARK: - 2. Contextual Filter Pills
                if !notifManager.notifications.isEmpty {
                    filterPillsBar
                        .padding(.top, 2)
                        .padding(.bottom, 10)
                }

                // MARK: - 3. Scrollable Content Area
                ScrollView(showsIndicators: false) {
                    VStack(spacing: ShopLayout.sectionSpacing) {
                        if shouldShowPushBanner {
                            pushPermissionCard
                                .padding(.horizontal, ShopLayout.screenPadding)
                        }

                        if filteredNotifications.isEmpty {
                            emptyStateView
                                .padding(.top, notifManager.notifications.isEmpty ? 32 : 16)
                        } else {
                            VStack(spacing: ShopLayout.sectionSpacing) {
                                ForEach(groupedNotifications) { group in
                                    notificationGroupSection(group)
                                }
                            }
                            .padding(.horizontal, ShopLayout.screenPadding)
                        }

                        Spacer(minLength: ShopLayout.bottomDetailClearance)
                    }
                    .padding(.top, 4)
                }
                .refreshable {
                    await notifManager.checkIntelligentNotifications(force: true)
                }
            }
            .background(Color.shopSurface.ignoresSafeArea())
            .navigationBarHidden(true)
            .onAppear {
                notifManager.checkAuthorization()
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    notifManager.checkAuthorization()
                }
            }
            .sheet(item: $selectedProduct) { prod in
                ProductDetailView(product: prod)
                    .shopSheetStyle()
            }
            .navigationDestination(isPresented: Binding(
                get: { navigatingStoreId != nil },
                set: { if !$0 { navigatingStoreId = nil } }
            )) {
                if let sId = navigatingStoreId {
                    ShopLazyView(StoreDetailView(storeId: sId, initialStoreName: navigatingStoreName ?? "Negozio Partner"))
                }
            }
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        ZStack {
            Text("Notifiche")
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .foregroundColor(.shopDark)

            HStack {
                Button(action: {
                    ShopHaptics.tap()
                    dismiss()
                }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.shopDark)
                        .shopNavCircle(size: 40)
                }
                .buttonStyle(ShopCardPressStyle(scale: 0.92, pressedOpacity: 0.85))
                .accessibilityLabel("Chiudi Notifiche")

                Spacer()

                if notifManager.unreadCount > 0 {
                    Button(action: {
                        ShopHaptics.tap()
                        notifManager.markAllAsRead()
                    }) {
                        Text("Segna lette")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundColor(.shopPurple)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ShopCardPressStyle.row)
                }
            }
        }
    }

    // MARK: - Filter Pills Bar

    private var filterPillsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(NotificationFilter.allCases) { filter in
                    let isSelected = selectedFilter == filter
                    let count: Int = {
                        switch filter {
                        case .all: return notifManager.notifications.count
                        case .priceDrop: return notifManager.notifications.filter { $0.type == .priceDrop }.count
                        case .backInStock: return notifManager.notifications.filter { $0.type == .backInStock }.count
                        case .promo: return notifManager.notifications.filter { $0.type == .promo }.count
                        }
                    }()

                    ShopInlineFilterTab(
                        title: filter.rawValue,
                        count: (filter != .all && count > 0) ? count : nil,
                        isSelected: isSelected,
                        accentColor: .shopPurple,
                        namespace: notifFilterNamespace,
                        matchedId: "notif_filter_tab"
                    ) {
                        ShopHaptics.tap()
                        withAnimation(ShopMotion.pillSlide) {
                            selectedFilter = filter
                        }
                    }
                }
            }
            .padding(.horizontal, ShopLayout.screenPadding)
        }
    }

    // MARK: - Push Permission Card

    private var pushPermissionCard: some View {
        let isDenied = notifManager.authorizationStatus == .denied
        let titleText: String = {
            if isDenied {
                return "Notifiche iOS disattivate"
            } else if !notifManager.isAuthorized {
                return "Attiva le notifiche push"
            } else {
                return "Avvisi push in pausa"
            }
        }()

        return HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.shopPurpleLight)
                    .frame(width: 40, height: 40)

                Image(systemName: "bell.badge.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.shopPurple)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(titleText)
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundColor(.shopDark)

                Text("Ti avvisiamo subito quando scende il prezzo dei tuoi salvati.")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundColor(.shopTextMuted)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            Button(action: {
                ShopHaptics.tap()
                if isDenied {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } else {
                    prefs.preferences.isPushNotificationEnabled = true
                    if !notifManager.isAuthorized {
                        notifManager.requestAuthorization { _ in }
                    }
                }
            }) {
                Text(isDenied ? "Apri" : "Attiva")
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7)
                    .background(Color.shopPurple)
                    .clipShape(Capsule())
            }
            .buttonStyle(ShopCardPressStyle.pill)
        }
        .shopCard(padding: 14, cornerRadius: ShopLayout.cardRadius)
    }

    // MARK: - Grouped Section Card

    private func notificationGroupSection(_ group: NotificationTimeGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(group.title)
                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                .foregroundColor(.shopTextMuted)
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                ForEach(Array(group.items.enumerated()), id: \.element.id) { index, notif in
                    NotificationRow(
                        notification: notif,
                        onTap: {
                            ShopHaptics.tap()
                            notifManager.markAsRead(id: notif.id)
                            handleNotificationAction(notif)
                        },
                        onMarkRead: {
                            ShopHaptics.tap()
                            notifManager.markAsRead(id: notif.id)
                        },
                        onDelete: {
                            notifManager.deleteNotification(id: notif.id)
                        }
                    )

                    if index < group.items.count - 1 {
                        Divider()
                            .background(Color.shopBorder.opacity(0.6))
                            .padding(.leading, 76)
                            .padding(.trailing, 14)
                    }
                }
            }
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: ShopLayout.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: ShopLayout.cardRadius, style: .continuous)
                    .stroke(Color.shopBorder.opacity(0.65), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.03), radius: 8, x: 0, y: 3)
        }
    }

    // MARK: - Empty State View

    private var emptyStateView: some View {
        let isFilteredEmpty = selectedFilter != .all && !notifManager.notifications.isEmpty

        let titleText: String
        let subtitleText: String
        let primaryTitle: String

        if isFilteredEmpty {
            switch selectedFilter {
            case .priceDrop:
                titleText = "Nessun calo di prezzo"
                subtitleText = "Quando un prodotto salvato scende di prezzo, lo vedrai qui."
            case .backInStock:
                titleText = "Nessun restock"
                subtitleText = "Quando una taglia esaurita torna disponibile, ti avvisiamo qui."
            case .promo:
                titleText = "Nessuna promo attiva"
                subtitleText = "Segui i tuoi negozi preferiti per ricevere avvisi su sconti e saldi."
            case .all:
                titleText = "Nessuna notifica"
                subtitleText = "Qui troverai cali di prezzo, taglie tornate disponibili e promo dei negozi che segui."
            }
            primaryTitle = "Mostra tutte"
        } else {
            titleText = "Nessuna notifica"
            subtitleText = "Qui troverai cali di prezzo, taglie tornate disponibili e promo dei negozi che segui."
            primaryTitle = "Esplora offerte"
        }

        return FitMatchEmptyStateView(
            icon: selectedFilter.icon,
            title: titleText,
            subtitle: subtitleText,
            primaryTitle: primaryTitle,
            onPrimaryTap: {
                if isFilteredEmpty {
                    withAnimation(ShopMotion.pillSlide) {
                        selectedFilter = .all
                    }
                } else {
                    dismiss()
                }
            },
            showsCardBackground: false
        )
        .padding(.horizontal, ShopLayout.screenPadding)
    }

    // MARK: - Action Handler

    private func handleNotificationAction(_ notif: AppNotification) {
        if let directProduct = notif.toMatchedProduct() {
            selectedProduct = directProduct
            let pid = notif.productId?.trimmingCharacters(in: .whitespacesAndNewlines)
            let pTitle = notif.productCanonicalName
            let targetUrl = notif.actionUrl
            Task {
                if let pid, !pid.isEmpty,
                   let hydrated = await SupabaseManager.shared.fetchHydratedProductDirect(
                    productId: pid,
                    preferredOfferUrl: targetUrl
                   ) {
                    selectedProduct = hydrated
                    return
                }
                if let pTitle,
                   let results = try? await APIService.shared.search(query: pTitle),
                   let first = results.first {
                    selectedProduct = first
                }
            }
            return
        }

        if let sId = notif.storeId, !sId.isEmpty {
            navigatingStoreId = sId
            navigatingStoreName = notif.storeName ?? "Negozio Partner"
            return
        }

        if let urlStr = notif.actionUrl, let url = URL(string: urlStr) {
            UIApplication.shared.open(url)
        }
    }
}

// MARK: - Notification Row Component

struct NotificationRow: View {
    let notification: AppNotification
    let onTap: () -> Void
    let onMarkRead: () -> Void
    let onDelete: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .center, spacing: 12) {
                leadingMedia

                VStack(alignment: .leading, spacing: 4) {
                    // Meta row: type · store ... time •
                    HStack(alignment: .center, spacing: 4) {
                        Text(notification.type.shortTitle)
                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                            .foregroundColor(notification.type.badgeColor)
                            .lineLimit(1)

                        if let store = notification.storeName, !store.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("· \(store)")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(.shopTextMuted)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 6)

                        Text(notification.timeAgo)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.shopTextMuted)
                            .lineLimit(1)

                        if !notification.isRead {
                            Circle()
                                .fill(Color.shopPurple)
                                .frame(width: 7, height: 7)
                        }
                    }

                    Text(notification.displayTitle)
                        .font(.system(size: 14.5, weight: notification.isRead ? .semibold : .bold, design: .rounded))
                        .foregroundColor(.shopDark)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    if let sub = notification.displaySubtitle {
                        Text(sub)
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundColor(.shopTextMuted)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }

                    if let newPrice = notification.formattedNewPrice {
                        HStack(spacing: 6) {
                            Text(newPrice)
                                .font(.system(size: 14, weight: .bold, design: .rounded))
                                .foregroundColor(.shopDark)

                            if let oldPrice = notification.formattedOldPrice {
                                Text(oldPrice)
                                    .font(.system(size: 12, weight: .regular))
                                    .foregroundColor(.shopTextMuted)
                                    .strikethrough()
                            }

                            if let badge = notification.formattedSavingsBadge {
                                Text(badge)
                                    .font(.system(size: 11, weight: .bold, design: .rounded))
                                    .foregroundColor(.shopGreen)
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 2)
                                    .background(Color.shopGreenLight)
                                    .clipShape(Capsule())
                            }
                        }
                        .padding(.top, 1)
                    }
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.shopTextMuted.opacity(0.55))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .background(notification.isRead ? Color.white : Color.shopPurpleLight.opacity(0.32))
            .contentShape(Rectangle())
        }
        .buttonStyle(ShopCardPressStyle.row)
        .contextMenu {
            if !notification.isRead {
                Button(action: onMarkRead) {
                    Label("Segna come letta", systemImage: "checkmark.circle")
                }
            }
            Button(role: .destructive, action: onDelete) {
                Label("Elimina", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private var leadingMedia: some View {
        if let imgUrl = notification.imageUrl,
           !imgUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let url = URL(string: imgUrl) {
            ShopCachedAsyncImage(url: url, maxPixelSize: 160) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFit()
                        .padding(4)
                case .empty:
                    ShopSkeletonBlock(cornerRadius: 13, width: 52, height: 52)
                default:
                    iconFallbackMedia
                }
            }
            .frame(width: 52, height: 52)
            .background(Color.shopSurface)
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(Color.shopBorder.opacity(0.7), lineWidth: 0.6)
            )
        } else if let store = notification.storeName,
                  !store.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ShopStoreLogo(storeName: store, showVerified: false, showLabel: false, size: 44)
                .frame(width: 52, height: 52)
        } else {
            iconFallbackMedia
        }
    }

    private var iconFallbackMedia: some View {
        RoundedRectangle(cornerRadius: 13, style: .continuous)
            .fill(notification.type.softBackgroundColor)
            .frame(width: 52, height: 52)
            .overlay(
                Image(systemName: notification.type.iconName)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(notification.type.badgeColor)
            )
    }
}
