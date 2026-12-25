import SwiftUI

/// Newest videos across subscriptions, kept on disk so that the feed opens instantly.
@MainActor
final class FeedModel: ObservableObject {
    @Published var isLoading = false
    @Published var completed = 0
    @Published var failed: [String] = []
    @Published private(set) var updatedAt: Date?
    /// Per channel, so that a feed group can filter without fetching again.
    @Published private var byChannel: [String: [InfoItem]] = [:] {
        didSet { sortedLists = [:] }
    }
    private var sortedLists: [[String]?: [InfoItem]] = [:]
    private var total = 0
    private var pending: ArraySlice<Subscription> = []
    /// Each channel checked passes its page here, so the subscription list learns its counts.
    private var onChannel: (ChannelDetails, Subscription) -> Void = { _, _ in }

    /// Below this, the cached feed is shown without checking again. Pull to refresh always checks.
    private static let freshFor: TimeInterval = 30 * 60
    /// Calls at once per engine. Above one, a second call parses while the first waits on the network.
    private static let callsPerEngine = 2

    private struct Cache: Codable {
        var updatedAt: Date
        var byChannel: [String: [InfoItem]]
    }

    private nonisolated static var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("feed.json")
    }

    func loadIfNeeded(_ subscriptions: [Subscription], settings: AppSettings,
                      onChannel: @escaping (ChannelDetails, Subscription) -> Void) async {
        self.onChannel = onChannel
        if updatedAt == nil, !isLoading {
            let cache = await Task.detached(priority: .userInitiated) { () -> Cache? in
                guard let data = try? Data(contentsOf: Self.cacheURL) else { return nil }
                return try? JSONDecoder().decode(Cache.self, from: data)
            }.value
            if let cache {
                byChannel = cache.byChannel
                updatedAt = cache.updatedAt
            }
        }
        let known = Set(byChannel.keys)
        let isMissingChannels = subscriptions.contains { !known.contains($0.url) }
        let isStale = updatedAt.map { Date().timeIntervalSince($0) > Self.freshFor } ?? true
        if isStale || isMissingChannels {
            await load(subscriptions, settings: settings, onChannel: onChannel)
        }
    }

    func load(_ subscriptions: [Subscription], settings: AppSettings,
              onChannel: @escaping (ChannelDetails, Subscription) -> Void) async {
        guard !isLoading, !subscriptions.isEmpty else { return }
        self.onChannel = onChannel
        isLoading = true
        completed = 0
        failed = []
        total = subscriptions.count
        pending = subscriptions[...]
        let engines = ExtractorEngine.workers(min(subscriptions.count, 3))
        await withTaskGroup(of: Void.self) { group in
            for engine in engines {
                group.addTask { await Self.prepare(engine, settings: settings) }
            }
            await group.waitForAll()
            for engine in engines {
                for _ in 0..<Self.callsPerEngine {
                    group.addTask { await self.work(on: engine) }
                }
            }
        }
        updatedAt = Date()
        isLoading = false
        save()
    }

    private nonisolated static func prepare(_ engine: ExtractorEngine, settings: AppSettings) async {
        try? await Extractor.configure(language: settings.language, country: settings.country,
                                       on: engine)
    }

    private func work(on engine: ExtractorEngine) async {
        while let subscription = pending.popFirst() {
            let result = try? await Self.videos(of: subscription, on: engine)
            completed += 1
            if case let (channel, videos)? = result {
                onChannel(channel, subscription)
                // A failed channel keeps its cached videos.
                byChannel[subscription.url] = videos
            } else {
                failed.append(subscription.name)
            }
        }
    }

    private nonisolated static func videos(of subscription: Subscription,
                                           on engine: ExtractorEngine) async throws
        -> (ChannelDetails, [InfoItem]) {
        let channel = try await Extractor.channel(serviceId: subscription.serviceId,
                                                  url: subscription.url, on: engine)
        guard let tab = channel.tabs.first(where: { $0.name == "videos" }) ?? channel.tabs.first else {
            return (channel, [])
        }
        let videos = try await Extractor.channelTab(serviceId: subscription.serviceId,
                                                    token: tab.token, on: engine)
            .items.filter { $0.type == .stream }
        return (channel, videos)
    }

    private func save() {
        guard let updatedAt else { return }
        let cache = Cache(updatedAt: updatedAt, byChannel: byChannel)
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(cache) {
                try? data.write(to: Self.cacheURL, options: .atomic)
            }
        }
    }

    /// Newest first across the given channels. Unsubscribed channels drop out because the caller
    /// only passes current ones. Remembered, since the view asks repeatedly while rendering.
    func items(in channels: [String]) -> [InfoItem] {
        if let known = sortedLists[channels] { return known }
        var seen = Set<String>()
        let sorted = channels.compactMap { byChannel[$0] }.flatMap { $0 }
            .filter { seen.insert($0.id).inserted }
            .sorted { ($0.uploadDate ?? 0) > ($1.uploadDate ?? 0) }
        sortedLists[channels] = sorted
        return sorted
    }

    var progressText: String { "Checked \(completed) of \(total) channels" }
}

struct FeedView: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject private var model = AppModel.shared.feed
    @State private var groupID: UUID?

    private var group: FeedGroup? {
        store.library.feedGroups.first { $0.id == groupID }
    }

    private var visibleItems: [InfoItem] {
        let items = model.items(in: group?.channelURLs ?? store.library.subscriptions.map(\.url))
        return store.library.settings.hideShorts ? items.filter { $0.isShort != true } : items
    }

    var body: some View {
        List {
            HomeTabsSlot()
            if store.library.subscriptions.isEmpty {
                VStack(spacing: 8) {
                    Text("No subscriptions yet").font(.headline)
                    Text("Subscribe from a channel page, or import a NewPipe export in Settings.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
            }
            if model.isLoading {
                Label {
                    Text(model.progressText).font(.footnote)
                } icon: {
                    ProgressView()
                }
            }
            if !model.failed.isEmpty {
                Text("Could not check: " + model.failed.joined(separator: ", "))
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            ForEach(visibleItems) { LinkedItemRow(item: $0) }
        }
        .listStyle(.plain)
        .navigationTitle(group?.name ?? "Feed")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                if !store.library.feedGroups.isEmpty {
                    Menu {
                        Picker("Feed group", selection: $groupID) {
                            Text("All").tag(UUID?.none)
                            ForEach(store.library.feedGroups) { Text($0.name).tag(UUID?.some($0.id)) }
                        }
                    } label: {
                        Label("Feed group", systemImage: "line.3.horizontal.decrease.circle")
                    }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                PlayAllMenu(items: visibleItems)
            }
        }
        .refreshable {
            await model.load(store.library.subscriptions, settings: store.library.settings,
                             onChannel: { store.remember($0, for: $1.url) })
        }
        .task {
            await model.loadIfNeeded(store.library.subscriptions, settings: store.library.settings,
                                     onChannel: { store.remember($0, for: $1.url) })
            // A feed still fresh was not checked: its rows would lack the counts never fetched.
            await SubscriptionRefresh.shared.checkOld(in: store)
        }
    }
}

/// Fetches the subscriptions' channel pages, a few at a time, to bring their names, pictures and
/// subscriber counts up to date. Shared, so that a refresh goes on, and still shows, when the user
/// leaves the list and comes back.
@MainActor
final class SubscriptionRefresh: ObservableObject {
    static let shared = SubscriptionRefresh()

    struct Progress {
        var done = 0
        let total: Int
    }

    /// Of the refresh the user asked for; nil when none runs.
    @Published private(set) var progress: Progress?
    /// Channels the last refresh could not load. They keep what was saved.
    @Published private(set) var failed: [String] = []

    private var refresh: Task<Void, Never>?
    private var isCheckingOld = false
    private static let callsPerEngine = 2

    @MainActor private final class Queue {
        var pending: ArraySlice<Subscription>
        init(_ subscriptions: [Subscription]) { pending = subscriptions[...] }
    }

    /// Every subscription. In a task of its own: the list's one is cancelled with the list.
    func refreshAll(in store: AppStore) async {
        if refresh == nil {
            let subscriptions = store.library.subscriptions
            guard !subscriptions.isEmpty else { return }
            progress = Progress(total: subscriptions.count)
            failed = []
            refresh = Task {
                await visit(subscriptions, in: store, engines: 3, while: { true }) {
                    subscription, isLoaded in
                    self.progress?.done += 1
                    if !isLoaded { self.failed.append(subscription.name) }
                }
                progress = nil
                refresh = nil
            }
        }
        await refresh?.value
    }

    /// Quietly, those never checked or not for a while. Stops when the user leaves the list, or
    /// asks for a full refresh.
    func checkOld(in store: AppStore) async {
        let old = store.library.subscriptions.filter { $0.needsCountCheck() }
        guard !old.isEmpty, !isCheckingOld, refresh == nil else { return }
        isCheckingOld = true
        defer { isCheckingOld = false }
        await visit(old, in: store, engines: 2,
                    while: { !Task.isCancelled && self.refresh == nil }) { _, _ in }
    }

    private func visit(_ subscriptions: [Subscription], in store: AppStore, engines count: Int,
                       while goesOn: @escaping @MainActor () -> Bool,
                       onEach: @escaping @MainActor (Subscription, Bool) -> Void) async {
        let settings = store.library.settings
        let engines = ExtractorEngine.workers(min(subscriptions.count, count))
        for engine in engines {
            try? await Extractor.configure(language: settings.language, country: settings.country,
                                           on: engine)
        }
        let queue = Queue(subscriptions)
        await withTaskGroup(of: Void.self) { group in
            for engine in engines {
                for _ in 0..<Self.callsPerEngine {
                    group.addTask { @MainActor in
                        while goesOn(), let subscription = queue.pending.popFirst() {
                            let channel = try? await Extractor.channel(
                                serviceId: subscription.serviceId, url: subscription.url, on: engine)
                            if let channel { store.remember(channel, for: subscription.url) }
                            onEach(subscription, channel != nil)
                        }
                    }
                }
            }
        }
    }
}

struct SubscriptionsView: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject private var refresh = SubscriptionRefresh.shared

    private var failure: String? {
        let failed = refresh.failed
        guard refresh.progress == nil, !failed.isEmpty else { return nil }
        let names = failed.prefix(5).joined(separator: ", ")
        return "Could not refresh: " + names
            + (failed.count > 5 ? " and \(failed.count - 5) more" : "")
    }

    var body: some View {
        List {
            HomeTabsSlot()
            if let progress = refresh.progress {
                ProgressView(value: Double(progress.done), total: Double(progress.total)) {
                    Text("Refreshed \(progress.done) of \(progress.total) channels")
                        .font(.footnote.monospacedDigit())
                }
            }
            if let failure {
                Text(failure).font(.footnote).foregroundColor(.secondary)
            }
            ForEach(store.library.subscriptions) { subscription in
                NavigationLink(value: Route.channel(serviceId: subscription.serviceId,
                                                    url: subscription.url,
                                                    name: subscription.name)) {
                    HStack {
                        Thumbnail(url: subscription.avatar.flatMap(URL.init(string:)))
                            .frame(width: 40, height: 40)
                            .clipShape(Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(subscription.name)
                            SubscriberCount(count: subscription.subscriberCount)
                                .font(.footnote)
                        }
                    }
                }
            }
            .onDelete { store.library.subscriptions.remove(atOffsets: $0) }
        }
        .listStyle(.plain)
        .navigationTitle("Subscriptions")
        .overlay {
            if store.library.subscriptions.isEmpty {
                Text("No subscriptions yet").foregroundColor(.secondary)
            }
        }
        .refreshable { await refresh.refreshAll(in: store) }
        .task { await refresh.checkOld(in: store) }
    }
}

extension AppStore {
    /// Brings a subscription up to date with its channel's page. Does nothing for other channels.
    func remember(_ channel: ChannelDetails, for url: String) {
        library.updateSubscription(url: url, name: channel.name,
                                   subscriberCount: channel.subscriberCount,
                                   avatar: channel.avatarString)
    }
}

extension ChannelDetails {
    /// The avatar a subscription keeps, as ChannelView has always saved it.
    var avatarString: String? { avatars.best(minWidth: 88)?.absoluteString }
}
