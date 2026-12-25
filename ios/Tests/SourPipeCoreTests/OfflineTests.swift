import Foundation
import XCTest
@testable import SourPipeCore

final class OfflineTests: XCTestCase {
    private func item(_ id: String, live: Bool = false) -> InfoItem {
        var item = InfoItem(type: .stream, serviceId: 0,
                            url: "https://www.youtube.com/watch?v=" + id, name: id)
        if live { item.streamType = "LIVE_STREAM" }
        return item
    }

    private func record(_ item: InfoItem, audio: Bool, file: String? = nil, label: String = "x",
                        at seconds: Double = 0) -> DownloadRecord {
        DownloadRecord(item: item, label: label, fileName: file ?? "Downloads/\(item.name)-\(audio)",
                       isAudio: audio, createdAt: Date(timeIntervalSince1970: seconds))
    }

    private let a = "aaaaaaaaaaa", b = "bbbbbbbbbbb", c = "ccccccccccc", d = "ddddddddddd"

    private func index(_ records: [DownloadRecord]) -> OfflineIndex {
        OfflineIndex(records: records,
                     files: Dictionary(records.map { ($0.fileName, 100) }) { first, _ in first })
    }

    func testOneKeyForAllAddressesOfAVideo() {
        let key = VideoKey.of(item(a))
        for url in ["https://youtu.be/\(a)?si=x", "https://m.youtube.com/watch?list=PL1&v=\(a)",
                    "https://www.youtube.com/shorts/\(a)", "https://www.youtube.com/live/\(a)?t=3"] {
            XCTAssertEqual(VideoKey.of(serviceId: 0, url: url), key, url)
        }
        XCTAssertNotEqual(VideoKey.of(serviceId: 0, url: "https://youtu.be/\(b)"), key)
        XCTAssertEqual(VideoKey.of(serviceId: 1, url: "https://soundcloud.com/x/y"),
                       "1:https://soundcloud.com/x/y")
    }

    func testIndexIgnoresRecordsWithoutAFile() {
        let kept = record(item(a), audio: true), gone = record(item(b), audio: true)
        let index = OfflineIndex(records: [kept, gone], files: [kept.fileName: 5])
        XCTAssertEqual(index.record(for: item(a)), kept)
        XCTAssertNil(index.record(for: item(b)))
        XCTAssertFalse(index.has(gone))
    }

    func testIndexPrefersTheKindThenTheNewest() {
        let sound = record(item(a), audio: true)
        let old = record(item(a), audio: false, file: "Downloads/old", at: 1)
        let new = record(item(a), audio: false, file: "Downloads/new", at: 2)
        let index = index([sound, old, new])
        XCTAssertEqual(index.record(for: item(a), prefer: .audio), sound)
        XCTAssertEqual(index.record(for: item(a), prefer: .video), new)
        XCTAssertEqual(self.index([sound]).record(for: item(a), prefer: .video), sound)
    }

    func testRequestSkipsWhatIsThereQueuedOrLive() {
        var library = LibraryData()
        let offline = index([record(item(a), audio: true), record(item(b), audio: false)])
        let items = [item(a), item(b), item(c), item(c), item(d, live: true)]
        XCTAssertEqual(library.requestDownloads(items, kind: .audio, offline: offline), 1)
        XCTAssertEqual(library.downloadQueue.map(\.item.name), [c])
        XCTAssertEqual(library.requestDownloads(items, kind: .audio, offline: offline), 0)
        // A sound file does not give the picture, nor does a queued one.
        XCTAssertEqual(library.requestDownloads(items, kind: .video, offline: offline), 2)
        XCTAssertEqual(library.downloadQueue.map(\.kind), [.audio, .video, .video])
    }

    func testChosenFormatIsSavedBesideAnother() {
        var library = LibraryData()
        let offline = index([record(item(a), audio: false, label: "720p")])
        XCTAssertEqual(library.requestDownloads([item(a)], kind: .video, label: "1080p",
                                                offline: offline), 1)
        XCTAssertEqual(library.requestDownloads([item(a)], kind: .video, label: "720p",
                                                offline: offline), 0)
    }

    func testFailedRequestStartsOverAndDoesNotBlockTheOthers() {
        var library = LibraryData()
        library.requestDownloads([item(a), item(b)], kind: .audio, offline: OfflineIndex())
        let first = library.downloadQueue[0].id
        library.failDownload(first, error: "private")
        XCTAssertEqual(library.nextDownload(excluding: [])?.item.name, b)
        XCTAssertNil(library.nextDownload(excluding: [library.downloadQueue[1].id]))
        let summary = library.offlineSummary(of: [item(a), item(b)], offline: OfflineIndex())
        XCTAssertEqual([summary.total, summary.saved, summary.waiting, summary.failed], [2, 0, 1, 1])
        XCTAssertEqual(library.requestDownloads([item(a)], kind: .audio, offline: OfflineIndex()), 0)
        XCTAssertEqual(library.nextDownload(excluding: [])?.id, first)
    }

    func testFinishingReplacesARecordWhoseFileIsGone() {
        var library = LibraryData()
        let gone = record(item(a), audio: true, file: "Downloads/gone")
        let video = record(item(a), audio: false)
        library.downloads = [gone, video]
        let offline = OfflineIndex(records: library.downloads, files: [video.fileName: 9])
        library.requestDownloads([item(b)], kind: .audio, offline: offline)
        let new = record(item(a), audio: true, file: "Downloads/new")
        library.finishDownload(library.downloadQueue[0].id, record: new, offline: offline)
        XCTAssertEqual(library.downloads, [new, video])
        XCTAssertTrue(library.downloadQueue.isEmpty)
    }

    func testSummaryCountsAVideoOnceAndAllItsBytes() {
        let library = LibraryData()
        let offline = index([record(item(a), audio: true), record(item(a), audio: false)])
        let summary = library.offlineSummary(of: [item(a)], offline: offline)
        XCTAssertTrue(summary.isComplete)
        XCTAssertEqual(summary.saved, 1)
        XCTAssertEqual(summary.bytes, 200)
        XCTAssertFalse(library.offlineSummary(of: [], offline: offline).isComplete)
    }

    func testKeepingAPlaylistTwiceAddsOnlyWhatIsNew() {
        var library = LibraryData()
        let source = PlaylistSource(serviceId: 0, url: "https://www.youtube.com/playlist?list=PL1")
        let id = library.keepPlaylist(name: "Mix", source: source, items: [item(a), item(b), item(b)])
        library.playlists[0].name = "Car"
        library.playlists[0].items.append(item(d))
        XCTAssertEqual(library.keepPlaylist(name: "Mix", source: source, items: [item(c), item(a)]), id)
        XCTAssertEqual(library.playlists.count, 1)
        XCTAssertEqual(library.playlists[0].name, "Car")
        XCTAssertEqual(library.playlists[0].items.map(\.name), [a, b, d, c])
    }

    /// A library.json written before downloads had a queue, as on the phones that have the app.
    func testOlderLibraryLoadsWhole() throws {
        let old = """
        {"settings":{},"subscriptions":[{"serviceId":0,"url":"https://x/c","name":"C"}],
         "history":[{"item":{"type":"stream","serviceId":0,"url":"https://x/v","name":"V","thumbnails":[]},
                     "watchedAt":0,"position":12}],
         "playlists":[{"id":"5B2C8F0E-0D52-4C55-9A53-2F1C1B7E9A11","name":"Mine",
                       "items":[{"type":"stream","serviceId":0,"url":"https://x/v","name":"V","thumbnails":[]}]}],
         "downloads":[{"id":"5B2C8F0E-0D52-4C55-9A53-2F1C1B7E9A12","label":"Audio 128 kbps m4a",
                       "item":{"type":"stream","serviceId":0,"url":"https://x/v","name":"V","thumbnails":[]},
                       "fileName":"Downloads/V.m4a","isAudio":true,"createdAt":0}],
         "searches":["s"],"savedPlaylists":[],"feedGroups":[]}
        """
        let library = try JSONDecoder().decode(LibraryData.self, from: Data(old.utf8))
        XCTAssertEqual(library.subscriptions.count, 1)
        XCTAssertEqual(library.history.first?.position, 12)
        XCTAssertEqual(library.playlists.first?.items.count, 1)
        XCTAssertNil(library.playlists.first?.keepsOffline)
        XCTAssertEqual(library.downloads.first?.fileName, "Downloads/V.m4a")
        XCTAssertTrue(library.downloadQueue.isEmpty)
        let again = try JSONDecoder().decode(LibraryData.self, from: JSONEncoder().encode(library))
        XCTAssertEqual(again, library)
    }

    func testUnknownOfflineSettingsDoNotCostTheLibrary() throws {
        let later = """
        {"subscriptions":[{"serviceId":0,"url":"https://x/c","name":"C"}],
         "playlists":[{"id":"5B2C8F0E-0D52-4C55-9A53-2F1C1B7E9A11","name":"Mine","items":[],
                       "keepsOffline":"hologram","source":7}],
         "downloadQueue":[{"kind":"hologram"}]}
        """
        let library = try JSONDecoder().decode(LibraryData.self, from: Data(later.utf8))
        XCTAssertEqual(library.subscriptions.count, 1)
        XCTAssertEqual(library.playlists.map(\.name), ["Mine"])
        XCTAssertTrue(library.downloadQueue.isEmpty)
    }

    func testQueueAndPlaylistSettingsAreSaved() throws {
        var library = LibraryData()
        library.keepPlaylist(name: "Mix", source: PlaylistSource(serviceId: 0, url: "u"), items: [item(a)])
        library.playlists[0].keepsOffline = .audio
        library.requestDownloads([item(a)], kind: .video, label: "1080p", offline: OfflineIndex())
        let again = try JSONDecoder().decode(LibraryData.self, from: JSONEncoder().encode(library))
        XCTAssertEqual(again, library)
    }

    func testRecovery() {
        XCTAssertEqual(DownloadRecovery.after(.network, attempts: 1, isOnline: false), .waitForNetwork)
        XCTAssertEqual(DownloadRecovery.after(.network, attempts: 1, isOnline: true), .retry(after: 5))
        XCTAssertEqual(DownloadRecovery.after(.network, attempts: 4, isOnline: true), .fail)
        XCTAssertEqual(DownloadRecovery.after(.refused, attempts: 1, isOnline: true), .retry(after: 1))
        XCTAssertEqual(DownloadRecovery.after(.init(kind: "botCheck"), attempts: 1, isOnline: true),
                       .pause)
        XCTAssertEqual(DownloadRecovery.after(.init(kind: "private"), attempts: 1, isOnline: true),
                       .fail)
    }

    func testPlaybackSkipsWhatCannotPlay() {
        let canPlay = [true, false, false, true, false]
        XCTAssertEqual(PlaybackQueue.next(after: 0, count: 5) { canPlay[$0] }, 3)
        XCTAssertNil(PlaybackQueue.next(after: 3, count: 5) { canPlay[$0] })
        XCTAssertNil(PlaybackQueue.next(after: 4, count: 5) { _ in true })
        XCTAssertEqual(PlaybackQueue.previous(before: 3) { canPlay[$0] }, 0)
        XCTAssertNil(PlaybackQueue.previous(before: 0) { _ in true })
        let shuffled = PlaybackQueue.shuffled(Array(0..<20), keeping: 7)
        XCTAssertEqual(shuffled.first, 7)
        XCTAssertEqual(shuffled.sorted(), Array(0..<20))
    }

    func testUsualFormats() {
        func video(_ resolution: String, only: Bool) -> VideoStreamInfo {
            VideoStreamInfo(url: "https://x/\(resolution)\(only)", delivery: "PROGRESSIVE_HTTP",
                            format: "MPEG-4", resolution: resolution, videoOnly: only,
                            height: Int(resolution.prefix { $0.isNumber }), codec: "avc1")
        }
        func audio(_ rate: Int, _ format: String) -> AudioStreamInfo {
            AudioStreamInfo(url: "https://x/\(rate)", delivery: "PROGRESSIVE_HTTP", format: format,
                            averageBitrate: rate, codec: format == "m4a" ? "mp4a" : "opus")
        }
        var stream = StreamDetails(
            serviceId: 0, url: "https://x/v", name: "n", thumbnails: [], uploaderAvatars: [],
            duration: 10, videoStreams: [video("360p", only: false)],
            videoOnlyStreams: ["2160p", "1080p", "720p60", "480p"].map { video($0, only: true) },
            audioStreams: [audio(160, "webm"), audio(128, "m4a"), audio(48, "m4a")],
            subtitles: [], relatedItems: [], segments: [])
        func label(_ kind: DownloadKind, _ chosen: String? = nil, limit: Int = 0) -> String? {
            PlaybackPlanner.downloadSource(for: stream, kind: kind, label: chosen, maxHeight: limit)?.label
        }
        XCTAssertEqual(label(.audio), "Audio 128 kbps m4a")
        XCTAssertEqual(label(.video), "720p60")
        XCTAssertEqual(label(.video, limit: 480), "480p")
        XCTAssertEqual(label(.video, "1080p"), "1080p")
        XCTAssertEqual(label(.video, "gone"), "720p60")
        stream.audioStreams = []
        XCTAssertNil(label(.audio))
    }
}
