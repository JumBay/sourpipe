import XCTest
@testable import SourPipeCore

final class CarScreensTests: XCTestCase {
    private func item(_ name: String, minutes: Int64 = 10) -> InfoItem {
        var item = InfoItem(type: .stream, serviceId: 0, url: "https://x/" + name, name: name)
        item.duration = minutes * 60
        item.uploaderName = "Channel"
        return item
    }

    private func screens(_ library: LibraryData, saved: [InfoItem] = [], online: Bool = true,
                         playing: InfoItem? = nil) -> CarScreens {
        var library = library
        var files: [String: Int64] = [:]
        for item in saved {
            library.downloads.append(DownloadRecord(item: item, label: "Audio",
                                                    fileName: item.name, isAudio: true))
            files[item.name] = 1
        }
        let offline = OfflineIndex(records: library.downloads, files: files)
        return CarScreens(library: library, offline: offline, isOnline: online,
                          playingURL: playing?.url)
    }

    private func rows(_ screen: CarScreen) -> [CarRow] { screen.sections.flatMap(\.rows) }

    func testPlaylistsSayWhatPlaysWithoutANetwork() {
        let a = item("a"), b = item("b"), c = item("c")
        var library = LibraryData()
        library.playlists = [LocalPlaylist(name: "All", items: [a, b]),
                             LocalPlaylist(name: "Some", items: [a, c]),
                             LocalPlaylist(name: "None", items: [c]),
                             LocalPlaylist(name: "Empty")]
        library.savedPlaylists = [InfoItem(type: .playlist, serviceId: 0, url: "p", name: "Mix")]

        let online = rows(screens(library, saved: [a, b]).playlists(resuming: nil))
        XCTAssertEqual(online.map(\.title), ["All", "Some", "None", "Mix"], "an empty one is left out")
        XCTAssertEqual(online.prefix(3).map(\.detail),
                       ["2 videos • Downloaded", "2 videos • 1 downloaded", "1 video"])
        XCTAssertTrue(online.allSatisfy(\.isEnabled))

        let offline = rows(screens(library, saved: [a, b], online: false).playlists(resuming: nil))
        XCTAssertEqual(offline.map(\.isEnabled), [true, true, false, false])
    }

    func testVideosOfAPlaylist() {
        let list = [item("a"), item("b"), item("c")]
        let shown = rows(screens(LibraryData(), saved: [list[0], list[2]], online: false).videos(list))
        XCTAssertEqual(shown.map(\.title), ["Shuffle", "a", "b", "c"])
        XCTAssertEqual(shown[0].detail, "2 videos", "only what can play now")
        XCTAssertEqual(shown.map(\.isEnabled), [true, true, false, true])
        XCTAssertEqual(shown.map(\.isRemote), [false, false, true, false])
        XCTAssertEqual(shown[3].action, .play(list, startingAt: 2))
        XCTAssertEqual(shown[1].detail, "Channel • 10:00")
        // One video has nothing to shuffle.
        XCTAssertEqual(rows(screens(LibraryData()).videos([list[0]])).map(\.title), ["a"])
    }

    func testDownloadsListEachVideoOnceAndOnlyRealFiles() {
        var library = LibraryData()
        library.downloads = [DownloadRecord(item: item("gone"), label: "", fileName: "gone",
                                            isAudio: true)]
        let shown = rows(screens(library, saved: [item("a"), item("a"), item("b")]).downloads())
        XCTAssertEqual(shown.map(\.title), ["Shuffle", "a", "b"])
        XCTAssertTrue(screens(library).downloads().isEmpty)
    }

    func testProgressMovesByTenthsAndNotForThePlayingVideo() {
        let a = item("a")
        var library = LibraryData()
        library.recordWatch(a, position: 151)
        XCTAssertEqual(rows(screens(library).recent()).first?.progress, 0.3)
        let playing = rows(screens(library, playing: a).recent()).first
        XCTAssertEqual(playing?.isPlaying, true)
        XCTAssertNil(playing?.progress)
        library.updatePosition(url: a.url, position: 599)
        XCTAssertNil(rows(screens(library).recent()).first?.progress, "played to the end")
    }

    func testFeed() {
        var library = LibraryData()
        XCTAssertEqual(screens(library).feed([], isLoading: false).emptyTitle, "No subscriptions yet")
        library.subscriptions = [Subscription(serviceId: 0, url: "c", name: "C")]
        XCTAssertTrue(screens(library).feed([], isLoading: true).isLoading)
        let offline = screens(library, online: false).feed([], isLoading: true)
        XCTAssertEqual(offline.emptyTitle, "You're offline")
        XCTAssertFalse(offline.isLoading, "it would spin for ever")

        var short = item("short")
        short.isShort = true
        library.settings.hideShorts = true
        let many = [short] + (0..<50).map { item("v\($0)") }
        let shown = rows(screens(library).feed(many, isLoading: false))
        XCTAssertEqual(shown.count, CarScreens.feedLimit)
        XCTAssertEqual(shown.first?.title, "v0")
    }

    func testResumeRow() throws {
        let a = item("a"), b = item("b")
        let saved = try XCTUnwrap(SavedQueue(items: [a, b], index: 1))
        let library = LibraryData()
        let row = rows(screens(library).playlists(resuming: saved)).first
        XCTAssertEqual(row?.title, "b")
        XCTAssertEqual(row?.action, .resume)
        XCTAssertTrue(screens(library, playing: a).playlists(resuming: saved).isEmpty)
        XCTAssertTrue(screens(library, online: false).playlists(resuming: saved).isEmpty)
        XCTAssertFalse(screens(library, saved: [b], online: false).playlists(resuming: saved).isEmpty)
    }

    func testQueueStartsAtTheVideoPlaying() {
        let a = item("a")
        let shown = rows(screens(LibraryData(), playing: a).queue([a, item("b"), a], index: 1))
        XCTAssertEqual(shown.map(\.title), ["b", "a"])
        XCTAssertEqual(shown.map(\.isPlaying), [true, false])
        XCTAssertEqual(shown.map(\.action), [.jump(queueIndex: 1), .jump(queueIndex: 2)])
    }

    func testLongQueueIsSavedAroundTheVideoPlaying() throws {
        let items = (0..<500).map { item("\($0)") }
        for index in [0, 250, 499] {
            let saved = try XCTUnwrap(SavedQueue(items: items, index: index))
            XCTAssertEqual(saved.items.count, SavedQueue.limit)
            XCTAssertEqual(saved.current, items[index])
        }
        XCTAssertNil(SavedQueue(items: [], index: 0))
    }
}
