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
