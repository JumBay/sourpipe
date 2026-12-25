import Foundation

/// Who says that a video is sponsored. Each source only proves a "yes": creators forget to declare,
/// and nobody may have marked the video yet. So there is no value for "not sponsored".
public struct Sponsorship: Equatable {
    /// YouTube's own "Includes paid promotion", which the creator ticks.
    public let isDeclared: Bool
    /// A sponsor segment, or the whole video, marked by SponsorBlock users.
    public let isReported: Bool

    /// nil when neither says so.
    public init?(isDeclared: Bool, isReported: Bool) {
        guard isDeclared || isReported else { return nil }
        self.isDeclared = isDeclared
        self.isReported = isReported
    }

    public var source: String {
        switch (isDeclared, isReported) {
        case (true, true): return "Declared on YouTube, reported by SponsorBlock users"
        case (true, false): return "Paid promotion declared on YouTube"
        default: return "Reported by SponsorBlock users"
        }
    }
}

/// YouTube's "Includes paid promotion" notice for one video. NewPipeExtractor does not read it.
public enum YouTubePaidPromotionAPI {
    /// The Android app's player answer, cut down by `fields` to a few hundred bytes: the web one
    /// wants a number that changes with each release of YouTube's player.
    public static func request(videoID: String) -> URLRequest? {
        YouTubeInnertube.request(
            "player", ["videoId": videoID],
            client: ["clientName": "ANDROID", "clientVersion": "20.10.38", "androidSdkVersion": 34],
            fields: "playerOverlayLayerRenderers(playerOverlayLayerRenderer("
                + "featurePlayerOverlayRenderers(featurePlayerOverlayRenderer(content("
                + "elementRenderer(compatibilityOptions(paidContentOverlayElementRendererOptions"
                + ")))))))")
    }

    /// False also when YouTube did not say, as for a video it refuses to play.
    public static func isDeclared(in data: Data) throws -> Bool {
        func holdsNotice(_ value: Any) -> Bool {
            if let object = value as? [String: Any] {
                return object["paidContentOverlayElementRendererOptions"] != nil
                    || object.values.contains(where: holdsNotice)
            }
            return (value as? [Any])?.contains(where: holdsNotice) ?? false
        }
        return holdsNotice(try JSONSerialization.jsonObject(with: data))
    }
}

/// YouTube's internal API, asked only for the fields named.
enum YouTubeInnertube {
    static func request(_ endpoint: String, _ body: [String: Any], client: [String: Any],
                        fields: String) -> URLRequest? {
        var components = URLComponents(string: "https://www.youtube.com/youtubei/v1/" + endpoint)
        components?.queryItems = [URLQueryItem(name: "prettyPrint", value: "false"),
                                  URLQueryItem(name: "fields", value: fields)]
        guard let url = components?.url else { return nil }
        var body = body
        // Always in English, whatever the app's language: some answers are text to read.
        body["context"] = ["client": client.merging(["hl": "en", "gl": "US"]) { $1 }]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }
}
