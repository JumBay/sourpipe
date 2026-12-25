import Foundation

/// What to keep of a video: the sound alone, or the picture with it.
public enum DownloadKind: String, Codable, Hashable, CaseIterable {
    case audio, video
}

/// The same video under any of its addresses: a list may hold a watch address, and a shared link
/// a short one.
public enum VideoKey {
    public static func of(_ item: InfoItem) -> String { of(serviceId: item.serviceId, url: item.url) }

    public static func of(serviceId: Int, url: String) -> String {
        "\(serviceId):" + (serviceId == 0 ? youTubeID(in: url) ?? url : url)
    }

    private static func youTubeID(in url: String) -> String? {
        if let id = YouTubeChannelAPI.videoID(in: url) { return id }
        guard let range = url.range(
            of: #"(youtu\.be/|youtube\.com/(shorts|live|embed)/)[A-Za-z0-9_-]{11}(?![A-Za-z0-9_-])"#,
            options: .regularExpression) else { return nil }
        return String(url[range].suffix(11))
    }
}

/// A download asked for and not finished. Kept with the library, so the queue survives the app.
public struct DownloadRequest: Codable, Hashable, Identifiable {
    public var id: UUID
    public var item: InfoItem
    public var kind: DownloadKind
    /// The format chosen by name, or nil for the usual one.
    public var label: String?
    /// Why it stopped; nil while it waits or runs.
    public var error: String?

    public init(id: UUID = UUID(), item: InfoItem, kind: DownloadKind, label: String? = nil,
                error: String? = nil) {
        self.id = id
        self.item = item
        self.kind = kind
        self.label = label
        self.error = error
    }
}

/// Where a playlist kept on this device came from, to bring its new videos later.
public struct PlaylistSource: Codable, Hashable {
    public var serviceId: Int
    public var url: String

    public init(serviceId: Int, url: String) {
        self.serviceId = serviceId
        self.url = url
    }
}

/// The downloads whose file is really there: Files can delete one without the app knowing.
public struct OfflineIndex: Equatable {
    /// Sizes by `DownloadRecord.fileName`.
    public private(set) var files: [String: Int64]
    private var records: [String: [DownloadRecord]] = [:]

    public init(records: [DownloadRecord] = [], files: [String: Int64] = [:]) {
        self.files = files
        for record in records where files[record.fileName] != nil {
            self.records[VideoKey.of(record.item), default: []].append(record)
        }
    }

    public func has(_ record: DownloadRecord) -> Bool { files[record.fileName] != nil }

    /// The newest file of the preferred kind, or else of the other one.
    public func record(for item: InfoItem, prefer kind: DownloadKind = .audio) -> DownloadRecord? {
        let found = records[VideoKey.of(item)] ?? []
        return newest(found.filter { $0.isAudio == (kind == .audio) }) ?? newest(found)
    }

    /// A video file also gives its sound; a sound file does not give the picture.
    public func satisfies(_ kind: DownloadKind, for item: InfoItem) -> Bool {
        guard let found = records[VideoKey.of(item)] else { return false }
        return kind == .audio || found.contains { !$0.isAudio }
    }

    public func records(for items: [InfoItem]) -> [DownloadRecord] {
        Set(items.map(VideoKey.of)).flatMap { records[$0] ?? [] }
    }

    public func bytes(of records: [DownloadRecord]) -> Int64 {
        records.reduce(0) { $0 + (files[$1.fileName] ?? 0) }
    }

    private func newest(_ records: [DownloadRecord]) -> DownloadRecord? {
        records.max { $0.createdAt < $1.createdAt }
    }
}

/// How much of a playlist is on this device.
public struct OfflineSummary: Equatable {
    /// Videos that can be kept: a live stream cannot.
    public var total = 0
    public var saved = 0
    public var waiting = 0
    public var failed = 0
    public var bytes: Int64 = 0

    public var isComplete: Bool { total > 0 && saved == total }
}

extension LibraryData {
    /// Queues what is not on this device yet; returns how many were added. A failed request for the
    /// same video starts over. With a `label` the user chose that format, so an existing file in
    /// another one does not count.
    @discardableResult
    public mutating func requestDownloads(_ items: [InfoItem], kind: DownloadKind,
                                          label: String? = nil, offline: OfflineIndex) -> Int {
        var queued: [String: [Int]] = [:]
        for (index, request) in downloadQueue.enumerated() {
            queued[VideoKey.of(request.item), default: []].append(index)
        }
        var added = 0
        for item in items where item.type == .stream && !item.isLive {
            let key = VideoKey.of(item)
            let same = (queued[key] ?? []).filter {
                downloadQueue[$0].label == label
                    && (downloadQueue[$0].kind == kind
                        || (label == nil && downloadQueue[$0].kind == .video))
            }
            if !same.isEmpty {
                for index in same { downloadQueue[index].error = nil }
                continue
            }
            if let label {
                if offline.records(for: [item]).contains(where: {
                    $0.label == label && $0.isAudio == (kind == .audio)
                }) { continue }
            } else if offline.satisfies(kind, for: item) {
                continue
            }
            queued[key, default: []].append(downloadQueue.count)
            downloadQueue.append(DownloadRequest(item: item, kind: kind, label: label))
            added += 1
        }
        return added
    }

    public func nextDownload(excluding running: Set<UUID>) -> DownloadRequest? {
        downloadQueue.first { $0.error == nil && !running.contains($0.id) }
    }

    /// Records the file and ends its request. A record of the same kind and format left without a
    /// file is replaced.
    public mutating func finishDownload(_ id: UUID, record: DownloadRecord, offline: OfflineIndex) {
        downloadQueue.removeAll { $0.id == id }
        let key = VideoKey.of(record.item)
        downloads.removeAll {
            $0.isAudio == record.isAudio && !offline.has($0) && VideoKey.of($0.item) == key
        }
        downloads.insert(record, at: 0)
    }

    public mutating func failDownload(_ id: UUID, error: String) {
        guard let index = downloadQueue.firstIndex(where: { $0.id == id }) else { return }
        downloadQueue[index].error = error
    }

    public func downloadRequests(for items: [InfoItem]) -> [DownloadRequest] {
        guard !downloadQueue.isEmpty else { return [] }
        let keys = Set(items.map(VideoKey.of))
        return downloadQueue.filter { keys.contains(VideoKey.of($0.item)) }
    }

    public func offlineSummary(of items: [InfoItem], offline: OfflineIndex) -> OfflineSummary {
        var summary = OfflineSummary()
        for item in items where item.type == .stream && !item.isLive {
            summary.total += 1
            if offline.record(for: item) != nil { summary.saved += 1 }
        }
        for request in downloadRequests(for: items) {
            if request.error == nil { summary.waiting += 1 } else { summary.failed += 1 }
        }
        summary.bytes = offline.bytes(of: offline.records(for: items))
        return summary
    }

    public func playlist(from source: PlaylistSource) -> LocalPlaylist? {
        playlists.first { $0.source == source }
    }

    /// Keeps a service's playlist here, so that it opens and plays with no network, and adds what
    /// is new in it to a copy already kept. Videos removed there, or added here by hand, stay.
    @discardableResult
    public mutating func keepPlaylist(name: String, source: PlaylistSource,
                                      items: [InfoItem]) -> UUID {
        let streams = items.filter { $0.type == .stream }
        if let index = playlists.firstIndex(where: { $0.source == source }) {
            var known = Set(playlists[index].items.map(VideoKey.of))
            let new = streams.filter { known.insert(VideoKey.of($0)).inserted }
            if !new.isEmpty { playlists[index].items += new }
            return playlists[index].id
        }
        var seen = Set<String>()
        var playlist = LocalPlaylist(name: name.isEmpty ? "Playlist" : name,
                                     items: streams.filter { seen.insert(VideoKey.of($0)).inserted })
        playlist.source = source
        playlists.append(playlist)
        return playlist.id
    }
}

/// What to do after a download stops on an error.
public enum DownloadRecovery: Equatable {
    case retry(after: TimeInterval)
    /// Starts again by itself once there is a network.
    case waitForNetwork
    /// Every other download would stop on it too: the queue waits for the user.
    case pause
    case fail

    public enum Cause: Equatable {
        /// This video only: private, removed, no format to save.
        case video
        case network
        /// The address of the file expired; asking again gives a new one.
        case refused
        /// The service blocks this network: a CAPTCHA, a bot check, too many requests.
        case blocked
        case storage

        /// From an `ExtractorFailure`'s kind.
        public init(kind: String) {
            switch kind {
            case "network": self = .network
            case "refused": self = .refused
            case "recaptcha", "botCheck": self = .blocked
            default: self = .video
            }
        }
    }

    public static func after(_ cause: Cause, attempts: Int, isOnline: Bool) -> DownloadRecovery {
        switch cause {
        case .video: return .fail
        case .blocked, .storage: return .pause
        case .refused: return attempts < 3 ? .retry(after: 1) : .fail
        case .network:
            guard isOnline else { return .waitForNetwork }
            return attempts < 4 ? .retry(after: Double(attempts) * 5) : .fail
        }
    }
}

public enum PlaybackQueue {
    /// The next entry that can play, or nil. Entries in between are skipped.
    public static func next(after index: Int, count: Int, where canPlay: (Int) -> Bool) -> Int? {
        index + 1 < count ? (index + 1..<count).first(where: canPlay) : nil
    }

    public static func previous(before index: Int, where canPlay: (Int) -> Bool) -> Int? {
        index > 0 ? (0..<index).last(where: canPlay) : nil
    }

    /// The current entry first, then the others in random order.
    public static func shuffled<T>(_ entries: [T], keeping index: Int) -> [T] {
        guard entries.indices.contains(index) else { return entries.shuffled() }
        var others = entries
        let current = others.remove(at: index)
        return [current] + others.shuffled()
    }
}
