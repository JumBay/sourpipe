import Foundation

/// What YouTube's About panel says of a channel, with its uploads split by kind. A field that
/// YouTube did not give is nil, and is not shown.
public struct ChannelAbout: Equatable {
    public struct Link: Equatable, Hashable {
        public var title: String
        public var text: String
        public var url: URL
    }

    /// As YouTube writes it: "Feb 19, 2012".
    public var joined: String?
    public var country: String?
    public var viewCount: Int64?
    /// Every public upload: long videos, Shorts, past live streams and members-only videos.
    public var videoCount: Int64?
    public var links: [Link] = []

    public init() {}
}

/// Uploads by kind, from the playlists YouTube keeps for each channel.
public struct ChannelUploads: Equatable {
    public var videos: Int64
    public var shorts: Int64
    public var streams: Int64

    public init(videos: Int64, shorts: Int64, streams: Int64) {
        self.videos = videos
        self.shorts = shorts
        self.streams = streams
    }

    /// The playlists only reach back over a channel's last 20,000 uploads, so past that their
    /// counts are too low.
    public var isComplete: Bool { total < 19_900 }

    public var total: Int64 { videos + shorts + streams }
}

/// The views that half of a channel's latest uploads of one kind passed. A median, as one video
/// that takes off would pull a mean far from what the channel usually gets.
public struct MedianViews: Equatable {
    /// The latest uploads looked at, like the sponsor count.
    public static let limit = 30
    /// Below this, a median says more about each video than about the channel.
    public static let minimum = 5

    public let views: Int64
    /// How many uploads it was taken from: fewer than `limit` when the channel has no more.
    public let count: Int

    /// From the views of each upload, newest first. nil when there are too few.
    public init?(_ latest: [Int64]) {
        let sorted = latest.prefix(Self.limit).sorted()
        guard sorted.count >= Self.minimum else { return nil }
        let middle = sorted.count / 2
        views = sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
        count = sorted.count
    }
}

/// One of the playlists YouTube keeps for each channel, as far as its first page tells.
public struct UploadList: Equatable {
    /// nil when YouTube did not say.
    public var count: Int64?
    /// Views of up to 100 uploads, newest first, as rounded as YouTube shows them ("4.4K"). An
    /// upload without a view count, such as a premiere to come, is left out.
    public var views: [Int64]

    public init(count: Int64?, views: [Int64] = []) {
        self.count = count
        self.views = views
    }
}

/// What a channel's playlists say together. Past lives are counted, but have no median.
public struct ChannelNumbers: Equatable {
    /// nil unless all three counts are known and complete.
    public let uploads: ChannelUploads?
    public let videoViews: MedianViews?
    public let shortViews: MedianViews?

    /// A list is nil when its request failed.
    public init(videos: UploadList?, shorts: UploadList?, streams: UploadList?) {
        if let videos = videos?.count, let shorts = shorts?.count, let streams = streams?.count {
            let uploads = ChannelUploads(videos: videos, shorts: shorts, streams: streams)
            self.uploads = uploads.isComplete ? uploads : nil
        } else {
            uploads = nil
        }
        videoViews = videos.flatMap { MedianViews($0.views) }
        shortViews = shorts.flatMap { MedianViews($0.views) }
    }
}

/// The requests behind `ChannelAbout` and `ChannelNumbers`. NewPipeExtractor reads neither, and
/// its channel and playlist pages weigh hundreds of kilobytes where these answers, cut down by
/// `fields`, take 30 at most.
public enum YouTubeChannelAPI {
    public enum UploadKind: String, CaseIterable {
        case videos = "UULF", shorts = "UUSH", streams = "UULV"
    }

    /// The "UC…" ID in a channel's address. Handles (`/@name`) do not hold it.
    public static func channelID(in url: String) -> String? {
        guard let range = url.range(of: #"/channel/UC[A-Za-z0-9_-]{22}(?![A-Za-z0-9_-])"#,
                                    options: .regularExpression) else { return nil }
        return String(url[range].dropFirst("/channel/".count))
    }

    /// The ID in a video's watch address.
    public static func videoID(in url: String) -> String? {
        guard let components = URLComponents(string: url),
              components.host?.hasSuffix("youtube.com") == true,
              let id = components.queryItems?.first(where: { $0.name == "v" })?.value,
              id.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil else {
            return nil
        }
        return id
    }

    public static func aboutRequest(channelID: String) -> URLRequest? {
        request(["continuation": aboutToken(channelID: channelID)],
                fields: "onResponseReceivedEndpoints(appendContinuationItemsAction(continuationItems("
                    + "aboutChannelRenderer(metadata(aboutChannelViewModel(country,viewCountText,"
                    + "joinedDateText(content),videoCountText,links(channelExternalLinkViewModel("
                    + "title(content),link(content,commandRuns(onTap(innertubeCommand("
                    + "urlEndpoint(url)))))))))))))")
    }

    public static func uploadsRequest(channelID: String, kind: UploadKind) -> URLRequest? {
        func nested(_ path: String, _ field: String) -> String {
            path.split(separator: "/").reversed().reduce(field) { "\($1)(\($0))" }
        }
        let parts = "metadataParts/text"
        let item: String?
        switch kind {
        case .videos:
            item = nested("lockupViewModel/metadata/lockupMetadataViewModel/metadata/"
                + "contentMetadataViewModel/metadataRows/" + parts, "content")
        case .shorts:
            item = nested("richGridRenderer/contents/richItemRenderer/content/"
                + "shortsLockupViewModel/overlayMetadata/secondRow/" + parts, "content")
        case .streams:
            item = nil // Only counted.
        }
        let list = item.map {
            "," + nested("contents/twoColumnBrowseResultsRenderer/tabs/tabRenderer/content/"
                + "sectionListRenderer/contents/itemSectionRenderer/contents", $0)
        }
        return request(["browseId": "VL" + kind.rawValue + channelID.dropFirst(2)],
                       fields: "header(playlistHeaderRenderer(numVideosText)),alerts" + (list ?? ""))
    }

    private static func request(_ body: [String: Any], fields: String) -> URLRequest? {
        YouTubeInnertube.request("browse", body,
                                 client: ["clientName": "WEB", "clientVersion": "2.20261120.01.00"],
                                 fields: fields)
    }

    /// The token that opens the About panel, which YouTube puts in the channel page: a protobuf
    /// holding the channel ID and a panel ID, whose value does not matter. Building it saves
    /// fetching that page.
    static func aboutToken(channelID: String) -> String {
        func field(_ tag: [UInt8], _ value: [UInt8]) -> [UInt8] { tag + [UInt8(value.count)] + value }
        func base64(_ bytes: [UInt8]) -> String {
            Data(bytes).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
        }
        let panel = field([0x0a], Array("00000000-0000-0000-0000-000000000000".utf8))
        let section = field([0xf2, 0x06], field([0x1a], field([0x9a, 0x01], panel)))
        let parameters = base64(section).replacingOccurrences(of: "=", with: "%3D")
        return base64(field([0xe2, 0xa9, 0x85, 0xb2, 0x02],
                            field([0x12], Array(channelID.utf8)) + field([0x1a], Array(parameters.utf8))))
    }

    // MARK: Answers

    private struct Text: Decodable { var content: String? }

    private struct AboutResponse: Decodable {
        struct Endpoint: Decodable { var appendContinuationItemsAction: Action? }
        struct Action: Decodable { var continuationItems: [Item]? }
        struct Item: Decodable { var aboutChannelRenderer: Renderer? }
        struct Renderer: Decodable { var metadata: Metadata? }
        struct Metadata: Decodable { var aboutChannelViewModel: Model? }
        struct Model: Decodable {
            var country: String?
            var viewCountText: String?
            var videoCountText: String?
            var joinedDateText: Text?
            var links: [LinkHolder]?
        }
        struct LinkHolder: Decodable { var channelExternalLinkViewModel: Link? }
        struct Link: Decodable {
            var title: Text?
            var link: Target?
        }
        struct Target: Decodable {
            var content: String?
            var commandRuns: [Run]?
        }
        struct Run: Decodable { var onTap: Tap? }
        struct Tap: Decodable { var innertubeCommand: Command? }
        struct Command: Decodable { var urlEndpoint: URLEndpoint? }
        struct URLEndpoint: Decodable { var url: String? }
        var onResponseReceivedEndpoints: [Endpoint]?
    }

    public static func about(from data: Data) throws -> ChannelAbout? {
        let response = try JSONDecoder().decode(AboutResponse.self, from: data)
        let model = (response.onResponseReceivedEndpoints ?? [])
            .flatMap { $0.appendContinuationItemsAction?.continuationItems ?? [] }
            .compactMap { $0.aboutChannelRenderer?.metadata?.aboutChannelViewModel }.first
        guard let model else { return nil }
        var about = ChannelAbout()
        if let joined = model.joinedDateText?.content, joined.hasPrefix("Joined ") {
            about.joined = String(joined.dropFirst("Joined ".count))
        }
        about.country = model.country
        about.viewCount = count(in: model.viewCountText)
        about.videoCount = count(in: model.videoCountText)
        about.links = (model.links ?? []).compactMap { holder in
            guard let link = holder.channelExternalLinkViewModel, let text = link.link?.content,
                  let url = target(text: text, tap: link.link?.commandRuns?.first?.onTap?
                      .innertubeCommand?.urlEndpoint?.url) else { return nil }
            return ChannelAbout.Link(title: link.title?.content ?? text, text: text, url: url)
        }
        return about
    }

    /// YouTube sends outside links through its own redirect page; this goes straight to them.
    private static func target(text: String, tap: String?) -> URL? {
        let components = tap.flatMap(URLComponents.init(string:))
        let link = components?.queryItems?.first { $0.name == "q" }?.value ?? tap ?? "https://" + text
        guard let url = URL(string: link), url.scheme == "https" || url.scheme == "http" else {
            return nil
        }
        return url
    }

    private struct PlaylistResponse: Decodable {
        struct Header: Decodable { var playlistHeaderRenderer: Renderer? }
        struct Renderer: Decodable { var numVideosText: Runs? }
        struct Runs: Decodable { var runs: [Run]? }
        struct Run: Decodable { var text: String? }
        struct Alert: Decodable { var alertRenderer: AlertRenderer? }
        struct AlertRenderer: Decodable { var text: Runs? }
        var header: Header?
        var alerts: [Alert]?
    }

    public static func uploadList(from data: Data) throws -> UploadList {
        UploadList(count: try uploadCount(from: data), views: try uploadViews(from: data))
    }

    private static func uploadViews(from data: Data) throws -> [Int64] {
        /// Every text under a value, in order.
        func texts(_ value: Any) -> [String] {
            if let object = value as? [String: Any] {
                return (object["content"] as? String).map { [$0] } ?? object.values.flatMap(texts)
            }
            return (value as? [Any])?.flatMap(texts) ?? []
        }
        func views(_ value: Any) -> [Int64] {
            guard let object = value as? [String: Any] else {
                return (value as? [Any])?.flatMap(views) ?? []
            }
            if let item = object["lockupViewModel"] ?? object["shortsLockupViewModel"] {
                // Last, as the channel's name comes before, and could read like a view count.
                return texts(item).compactMap(viewCount(in:)).suffix(1)
            }
            return object.values.flatMap(views)
        }
        return views(try JSONSerialization.jsonObject(with: data))
    }

    /// "4.4K views" -> 4400, "No views" -> 0. nil for any other text, as "3 waiting" or "2 days ago".
    static func viewCount(in text: String) -> Int64? {
        if text == "No views" { return 0 }
        guard text.range(of: #"^[0-9][0-9.,]*[KMB]? views?$"#, options: .regularExpression) != nil,
              let number = text.split(separator: " ").first else { return nil }
        let scale: Double = ["K": 1e3, "M": 1e6, "B": 1e9][number.suffix(1)] ?? 1
        return Double(number.filter { $0.isNumber || $0 == "." }).map { Int64(($0 * scale).rounded()) }
    }

    /// nil when the answer does not say. A channel with none of a kind has no such playlist: 0.
    private static func uploadCount(from data: Data) throws -> Int64? {
        let response = try JSONDecoder().decode(PlaylistResponse.self, from: data)
        func text(_ runs: PlaylistResponse.Runs?) -> String {
            (runs?.runs ?? []).compactMap(\.text).joined()
        }
        if let count = count(in: text(response.header?.playlistHeaderRenderer?.numVideosText)) {
            return count
        }
        let isMissing = (response.alerts ?? [])
            .contains { text($0.alertRenderer?.text).contains("does not exist") }
        return isMissing ? 0 : nil
    }

    /// "1,024 videos" -> 1024, "No views" -> 0.
    private static func count(in text: String?) -> Int64? {
        guard let text else { return nil }
        if text.hasPrefix("No ") { return 0 }
        return Int64(text.prefix { $0.isNumber || $0 == "," }.filter(\.isNumber))
    }
}
