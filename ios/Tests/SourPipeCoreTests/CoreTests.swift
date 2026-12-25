import Foundation
#if canImport(AVFoundation)
import AVFoundation
#endif
import XCTest
@testable import SourPipeCore

final class CoreTests: XCTestCase {
    private func stream(hls: String? = nil, video: [VideoStreamInfo] = [],
                        videoOnly: [VideoStreamInfo] = [],
                        audio: [AudioStreamInfo] = []) -> StreamDetails {
        StreamDetails(serviceId: 0, url: "https://x/v", id: "v", name: "n", streamType: "VIDEO_STREAM",
                      thumbnails: [], uploaderName: nil, uploaderUrl: nil, uploaderAvatars: [],
                      uploaderSubscriberCount: nil, uploadDate: nil, textualUploadDate: nil,
                      duration: 10, viewCount: nil, likeCount: nil, ageLimit: nil, description: nil,
                      descriptionType: nil, category: nil, licence: nil, tags: nil, hlsUrl: hls,
                      dashMpdUrl: nil, startPosition: nil, videoStreams: video,
                      videoOnlyStreams: videoOnly, audioStreams: audio, subtitles: [],
                      relatedItems: [], segments: [])
    }

    private func video(_ height: Int, format: String = "MPEG-4", codec: String = "avc1.4D401F",
                       only: Bool = false) -> VideoStreamInfo {
        VideoStreamInfo(url: "https://x/\(format)\(height)", delivery: "PROGRESSIVE_HTTP",
                        format: format, resolution: "\(height)p", videoOnly: only, height: height,
                        codec: codec)
    }

    private func audio(_ rate: Int, format: String = "m4a", codec: String = "mp4a.40.2",
                       type: String? = nil) -> AudioStreamInfo {
        AudioStreamInfo(url: "https://x/a\(rate)\(format)", delivery: "PROGRESSIVE_HTTP",
                        format: format, averageBitrate: rate, codec: codec, trackType: type)
    }

    func testLongAudioComesFromTheAdaptiveStream() {
        let hls = PlaybackSource.hls(URL(string: "https://x/master.m3u8")!)
        var s = stream(hls: "https://x/master.m3u8", video: [video(360)], audio: [audio(128)])
        let audioOnly = PlaybackPreferences(audioOnly: true)
        s.duration = 14 * 60
        XCTAssertEqual(PlaybackPlanner.sources(for: s, preferences: audioOnly).map(\.label),
                       ["Audio 128 kbps m4a", hls.label, "360p"])
        s.duration = 6 * 3600
        XCTAssertEqual(PlaybackPlanner.sources(for: s, preferences: audioOnly).map(\.label),
                       [hls.label, "Audio 128 kbps m4a", "360p"])
        s.hlsUrl = nil
        XCTAssertEqual(PlaybackPlanner.sources(for: s, preferences: audioOnly).first?.label,
                       "Audio 128 kbps m4a")
    }

    func testHlsIsPreferredForVideo() {
        let s = stream(hls: "https://x/master.m3u8", video: [video(360)], audio: [audio(128)])
        let sources = PlaybackPlanner.sources(for: s, preferences: .init())
        XCTAssertEqual(sources.first, .hls(URL(string: "https://x/master.m3u8")!))
        XCTAssertEqual(sources[1].label, "360p")
    }

    func testAudioOnlyPutsBestAacFirstAndNeverOpus() {
        let s = stream(hls: "https://x/m.m3u8", audio: [
            audio(160, format: "WebM Opus", codec: "opus"), audio(48), audio(128),
        ])
        let sources = PlaybackPlanner.sources(for: s, preferences: .init(audioOnly: true))
        XCTAssertEqual(sources.first, .file(URL(string: "https://x/a128m4a")!,
                                            label: "Audio 128 kbps m4a"))
        XCTAssertFalse(sources.contains { $0.label.contains("Opus") })
    }

    func testVideoOnlyIsMergedWithoutUndecodableCodecs() {
        let s = stream(videoOnly: [
            video(2160, format: "WebM", codec: "vp9", only: true),
            video(1440, codec: "av01.0.12M.08", only: true),
            video(1080, only: true), video(720, only: true), video(480, only: true),
        ], audio: [audio(128)])
        let sources = PlaybackPlanner.sources(for: s, preferences: .init())
        XCTAssertEqual(sources.first, .merged(video: URL(string: "https://x/MPEG-41080")!,
                                              audio: URL(string: "https://x/a128m4a")!,
                                              label: "1080p"))
        XCTAssertEqual(sources.filter {
            if case .merged = $0 { return true }
            return false
        }.count, 2)
    }

    func testMaxHeightOrdersWithinLimitFirst() {
        let s = stream(video: [video(1080), video(720), video(360)])
        let labels = PlaybackPlanner.sources(for: s, preferences: .init(maxHeight: 720))
            .map(\.label)
        XCTAssertEqual(labels, ["720p", "360p", "1080p"])
    }

    func testDubbedAudioDoesNotBeatOriginal() {
        let s = stream(audio: [audio(256, type: "DUBBED"), audio(128, type: "ORIGINAL")])
        XCTAssertEqual(PlaybackPlanner.playableAudio(in: s).map(\.averageBitrate), [128])
    }

    func testDownloadOptionsExcludeHls() {
        let s = stream(hls: "https://x/m.m3u8", videoOnly: [video(1080, only: true)],
                       audio: [audio(128)])
        XCTAssertEqual(PlaybackPlanner.downloadOptions(for: s).map(\.label),
                       ["1080p", "Audio 128 kbps m4a"])
    }

    func testBestImage() {
        let images = [RemoteImage(url: "https://x/1", width: 120, height: 90),
                      RemoteImage(url: "https://x/2", width: 480, height: 360),
                      RemoteImage(url: "https://x/3", width: 1280, height: 720)]
        XCTAssertEqual(images.best()?.absoluteString, "https://x/2")
        XCTAssertEqual(images.best(minWidth: 4000)?.absoluteString, "https://x/3")
        XCTAssertNil([RemoteImage]().best())
    }

    func testFormatting() {
        XCTAssertEqual(Format.duration(59), "0:59")
        XCTAssertEqual(Format.duration(3725), "1:02:05")
        XCTAssertEqual(Format.compact(999), "999")
        XCTAssertEqual(Format.compact(1234), "1.2K")
        XCTAssertEqual(Format.compact(1_000_000), "1M")
        XCTAssertEqual(Format.compact(250_400), "250K")
        XCTAssertNil(Format.compact(-1))
        XCTAssertEqual(Format.kioskTitle("trending_movies_and_shows"), "Movies And Shows")
    }

    func testTimestampsShowOnlyTheDate() {
        XCTAssertEqual(Format.date("2026-10-28T19:28:59.546Z"), "2026-10-28")
        XCTAssertEqual(Format.date("3 days ago"), "3 days ago")
    }

    // MARK: Library file compatibility

    func testLibraryFromTheFirstReleaseKeepsItsDataAndGainsDefaults() throws {
        let old = #"""
        {"settings":{"serviceId":3,"language":"de","country":"DE","maxHeight":720,"audioOnly":true,
         "autoplayRelated":false,"resumePlayback":true,"recordHistory":true,"showComments":true,
         "hideShorts":false},
         "subscriptions":[{"serviceId":0,"url":"u","name":"N"}],
         "history":[{"item":{"type":"stream","serviceId":0,"url":"h","name":"H","thumbnails":[]},
                     "watchedAt":0,"position":12}]}
        """#.data(using: .utf8)!
        let library = try JSONDecoder().decode(LibraryData.self, from: old)
        XCTAssertEqual(library.settings.serviceId, 3)
        XCTAssertEqual(library.settings.maxHeight, 720)
        XCTAssertFalse(library.settings.sponsorBlockEnabled)
        XCTAssertEqual(library.subscriptions.count, 1)
        XCTAssertEqual(library.history.first?.position, 12)
    }

    // MARK: Zip

    private func fixture() throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "newpipe-backup", withExtension: "zip",
                                                  subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    func testZipReadsStoredAndDeflatedEntries() throws {
        let zip = try ZipArchive(fixture())
        XCTAssertEqual(zip.names, ["newpipe.db", "newpipe.settings", "preferences.json", "stored.txt"])
        XCTAssertEqual(String(decoding: try zip.read("stored.txt"), as: UTF8.self), "stored entry")
        XCTAssertEqual(try zip.read("newpipe.db").prefix(15), Data("SQLite format 3".utf8))
        XCTAssertThrowsError(try zip.read("absent"))
    }

    func testZipRejectsDamage() throws {
        XCTAssertThrowsError(try ZipArchive(Data("not a zip at all, but long enough".utf8)))
        var damaged = try fixture()
        let archive = try ZipArchive(damaged)
        XCTAssertNoThrow(try archive.read("newpipe.db"))
        // Flip a byte in the payload of stored.txt, the first entry: 30-byte header, 10-byte name.
        damaged[42] ^= 0xFF
        let broken = try ZipArchive(damaged)
        XCTAssertThrowsError(try broken.names.forEach { _ = try broken.read($0) })
    }

    // MARK: SponsorBlock

    func testSha256MatchesKnownValues() {
        XCTAssertEqual(SHA256Hash.hex("abc"),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(SHA256Hash.hex(String(repeating: "a", count: 119)).count, 64)
    }

    func testSponsorBlockUrlUsesOnlyTheHashPrefix() throws {
        var settings = SponsorBlockSettings()
        let url = try XCTUnwrap(SponsorBlockAPI.url(videoID: "abc", settings: settings))
        XCTAssertTrue(url.path.hasSuffix("/api/skipSegments/ba78"))
        XCTAssertFalse(url.absoluteString.contains("abc&"))
        XCTAssertTrue(url.query?.contains("sponsor") == true)
        XCTAssertFalse(url.query?.contains("filler") == true, "off by default")
        for category in SponsorCategory.allCases { settings.modes[category.rawValue] = .off }
        XCTAssertNil(SponsorBlockAPI.url(videoID: "abc", settings: settings))
    }

    func testSponsorBlockKeepsOnlyThisVideo() throws {
        let json = #"""
        [{"videoID":"other","segments":[{"category":"sponsor","actionType":"skip","segment":[1,2],"UUID":"x"}]},
         {"videoID":"mine","segments":[
           {"category":"intro","actionType":"skip","segment":[50,60],"UUID":"b","votes":1},
           {"category":"sponsor","actionType":"skip","segment":[10,20],"UUID":"a"},
           {"category":"poi_highlight","actionType":"poi","segment":[30,30],"UUID":"c"},
           {"category":"sponsor","actionType":"mute","segment":[70,80],"UUID":"m"},
           {"category":"future_kind","actionType":"skip","segment":[90,95],"UUID":"f"}]}]
        """#.data(using: .utf8)!
        let segments = try SponsorBlockAPI.segments(from: json, videoID: "mine")
        XCTAssertEqual(segments.map(\.uuid), ["a", "c", "b"])
        XCTAssertEqual(segments[1].isHighlight, true)
    }

    func testSponsorCheckAsksForEveryCategoryByHashPrefix() throws {
        let url = try XCTUnwrap(SponsorBlockAPI.sponsorCheckURL(videoID: "abc",
                                                                server: "https://sb.example/api"))
        XCTAssertTrue(url.absoluteString.hasPrefix("https://sb.example/api/skipSegments/ba78?"))
        let query = try XCTUnwrap(url.query?.removingPercentEncoding)
        for category in SponsorCategory.allCases {
            XCTAssertTrue(query.contains("\"\(category.rawValue)\""), category.rawValue)
        }
        XCTAssertTrue(query.contains(#""full""#))
    }

    func testSponsorStatusTellsNoSponsorFromNoData() throws {
        let json = #"""
        [{"videoID":"whole","segments":[{"category":"sponsor","actionType":"full","segment":[0,0],"UUID":"a"}]},
         {"videoID":"own","segments":[
           {"category":"selfpromo","actionType":"skip","segment":[1,2],"UUID":"b"},
           {"category":"intro","actionType":"skip","segment":[0,1],"UUID":"c"}]}]
        """#.data(using: .utf8)!
        XCTAssertEqual(try SponsorBlockAPI.sponsorStatus(from: json, videoID: "whole"), .sponsored)
        XCTAssertEqual(try SponsorBlockAPI.sponsorStatus(from: json, videoID: "own"), .notReported)
        XCTAssertEqual(try SponsorBlockAPI.sponsorStatus(from: json, videoID: "absent"), .unknown)
    }

    func testSponsorTallySaysWhatItCounted() throws {
        XCTAssertNil(SponsorTally([]))
        let mixed = try XCTUnwrap(SponsorTally([.sponsored, .notReported, .unknown, .sponsored]))
        XCTAssertEqual(mixed.title, "2 of the last 4 videos sponsored")
        XCTAssertTrue(mixed.note.hasSuffix("1 without data"))
        XCTAssertEqual(SponsorTally([.notReported, .notReported])?.title,
                       "0 of the last 2 videos sponsored")
        XCTAssertEqual(SponsorTally([.unknown, .unknown])?.title,
                       "No sponsor data for the last 2 videos")
        XCTAssertEqual(SponsorTally([.sponsored])?.title, "The last video is sponsored")
    }

    func testSponsorCheckIsKeptLongerForOldVideos() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 24 * 3600
        let check = SponsorCheck(status: .unknown, checkedAt: now.addingTimeInterval(-2 * day))
        XCTAssertFalse(check.isFresh(uploadedAt: now.addingTimeInterval(-3 * day), now: now))
        XCTAssertFalse(check.isFresh(uploadedAt: nil, now: now))
        XCTAssertTrue(check.isFresh(uploadedAt: now.addingTimeInterval(-90 * day), now: now))
        let sponsored = SponsorCheck(status: .sponsored, checkedAt: check.checkedAt)
        XCTAssertTrue(sponsored.isFresh(uploadedAt: nil, now: now))
    }

    func testVideoIDFromWatchAddress() {
        XCTAssertEqual(YouTubeChannelAPI.videoID(in: "https://www.youtube.com/watch?v=dQw4w9WgXcQ"),
                       "dQw4w9WgXcQ")
        XCTAssertNil(YouTubeChannelAPI.videoID(in: "https://www.youtube.com/watch?v=short"))
        XCTAssertNil(YouTubeChannelAPI.videoID(in: "https://example.com/watch?v=dQw4w9WgXcQ"))
    }

    func testSkipPlanner() {
        var settings = SponsorBlockSettings()
        let sponsor = SponsorSegment(uuid: "s", category: .sponsor, start: 10, end: 20)
        let promo = SponsorSegment(uuid: "p", category: .selfpromo, start: 30, end: 40)
        let intro = SponsorSegment(uuid: "i", category: .intro, start: 0, end: 5)
        let spot = SponsorSegment(uuid: "h", category: .highlight, isHighlight: true, start: 50, end: 50)
        let all = [intro, sponsor, promo, spot]
        func decide(_ at: Double, _ handled: Set<String> = []) -> SkipPlanner.Decision {
            SkipPlanner.decide(position: at, segments: all, settings: settings, handled: handled)
        }
        XCTAssertEqual(decide(2), .none, "category switched off")
        XCTAssertEqual(decide(15), .skip(sponsor))
        XCTAssertEqual(decide(19.9), .none, "a seek that lands just short must not repeat")
        XCTAssertEqual(decide(15, ["s"]), .none, "seeking back lets the user watch it")
        XCTAssertEqual(decide(35), .offer(promo))
        XCTAssertEqual(decide(50), .none, "highlights are jumped to, never skipped")

        func hidden(_ at: Double) -> SkipPlanner.Decision {
            SkipPlanner.decide(position: at, segments: all, settings: settings, handled: [],
                               canShowButton: false)
        }
        XCTAssertEqual(hidden(35), .skip(promo), "no button can be tapped in Picture in Picture")
        XCTAssertEqual(hidden(15), .skip(sponsor))
        XCTAssertEqual(hidden(2), .none, "categories switched off stay off")
        settings.skipAskedWhenHidden = false
        XCTAssertEqual(hidden(35), .none, "plays through, with no button to offer")
    }

    func testDislikeResponse() throws {
        let json = #"{"id":"x","likes":110304,"dislikes":18652,"rating":4.4,"deleted":false}"#
        let counts = try ReturnYouTubeDislikeAPI.counts(from: Data(json.utf8))
        XCTAssertEqual(counts.dislikes, 18652)
        XCTAssertEqual(ReturnYouTubeDislikeAPI.url(videoID: "a b", server: "https://e.com")?.absoluteString,
                       "https://e.com/votes?videoId=a%20b")
    }

    // MARK: Backup import

    private func entry(_ url: String, at seconds: Double, position: Double = 0) -> HistoryEntry {
        HistoryEntry(item: InfoItem(type: .stream, serviceId: 0, url: url, name: url),
                     watchedAt: Date(timeIntervalSince1970: seconds), position: position)
    }

    func testMergeKeepsNewestAndIsRepeatable() {
        var library = LibraryData()
        library.history = [entry("kept", at: 100), entry("updated", at: 50, position: 1)]
        library.playlists = [LocalPlaylist(name: "Mine", items: [
            InfoItem(type: .stream, serviceId: 0, url: "a", name: "a"),
        ])]
        library.searches = ["local"]
        var backup = NewPipeBackup()
        backup.history = [entry("kept", at: 10), entry("updated", at: 90, position: 7), entry("new", at: 70)]
        backup.playlists = [LocalPlaylist(name: "Mine", items: [
            InfoItem(type: .stream, serviceId: 0, url: "a", name: "a"),
            InfoItem(type: .stream, serviceId: 0, url: "b", name: "b"),
        ]), LocalPlaylist(name: "Theirs")]
        backup.searches = ["local", "remote"]
        backup.savedPlaylists = [InfoItem(type: .playlist, serviceId: 0, url: "r", name: "R")]
        backup.feedGroups = [FeedGroup(name: "G", channelURLs: ["c"])]
        backup.sponsorBlockWhitelist = ["Someone"]

        let first = library.merge(backup)
        XCTAssertEqual(library.history.map(\.item.url), ["kept", "updated", "new"])
        XCTAssertEqual(library.history[1].position, 7)
        XCTAssertEqual(library.playlists.first?.items.map(\.url), ["a", "b"])
        XCTAssertEqual(library.playlists.count, 2)
        XCTAssertEqual(library.searches, ["local", "remote"])
        XCTAssertEqual(first.history, 2)
        XCTAssertEqual(library.settings.sponsorBlock.whitelist, ["Someone"])

        let snapshot = library
        let second = library.merge(backup)
        XCTAssertEqual(library, snapshot, "importing twice changes nothing")
        XCTAssertEqual(second.history, 0)
        XCTAssertEqual(second.playlistItems, 0)
    }

    #if canImport(SQLite3)
    func testRealSchemaBackupImports() throws {
        let backup = try NewPipeBackupReader.read(fixture())
        XCTAssertEqual(backup.subscriptions.map(\.name), ["Blender", "Ambient Label"])
        XCTAssertEqual(backup.subscriptions[0].avatar, "https://img/blender.jpg")
        XCTAssertEqual(backup.history.map(\.item.name), ["Sprite Fright", "Agent 327", "Resume only"])
        let first = backup.history[0]
        XCTAssertEqual(first.position, 95.5, "progress_time is in milliseconds")
        XCTAssertEqual(first.repeatCount, 3)
        XCTAssertEqual(first.watchedAt.timeIntervalSince1970, 1_700_000_000)
        XCTAssertEqual(first.item.duration, 629)
        XCTAssertEqual(first.item.streamType, "VIDEO_STREAM")
        XCTAssertEqual(first.item.thumbnails.first?.url, "https://img/sprite.jpg")
        XCTAssertEqual(first.item.uploadDate, 1_600_000_000_000)
        XCTAssertEqual(backup.playlists.map(\.name), ["Favourites", "Empty list"])
        XCTAssertEqual(backup.playlists[0].items.map(\.name), ["Agent 327", "Sprite Fright"],
                       "join_index order, without the duplicate")
        XCTAssertEqual(backup.savedPlaylists.map(\.name), ["Open Movies"])
        XCTAssertEqual(backup.savedPlaylists[0].streamCount, 14)
        XCTAssertEqual(backup.feedGroups.map(\.name), ["Art"])
        XCTAssertEqual(backup.feedGroups[0].channelURLs, ["https://www.youtube.com/channel/blender"])
        XCTAssertEqual(backup.searches, ["newest search", "older search"])
        XCTAssertEqual(backup.sponsorBlockWhitelist, ["Blender"])
        XCTAssertEqual(backup.skippedOtherServices, 3, "BiliBili subscription, list row and remote list")

        var library = LibraryData()
        let summary = library.merge(backup)
        XCTAssertEqual(summary.subscriptions, 2)
        XCTAssertEqual(library.resumePosition(url: first.item.url, duration: 629), 95.5)
    }

    func testBareDatabaseAndWrongFiles() throws {
        let database = try ZipArchive(fixture()).read("newpipe.db")
        XCTAssertEqual(try NewPipeBackupReader.read(database).subscriptions.count, 2)
        XCTAssertThrowsError(try NewPipeBackupReader.read(Data("{}".utf8))) {
            XCTAssertEqual($0 as? NewPipeBackupError, .notABackup)
        }
    }
    #endif

    func testHtmlIsStripped() {
        XCTAssertEqual(HTMLText.plain("a<br>b&apos;s &amp; <a href=\"x\">c</a>", isHTML: true), "a\nb's & c")
        XCTAssertEqual(HTMLText.plain("a<b", isHTML: false), "a<b")
    }

    func testHistoryMovesToFrontAndResumeRules() {
        var library = LibraryData()
        let a = InfoItem(type: .stream, serviceId: 0, url: "a", name: "A")
        let b = InfoItem(type: .stream, serviceId: 0, url: "b", name: "B")
        library.recordWatch(a, position: 50)
        library.recordWatch(b, position: 3)
        library.recordWatch(a, position: 95)
        XCTAssertEqual(library.history.map(\.item.url), ["a", "b"])
        XCTAssertEqual(library.resumePosition(url: "a", duration: 200), 95)
        XCTAssertNil(library.resumePosition(url: "a", duration: 100), "nearly finished")
        XCTAssertNil(library.resumePosition(url: "b", duration: 100), "barely started")
        XCTAssertNil(library.resumePosition(url: "c", duration: 100))
    }

    func testOlderLibraryFileLoadsWithDefaults() throws {
        let data = #"{"subscriptions":[{"serviceId":0,"url":"u","name":"N"}]}"#.data(using: .utf8)!
        let library = try JSONDecoder().decode(LibraryData.self, from: data)
        XCTAssertEqual(library.subscriptions.count, 1)
        XCTAssertEqual(library.settings, AppSettings())
    }

    func testLibraryRoundTrips() throws {
        var library = LibraryData()
        library.settings.maxHeight = 720
        library.recordSearch(" cats ")
        library.recordWatch(InfoItem(type: .stream, serviceId: 1, url: "u", name: "n"), position: 12)
        let encoded = try JSONEncoder().encode(library)
        let decoded = try JSONDecoder().decode(LibraryData.self, from: encoded)
        XCTAssertEqual(decoded.settings.maxHeight, 720)
        XCTAssertEqual(decoded.searches, ["cats"])
        XCTAssertEqual(decoded.history.first?.position, 12)
    }

    func testNewPipeSubscriptionImportMergesWithoutDuplicates() throws {
        let export = #"""
        {"app_version":"0.27.0","app_version_int":1000,"subscriptions":[
          {"service_id":0,"url":"https://www.youtube.com/channel/A","name":"Zed"},
          {"service_id":1,"url":"https://soundcloud.com/b","name":"Abe"}]}
        """#.data(using: .utf8)!
        var library = LibraryData()
        library.subscriptions = [Subscription(serviceId: 0,
                                              url: "https://www.youtube.com/channel/A", name: "Z")]
        let added = NewPipeImport.merge(try NewPipeImport.subscriptions(from: export), into: &library)
        XCTAssertEqual(added, 1)
        XCTAssertEqual(library.subscriptions.map(\.name), ["Abe", "Z"])
    }

    func testSubscriptionKeepsChannelCounts() throws {
        // A library saved before counts existed still loads.
        let old = #"{"subscriptions":[{"serviceId":0,"url":"https://y/c/A","name":"A"}]}"#
        var library = try JSONDecoder().decode(LibraryData.self, from: old.data(using: .utf8)!)
        XCTAssertNil(library.subscriptions[0].subscriberCount)
        XCTAssertTrue(library.subscriptions[0].needsCountCheck())

        let now = Date()
        library.updateSubscription(url: "https://y/c/A", name: "A", subscriberCount: 1200,
                                   avatar: "https://i/a", at: now)
        library.updateSubscription(url: "https://y/c/unknown", name: "U", subscriberCount: 5,
                                   avatar: nil)
        XCTAssertEqual(library.subscriptions.count, 1)
        XCTAssertEqual(library.subscriptions[0].subscriberCount, 1200)
        XCTAssertEqual(library.subscriptions[0].avatar, "https://i/a")
        XCTAssertFalse(library.subscriptions[0].needsCountCheck(now: now))
        XCTAssertTrue(library.subscriptions[0].needsCountCheck(now: now + 8 * 24 * 3600))

        // What the service did not give (a count of -1, no name or picture) keeps its last value.
        library.updateSubscription(url: "https://y/c/A", name: "", subscriberCount: -1, avatar: nil)
        XCTAssertEqual(library.subscriptions[0].name, "A")
        XCTAssertEqual(library.subscriptions[0].subscriberCount, 1200)
        XCTAssertEqual(library.subscriptions[0].avatar, "https://i/a")

        let data = try JSONEncoder().encode(library)
        XCTAssertEqual(try JSONDecoder().decode(LibraryData.self, from: data), library)
    }

    func testRefreshFollowsRenamedChannelsWithoutLosingAny() throws {
        let saved = #"""
        {"subscriptions":[
          {"serviceId":0,"url":"https://y/c/A","name":"Alpha","avatar":"https://i/old",
           "subscriberCount":10,"checkedAt":700000000},
          {"serviceId":0,"url":"https://y/c/B","name":"Beta"},
          {"serviceId":0,"url":"https://y/c/C","name":"Gamma"}],
         "history":[{"item":{"type":"stream","serviceId":0,"url":"h","name":"H","thumbnails":[]},
                     "watchedAt":1,"position":3}],
         "feedGroups":[]}
        """#
        var library = try JSONDecoder().decode(LibraryData.self, from: Data(saved.utf8))
        library.updateSubscription(url: "https://y/c/A", name: "Zeta", subscriberCount: 25,
                                   avatar: "https://i/new")
        XCTAssertEqual(library.subscriptions.map(\.name), ["Beta", "Gamma", "Zeta"])
        XCTAssertEqual(library.subscriptions[2].url, "https://y/c/A")
        XCTAssertEqual(library.subscriptions[2].avatar, "https://i/new")
        XCTAssertEqual(library.subscriptions[2].subscriberCount, 25)

        // Unsubscribed while the refresh was loading it: it stays gone.
        library.subscriptions.removeAll { $0.url == "https://y/c/B" }
        library.updateSubscription(url: "https://y/c/B", name: "Beta", subscriberCount: 1, avatar: nil)
        XCTAssertEqual(library.subscriptions.map(\.name), ["Gamma", "Zeta"])

        let reloaded = try JSONDecoder().decode(LibraryData.self,
                                                from: JSONEncoder().encode(library))
        XCTAssertEqual(reloaded, library)
        XCTAssertEqual(reloaded.history.map(\.item.url), ["h"])
    }

    /// Live bridge output, written by `bun extractor/test/dump-fixtures.mjs <dir>`. Not committed,
    /// because it contains stream URLs tied to the IP address that requested them.
    func testBridgeJsonDecodes() throws {
        guard let dir = ProcessInfo.processInfo.environment["FIXTURE_DIR"] else {
            throw XCTSkip("FIXTURE_DIR not set")
        }
        func load<T: Decodable>(_ name: String, as type: T.Type) throws -> T {
            let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".json")
            return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
        }
        XCTAssertGreaterThanOrEqual(try load("services", as: ServiceList.self).services.count, 5)
        XCTAssertFalse(try load("search", as: ItemPage.self).items.isEmpty)
        XCTAssertFalse(try load("kiosk", as: ItemPage.self).items.isEmpty)
        XCTAssertFalse(try load("channel", as: ChannelDetails.self).tabs.isEmpty)
        XCTAssertFalse(try load("channelTab", as: ItemPage.self).items.isEmpty)
        XCTAssertFalse(try load("playlist", as: PlaylistDetails.self).items.isEmpty)
        XCTAssertFalse(try load("comments", as: CommentPage.self).items.isEmpty)
        let yt = try load("streamYoutube", as: StreamDetails.self)
        let plan = PlaybackPlanner.sources(for: yt, preferences: .init())
        XCTAssertFalse(plan.isEmpty)
        if case .hls = plan[0] {} else { XCTFail("YouTube should start with HLS: \(plan[0])") }
        XCTAssertFalse(PlaybackPlanner.sources(for: yt, preferences: .init(audioOnly: true)).isEmpty)
        for name in ["streamSoundcloud", "streamPeertube", "streamBandcamp", "streamMediaccc"] {
            let details = try load(name, as: StreamDetails.self)
            XCTAssertFalse(PlaybackPlanner.sources(for: details, preferences: .init()).isEmpty, name)
        }
    }

    func testCaptchaRedirectGivesTheExemptionCookie() throws {
        let redirect = URL(string: "https://www.youtube.com/watch?v=abc&google_abuse="
            + "GOOGLE_ABUSE_EXEMPTION%3DID%3D0a1b:TM%3D1700000000:C%3Dr:IP%3D203.0.113.9-:S%3Dxyz%3D"
            + "%3B+path%3D/%3B+domain%3Dyoutube.com%3B+expires%3DThu,+05-Nov-2026+12:00:00+GMT")!
        let cookie = try XCTUnwrap(CaptchaCookieJar.abuseExemption(fromRedirect: redirect))
        XCTAssertEqual(cookie.name, "GOOGLE_ABUSE_EXEMPTION")
        XCTAssertEqual(cookie.value, "ID=0a1b:TM=1700000000:C=r:IP=203.0.113.9-:S=xyz=")
        XCTAssertEqual(cookie.domain, "youtube.com")
        XCTAssertEqual(cookie.expires, Date(timeIntervalSince1970: 1_793_880_000))
        XCTAssertNil(CaptchaCookieJar.abuseExemption(
            fromRedirect: URL(string: "https://www.youtube.com/watch?v=abc")!))
    }

    func testCaptchaCookiesGoOnlyToTheirSite() {
        let now = Date(timeIntervalSince1970: 1_000)
        var jar = CaptchaCookieJar()
        jar.store([
            StoredCookie(name: "GOOGLE_ABUSE_EXEMPTION", value: "a", domain: ".youtube.com"),
            StoredCookie(name: "old", value: "x", domain: "youtube.com",
                         expires: Date(timeIntervalSince1970: 500)),
        ], now: now)
        jar.store([StoredCookie(name: "GOOGLE_ABUSE_EXEMPTION", value: "b", domain: "youtube.com")],
                  now: now)
        XCTAssertEqual(jar.cookies.count, 1)
        XCTAssertEqual(jar.header(for: URL(string: "https://www.youtube.com/youtubei/v1/player")!,
                                  now: now), "GOOGLE_ABUSE_EXEMPTION=b")
        XCTAssertNil(jar.header(for: URL(string: "https://notyoutube.com/")!, now: now))
        XCTAssertNil(jar.header(for: URL(string: "https://api-v2.soundcloud.com/")!, now: now))

        XCTAssertEqual(CaptchaCookieJar.merge(existing: "SOCS=CAE; GOOGLE_ABUSE_EXEMPTION=mine",
                                              extra: "GOOGLE_ABUSE_EXEMPTION=b; s_gl=GB"),
                       "SOCS=CAE; GOOGLE_ABUSE_EXEMPTION=mine; s_gl=GB")
        XCTAssertEqual(CaptchaCookieJar.merge(existing: nil, extra: "a=1"), "a=1")
        XCTAssertEqual(CaptchaCookieJar.merge(existing: "a=1", extra: nil), "a=1")

        let kept = CaptchaCookieJar.relevant([
            StoredCookie(name: "NID", value: "1", domain: ".google.com"),
            StoredCookie(name: "GOOGLE_ABUSE_EXEMPTION", value: "2", domain: ".google.com"),
            StoredCookie(name: "PREF", value: "3", domain: ".youtube.com"),
            StoredCookie(name: "cf_clearance", value: "4", domain: ".example.org"),
            StoredCookie(name: "tracker", value: "5", domain: "ads.other.net"),
        ], challengeHost: "video.example.org")
        XCTAssertEqual(kept.map(\.value), ["2", "4"])
        XCTAssertTrue(CaptchaCookieJar.isChallengePage(
            URL(string: "https://www.google.com/sorry/index?continue=x")!))
        XCTAssertFalse(CaptchaCookieJar.isChallengePage(URL(string: "https://www.youtube.com/")!))
    }

    func testCaptchaFailureCarriesItsUrl() throws {
        let failure = try JSONDecoder().decode(ExtractorFailure.self, from: Data(
            #"{"kind":"recaptcha","message":"m","url":"https://www.youtube.com/watch?v=a"}"#.utf8))
        XCTAssertEqual(failure.url, "https://www.youtube.com/watch?v=a")
        XCTAssertNil(try JSONDecoder().decode(ExtractorFailure.self,
                                              from: Data(#"{"kind":"network","message":"m"}"#.utf8)).url)
    }

    func testCustomisationSettingsSurviveOldAndUnknownData() throws {
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"language":"de"}"#.utf8))
        XCTAssertEqual(old.streamMenu, MenuEntrySetting.defaults)
        XCTAssertEqual(old.homePages, HomePage.defaults)
        XCTAssertEqual(old.themeColor, .green)

        var settings = AppSettings()
        settings.streamMenu = [MenuEntrySetting(entry: .share, shown: false),
                               MenuEntrySetting(entry: .background)]
        settings.homePages = [.feed, .kiosk(serviceId: 0, id: "live"),
                              .channel(serviceId: 0, url: "https://y/c", name: "C")]
        settings.themeColor = .purple
        let decoded = try JSONDecoder().decode(AppSettings.self,
                                               from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.homePages, settings.homePages)
        XCTAssertEqual(decoded.themeColor, .purple)
        XCTAssertEqual(decoded.streamMenu.prefix(2).map(\.entry), [.share, .background])
        XCTAssertFalse(decoded.streamMenu[0].shown)
        XCTAssertEqual(decoded.streamMenu.count, StreamMenuEntry.allCases.count)

        let future = try JSONDecoder().decode(AppSettings.self, from: Data(
            (#"{"language":"fr","themeColor":"plaid","homePages":[{"somethingNew":{}}],"#
             + #""streamMenu":[{"entry":"teleport","shown":true}]}"#).utf8))
        XCTAssertEqual(future.language, "fr")
        XCTAssertEqual(future.themeColor, .green)
        XCTAssertEqual(future.homePages, HomePage.defaults)
        XCTAssertEqual(future.streamMenu, MenuEntrySetting.defaults)
    }

    func testHomeLeftAsTheOriginalTakesTheNewDefaultsOnce() throws {
        // Saved before the fork's defaults: the original Home moves to What's new and Subscriptions.
        let saved = try JSONDecoder().decode(AppSettings.self, from: Data(
            #"{"homePages":[{"serviceSections":{}}]}"#.utf8))
        XCTAssertEqual(saved.homePages, [.feed, .subscriptions])
        // Chosen again after that, it stays.
        var chosen = saved
        chosen.homePages = [.serviceSections]
        let again = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(chosen))
        XCTAssertEqual(again.homePages, [.serviceSections])
        // Any other saved Home is kept.
        let custom = try JSONDecoder().decode(AppSettings.self, from: Data(
            #"{"homePages":[{"history":{}}]}"#.utf8))
        XCTAssertEqual(custom.homePages, [.history])
    }

    func testMarkWatchedStopsResume() {
        var library = LibraryData()
        var item = InfoItem(type: .stream, serviceId: 0, url: "https://y/w", name: "W")
        item.duration = 600
        library.recordWatch(item, position: 120)
        XCTAssertEqual(library.resumePosition(url: item.url, duration: 600), 120)
        library.markWatched(item)
        XCTAssertNil(library.resumePosition(url: item.url, duration: 600))
        XCTAssertEqual(library.history.count, 1)
    }

    func testContentRangeTotal() {
        XCTAssertEqual(ByteRange.total(contentRange: "bytes 0-8388607/1362269481"), 1_362_269_481)
        XCTAssertNil(ByteRange.total(contentRange: "bytes 0-99/*"))
        XCTAssertNil(ByteRange.total(contentRange: nil))
    }

    func testFragmentedMp4LengthComesFromItsIndex() throws {
        // The first 4 KB of real YouTube DASH files (itag 134 video, 140 audio) of a 635 s video.
        func head(_ name: String) throws -> Data {
            try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: name,
                withExtension: "mp4", subdirectory: "Fixtures")))
        }
        let video = try XCTUnwrap(MP4Index.duration(of: head("youtube-134-head")))
        let audio = try XCTUnwrap(MP4Index.duration(of: head("youtube-140-head")))
        XCTAssertEqual(video, 634.57, accuracy: 0.01)
        XCTAssertEqual(audio, 634.62, accuracy: 0.01)
        XCTAssertNil(MP4Index.duration(of: Data("not an mp4 at all".utf8)))
        XCTAssertNil(MP4Index.duration(of: try head("youtube-134-head").prefix(100)))
    }

    #if canImport(AVFoundation)
    /// What MediaMerge does in the app, on real AVFoundation: a YouTube-style fragmented file
    /// whose header states its length must save at that length, not twice it.
    func testFragmentedFileSavesAtItsRealLength() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "youtube-140-fragmented",
                                                  withExtension: "m4a", subdirectory: "Fixtures"))
        let indexed = try XCTUnwrap(MP4Index.duration(of: Data(contentsOf: url)))
        XCTAssertEqual(indexed, 29.95, accuracy: 0.01)
        let asset = AVURLAsset(url: url)
        let declared = try await asset.load(.duration).seconds
        print("fragmented fixture: AVFoundation says \(declared)s, index says \(indexed)s")
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try XCTUnwrap(tracks.first)
        let composition = AVMutableComposition()
        let length = min(CMTime(seconds: declared, preferredTimescale: 600),
                         CMTime(seconds: indexed, preferredTimescale: 600))
        try composition.addMutableTrack(withMediaType: .audio,
                                        preferredTrackID: kCMPersistentTrackID_Invalid)?
            .insertTimeRange(CMTimeRange(start: .zero, duration: length), of: track, at: .zero)
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: output) }
        let export = try XCTUnwrap(AVAssetExportSession(asset: composition,
                                                        presetName: AVAssetExportPresetPassthrough))
        export.outputURL = output
        export.outputFileType = .m4a
        await export.export()
        XCTAssertNil(export.error)
        let saved = try await AVURLAsset(url: output).load(.duration).seconds
        print("saved: \(saved)s")
        XCTAssertEqual(saved, indexed, accuracy: 0.2)
    }
    #endif

    // MARK: Channel numbers

    func testRowsShowViewsApartFromTheSecondaryLine() {
        var item = InfoItem(type: .stream, serviceId: 0, url: "https://x/v", name: "n")
        item.uploaderName = "Someone"
        item.viewCount = 239_000_000
        item.textualUploadDate = "8 days ago"
        XCTAssertEqual(Format.subtitle(for: item), "Someone • 8 days ago")
        XCTAssertEqual(Format.views(item.viewCount), "239M views")
        XCTAssertNil(Format.views(-1), "unknown")
        XCTAssertEqual(Format.exact(27_807), "27,807")
    }

    func testChannelRowsShowSubscribersApart() {
        var item = InfoItem(type: .channel, serviceId: 0, url: "https://x/c", name: "n")
        item.subscriberCount = 1_250_000
        item.streamCount = 40
        XCTAssertEqual(Format.subtitle(for: item), "40 videos")
        XCTAssertEqual(Format.subscribers(item.subscriberCount), "1.3M subscribers")
        XCTAssertEqual(Format.subscribers(1), "1 subscriber")
        XCTAssertNil(Format.subscribers(-1), "hidden")
    }

    func testReachComparesViewsWithSubscribers() {
        func reach(_ views: Int64?, _ subscribers: Int64?) -> String? {
            Format.reach(views: views, subscribers: subscribers)
        }
        XCTAssertEqual(reach(250_000, 100_000), "2.5×")
        XCTAssertEqual(reach(100_000, 100_000), "1×")
        XCTAssertEqual(reach(996, 1000), "1×")
        XCTAssertEqual(reach(350, 1000), "0.35×")
        XCTAssertEqual(reach(500, 1000), "0.5×")
        XCTAssertEqual(reach(40, 1000), "0.04×")
        XCTAssertEqual(reach(1, 1000), "<0.01×")
        XCTAssertEqual(reach(9960, 1000), "10×")
        XCTAssertEqual(reach(38_400, 1000), "38×")
        XCTAssertEqual(reach(1_200_000, 1000), "1.2K×")
        for (views, subscribers) in [(100, nil), (100, 0), (100, -1), (nil, 100), (0, 100),
                                     (-1, 100)] as [(Int64?, Int64?)] {
            XCTAssertNil(reach(views, subscribers))
        }
    }

    func testSubscriberCountIsFoundForSubscribedChannelsOnly() {
        let id = "UCX6OQ3DkcsbYNE6H8uQQuVA"
        var library = LibraryData()
        library.subscriptions = [
            Subscription(serviceId: 0, url: "http://youtube.com/channel/" + id, name: "A",
                         subscriberCount: 1200),
            Subscription(serviceId: 1, url: "https://soundcloud.com/b", name: "B",
                         subscriberCount: 7),
        ]
        XCTAssertEqual(library.subscriberCount(
            ofChannel: "https://www.youtube.com/channel/" + id), 1200)
        XCTAssertEqual(library.subscriberCount(ofChannel: "https://soundcloud.com/b"), 7)
        XCTAssertNil(library.subscriberCount(ofChannel: "https://soundcloud.com/c"))
        XCTAssertNil(library.subscriberCount(ofChannel: nil))
    }

    func testChannelIDFromURL() {
        XCTAssertEqual(YouTubeChannelAPI.channelID(
            in: "https://www.youtube.com/channel/UCX6OQ3DkcsbYNE6H8uQQuVA?x=1"),
            "UCX6OQ3DkcsbYNE6H8uQQuVA")
        XCTAssertNil(YouTubeChannelAPI.channelID(in: "https://www.youtube.com/@MrBeast"))
    }

    func testAboutTokenMatchesYouTubes() throws {
        // The channel page's own token, but for the panel ID.
        let token = YouTubeChannelAPI.aboutToken(channelID: "UCX6OQ3DkcsbYNE6H8uQQuVA")
        XCTAssertTrue(token.hasPrefix(
            "4qmFsgJgEhhVQ1g2T1EzRGtjc2JZTkU2SDh1UVF1VkEaRDhnWXJHaW1hQVNZS0pE"), token)
        XCTAssertTrue(token.hasSuffix("JTNEJTNE"), token)
    }

    func testChannelRequestsAskForWellFormedFields() throws {
        let requests = [YouTubeChannelAPI.aboutRequest(channelID: "UCX6OQ3DkcsbYNE6H8uQQuVA"),
                        YouTubeChannelAPI.uploadsRequest(channelID: "UCX6OQ3DkcsbYNE6H8uQQuVA",
                                                         kind: .videos),
                        YouTubeChannelAPI.uploadsRequest(channelID: "UCX6OQ3DkcsbYNE6H8uQQuVA",
                                                         kind: .shorts),
                        YouTubePaidPromotionAPI.request(videoID: "dQw4w9WgXcQ")]
        for request in requests {
            // YouTube refuses the whole request over one unbalanced parenthesis.
            let query = try XCTUnwrap(request?.url?.query)
            XCTAssertEqual(query.filter { $0 == "(" }.count, query.filter { $0 == ")" }.count, query)
        }
    }

    func testMedianViews() {
        XCTAssertEqual(MedianViews([5, 1, 129_000, 3, 4])?.views, 4, "odd: the middle one")
        XCTAssertEqual(MedianViews([10, 1, 129_000, 3, 4, 20])?.views, 7, "even: between the two")
        XCTAssertEqual(MedianViews([0, 0, 0, 2, 9])?.views, 0, "no views is a number")
        XCTAssertNil(MedianViews([1, 2, 3, 4]), "too few")
        XCTAssertNil(MedianViews([]))
        let long = MedianViews(Array(repeating: 100, count: 30) + Array(repeating: 9000, count: 70))
        XCTAssertEqual(long?.views, 100, "only the latest")
        XCTAssertEqual(long?.count, 30)
        XCTAssertEqual(MedianViews([1, 2, 3, 4, 5])?.count, 5)
    }

    func testViewCountText() {
        for (text, views) in ["4.4K views": 4400, "932 views": 932, "1 view": 1, "No views": 0,
                              "71M views": 71_000_000, "1.1B views": 1_100_000_000,
                              "1,234 views": 1234] as [String: Int64] {
            XCTAssertEqual(YouTubeChannelAPI.viewCount(in: text), views, text)
        }
        for text in ["2 days ago", "3 waiting", "1.2K watching", "Premieres 12/26/26, 6:00 PM",
                     "Room views", "K views", ""] {
            XCTAssertNil(YouTubeChannelAPI.viewCount(in: text), text)
        }
    }

    func testUploadListViews() throws {
        func parts(_ texts: [String]) -> String {
            "{\"metadataParts\":[" + texts.map { "{\"text\":{\"content\":\"\($0)\"}}" }
                .joined(separator: ",") + "]}"
        }
        func list(_ items: [String]) throws -> UploadList {
            try YouTubeChannelAPI.uploadList(from: Data("""
                {"header":{"playlistHeaderRenderer":{"numVideosText":{"runs":[{"text":"45"},{"text":" videos"}]}}},
                "contents":{"twoColumnBrowseResultsRenderer":{"tabs":[{"tabRenderer":{"content":
                {"sectionListRenderer":{"contents":[{"itemSectionRenderer":{"contents":[
                \(items.joined(separator: ","))]}}]}}}}]}}}
                """.utf8))
        }
        func video(_ rows: [String]...) -> String {
            """
            {"lockupViewModel":{"metadata":{"lockupMetadataViewModel":{"metadata":
            {"contentMetadataViewModel":{"metadataRows":[\(rows.map(parts).joined(separator: ","))]}}}}}}
            """
        }
        let videos = try list([video(["Krysalid"], ["12K views", "21 hours ago"]),
                               video(["Krysalid"], ["Premieres 12/26/26, 6:00 PM"]),
                               video(["7 views"], ["932 views", "4 days ago"]),
                               video(["Krysalid"]),
                               "{\"continuationItemRenderer\":{}}",
                               video(["No views", "1 minute ago"])])
        XCTAssertEqual(videos, UploadList(count: 45, views: [12_000, 932, 0]))
        let short = { (views: String) in """
            {"richItemRenderer":{"content":{"shortsLockupViewModel":{"overlayMetadata":
            {"secondRow":\(parts([views]))}}}}}
            """ }
        let shorts = try list(["{\"richGridRenderer\":{\"contents\":["
            + short("71 views") + "," + short("129K views") + "]}}"])
        XCTAssertEqual(shorts.views, [71, 129_000])
    }

    func testChannelNumbersKeepKindsApart() {
        let videos = UploadList(count: 45, views: [10, 20, 30, 40, 50])
        let shorts = UploadList(count: 15, views: [1, 2, 3, 4, 5, 6, 7])
        let lives = UploadList(count: 9, views: Array(repeating: 1_000_000, count: 9))
        let mixed = ChannelNumbers(videos: videos, shorts: shorts, streams: lives)
        XCTAssertEqual(mixed.uploads, ChannelUploads(videos: 45, shorts: 15, streams: 9))
        XCTAssertEqual(mixed.videoViews?.views, 30, "lives do not count")
        XCTAssertEqual(mixed.shortViews?.views, 4)

        let noShorts = ChannelNumbers(videos: videos, shorts: UploadList(count: 0), streams: nil)
        XCTAssertNil(noShorts.shortViews)
        XCTAssertNil(noShorts.uploads, "one count did not come")
        XCTAssertEqual(noShorts.videoViews?.count, 5, "the medians do not need the counts")

        // BBC News: too many uploads to count, but the latest are there.
        let huge = ChannelNumbers(videos: UploadList(count: 13_561, views: videos.views),
                                  shorts: UploadList(count: 6434), streams: UploadList(count: 6))
        XCTAssertNil(huge.uploads)
        XCTAssertNotNil(huge.videoViews)
    }

    func testPaidPromotionNotice() throws {
        func isDeclared(_ options: String) throws -> Bool {
            try YouTubePaidPromotionAPI.isDeclared(in: Data("""
                {"playerOverlayLayerRenderers":[{"playerOverlayLayerRenderer":
                {"featurePlayerOverlayRenderers":[{"featurePlayerOverlayRenderer":{"content":
                {"elementRenderer":{\(options)}}}}]}}]}
                """.utf8))
        }
        XCTAssertTrue(try isDeclared("""
            "compatibilityOptions":{"paidContentOverlayElementRendererOptions":{"durationMs":"10000"}}
            """))
        XCTAssertFalse(try isDeclared(""))
        XCTAssertFalse(try YouTubePaidPromotionAPI.isDeclared(in: Data("{}".utf8)))
    }

    func testSponsorshipNeedsAPositiveSource() {
        XCTAssertNil(Sponsorship(isDeclared: false, isReported: false))
        XCTAssertEqual(Sponsorship(isDeclared: true, isReported: false)?.source,
                       "Paid promotion declared on YouTube")
        XCTAssertEqual(Sponsorship(isDeclared: false, isReported: true)?.source,
                       "Reported by SponsorBlock users")
    }

    func testAboutPanel() throws {
        let json = """
        {"onResponseReceivedEndpoints":[{"appendContinuationItemsAction":{"continuationItems":[
        {"aboutChannelRenderer":{"metadata":{"aboutChannelViewModel":{"country":"United States",
        "viewCountText":"151,651,030,187 views","joinedDateText":{"content":"Joined Feb 19, 2012"},
        "videoCountText":"1,024 videos","links":[
        {"channelExternalLinkViewModel":{"title":{"content":"Shop"},"link":{"content":"mrbeast.store",
        "commandRuns":[{"onTap":{"innertubeCommand":{"urlEndpoint":{"url":
        "https://www.youtube.com/redirect?event=channel_header&q=https%3A%2F%2Fmrbeast.store%2Fa"}}}}]}}},
        {"channelExternalLinkViewModel":{"title":{"content":"Plain"},"link":{"content":"x.com/a"}}}
        ]}}}}]}}]}
        """
        let about = try XCTUnwrap(YouTubeChannelAPI.about(from: Data(json.utf8)))
        XCTAssertEqual(about.joined, "Feb 19, 2012")
        XCTAssertEqual(about.country, "United States")
        XCTAssertEqual(about.viewCount, 151_651_030_187)
        XCTAssertEqual(about.videoCount, 1024)
        XCTAssertEqual(about.links.map(\.url.absoluteString),
                       ["https://mrbeast.store/a", "https://x.com/a"])
        XCTAssertNil(try YouTubeChannelAPI.about(from: Data("{}".utf8)))
    }

    func testUploadCounts() throws {
        func count(_ json: String) throws -> Int64? {
            try YouTubeChannelAPI.uploadList(from: Data(json.utf8)).count
        }
        XCTAssertEqual(try count("""
        {"header":{"playlistHeaderRenderer":{"numVideosText":{"runs":[{"text":"1,218"},{"text":" videos"}]}}}}
        """), 1218)
        XCTAssertEqual(try count("""
        {"header":{"playlistHeaderRenderer":{"numVideosText":{"runs":[{"text":"1 video"}]}}}}
        """), 1)
        XCTAssertEqual(try count("""
        {"alerts":[{"alertRenderer":{"type":"ERROR","text":{"runs":[{"text":"The playlist does not exist."}]}}}]}
        """), 0)
        XCTAssertNil(try count("{}"), "an answer that says nothing is not a zero")
        XCTAssertTrue(ChannelUploads(videos: 809, shorts: 215, streams: 0).isComplete)
        // BBC News: YouTube's playlists stop at 20,000 uploads, of 35,233.
        XCTAssertFalse(ChannelUploads(videos: 13_561, shorts: 6434, streams: 6).isComplete)
    }

    func testVerticalVideo() {
        var tall = video(1920, only: true), wide = video(1080, only: true)
        tall.width = 1080
        wide.width = 1920
        XCTAssertEqual(stream(videoOnly: [tall]).isVertical, true)
        XCTAssertEqual(stream(videoOnly: [wide]).isVertical, false)
        XCTAssertNil(stream(hls: "https://x/m.m3u8").isVertical)
    }
}
