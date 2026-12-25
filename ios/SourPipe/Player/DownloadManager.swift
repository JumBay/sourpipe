import AVFoundation
import Combine
import UIKit

/// Works through the library's download queue, two at a time, into Documents/Downloads (visible in
/// the Files app). Whatever adds to or removes from `library.downloadQueue` starts or stops one.
@MainActor
final class DownloadManager: ObservableObject {
    /// A download under way. Apart from the manager, so that only the views showing its progress
    /// redraw with it.
    @MainActor
    final class Active: ObservableObject {
        @Published fileprivate(set) var fraction = 0.0
        @Published fileprivate(set) var phase = "Preparing"
        fileprivate var task: Task<Void, Never>?
    }

    /// Why the whole queue waits.
    enum Pause: Equatable {
        case network
        /// Until the user asks again: the service or the device refuses every download.
        case blocked(String)
    }

    @Published private(set) var active: [UUID: Active] = [:]
    @Published private(set) var pause: Pause?

    private static let limit = 2
    private let store: AppStore
    private let background = BackgroundDownloads()
    private var attempts: [UUID: Int] = [:]
    /// Waiting for a moment before another attempt.
    private var delayed = Set<UUID>()
    /// Finished since the queue was last empty, for the progress of the whole.
    private var finished = 0
    private var isAnnounced = false
    private var observers: [AnyCancellable] = []

    init(store: AppStore) {
        self.store = store
        PartialFile.discard { id in !store.library.downloadQueue.contains { $0.id == id } }
        store.$library.map(\.downloadQueue).removeDuplicates()
            // The publisher speaks before the change is in place.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.queueChanged() }
            .store(in: &observers)
        NetworkStatus.shared.$isOnline.removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.networkChanged() }
            .store(in: &observers)
        let center = NotificationCenter.default
        center.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in
                guard let self, !self.active.isEmpty else { return }
                self.background.appDidEnterBackground()
            }
            .store(in: &observers)
        center.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.appBecameActive() }
            .store(in: &observers)
    }

    // MARK: Asking

    /// Queues what is not saved yet.
    func request(_ items: [InfoItem], kind: DownloadKind, label: String? = nil) {
        store.library.requestDownloads(items, kind: kind, label: label, offline: store.offline)
        resume()
    }

    func retry(_ requests: [DownloadRequest]) {
        let ids = Set(requests.map(\.id))
        for id in ids { attempts[id] = nil }
        for index in store.library.downloadQueue.indices
        where ids.contains(store.library.downloadQueue[index].id) {
            store.library.downloadQueue[index].error = nil
        }
        resume()
    }

    func cancel(_ requests: [DownloadRequest]) {
        let ids = Set(requests.map(\.id))
        store.library.downloadQueue.removeAll { ids.contains($0.id) }
    }

    /// After a pause the user can see.
    func resume() {
        pause = NetworkStatus.shared.isOnline ? nil : .network
        pump()
    }

    func delete(_ records: [DownloadRecord]) {
        for record in records {
            try? FileManager.default.removeItem(at: AppStore.file(of: record))
            try? FileManager.default.removeItem(at: AppStore.artworkFile(of: record))
        }
        let ids = Set(records.map(\.id))
        store.library.downloads.removeAll { ids.contains($0.id) }
    }

    /// Frees what a playlist's videos take, and stops downloading them.
    func removeDownloads(ofPlaylist id: UUID) {
        guard let index = store.library.playlists.firstIndex(where: { $0.id == id }) else { return }
        store.library.playlists[index].keepsOffline = nil
        let items = store.library.playlists[index].items
        cancel(store.library.downloadRequests(for: items))
        delete(store.offline.records(for: items))
    }

    // MARK: Playlists

    /// Keeps a service's playlist in the library and downloads it. Its first page is there at
    /// once; the others follow.
    func download(_ playlist: PlaylistDetails, kind: DownloadKind) {
        let source = PlaylistSource(serviceId: playlist.serviceId, url: playlist.url)
        store.library.keepPlaylist(name: playlist.name, source: source, items: playlist.items)
        request(playlist.items, kind: kind)
        Task {
            await ServicePlaylist.followingPages(of: playlist) { items in
                store.library.keepPlaylist(name: playlist.name, source: source, items: items)
                request(items, kind: kind)
            }
        }
    }

    /// Adds what is new in the playlist this one was kept from.
    func refresh(playlist id: UUID) async throws {
        guard let playlist = store.library.playlists.first(where: { $0.id == id }),
              let source = playlist.source else { return }
        let details = try await Extractor.playlist(serviceId: source.serviceId, url: source.url)
        func add(_ items: [InfoItem]) {
            // Deleted while this ran: it must not come back.
            guard let kept = store.library.playlist(from: source) else { return }
            let known = Set(kept.items.map(VideoKey.of))
            let new = items.filter { !known.contains(VideoKey.of($0)) }
            guard !new.isEmpty else { return }
            store.library.keepPlaylist(name: kept.name, source: source, items: new)
            if let kind = kept.keepsOffline { request(new, kind: kind) }
        }
        add(details.items)
        await ServicePlaylist.followingPages(of: details, add)
    }

    // MARK: Queue

    private func queueChanged() {
        let ids = Set(store.library.downloadQueue.map(\.id))
        for (id, download) in active where !ids.contains(id) { download.task?.cancel() }
        PartialFile.discard { !ids.contains($0) && active[$0] == nil }
        pump()
    }

    private func networkChanged() {
        if NetworkStatus.shared.isOnline {
            if pause == .network { pause = nil }
            pump()
        } else if pause == nil, !store.library.downloadQueue.isEmpty {
            pause = .network
        }
    }

    private func appBecameActive() {
        store.refreshOffline()
        if isAnnounced { background.begin(subtitle: summary) }
        pump()
    }

    private func pump() {
        if pause == nil {
            while active.count < Self.limit,
                  let request = store.library.nextDownload(
                    excluding: delayed.union(active.keys)) {
                guard NetworkStatus.shared.isOnline else {
                    pause = .network
                    break
                }
                start(request)
            }
        }
        if !active.isEmpty, !isAnnounced {
            isAnnounced = true
            finished = 0
            background.begin(subtitle: summary)
        } else if isAnnounced, active.isEmpty, delayed.isEmpty {
            isAnnounced = false
            background.end()
        }
    }

    private func start(_ request: DownloadRequest) {
        let download = Active()
        active[request.id] = download
        attempts[request.id, default: 0] += 1
        download.task = Task { [weak self] in
            await self?.run(request)
            self?.active[request.id] = nil
            // Cancelled ones are no longer in the queue.
            if self?.store.library.downloadQueue.contains(where: { $0.id == request.id }) != true {
                self?.attempts[request.id] = nil
                PartialFile.discard { $0 == request.id }
            }
            self?.pump()
        }
    }

    private var summary: String {
        let left = store.library.downloadQueue.filter { $0.error == nil }.count
        return "\(min(finished + 1, finished + left)) of \(finished + left)"
    }

    private func update(_ id: UUID, fraction: Double, phase: String? = nil) {
        guard let download = active[id] else { return }
        if let phase, download.phase != phase { download.phase = phase }
        guard abs(download.fraction - fraction) >= 0.01 || fraction >= 1 else { return }
        download.fraction = fraction
        let left = store.library.downloadQueue.filter { $0.error == nil }.count
        let running = active.values.reduce(0) { $0 + $1.fraction }
        background.update(fraction: (Double(finished) + running) / Double(max(finished + left, 1)),
                          subtitle: summary)
    }

    private func run(_ request: DownloadRequest) async {
        do {
            let record = try await save(request)
            try Task.checkCancellation()
            store.library.finishDownload(request.id, record: record, offline: store.offline)
            store.saveNow()
            finished += 1
        } catch {
            guard !Task.isCancelled else { return }
            NSLog("[download] failed: %@", error.localizedDescription)
            let recovery = DownloadRecovery.after(Self.cause(of: error),
                                                  attempts: attempts[request.id] ?? 1,
                                                  isOnline: NetworkStatus.shared.isOnline)
            switch recovery {
            case .retry(let seconds):
                delayed.insert(request.id)
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    self?.delayed.remove(request.id)
                    self?.pump()
                }
            case .waitForNetwork:
                attempts[request.id] = 0
                pause = .network
            case .pause:
                attempts[request.id] = 0
                pause = .blocked(error.localizedDescription)
            case .fail:
                attempts[request.id] = nil
                store.library.failDownload(request.id, error: error.localizedDescription)
            }
        }
    }

    private static func cause(of error: Error) -> DownloadRecovery.Cause {
        if let failure = error as? ExtractorFailure { return .init(kind: failure.kind) }
        let error = error as NSError
        switch (error.domain, error.code) {
        case (NSPOSIXErrorDomain, Int(ENOSPC)), (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError),
             (AVFoundationErrorDomain, AVError.diskFull.rawValue):
            return .storage
        case (AVFoundationErrorDomain, AVError.operationInterrupted.rawValue), (NSURLErrorDomain, _):
            // iOS interrupts exports in the background: like a lost connection, worth another try.
            return .network
        default:
            if let underlying = error.userInfo[NSUnderlyingErrorKey] as? Error {
                return cause(of: underlying)
            }
            return .video
        }
    }

    // MARK: One video

    private func save(_ request: DownloadRequest) async throws -> DownloadRecord {
        let id = request.id
        let settings = store.library.settings
        // An engine of its own: reading a page of a long queue must not hold up the screen.
        let engine = ExtractorEngine.workers(1)[0]
        try? await Extractor.configure(language: settings.language, country: settings.country,
                                       on: engine)
        let details = try await Extractor.stream(serviceId: request.item.serviceId,
                                                 url: request.item.url, on: engine)
        try Task.checkCancellation()
        guard !details.isLive else {
            throw ExtractorFailure(kind: "format", message: "A live stream cannot be downloaded.")
        }
        guard let source = PlaybackPlanner.downloadSource(
            for: details, kind: request.kind, label: request.label,
            maxHeight: settings.maxHeight) else {
            throw ExtractorFailure(kind: "format", message: request.kind == .audio
                ? "This video has no separate audio to save." : "No video that iOS can play was found.")
        }
        update(id, fraction: 0.05, phase: "Downloading")

        let safeName = String(details.name.unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) || $0 == " " ? Character($0) : "_"
        }.prefix(80))
        let fileName = "Downloads/\(safeName) \(id.uuidString.prefix(8))."
            + Self.fileExtension(for: source)
        let destination = AppStore.documents.appendingPathComponent(fileName)
        AppStore.createFolder(destination.deletingLastPathComponent())
        // Left by an attempt that stopped halfway.
        try? FileManager.default.removeItem(at: destination)

        let expected = Double(details.duration)
        switch source {
        case .hls:
            throw ExtractorFailure(kind: "format", message: "HLS cannot be saved")
        case .file(let url, _):
            let file = try await fetch(url, id: id, role: "file", from: 0.05, to: 0.95)
            if await MediaMerge.indexedLength(of: file) != nil {
                // Fragmented: rewrite as an ordinary file, or players show double the length.
                update(id, fraction: 0.95, phase: "Finishing")
                try await Self.export(MediaMerge.asset(for: file, expected: expected),
                                      to: destination, type: source.isAudio ? .m4a : .mp4)
            } else {
                try FileManager.default.moveItem(at: file, to: destination)
            }
        case .merged(let video, let audio, _):
            let videoFile = try await fetch(video, id: id, role: "video", from: 0.05, to: 0.8)
            let audioFile = try await fetch(audio, id: id, role: "audio", from: 0.8, to: 0.95)
            update(id, fraction: 0.95, phase: "Combining")
            try await Self.export(
                MediaMerge.composition(video: videoFile, audio: audioFile, expected: expected),
                to: destination, type: .mp4)
        }

        var item = details.asItem
        // A list finds its file by the address it holds.
        if VideoKey.of(item) != VideoKey.of(request.item) { item.url = request.item.url }
        var record = DownloadRecord(id: id, item: item, label: source.label, fileName: fileName,
                                    isAudio: source.isAudio)
        await Self.saveArtwork(for: record)
        if settings.sponsorBlockEnabled, details.serviceId == 0, let videoID = details.id {
            record.segments = await CommunityServices.segments(videoID: videoID,
                                                               settings: settings.sponsorBlock)
        }
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: destination)
            throw CancellationError()
        }
        let size = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        NSLog("[download] saved %@ (%ld bytes)", fileName, size)
        return record
    }

    /// The picture for the lists, the lock screen and the car when there is no network.
    private static func saveArtwork(for record: DownloadRecord) async {
        guard let url = record.item.thumbnails.best(minWidth: 480) else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              UIImage(data: data) != nil else { return }
        let file = AppStore.artworkFile(of: record)
        AppStore.createFolder(file.deletingLastPathComponent())
        try? data.write(to: file, options: .atomic)
    }

    private func fetch(_ url: URL, id: UUID, role: String, from: Double, to: Double) async throws -> URL {
        try await Self.fetchInChunks(url, id: id, role: role) { [weak self] fraction in
            Task { @MainActor in
                self?.update(id, fraction: from + (to - from) * min(fraction, 1))
            }
        }
    }

    /// YouTube sends a whole file at a trickle: an audio stream stalled after 290 KB, while ranged
    /// requests for the same URL ran at full speed. So fetch in ranges, as NewPipe does.
    nonisolated private static let chunkSize: Int64 = 8 << 20

    nonisolated private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.httpAdditionalHeaders = ["User-Agent": ExtractorEngine.userAgent]
        return URLSession(configuration: configuration)
    }()

    /// Goes on from where an earlier attempt stopped, when the file is still the same length.
    nonisolated private static func fetchInChunks(
        _ url: URL, id: UUID, role: String, report: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        var partial = try PartialFile.open(id: id, role: role)
        var offset = partial.size
        if let total = partial.total, offset >= total { return partial.url }
        while partial.total.map({ offset < $0 }) ?? true {
            try Task.checkCancellation()
            var request = URLRequest(url: url)
            request.setValue("bytes=\(offset)-\(offset + chunkSize - 1)", forHTTPHeaderField: "Range")
            let start = offset
            let knownTotal = partial.total
            let (file, response) = try await withRetries {
                try await session.download(for: request, delegate: Progress { fraction in
                    guard let knownTotal, knownTotal > 0 else { return }
                    let size = min(chunkSize, knownTotal - start)
                    report((Double(start) + fraction * Double(size)) / Double(knownTotal))
                })
            }
            defer { try? FileManager.default.removeItem(at: file) }
            guard let http = response as? HTTPURLResponse else {
                throw ExtractorFailure(kind: "network", message: "No HTTP response")
            }
            switch http.statusCode {
            case 200:
                // The server ignored the range and sent everything.
                try partial.replace(with: file)
                report(1)
                return partial.url
            case 206:
                break
            case 416:
                try partial.restart()
                throw ExtractorFailure(kind: "refused", message: "HTTP 416")
            case 429:
                throw ExtractorFailure(kind: "botCheck", message: "HTTP 429")
            case 500...:
                throw ExtractorFailure(kind: "network", message: "HTTP \(http.statusCode)")
            default:
                throw ExtractorFailure(kind: "refused", message: "HTTP \(http.statusCode)")
            }
            let total = ByteRange.total(contentRange: http.value(forHTTPHeaderField: "Content-Range"))
            if let known = partial.total, total != known {
                // Another file than the one begun: start again from its first byte.
                try partial.restart()
                offset = 0
                continue
            }
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            guard !data.isEmpty else {
                throw ExtractorFailure(kind: "network", message: "Empty response")
            }
            if let total, partial.total == nil { try partial.setTotal(total) }
            try partial.append(data)
            offset += Int64(data.count)
            // Without a total, a short chunk is the last one.
            if partial.total == nil && Int64(data.count) < chunkSize { break }
            report(partial.total.map { Double(offset) / Double($0) } ?? 0)
        }
        return partial.url
    }

    /// Mobile connections drop; retry a chunk a few times before failing the download.
    nonisolated private static func withRetries<T>(
        _ attempt: () async throws -> T
    ) async throws -> T {
        var tries = 0
        while true {
            do {
                return try await attempt()
            } catch let error as URLError where error.code != .cancelled && tries < 4 {
                tries += 1
                NSLog("[download] retrying after %@", error.localizedDescription)
                try await Task.sleep(nanoseconds: UInt64(tries) * 1_500_000_000)
            }
        }
    }

    /// URLSession calls this once, before any progress can be reported.
    private final class Progress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let report: @Sendable (Double) -> Void
        private var observation: NSKeyValueObservation?

        init(report: @escaping @Sendable (Double) -> Void) {
            self.report = report
        }

        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            // This fires for every packet; the UI only needs whole percents.
            var last = -1.0
            observation = task.progress.observe(\.fractionCompleted) { [report] progress, _ in
                let fraction = progress.fractionCompleted
                guard fraction - last >= 0.01 || fraction >= 1 else { return }
                last = fraction
                report(fraction)
            }
        }
    }

    /// The saved file's name must match its format: iOS will not play an MP3 named .m4a.
    nonisolated private static func fileExtension(for source: PlaybackSource) -> String {
        if case .file(let url, let label) = source {
            let known = ["mp3", "m4a", "mp4", "m4v", "mov", "aac"]
            let fromURL = url.pathExtension.lowercased()
            if known.contains(fromURL) { return fromURL }
            if label.lowercased().contains("mp3") { return "mp3" }
        }
        return source.isAudio ? "m4a" : "mp4"
    }

    nonisolated private static func export(_ asset: AVAsset, to destination: URL,
                                           type: AVFileType) async throws {
        guard let export = AVAssetExportSession(asset: asset,
                                                presetName: AVAssetExportPresetPassthrough) else {
            throw ExtractorFailure(kind: "format", message: "Cannot export this format")
        }
        export.outputURL = destination
        export.outputFileType = type
        await export.export()
        if let error = export.error { throw error }
        guard export.status == .completed else {
            throw ExtractorFailure(kind: "format", message: "Could not save the file")
        }
    }
}

/// What a download has fetched so far, kept between attempts and launches. The name holds the full
/// length, `<request>-<role>-<length>.mp4`: a format chosen again may be another file.
struct PartialFile {
    private(set) var url: URL
    private(set) var total: Int64?
    private let id: UUID
    private let role: String

    private static var folder: URL {
        AppStore.support.appendingPathComponent("Partial downloads", isDirectory: true)
    }

    private static func url(id: UUID, role: String, total: Int64?) -> URL {
        // AVFoundation reads the format from the extension.
        folder.appendingPathComponent("\(id.uuidString)-\(role)-\(total ?? 0).mp4")
    }

    static func open(id: UUID, role: String) throws -> PartialFile {
        AppStore.createFolder(folder)
        let prefix = "\(id.uuidString)-\(role)-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix(prefix) {
            let url = folder.appendingPathComponent(name)
            if let total = Int64(name.dropFirst(prefix.count).prefix { $0.isNumber }), total > 0 {
                return PartialFile(url: url, total: total, id: id, role: role)
            }
            try FileManager.default.removeItem(at: url)
        }
        let partial = PartialFile(url: url(id: id, role: role, total: nil), total: nil, id: id,
                                  role: role)
        guard FileManager.default.createFile(atPath: partial.url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return partial
    }

    /// Removes those of the requests that `isUnused` accepts.
    static func discard(where isUnused: (UUID) -> Bool) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names {
            if let id = UUID(uuidString: String(name.prefix(36))), !isUnused(id) { continue }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    var size: Int64 {
        Int64((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0)
    }

    mutating func setTotal(_ total: Int64) throws {
        let target = Self.url(id: id, role: role, total: total)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: url, to: target)
        url = target
        self.total = total
    }

    func append(_ data: Data) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    mutating func restart() throws {
        try? FileManager.default.removeItem(at: url)
        self = try Self.open(id: id, role: role)
    }

    func replace(with file: URL) throws {
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: file, to: url)
    }
}

/// The pages of a service's playlist after the first one.
enum ServicePlaylist {
    private static let limit = 1000
    /// YouTube's mixes have no end.
    private static let mixLimit = 50

    static func followingPages(of playlist: PlaylistDetails,
                               _ found: @MainActor ([InfoItem]) -> Void) async {
        var count = playlist.items.count
        var next = playlist.nextPage
        let limit = playlist.url.contains("list=RD") ? mixLimit : limit
        while let page = next, count < limit, !Task.isCancelled {
            guard let more = try? await Extractor.more(
                serviceId: playlist.serviceId, source: .playlist(url: playlist.url), page: page),
                  !more.items.isEmpty else { return }
            await found(more.items)
            count += more.items.count
            next = more.nextPage
        }
    }
}
