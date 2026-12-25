import Foundation

/// The community databases Tubular and PipePipe use. Failures only mean the extras are missing, so
/// they are logged and never interrupt playback.
enum CommunityServices {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        return URLSession(configuration: configuration)
    }()

    static func segments(videoID: String, settings: SponsorBlockSettings) async -> [SponsorSegment] {
        guard let url = SponsorBlockAPI.url(videoID: videoID, settings: settings) else { return [] }
        do {
            let (data, response) = try await session.data(from: url)
            // 404 is how the API says that no video with this prefix has segments.
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            return try SponsorBlockAPI.segments(from: data, videoID: videoID)
        } catch {
            NSLog("[sponsorblock] %@", error.localizedDescription)
            return []
        }
    }

    /// nil when the server gave no answer.
    static func sponsorStatus(videoID: String, server: String) async -> SponsorStatus? {
        guard let url = SponsorBlockAPI.sponsorCheckURL(videoID: videoID, server: server) else {
            return nil
        }
        do {
            let (data, response) = try await session.data(from: url)
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200: return try SponsorBlockAPI.sponsorStatus(from: data, videoID: videoID)
            case 404: return .unknown
            default: return nil
            }
        } catch {
            NSLog("[sponsorblock] %@", error.localizedDescription)
            return nil
        }
    }

    /// Whether YouTube shows its "Includes paid promotion" notice on the video.
    static func declaresPaidPromotion(videoID: String) async -> Bool {
        guard let request = YouTubePaidPromotionAPI.request(videoID: videoID) else { return false }
        do {
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return false }
            return try YouTubePaidPromotionAPI.isDeclared(in: data)
        } catch {
            NSLog("[sponsorship] %@", error.localizedDescription)
            return false
        }
    }

    static func dislikes(videoID: String, server: String) async -> DislikeCounts? {
        guard let url = ReturnYouTubeDislikeAPI.url(videoID: videoID, server: server) else { return nil }
        do {
            let (data, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try ReturnYouTubeDislikeAPI.counts(from: data)
        } catch {
            NSLog("[dislikes] %@", error.localizedDescription)
            return nil
        }
    }
}

/// Which of a channel's latest videos SponsorBlock reports as sponsored. Answers are kept on disk,
/// so that opening a channel again asks only for new videos and old answers.
actor SponsorChecks {
    static let shared = SponsorChecks()

    struct Video: Hashable {
        let id: String
        let uploadedAt: Date?
    }

    private static let requestsAtOnce = 4
    private static let keptFor: TimeInterval = 60 * 24 * 3600
    private static var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("sponsor-checks.json")
    }

    private lazy var checks: [String: SponsorCheck] = {
        guard let data = try? Data(contentsOf: Self.cacheURL) else { return [:] }
        return (try? JSONDecoder().decode([String: SponsorCheck].self, from: data)) ?? [:]
    }()

    /// nil when the server could not be reached for some of the videos: a partial count would look
    /// like a low one. What did arrive is kept for the next try.
    func tally(of videos: [Video], server: String) async -> SponsorTally? {
        let missing = videos.filter { checks[$0.id]?.isFresh(uploadedAt: $0.uploadedAt) != true }
        if !missing.isEmpty {
            var queue = missing[...]
            await withTaskGroup(of: (String, SponsorStatus?).self) { group in
                func addNext() {
                    guard !Task.isCancelled, let video = queue.popFirst() else { return }
                    group.addTask {
                        (video.id, await CommunityServices.sponsorStatus(videoID: video.id,
                                                                         server: server))
                    }
                }
                for _ in 0..<Self.requestsAtOnce { addNext() }
                for await (id, status) in group {
                    if let status { checks[id] = SponsorCheck(status: status, checkedAt: Date()) }
                    else { queue = [] } // The server fails or refuses: do not insist.
                    addNext()
                }
            }
            save()
        }
        let statuses = videos.compactMap { checks[$0.id]?.status }
        return statuses.count == videos.count ? SponsorTally(statuses) : nil
    }

    /// What SponsorBlock says of one video, from the same saved answers.
    func isReported(_ video: Video, server: String) async -> Bool {
        await tally(of: [video], server: server)?.sponsored == 1
    }

    private func save() {
        checks = checks.filter { Date().timeIntervalSince($0.value.checkedAt) < Self.keptFor }
        guard let data = try? JSONEncoder().encode(checks) else { return }
        try? data.write(to: Self.cacheURL, options: .atomic)
    }
}

/// The About panel and upload counts of a YouTube channel. Extras too: the page shows without them.
enum ChannelServices {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        return URLSession(configuration: configuration)
    }()

    static func about(channelID: String) async -> ChannelAbout? {
        await fetch(YouTubeChannelAPI.aboutRequest(channelID: channelID),
                    parse: YouTubeChannelAPI.about(from:))
    }

    /// nil unless all three counts are known and complete.
    static func uploads(channelID: String) async -> ChannelUploads? {
        @Sendable func count(_ kind: YouTubeChannelAPI.UploadKind) async -> Int64? {
            await fetch(YouTubeChannelAPI.uploadsRequest(channelID: channelID, kind: kind),
                        parse: YouTubeChannelAPI.uploadCount(from:))
        }
        async let videos = count(.videos)
        async let shorts = count(.shorts)
        async let streams = count(.streams)
        guard let videos = await videos, let shorts = await shorts,
              let streams = await streams else { return nil }
        let uploads = ChannelUploads(videos: videos, shorts: shorts, streams: streams)
        return uploads.isComplete ? uploads : nil
    }

    private static func fetch<T>(_ request: URLRequest?, parse: (Data) throws -> T?) async -> T? {
        guard let request else { return nil }
        do {
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try parse(data)
        } catch {
            NSLog("[channel] %@", error.localizedDescription)
            return nil
        }
    }
}
