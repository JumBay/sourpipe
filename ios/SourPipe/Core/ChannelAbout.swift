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
    public var isComplete: Bool { videos + shorts + streams < 19_900 }
}

/// The two requests behind `ChannelAbout` and `ChannelUploads`. NewPipeExtractor reads neither, and
/// its channel and playlist pages weigh hundreds of kilobytes where these answers, cut down by
/// `fields`, take a few.
public enum YouTubeChannelAPI {
    public enum UploadKind: String, CaseIterable {
        case videos = "UULF", shorts = "UUSH", streams = "UULV"
    }

    private static let endpoint = "https://www.youtube.com/youtubei/v1/browse"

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
        request(["browseId": "VL" + kind.rawValue + channelID.dropFirst(2)],
                fields: "header(playlistHeaderRenderer(numVideosText)),alerts")
    }

    private static func request(_ body: [String: Any], fields: String) -> URLRequest? {
        var components = URLComponents(string: endpoint)
        components?.queryItems = [URLQueryItem(name: "prettyPrint", value: "false"),
                                  URLQueryItem(name: "fields", value: fields)]
        guard let url = components?.url else { return nil }
        var body = body
        // Always in English, whatever the app's language: the answers are text to read.
        body["context"] = ["client": ["clientName": "WEB", "clientVersion": "2.20261120.01.00",
                                      "hl": "en", "gl": "US"]]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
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

    /// nil when the answer does not say. A channel with none of a kind has no such playlist: 0.
    public static func uploadCount(from data: Data) throws -> Int64? {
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
