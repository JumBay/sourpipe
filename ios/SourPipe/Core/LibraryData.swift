import Foundation

public struct Subscription: Codable, Hashable, Identifiable {
    public var serviceId: Int
    public var url: String
    public var name: String
    public var avatar: String?
    /// Last count seen on the channel page or while checking the feed, shown in the list.
    public var subscriberCount: Int64?
    /// When `subscriberCount` was last checked, so that the list refreshes only old counts.
    public var checkedAt: Date?
    public var id: String { url }

    public init(serviceId: Int, url: String, name: String, avatar: String? = nil,
                subscriberCount: Int64? = nil, checkedAt: Date? = nil) {
        self.serviceId = serviceId
        self.url = url
        self.name = name
        self.avatar = avatar
        self.subscriberCount = subscriberCount
        self.checkedAt = checkedAt
    }

    /// How long a subscriber count is kept before the list checks it again.
    public static let countFreshFor: TimeInterval = 7 * 24 * 3600

    public func needsCountCheck(now: Date = Date()) -> Bool {
        guard let checkedAt else { return true }
        return now.timeIntervalSince(checkedAt) > Self.countFreshFor
    }
}

public struct HistoryEntry: Codable, Hashable, Identifiable {
    public var item: InfoItem
    public var watchedAt: Date
    /// Seconds watched, used to resume.
    public var position: Double
    public var repeatCount: Int?
    public var id: String { item.url }

    public init(item: InfoItem, watchedAt: Date, position: Double, repeatCount: Int? = nil) {
        self.item = item
        self.watchedAt = watchedAt
        self.position = position
        self.repeatCount = repeatCount
    }
}

public struct LocalPlaylist: Codable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var items: [InfoItem]
    /// The service's playlist this one was kept from.
    public var source: PlaylistSource?
    /// Videos added from now on are downloaded too, in this kind.
    public var keepsOffline: DownloadKind?

    public init(id: UUID = UUID(), name: String, items: [InfoItem] = []) {
        self.id = id
        self.name = name
        self.items = items
    }

    /// The settings of a later version must not make the whole library unreadable.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        items = try c.decode([InfoItem].self, forKey: .items)
        source = (try? c.decodeIfPresent(PlaylistSource.self, forKey: .source)) ?? nil
        keepsOffline = (try? c.decodeIfPresent(DownloadKind.self, forKey: .keepsOffline)) ?? nil
    }
}

public struct DownloadRecord: Codable, Hashable, Identifiable {
    public var id: UUID
    public var item: InfoItem
    public var label: String
    /// Relative to the Documents directory, because the container path changes between installs.
    public var fileName: String
    public var isAudio: Bool
    public var createdAt: Date
    /// SponsorBlock's segments when it was saved, to skip them with no network.
    public var segments: [SponsorSegment]?

    public init(id: UUID = UUID(), item: InfoItem, label: String, fileName: String, isAudio: Bool,
                createdAt: Date = Date(), segments: [SponsorSegment]? = nil) {
        self.id = id
        self.item = item
        self.label = label
        self.fileName = fileName
        self.isAudio = isAudio
        self.createdAt = createdAt
        self.segments = segments
    }
}

public struct AppSettings: Codable, Equatable {
    public var serviceId = 0
    public var language = "en"
    public var country = "US"
    public var maxHeight = 0
    public var audioOnly = false
    public var autoplayRelated = false
    public var resumePlayback = true
    public var recordHistory = true
    public var showComments = true
    public var hideShorts = false
    /// Off until chosen: both features contact a third-party server.
    public var sponsorBlockEnabled = false
    public var sponsorBlock = SponsorBlockSettings()
    public var dislikesEnabled = false
    public var dislikesServer = ReturnYouTubeDislikeAPI.defaultServer
    public var streamMenu = MenuEntrySetting.defaults
    public var homePages = HomePage.defaults
    /// The `HomePage.defaultsRevision` this Home was last brought up to.
    public var homeRevision = HomePage.defaultsRevision
    public var themeColor = ThemeColor.green
    public var appearance = Appearance.system

    public init() {}

    enum CodingKeys: CodingKey {
        case serviceId, language, country, maxHeight, audioOnly, autoplayRelated, resumePlayback
        case recordHistory, showComments, hideShorts, sponsorBlockEnabled, sponsorBlock
        case dislikesEnabled, dislikesServer, streamMenu, homePages, themeColor, appearance
        case homeRevision
    }

    /// Every key is optional: a file saved by an older version must load, not fail as a whole.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) throws -> T {
            try c.decodeIfPresent(T.self, forKey: key) ?? fallback
        }
        serviceId = try value(.serviceId, 0)
        language = try value(.language, "en")
        country = try value(.country, "US")
        maxHeight = try value(.maxHeight, 0)
        audioOnly = try value(.audioOnly, false)
        autoplayRelated = try value(.autoplayRelated, false)
        resumePlayback = try value(.resumePlayback, true)
        recordHistory = try value(.recordHistory, true)
        showComments = try value(.showComments, true)
        hideShorts = try value(.hideShorts, false)
        sponsorBlockEnabled = try value(.sponsorBlockEnabled, false)
        sponsorBlock = try value(.sponsorBlock, SponsorBlockSettings())
        dislikesEnabled = try value(.dislikesEnabled, false)
        dislikesServer = try value(.dislikesServer, ReturnYouTubeDislikeAPI.defaultServer)
        // Choices a later version may extend: an unknown value resets only that setting.
        func lenient<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        streamMenu = MenuEntrySetting.normalised(lenient(.streamMenu, []))
        homePages = lenient(.homePages, HomePage.defaults)
        if homePages.isEmpty { homePages = HomePage.defaults }
        // A Home left as the original one (the service's sections) takes the new defaults, once.
        let revision = lenient(.homeRevision, 0)
        if revision < HomePage.defaultsRevision, homePages == [.serviceSections] {
            homePages = HomePage.defaults
        }
        homeRevision = HomePage.defaultsRevision
        themeColor = lenient(.themeColor, ThemeColor.green)
        appearance = lenient(.appearance, Appearance.system)
    }
}

/// Everything the app persists. Plain data: AppStore wraps it for SwiftUI and writes it to disk.
public struct LibraryData: Codable, Equatable {
    public static let historyLimit = 5000
    public static let searchLimit = 50

    public var settings = AppSettings()
    public var subscriptions: [Subscription] = []
    public var history: [HistoryEntry] = []
    public var playlists: [LocalPlaylist] = []
    public var downloads: [DownloadRecord] = []
    public var downloadQueue: [DownloadRequest] = []
    public var searches: [String] = []
    public var savedPlaylists: [InfoItem] = []
    public var feedGroups: [FeedGroup] = []

    public init() {}

    enum CodingKeys: CodingKey {
        case settings, subscriptions, history, playlists, downloads, searches
        case savedPlaylists, feedGroups, downloadQueue
    }

    /// Fields missing from an older file keep their defaults instead of failing the whole load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        settings = try c.decodeIfPresent(AppSettings.self, forKey: .settings) ?? AppSettings()
        subscriptions = try c.decodeIfPresent([Subscription].self, forKey: .subscriptions) ?? []
        history = try c.decodeIfPresent([HistoryEntry].self, forKey: .history) ?? []
        playlists = try c.decodeIfPresent([LocalPlaylist].self, forKey: .playlists) ?? []
        downloads = try c.decodeIfPresent([DownloadRecord].self, forKey: .downloads) ?? []
        searches = try c.decodeIfPresent([String].self, forKey: .searches) ?? []
        savedPlaylists = try c.decodeIfPresent([InfoItem].self, forKey: .savedPlaylists) ?? []
        feedGroups = try c.decodeIfPresent([FeedGroup].self, forKey: .feedGroups) ?? []
        // Asking again is easy: an entry that cannot be read must not cost the library.
        downloadQueue = (try? c.decodeIfPresent([DownloadRequest].self, forKey: .downloadQueue)) ?? []
    }

    public func isSubscribed(_ url: String) -> Bool {
        subscriptions.contains { $0.url == url }
    }

    /// The count saved with a subscription; nil for any other channel. An imported subscription may
    /// write its YouTube address another way, so the channel's ID counts too.
    public func subscriberCount(ofChannel url: String?) -> Int64? {
        guard let url, !url.isEmpty else { return nil }
        if let known = subscriptions.first(where: { $0.url == url }) { return known.subscriberCount }
        guard let id = YouTubeChannelAPI.channelID(in: url) else { return nil }
        return subscriptions.first { $0.url.contains("/channel/" + id) }?.subscriberCount
    }

    public mutating func toggleSubscription(_ subscription: Subscription) {
        if let index = subscriptions.firstIndex(where: { $0.url == subscription.url }) {
            subscriptions.remove(at: index)
        } else {
            subscriptions.append(subscription)
            sortSubscriptions()
        }
    }

    mutating func sortSubscriptions() {
        subscriptions.sort { $0.name.lowercased() < $1.name.lowercased() }
    }

    /// Keeps what a channel page, the feed or a refresh just saw: channels change their name and
    /// picture. What the service did not give keeps its last value, and unknown channels are left
    /// alone, so one removed while a refresh runs does not come back.
    public mutating func updateSubscription(url: String, name: String?, subscriberCount: Int64?,
                                            avatar: String?, at date: Date = Date()) {
        guard let index = subscriptions.firstIndex(where: { $0.url == url }) else { return }
        var subscription = subscriptions[index]
        if let subscriberCount, subscriberCount >= 0 { subscription.subscriberCount = subscriberCount }
        if let avatar, !avatar.isEmpty { subscription.avatar = avatar }
        if let name, !name.isEmpty { subscription.name = name }
        subscription.checkedAt = date
        let isRenamed = subscription.name != subscriptions[index].name
        if subscription != subscriptions[index] { subscriptions[index] = subscription }
        if isRenamed { sortSubscriptions() }
    }

    public mutating func recordWatch(_ item: InfoItem, position: Double, at date: Date = Date()) {
        history.removeAll { $0.item.url == item.url }
        history.insert(HistoryEntry(item: item, watchedAt: date, position: position), at: 0)
        if history.count > Self.historyLimit {
            history.removeLast(history.count - Self.historyLimit)
        }
    }

    /// Watched to the end, as NewPipe's "Mark as watched" does.
    public mutating func markWatched(_ item: InfoItem, at date: Date = Date()) {
        let length = Double(item.duration ?? 0)
        let repeats = history.first { $0.item.url == item.url }?.repeatCount
        recordWatch(item, position: length > 0 ? length : 1, at: date)
        history[0].repeatCount = repeats
    }

    public mutating func updatePosition(url: String, position: Double) {
        guard let index = history.firstIndex(where: { $0.item.url == url }) else { return }
        history[index].position = position
    }

    /// Where to resume, or nil when nearly finished or barely started.
    public func resumePosition(url: String, duration: Double) -> Double? {
        guard let entry = history.first(where: { $0.item.url == url }),
              entry.position > 5, duration <= 0 || entry.position < duration - 10 else {
            return nil
        }
        return entry.position
    }

    public mutating func recordSearch(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searches.removeAll { $0 == trimmed }
        searches.insert(trimmed, at: 0)
        if searches.count > Self.searchLimit { searches.removeLast(searches.count - Self.searchLimit) }
    }

    public mutating func add(_ item: InfoItem, toPlaylist id: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == id }),
              !playlists[index].items.contains(where: { $0.url == item.url }) else { return }
        playlists[index].items.append(item)
    }
}

/// Reads the subscriptions.json that NewPipe on Android exports.
public enum NewPipeImport {
    private struct Export: Decodable {
        struct Entry: Decodable {
            var service_id: Int
            var url: String
            var name: String
        }
        var subscriptions: [Entry]
    }

    public static func subscriptions(from data: Data) throws -> [Subscription] {
        try JSONDecoder().decode(Export.self, from: data).subscriptions.map {
            Subscription(serviceId: $0.service_id, url: $0.url, name: $0.name)
        }
    }

    /// Merges without duplicates; returns how many were new.
    @discardableResult
    public static func merge(_ incoming: [Subscription], into library: inout LibraryData) -> Int {
        var added = 0
        for subscription in incoming where !library.isSubscribed(subscription.url) {
            library.subscriptions.append(subscription)
            added += 1
        }
        library.sortSubscriptions()
        return added
    }
}
