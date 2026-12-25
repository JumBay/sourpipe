@preconcurrency import AVFoundation
import Combine
import MediaPlayer
import UIKit

/// The single app-wide player: a queue, source fallback, background audio and lock-screen controls.
/// The playback time, kept apart from PlayerController so that only the views showing it redraw.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published fileprivate(set) var position: Double = 0
    @Published fileprivate(set) var duration: Double = 0
}

@MainActor
final class PlayerController: ObservableObject {
    enum State: Equatable {
        case idle
        case loading
        case ready
        case failed(String)
    }

    /// NewPipe's three players: the main one, audio only in the background, and the popup,
    /// which on iOS is Picture in Picture.
    enum PlayMode {
        case normal, background, popup
    }

    struct QueueEntry: Identifiable, Equatable {
        let id = UUID()
        let item: InfoItem
        /// The download to play, chosen by the user. Without one, the entry still plays from a
        /// download of the same video when there is one.
        var record: DownloadRecord?
        /// Part of a list: its sound saved on this device is enough, even online. A single video
        /// opened to be watched is streamed when only its sound was saved.
        var isFromList = false
        /// The user wants what the saved file does not have, or the file does not play.
        var isStreamed = false

        static func == (a: QueueEntry, b: QueueEntry) -> Bool { a.id == b.id }
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var queue: [QueueEntry] = []
    @Published private(set) var index = 0
    @Published private(set) var details: StreamDetails?
    @Published private(set) var isPlaying = false
    @Published private(set) var sourceLabel = ""
    /// Changes twice a second, so it is not published here: every view watching the player would
    /// redraw. Views that show the time watch `clock` instead.
    private(set) var position: Double = 0 {
        didSet { if clock.position != position { clock.position = position } }
    }
    private(set) var duration: Double = 0 {
        didSet { if clock.duration != duration { clock.duration = duration } }
    }
    let clock = PlaybackClock()
    @Published private(set) var isAudioOnly = false
    /// The video is taller than wide, as Shorts are: full screen then stays upright.
    @Published private(set) var isVertical = false
    @Published private(set) var segments: [SponsorSegment] = []
    /// A segment the user can skip with a button.
    @Published private(set) var offeredSkip: SponsorSegment?
    /// The segment just skipped automatically, shown briefly with an undo.
    @Published private(set) var recentSkip: SponsorSegment?

    /// Set when playback should move into Picture in Picture; PopupHost starts it and clears it.
    @Published var popupRequested = false
    /// Set to ask PopupHost to end the popup, so that only one player shows the video.
    @Published var popupCloseRequested = false
    /// Playing in the popup now. The video page shows a placeholder instead of a second copy.
    @Published private(set) var isInPopup = false

    func popupDidChange(_ active: Bool) {
        isInPopup = active
        isInPictureInPicture = active
    }

    /// NewPipe moves a video back from the popup when the main player opens; so does this.
    func closePopup() {
        if isInPopup { popupCloseRequested = true }
    }

    /// The download being played; nil while streaming.
    @Published private(set) var playingRecord: DownloadRecord?
    var isPlayingDownload: Bool { playingRecord != nil }

    /// The entries after the current one are in random order.
    @Published private(set) var isShuffled = false
    /// The entries' own order, to come back to.
    private var order: [UUID] = []

    let player = AVPlayer()
    var isInPictureInPicture = false {
        didSet { NSLog("[player] picture in picture: %d", isInPictureInPicture ? 1 : 0) }
    }

    private let store: AppStore
    private var sources: [PlaybackSource] = []
    private var sourceIndex = 0
    private var loadTask: Task<Void, Never>?
    private var itemObservers: [NSKeyValueObservation] = []
    private var endObserver: NSObjectProtocol?
    private var timeObserver: Any?
    private var rateObserver: NSKeyValueObservation?
    private var lastSavedPosition: Double = 0
    /// The real length when known: from a fragmented file's index, else the service's figure.
    /// AVFoundation can report YouTube's fragmented files at double their length.
    private var knownLength: Double?
    private var artwork: MPMediaItemArtwork?
    private var handledSegments = Set<String>()
    private var segmentTask: Task<Void, Never>?
    private var recentSkipTask: Task<Void, Never>?
    let keeper = QueueKeeper()
    /// What a voice search looks for, while it does. See VoiceSearch.
    @Published var searching: String?
    var searchTask: Task<Void, Never>?
    /// Asked through Siri, whose end must start the sound even if nothing played before.
    var startedByVoice = false
    let searchSound = SearchSound()
    private var interruptionObserver: NSObjectProtocol?
    /// The mode asked for; an entry of which only the sound is saved plays as audio in any mode.
    private var wantsAudioOnly = false
    /// Keeps the app awake between two videos with the screen locked, when nothing sounds yet.
    private var loadingGrant = UIBackgroundTaskIdentifier.invalid

    var current: QueueEntry? { queue.indices.contains(index) ? queue[index] : nil }
    var hasNext: Bool { nextIndex != nil }
    var hasPrevious: Bool { previousIndex != nil }
    private var nextIndex: Int? { PlaybackQueue.next(after: index, count: queue.count, where: canPlay) }
    private var previousIndex: Int? { PlaybackQueue.previous(before: index, where: canPlay) }

    /// False for a video that is not saved here while there is no network.
    func canPlay(_ item: InfoItem) -> Bool {
        NetworkStatus.shared.isOnline || store.offline.record(for: item) != nil
    }

    /// With no network, only what is saved here.
    private func canPlay(_ index: Int) -> Bool {
        NetworkStatus.shared.isOnline || record(for: queue[index]) != nil
    }

    private func record(for entry: QueueEntry) -> DownloadRecord? {
        guard !entry.isStreamed || !NetworkStatus.shared.isOnline else { return nil }
        if let record = entry.record, store.offline.has(record) { return record }
        guard let record = store.offline.record(for: entry.item,
                                                prefer: wantsAudioOnly ? .audio : .video) else {
            return nil
        }
        let isEnough = wantsAudioOnly || !record.isAudio || entry.isFromList
            || !NetworkStatus.shared.isOnline
        return isEnough ? record : nil
    }

    init(store: AppStore) {
        self.store = store
        isAudioOnly = store.library.settings.audioOnly
        wantsAudioOnly = isAudioOnly
        player.allowsExternalPlayback = true
        configureAudioSession()
        configureRemoteCommands()
        keeper.watch(self)
        interruptionObserver = observeInterruptions()
        rateObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let playing = player.timeControlStatus != .paused
            Task { @MainActor in
                guard let self, self.isPlaying != playing else { return }
                self.isPlaying = playing
                if !playing { self.savePosition() }
                self.updateNowPlaying()
            }
        }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
    }

    // MARK: Queue

    func play(_ item: InfoItem, mode: PlayMode = .normal) {
        play([QueueEntry(item: item)], mode: mode)
    }

    /// Plays a list from `start`, or shuffled from a random video. What is saved on this device
    /// plays from there, even online; with no network, the rest is skipped.
    func playPlaylist(_ items: [InfoItem], startingAt start: Int = 0, shuffled: Bool = false,
                      mode: PlayMode = .normal) {
        let first = items.indices.contains(start) ? items[start] : nil
        let entries = items.filter { $0.type == .stream }.map { QueueEntry(item: $0, isFromList: true) }
        play(entries, startingAt: entries.firstIndex { $0.item == first } ?? 0, shuffled: shuffled,
             mode: mode)
    }

    /// Plays downloads one after the other, each from the file it names.
    func playDownloads(_ records: [DownloadRecord], startingAt start: Int = 0, shuffled: Bool = false) {
        play(records.map { QueueEntry(item: $0.item, record: $0, isFromList: true) },
             startingAt: start, shuffled: shuffled)
    }

    private func play(_ entries: [QueueEntry], startingAt start: Int = 0, shuffled: Bool = false,
                      mode: PlayMode = .normal) {
        guard !entries.isEmpty else { return }
        cancelSearch()
        switch mode {
        case .normal: wantsAudioOnly = store.library.settings.audioOnly
        case .background: wantsAudioOnly = true
        case .popup: wantsAudioOnly = false
        }
        savePosition()
        order = entries.map(\.id)
        isShuffled = shuffled
        queue = shuffled ? entries.shuffled() : entries
        index = shuffled ? 0 : min(max(start, 0), entries.count - 1)
        loadCurrent(isChosen: entries.count == 1)
        popupRequested = mode == .popup
    }

    /// Shuffles what comes after the current entry, or puts the queue back in its own order.
    func setShuffled(_ shuffled: Bool) {
        guard shuffled != isShuffled, let current else { return }
        isShuffled = shuffled
        if shuffled {
            queue = PlaybackQueue.shuffled(queue, keeping: index)
        } else {
            let places = Dictionary(order.enumerated().map { ($1, $0) }) { first, _ in first }
            queue.sort { places[$0.id] ?? .max < places[$1.id] ?? .max }
        }
        index = queue.firstIndex(of: current) ?? 0
    }

    func enqueue(_ item: InfoItem) {
        if queue.isEmpty {
            play(item)
        } else {
            let entry = QueueEntry(item: item, isFromList: true)
            queue.append(entry)
            order.append(entry.id)
        }
    }

    func enqueueNext(_ item: InfoItem) {
        guard let current else { return play(item) }
        let entry = QueueEntry(item: item, isFromList: true)
        queue.insert(entry, at: index + 1)
        order.insert(entry.id, at: (order.firstIndex(of: current.id) ?? order.count - 1) + 1)
    }

    func removeFromQueue(at offsets: IndexSet) {
        let removingCurrent = offsets.contains(index)
        let before = offsets.filter { $0 < index }.count
        for offset in offsets.reversed() { queue.remove(at: offset) }
        index -= before
        if removingCurrent {
            if queue.isEmpty {
                stop()
            } else {
                index = min(index, queue.count - 1)
                loadCurrent()
            }
        }
    }

    func jump(to entry: QueueEntry) {
        guard let target = queue.firstIndex(of: entry) else { return }
        savePosition()
        index = target
        loadCurrent(isChosen: true)
    }

    func next() {
        guard let nextIndex else { return }
        savePosition()
        index = nextIndex
        loadCurrent()
    }

    func previous() {
        if position <= 5, let previousIndex {
            savePosition()
            index = previousIndex
            loadCurrent()
        } else {
            seek(to: 0)
        }
    }

    /// Loads the current entry again after a failure.
    func reload() {
        loadCurrent(isChosen: true)
    }

    func stop() {
        cancelSearch()
        searchSound.stop()
        savePosition()
        loadTask?.cancel()
        player.replaceCurrentItem(with: nil)
        clearItemObservers()
        queue = []
        order = []
        isShuffled = false
        index = 0
        details = nil
        playingRecord = nil
        endLoadingGrant()
        state = .idle
        position = 0
        duration = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        artwork = nil
        clearSegments()
    }

    // MARK: Loading

    /// Same stream as the one the user is looking at? Then the page must not restart it.
    func isCurrent(url: String) -> Bool {
        current?.item.url == url
    }

    func setAudioOnly(_ audioOnly: Bool) {
        wantsAudioOnly = audioOnly
        guard audioOnly != isAudioOnly else { return }
        if let playingRecord {
            if audioOnly || !playingRecord.isAudio {
                isAudioOnly = audioOnly
            } else if NetworkStatus.shared.isOnline {
                // The saved file has no picture: stream it from here.
                savePosition()
                queue[index].isStreamed = true
                loadCurrent(isChosen: true, resumeAt: position)
            }
            return
        }
        isAudioOnly = audioOnly
        guard let details else { return }
        let resume = position
        sources = PlaybackPlanner.sources(for: details, preferences: preferences())
        sourceIndex = 0
        startSource(resumeAt: resume)
    }

    func setMaxHeight(_ height: Int) {
        var settings = store.library.settings
        settings.maxHeight = height
        store.library.settings = settings
        guard let details, !isPlayingDownload else { return }
        applyQualityLimit()
        // An HLS item changes quality live; file sources need another URL.
        if case .hls = currentSource { return }
        let resume = position
        sources = PlaybackPlanner.sources(for: details, preferences: preferences())
        sourceIndex = 0
        startSource(resumeAt: resume)
    }

    private var currentSource: PlaybackSource? {
        sources.indices.contains(sourceIndex) ? sources[sourceIndex] : nil
    }

    private func preferences() -> PlaybackPreferences {
        PlaybackPreferences(audioOnly: isAudioOnly, maxHeight: store.library.settings.maxHeight)
    }

    /// `isChosen`: the user picked this very video, so a failure shows instead of moving on.
    private func loadCurrent(isChosen: Bool = false, resumeAt: Double? = nil) {
        guard let entry = current else { return }
        let record = record(for: entry)
        if record == nil, !NetworkStatus.shared.isOnline, !isChosen, let nextIndex {
            index = nextIndex
            return loadCurrent()
        }
        beginLoadingGrant()
        playingRecord = record
        isAudioOnly = wantsAudioOnly || record?.isAudio == true
        loadTask?.cancel()
        player.replaceCurrentItem(with: nil)
        clearItemObservers()
        details = nil
        isVertical = entry.item.isShort == true || entry.item.url.contains("/shorts/")
        state = .loading
        sourceLabel = ""
        position = 0
        duration = Double(entry.item.duration ?? 0)
        artwork = nil
        clearSegments()
        activateAudioSession()
        updateNowPlaying()

        if let record {
            sources = [.file(AppStore.file(of: record), label: "Downloaded")]
            sourceIndex = 0
            recordWatch(entry.item)
            startSource(resumeAt: resumeAt ?? resumePosition(for: entry.item))
            loadArtwork(from: store.localArtwork(for: entry.item)
                ?? entry.item.thumbnails.best(minWidth: 480))
            loadSegments(for: record, entry: entry)
            return
        }
        guard NetworkStatus.shared.isOnline else {
            fail("This video is not downloaded, and there is no network.")
            return
        }

        loadTask = Task { [weak self] in
            do {
                let details = try await Extractor.stream(serviceId: entry.item.serviceId,
                                                         url: entry.item.url)
                guard let self, !Task.isCancelled, self.current?.id == entry.id else { return }
                self.details = details
                if let isVertical = details.isVertical { self.isVertical = isVertical }
                self.sources = PlaybackPlanner.sources(for: details, preferences: self.preferences())
                self.sourceIndex = 0
                self.loadArtwork(from: details.thumbnails.best(minWidth: 480))
                guard !self.sources.isEmpty else {
                    self.advance(orFail: "No stream that iOS can play was found.", isChosen: isChosen)
                    return
                }
                self.recordWatch(details.asItem)
                self.loadSegments(for: details, entry: entry)
                let start = details.startPosition.map(Double.init).flatMap { $0 > 0 ? $0 : nil }
                self.startSource(resumeAt: resumeAt ?? start
                    ?? self.resumePosition(for: details.asItem))
            } catch {
                guard let self, !Task.isCancelled, self.current?.id == entry.id else { return }
                let cause = DownloadRecovery.Cause(kind: (error as? ExtractorFailure)?.kind ?? "")
                self.advance(orFail: error.localizedDescription, isChosen: isChosen,
                             onlySaved: cause != .video)
            }
        }
    }

    private func fail(_ message: String) {
        state = .failed(message)
        endLoadingGrant()
    }

    /// In a list, a video that cannot play gives way to the next one, so that listening goes on.
    /// `onlySaved`: the service is out of reach, so only a download can follow.
    private func advance(orFail message: String, isChosen: Bool, onlySaved: Bool = false) {
        let following = PlaybackQueue.next(after: index, count: queue.count) {
            onlySaved ? record(for: queue[$0]) != nil : canPlay($0)
        }
        guard !isChosen, let following else { return fail(message) }
        NSLog("[player] skipping an entry: %@", message)
        index = following
        loadCurrent()
    }

    func beginLoadingGrant() {
        guard loadingGrant == .invalid else { return }
        loadingGrant = UIApplication.shared.beginBackgroundTask(withName: "Next video") { [weak self] in
            MainActor.assumeIsolated { self?.endLoadingGrant() }
        }
    }

    func endLoadingGrant() {
        guard loadingGrant != .invalid else { return }
        UIApplication.shared.endBackgroundTask(loadingGrant)
        loadingGrant = .invalid
    }

    private func resumePosition(for item: InfoItem) -> Double {
        guard store.library.settings.resumePlayback, !item.isLive else { return 0 }
        return store.library.resumePosition(url: item.url, duration: Double(item.duration ?? 0)) ?? 0
    }

    private func recordWatch(_ item: InfoItem) {
        guard store.library.settings.recordHistory else { return }
        let existing = store.library.history.first { $0.item.url == item.url }?.position ?? 0
        store.library.recordWatch(item, position: existing)
    }

    private func startSource(resumeAt seconds: Double) {
        guard let source = currentSource else {
            if isPlayingDownload, NetworkStatus.shared.isOnline {
                // The file is damaged: the service still has the video.
                queue[index].isStreamed = true
                loadCurrent(resumeAt: seconds)
            } else {
                advance(orFail: "None of the available streams could be played.",
                        isChosen: queue.count == 1)
            }
            return
        }
        loadTask?.cancel()
        sourceLabel = source.label
        clearItemObservers()
        let expected = current?.id
        let seconds_ = seconds
        let stated = details.map { Double($0.duration) } ?? current?.item.duration.map(Double.init)
        knownLength = (stated ?? 0) > 0 && !(current?.item.isLive ?? false) ? (stated! + 1) : nil
        switch source {
        case .hls(let url):
            guard isAudioOnly else {
                attach(AVPlayerItem(asset: AVURLAsset(url: url)), resumeAt: seconds_)
                break
            }
            loadTask = Task { [weak self] in
                let sound = await MediaMerge.audioPlaylist(of: url)
                guard let self, !Task.isCancelled, self.current?.id == expected else { return }
                self.attach(AVPlayerItem(asset: AVURLAsset(url: sound ?? url)), resumeAt: seconds_)
            }
        case .file(let url, _):
            let duration = details.map { Double($0.duration) }
                ?? current.flatMap { $0.item.duration.map(Double.init) }
            loadTask = Task { [weak self] in
                let indexed = await MediaMerge.indexedLength(of: url)
                if let indexed { self?.knownLength = indexed }
                let asset: AVAsset?
                do {
                    asset = try await MediaMerge.asset(for: url, expected: duration)
                } catch {
                    NSLog("[player] file refused: %@", error.localizedDescription)
                    asset = nil
                }
                guard let self, !Task.isCancelled, self.current?.id == expected else { return }
                if let asset {
                    self.attach(AVPlayerItem(asset: asset), resumeAt: seconds_)
                } else {
                    self.tryNextSource(resumeAt: seconds_)
                }
            }
        case .merged(let video, let audio, _):
            let duration = details.map { Double($0.duration) }
            loadTask = Task { [weak self] in
                do {
                    let asset = try await MediaMerge.composition(video: video, audio: audio,
                                                                 expected: duration)
                    guard let self, !Task.isCancelled, self.current?.id == expected else { return }
                    self.attach(AVPlayerItem(asset: asset), resumeAt: seconds_)
                } catch {
                    guard let self, !Task.isCancelled, self.current?.id == expected else { return }
                    NSLog("[player] merge failed: %@", error.localizedDescription)
                    self.tryNextSource(resumeAt: seconds_)
                }
            }
        }
    }

    private func attach(_ item: AVPlayerItem, resumeAt seconds: Double) {
        applyQualityLimit(to: item)
        itemObservers.append(item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status
            let error = item.error?.localizedDescription
            Task { @MainActor in
                guard let self, self.player.currentItem === item else { return }
                switch status {
                case .readyToPlay:
                    self.state = .ready
                    self.endLoadingGrant()
                    NSLog("[player] ready: %@", self.sourceLabel)
                    self.updateDuration(from: item)
                    self.updateNowPlaying()
                case .failed:
                    NSLog("[player] %@ failed: %@", self.sourceLabel, error ?? "unknown")
                    self.tryNextSource(resumeAt: self.position > 0 ? self.position : seconds)
                default:
                    break
                }
            }
        })
        // The size really playing: the only one known for downloads and many HLS streams.
        itemObservers.append(item.observe(\.presentationSize, options: [.new]) { [weak self] item, _ in
            let size = item.presentationSize
            Task { @MainActor in
                guard let self, self.player.currentItem === item, size.width > 0, size.height > 0,
                      self.isVertical != (size.height > size.width) else { return }
                self.isVertical = size.height > size.width
                self.applyQualityLimit()
            }
        })
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.finishedCurrent() }
        }
        player.replaceCurrentItem(with: item)
        if seconds > 0 {
            item.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                      completionHandler: nil)
        }
        player.play()
    }

    private func tryNextSource(resumeAt seconds: Double) {
        sourceIndex += 1
        startSource(resumeAt: seconds)
    }

    private func applyQualityLimit(to item: AVPlayerItem? = nil) {
        guard let item = item ?? player.currentItem else { return }
        if isAudioOnly {
            // When the adaptive stream has no sound apart: the smallest picture, which nobody sees.
            item.preferredMaximumResolution = CGSize(width: 1, height: 1)
            return
        }
        // "1080p" names the short side: 1920x1080 lying down, 1080x1920 upright.
        let short = CGFloat(store.library.settings.maxHeight)
        let long = short * 16 / 9
        item.preferredMaximumResolution = isVertical ? CGSize(width: short, height: long)
                                                     : CGSize(width: long, height: short)
    }

    private func clearItemObservers() {
        itemObservers.removeAll()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
    }

    private func finishedCurrent() {
        if let url = current?.item.url {
            store.library.updatePosition(url: url, position: 0)
        }
        if let nextIndex {
            index = nextIndex
            loadCurrent()
        } else if store.library.settings.autoplayRelated,
                  let next = details?.relatedItems.first(where: { $0.type == .stream }) {
            enqueue(next)
            index = queue.count - 1
            loadCurrent()
        }
    }

    // MARK: Transport

    /// From the car, the lock screen or headphones too: with nothing loaded, the last queue.
    func resumePlaying() {
        guard searching == nil else { return searchSound.start() }
        guard current != nil else { return resumeSavedQueue() }
        // A tunnel, perhaps: what failed is worth another try.
        if case .failed = state { return loadCurrent() }
        activateAudioSession()
        player.play()
    }

    func togglePlayPause() {
        if searching != nil { return cancelSearch() }
        if player.timeControlStatus == .paused {
            resumePlaying()
        } else {
            player.pause()
            savePosition()
        }
    }

    func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: max(seconds, 0), preferredTimescale: 600))
        position = max(seconds, 0)
        updateNowPlaying()
    }

    func skip(by seconds: Double) {
        seek(to: position + seconds)
    }

    private func tick(_ time: CMTime) {
        guard time.isNumeric else { return }
        position = time.seconds
        applySkips()
        if let item = player.currentItem { updateDuration(from: item) }
        // Each save redraws library views and rewrites the library file; pausing, stopping,
        // changing video and leaving the app also save.
        if abs(position - lastSavedPosition) >= 30 { savePosition() }
    }

    private func updateDuration(from item: AVPlayerItem) {
        let length = item.duration
        guard length.isNumeric, length.seconds > 0 else { return }
        let before = duration
        defer {
            // The lock screen keeps the length it was given, so pass on any change.
            if abs(duration - before) > 0.5 { updateNowPlaying() }
        }
        if let known = knownLength, known > 0, length.seconds > known * 1.5 {
            // Doubled: show the real length and end the item there, so the queue moves on.
            if item.forwardPlaybackEndTime != CMTime(seconds: known, preferredTimescale: 600) {
                item.forwardPlaybackEndTime = CMTime(seconds: known, preferredTimescale: 600)
                NSLog("[player] item reports %.1fs; using %.1fs", length.seconds, known)
            }
            duration = known
        } else {
            duration = length.seconds
        }
    }

    func savePosition() {
        guard let item = current?.item, !item.isLive, store.library.settings.recordHistory,
              position > 0 else { return }
        lastSavedPosition = position
        store.library.updatePosition(url: item.url, position: position)
    }

    // MARK: SponsorBlock

    private func clearSegments() {
        segmentTask?.cancel()
        recentSkipTask?.cancel()
        segments = []
        handledSegments = []
        offeredSkip = nil
        recentSkip = nil
    }

    private func loadSegments(for details: StreamDetails, entry: QueueEntry) {
        let settings = store.library.settings
        guard settings.sponsorBlockEnabled, details.serviceId == 0, !details.isLive,
              let videoID = details.id,
              !settings.sponsorBlock.whitelist.contains(details.uploaderName ?? "") else { return }
        segmentTask = Task { [weak self] in
            let found = await CommunityServices.segments(videoID: videoID,
                                                         settings: settings.sponsorBlock)
            guard let self, !Task.isCancelled, self.current?.id == entry.id else { return }
            self.segments = found
        }
    }

    /// A download brings the segments saved with it; the server has newer ones when it answers.
    private func loadSegments(for record: DownloadRecord, entry: QueueEntry) {
        let settings = store.library.settings
        guard settings.sponsorBlockEnabled, record.item.serviceId == 0,
              let videoID = YouTubeChannelAPI.videoID(in: record.item.url),
              !settings.sponsorBlock.whitelist.contains(record.item.uploaderName ?? "") else { return }
        segments = record.segments ?? []
        guard NetworkStatus.shared.isOnline else { return }
        segmentTask = Task { [weak self] in
            let found = await CommunityServices.segments(videoID: videoID,
                                                         settings: settings.sponsorBlock)
            guard let self, !found.isEmpty, !Task.isCancelled, self.current?.id == entry.id else { return }
            self.segments = found
        }
    }

    /// False in Picture in Picture and in the background, where the skip button is out of reach.
    private var canShowSkipButton: Bool {
        !isInPictureInPicture && UIApplication.shared.applicationState == .active
    }

    private func applySkips() {
        #if DEBUG
        injectTestSegments()
        #endif
        guard !segments.isEmpty else { return }
        switch SkipPlanner.decide(position: position, segments: segments,
                                  settings: store.library.settings.sponsorBlock,
                                  handled: handledSegments, canShowButton: canShowSkipButton) {
        case .skip(let segment):
            handledSegments.insert(segment.uuid)
            offeredSkip = nil
            NSLog("[player] skipping %@ %.1f to %.1f, at %.1f, app state %d, pip %d",
                  segment.category.rawValue, segment.start, segment.end, position,
                  UIApplication.shared.applicationState.rawValue, isInPictureInPicture ? 1 : 0)
            seek(to: segment.end)
            recentSkip = segment
            recentSkipTask?.cancel()
            recentSkipTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if !Task.isCancelled { self?.recentSkip = nil }
            }
        case .offer(let segment):
            if offeredSkip != segment { offeredSkip = segment }
        case .none:
            if offeredSkip != nil { offeredSkip = nil }
        }
    }

    #if DEBUG
    /// CI cannot play YouTube, so `-testSkipAfter <seconds>` adds segments to any stream.
    private func injectTestSegments() {
        let delay = UserDefaults.standard.double(forKey: "testSkipAfter")
        guard delay > 0, segments.isEmpty, handledSegments.isEmpty, position > 0 else { return }
        segments = [
            SponsorSegment(uuid: "test-sponsor", category: .sponsor,
                           start: position + delay, end: position + delay + 10),
            SponsorSegment(uuid: "test-ask", category: .selfpromo,
                           start: position + delay + 20, end: position + delay + 30),
        ]
        NSLog("[player] test segments added at %.1f", position)
    }
    #endif

    func acceptOfferedSkip() {
        guard let segment = offeredSkip else { return }
        handledSegments.insert(segment.uuid)
        offeredSkip = nil
        seek(to: segment.end)
    }

    func undoRecentSkip() {
        guard let segment = recentSkip else { return }
        recentSkipTask?.cancel()
        recentSkip = nil
        seek(to: segment.start)
    }

    /// Whether a channel's segments apply. Takes effect at once for the video playing now.
    func setWhitelisted(_ whitelisted: Bool, uploader: String) {
        store.library.settings.sponsorBlock.whitelist.removeAll { $0 == uploader }
        if whitelisted {
            store.library.settings.sponsorBlock.whitelist.append(uploader)
            clearSegments()
        } else if let details, let entry = current, details.uploaderName == uploader {
            loadSegments(for: details, entry: entry)
        }
    }

    // MARK: System integration

    private func configureAudioSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    func activateAudioSession() {
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        func handle(_ command: MPRemoteCommand, _ action: @escaping @MainActor () -> Void) {
            command.addTarget { _ in
                Task { @MainActor in action() }
                return .success
            }
        }
        handle(center.playCommand) { [weak self] in self?.resumePlaying() }
        handle(center.pauseCommand) { [weak self] in
            self?.cancelSearch()
            self?.player.pause()
        }
        handle(center.togglePlayPauseCommand) { [weak self] in self?.togglePlayPause() }
        handle(center.nextTrackCommand) { [weak self] in self?.next() }
        handle(center.previousTrackCommand) { [weak self] in self?.previous() }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let target = event.positionTime
            Task { @MainActor in self?.seek(to: target) }
            return .success
        }
    }

    func updateNowPlaying() {
        if let searching { return showSearching(searching) }
        guard let entry = current else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: details?.name ?? entry.item.name,
            MPMediaItemPropertyArtist: details?.uploaderName ?? entry.item.uploaderName ?? "",
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: Double(player.rate),
            MPNowPlayingInfoPropertyIsLiveStream: entry.item.isLive || details?.isLive == true,
        ]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func loadArtwork(from url: URL?) {
        guard let url else { return }
        let entryId = current?.id
        Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data),
                  let self, self.current?.id == entryId else { return }
            self.artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.updateNowPlaying()
        }
    }
}
