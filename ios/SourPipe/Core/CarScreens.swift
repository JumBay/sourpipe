import Foundation

/// What the car's screens list, as plain data: the CarPlay code only draws it. Everything started
/// from here plays as audio.
public struct CarRow: Equatable {
    public enum Action: Equatable {
        case play([InfoItem], startingAt: Int)
        case shuffle([InfoItem])
        case resume
        case jump(queueIndex: Int)
        case openPlaylist(UUID)
        /// A playlist of the service, bookmarked: its videos are fetched when it opens.
        case openBookmark(InfoItem)
    }

    public var title: String
    public var detail: String?
    public var image: URL?
    public var symbol: String?
    public var isPlaying = false
    /// From 0 to 1; nil when never started.
    public var progress: Double?
    /// Needs the network: not downloaded.
    public var isRemote = false
    /// False without a network, for what is not downloaded.
    public var isEnabled = true
    public var action: Action

    public init(title: String, detail: String? = nil, image: URL? = nil, symbol: String? = nil,
                action: Action) {
        self.title = title
        self.detail = detail
        self.image = image
        self.symbol = symbol
        self.action = action
    }
}

public struct CarSection: Equatable {
    public var header: String?
    public var rows: [CarRow]

    public init(header: String? = nil, rows: [CarRow]) {
        self.header = header
        self.rows = rows
    }
}

public struct CarScreen: Equatable {
    public var sections: [CarSection]
    /// Shown when there is no row.
    public var emptyTitle: String
    public var emptySubtitle: String
    public var isLoading = false

    public init(sections: [CarSection], emptyTitle: String, emptySubtitle: String,
                isLoading: Bool = false) {
        self.sections = sections.filter { !$0.rows.isEmpty }
        self.emptyTitle = emptyTitle
        self.emptySubtitle = emptySubtitle
        self.isLoading = isLoading
    }

    public var isEmpty: Bool { sections.isEmpty }
}

extension LibraryData {
    /// The videos on this device, newest download first. One saved twice, as audio and as video,
    /// is there once.
    public func downloadedItems(offline: OfflineIndex) -> [InfoItem] {
        var seen = Set<String>()
        return downloads.filter(offline.has).map(\.item)
            .filter { seen.insert(VideoKey.of($0)).inserted }
    }
}

/// Builds the screens from the library. `isOnline` false leaves only what is on the iPhone.
public struct CarScreens {
    public var library: LibraryData
    public var isOnline: Bool
    public var playingURL: String?
    /// The picture of a video: one kept on the iPhone, when there is.
    public var artwork: (InfoItem) -> URL? = { $0.thumbnails.best(minWidth: 240) }
    private let offline: OfflineIndex

    /// Long lists are for the iPhone: the car shows the start and plays the rest.
    public static let feedLimit = 30
    public static let recentLimit = 20

    public init(library: LibraryData, offline: OfflineIndex, isOnline: Bool,
                playingURL: String? = nil) {
        self.library = library
        self.offline = offline
        self.isOnline = isOnline
        self.playingURL = playingURL
    }

    public func isDownloaded(_ item: InfoItem) -> Bool {
        offline.record(for: item) != nil
    }

    private func canPlay(_ item: InfoItem) -> Bool {
        item.type == .stream && (isOnline || isDownloaded(item))
    }

    // MARK: Screens

    public func playlists(resuming saved: SavedQueue?) -> CarScreen {
        var resume: [CarRow] = []
        if playingURL == nil, let item = saved?.current, isOnline || isDownloaded(item) {
            var row = self.row(item, action: .resume)
            row.isRemote = false
            resume = [row]
        }
        let local = library.playlists.filter { !$0.items.isEmpty }.map { playlist -> CarRow in
            var row = CarRow(title: playlist.name, detail: summary(of: playlist.items),
                             image: playlist.items.first.flatMap(artwork),
                             symbol: "music.note.list", action: .openPlaylist(playlist.id))
            row.isEnabled = playlist.items.contains(where: canPlay)
            return row
        }
        // One also kept as a playlist here is above already.
        let bookmarks = library.savedPlaylists.filter {
            library.playlist(from: PlaylistSource(serviceId: $0.serviceId, url: $0.url)) == nil
        }.map { item -> CarRow in
            var row = CarRow(title: item.name, detail: Format.subtitle(for: item),
                             image: artwork(item), symbol: "bookmark",
                             action: .openBookmark(item))
            row.isEnabled = isOnline
            return row
        }
        return CarScreen(
            sections: [CarSection(header: "Continue", rows: resume),
                       CarSection(header: bookmarks.isEmpty && resume.isEmpty ? nil : "Playlists",
                                  rows: local),
                       CarSection(header: "Bookmarked", rows: bookmarks)],
            emptyTitle: "No playlists yet",
            emptySubtitle: "Playlists made in SourPipe appear here.")
    }

    public func downloads() -> CarScreen {
        list(library.downloadedItems(offline: offline), emptyTitle: "Nothing downloaded",
             emptySubtitle: "Downloads play without a network.")
    }

    /// The videos of one playlist, local or bookmarked.
    public func videos(_ items: [InfoItem], isLoading: Bool = false,
                       failure: String? = nil) -> CarScreen {
        var screen = list(items.filter { $0.type == .stream },
                          emptyTitle: failure == nil ? "This playlist is empty" : "Could not load",
                          emptySubtitle: failure ?? "")
        screen.isLoading = isLoading
        return screen
    }

    public func feed(_ items: [InfoItem], isLoading: Bool) -> CarScreen {
        let visible = items.filter { !(library.settings.hideShorts && $0.isShort == true) }
        var screen = list(Array(visible.prefix(Self.feedLimit)), shuffles: false,
                          emptyTitle: "", emptySubtitle: "")
        if library.subscriptions.isEmpty {
            screen.emptyTitle = "No subscriptions yet"
            screen.emptySubtitle = "New videos from your subscriptions appear here."
        } else if !isOnline {
            screen.emptyTitle = "You're offline"
            screen.emptySubtitle = "Playlists and downloads still play."
        } else {
            screen.isLoading = isLoading
            screen.emptyTitle = "No new videos"
            screen.emptySubtitle = "New videos from your subscriptions appear here."
        }
        return screen
    }

    /// The history, with how far each video was played.
    public func recent() -> CarScreen {
        let items = library.history.prefix(Self.recentLimit).map(\.item)
        // Each plays alone: what was heard last is not a playlist.
        let rows = items.map { row($0, action: .play([$0], startingAt: 0)) }
        return CarScreen(sections: [CarSection(rows: rows)], emptyTitle: "Nothing played yet",
                         emptySubtitle: "What you play in SourPipe appears here.")
    }

    /// From the video playing on. Those before it stay reachable with the previous button.
    public func queue(_ items: [InfoItem], index: Int) -> CarScreen {
        let rows = items.enumerated().dropFirst(index).map { offset, item -> CarRow in
            var row = self.row(item, action: .jump(queueIndex: offset))
            // The same video may be in the queue twice.
            row.isPlaying = offset == index
            return row
        }
        return CarScreen(sections: [CarSection(rows: rows)], emptyTitle: "The queue is empty",
                         emptySubtitle: "")
    }

    // MARK: Rows

    private func list(_ items: [InfoItem], shuffles: Bool = true, emptyTitle: String,
                      emptySubtitle: String) -> CarScreen {
        // The whole list goes to the player, which leaves out what cannot play without a network.
        let rows = items.enumerated().map { offset, item in
            row(item, action: .play(items, startingAt: offset))
        }
        let playable = items.filter(canPlay).count
        var shuffle: [CarRow] = []
        if shuffles, playable > 1 {
            shuffle = [CarRow(title: "Shuffle", detail: Self.count(playable), symbol: "shuffle",
                              action: .shuffle(items))]
        }
        return CarScreen(sections: [CarSection(rows: shuffle + rows)],
                         emptyTitle: emptyTitle, emptySubtitle: emptySubtitle)
    }

    private func row(_ item: InfoItem, action: CarRow.Action) -> CarRow {
        let length = item.isLive ? "Live" : item.duration.map(Format.duration)
        let detail = [item.uploaderName, length].compactMap { $0 }.filter { !$0.isEmpty }
        var row = CarRow(title: item.name, detail: detail.joined(separator: " • "),
                         image: artwork(item), symbol: "waveform",
                         action: action)
        row.isRemote = !isDownloaded(item)
        row.isEnabled = isOnline || !row.isRemote
        row.isPlaying = item.url == playingURL
        if !row.isPlaying { row.progress = progress(of: item) }
        return row
    }

    private func progress(of item: InfoItem) -> Double? {
        guard let length = item.duration, length > 0,
              let position = library.resumePosition(url: item.url, duration: Double(length)) else {
            return nil
        }
        // A tenth at a time: the row would otherwise be redrawn at every save.
        return min((position / Double(length) * 10).rounded() / 10, 1)
    }

    /// "12 videos • 8 downloaded"
    private func summary(of items: [InfoItem]) -> String {
        let count = Self.count(items.filter { $0.type == .stream }.count)
        let summary = library.offlineSummary(of: items, offline: offline)
        if summary.saved == 0 { return count }
        return count + (summary.isComplete ? " • Downloaded" : " • \(summary.saved) downloaded")
    }

    private static func count(_ count: Int) -> String { count == 1 ? "1 video" : "\(count) videos" }
}

/// The queue as it was left, so that the next drive starts where the last one stopped. The
/// position in the video is in the history.
public struct SavedQueue: Codable, Equatable {
    public var items: [InfoItem]
    public var index: Int
    public static let limit = 200

    /// Keeps what comes after the video playing when the queue is too long to save whole.
    public init?(items: [InfoItem], index: Int) {
        guard items.indices.contains(index) else { return nil }
        let start = items.count > Self.limit ? min(index, items.count - Self.limit) : 0
        self.items = Array(items[start...].prefix(Self.limit))
        self.index = index - start
    }

    public var current: InfoItem? { items.indices.contains(index) ? items[index] : nil }
}
