import Foundation

public enum SkipMode: String, Codable, CaseIterable {
    case off, offer, automatic
}

public enum SponsorCategory: String, Codable, CaseIterable, Identifiable {
    case sponsor, selfpromo, interaction, intro, outro, preview, filler
    case musicOfftopic = "music_offtopic"
    case highlight = "poi_highlight"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .sponsor: return "Sponsor"
        case .selfpromo: return "Self-promotion"
        case .interaction: return "Interaction reminder"
        case .intro: return "Intro"
        case .outro: return "Outro"
        case .preview: return "Preview or recap"
        case .filler: return "Filler"
        case .musicOfftopic: return "Non-music section"
        case .highlight: return "Highlight"
        }
    }

    public var defaultMode: SkipMode {
        switch self {
        case .sponsor: return .automatic
        case .selfpromo, .interaction, .highlight: return .offer
        default: return .off
        }
    }
}

public struct SponsorSegment: Codable, Hashable, Identifiable {
    public var uuid: String
    public var category: SponsorCategory
    public var isHighlight: Bool
    public var start: Double
    public var end: Double
    public var id: String { uuid }

    public init(uuid: String, category: SponsorCategory, isHighlight: Bool = false,
                start: Double, end: Double) {
        self.uuid = uuid
        self.category = category
        self.isHighlight = isHighlight
        self.start = start
        self.end = end
    }
}

public struct SponsorBlockSettings: Codable, Equatable {
    public static let defaultServer = "https://sponsor.ajay.app/api/"

    public var server = SponsorBlockSettings.defaultServer
    public var modes: [String: SkipMode] = [:]
    /// Uploader names, matching the whitelist in a Tubular backup.
    public var whitelist: [String] = []
    /// A skip button cannot be tapped in Picture in Picture or from the lock screen, so "ask"
    /// segments are skipped there instead of playing through.
    public var skipAskedWhenHidden = true

    public init() {}

    public func mode(for category: SponsorCategory) -> SkipMode {
        modes[category.rawValue] ?? category.defaultMode
    }

    enum CodingKeys: CodingKey { case server, modes, whitelist, skipAskedWhenHidden }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        server = try c.decodeIfPresent(String.self, forKey: .server) ?? Self.defaultServer
        modes = try c.decodeIfPresent([String: SkipMode].self, forKey: .modes) ?? [:]
        whitelist = try c.decodeIfPresent([String].self, forKey: .whitelist) ?? []
        skipAskedWhenHidden = try c.decodeIfPresent(Bool.self, forKey: .skipAskedWhenHidden) ?? true
    }
}

public enum SponsorBlockAPI {
    /// The hash prefix means the server never learns which video is being watched.
    public static func url(videoID: String, settings: SponsorBlockSettings) -> URL? {
        let categories = SponsorCategory.allCases.filter { settings.mode(for: $0) != .off }
        guard !categories.isEmpty else { return nil }
        return url(videoID: videoID, server: settings.server, categories: categories.map(\.rawValue),
                   actionTypes: ["skip", "poi"])
    }

    /// Asks for every category, whatever the user skips: a video that only has an intro marked was
    /// looked at by someone, one with nothing at all perhaps never was.
    public static func sponsorCheckURL(videoID: String, server: String) -> URL? {
        url(videoID: videoID, server: server, categories: SponsorCategory.allCases.map(\.rawValue),
            actionTypes: ["skip", "mute", "full", "poi"])
    }

    private static func url(videoID: String, server: String, categories: [String],
                            actionTypes: [String]) -> URL? {
        var base = server.trimmingCharacters(in: .whitespacesAndNewlines)
        if !base.hasSuffix("/") { base += "/" }
        guard var components = URLComponents(
            string: base + "skipSegments/" + SHA256Hash.hex(videoID).prefix(4)) else { return nil }
        func list(_ names: [String]) -> String {
            "[" + names.map { "\"\($0)\"" }.joined(separator: ",") + "]"
        }
        components.queryItems = [
            URLQueryItem(name: "categories", value: list(categories)),
            URLQueryItem(name: "actionTypes", value: list(actionTypes)),
        ]
        return components.url
    }

    private struct Video: Decodable {
        struct Segment: Decodable {
            var category: String
            var actionType: String?
            var segment: [Double]
            var UUID: String
        }
        var videoID: String
        var segments: [Segment]
    }

    /// The response lists every video sharing the prefix; only this video's segments are kept.
    public static func segments(from data: Data, videoID: String) throws -> [SponsorSegment] {
        let videos = try JSONDecoder().decode([Video].self, from: data)
        return videos.filter { $0.videoID == videoID }.flatMap(\.segments).compactMap { raw in
            guard raw.segment.count == 2,
                  let category = SponsorCategory(rawValue: raw.category) else { return nil }
            let isHighlight = raw.actionType == "poi" || category == .highlight
            guard isHighlight || raw.actionType == nil || raw.actionType == "skip" else { return nil }
            return SponsorSegment(uuid: raw.UUID, category: category, isHighlight: isHighlight,
                                  start: raw.segment[0], end: raw.segment[1])
        }.sorted { $0.start < $1.start }
    }

    /// What the database says of one video. Own products ("selfpromo") are not a sponsor.
    public static func sponsorStatus(from data: Data, videoID: String) throws -> SponsorStatus {
        let segments = try JSONDecoder().decode([Video].self, from: data)
            .filter { $0.videoID == videoID }.flatMap(\.segments)
        if segments.isEmpty { return .unknown }
        return segments.contains { $0.category == SponsorCategory.sponsor.rawValue }
            ? .sponsored : .notReported
    }
}

public enum SponsorStatus: String, Codable {
    case sponsored
    /// Someone marked other segments, but no sponsor.
    case notReported
    /// Nobody marked anything: the video may have a sponsor or not.
    case unknown
}

public struct SponsorCheck: Codable, Equatable {
    public var status: SponsorStatus
    public var checkedAt: Date

    public init(status: SponsorStatus, checkedAt: Date) {
        self.status = status
        self.checkedAt = checkedAt
    }

    /// Segments mostly come in a video's first days, so an older video is checked again less often.
    public func isFresh(uploadedAt: Date?, now: Date = Date()) -> Bool {
        let day: TimeInterval = 24 * 3600
        let isOld = uploadedAt.map { now.timeIntervalSince($0) > 30 * day } ?? false
        let lifetime: TimeInterval
        switch status {
        case .sponsored: lifetime = 30 * day
        case .notReported, .unknown: lifetime = isOld ? 14 * day : day
        }
        return now.timeIntervalSince(checkedAt) < lifetime
    }
}

/// How many of a channel's latest videos SponsorBlock reports as sponsored. Never a total for the
/// channel: only the videos counted are known.
public struct SponsorTally: Equatable {
    public static let videoLimit = 30

    public let sponsored: Int
    public let unknown: Int
    public let total: Int

    /// nil when there is nothing to count.
    public init?(_ statuses: [SponsorStatus]) {
        guard !statuses.isEmpty else { return nil }
        total = statuses.count
        sponsored = statuses.filter { $0 == .sponsored }.count
        unknown = statuses.filter { $0 == .unknown }.count
    }

    public var title: String {
        if total == 1 {
            switch (sponsored, unknown) {
            case (1, _): return "The last video is sponsored"
            case (_, 1): return "No sponsor data for the last video"
            default: return "No sponsor in the last video"
            }
        }
        return unknown == total ? "No sponsor data for the last \(total) videos"
            : "\(sponsored) of the last \(total) videos sponsored"
    }

    public var note: String {
        guard unknown > 0, unknown < total else { return "Reported by SponsorBlock users" }
        return "Reported by SponsorBlock users • \(unknown) without data"
    }
}

public enum SkipPlanner {
    public enum Decision: Equatable {
        case none
        case skip(SponsorSegment)
        case offer(SponsorSegment)
    }

    /// `handled` holds segments already skipped or dismissed, so that seeking back into one lets
    /// the user watch it.
    public static func decide(position: Double, segments: [SponsorSegment],
                              settings: SponsorBlockSettings, handled: Set<String>,
                              canShowButton: Bool = true) -> Decision {
        var offer: SponsorSegment?
        for segment in segments where !segment.isHighlight && !handled.contains(segment.uuid) {
            // The margin stops an imprecise seek from landing just before the end and repeating.
            guard position >= segment.start, position < segment.end - 0.3 else { continue }
            switch settings.mode(for: segment.category) {
            case .automatic: return .skip(segment)
            case .offer:
                if !canShowButton && settings.skipAskedWhenHidden { return .skip(segment) }
                if canShowButton { offer = offer ?? segment }
            case .off: break
            }
        }
        return offer.map(Decision.offer) ?? .none
    }
}

public struct DislikeCounts: Codable, Equatable {
    public var likes: Int64?
    public var dislikes: Int64?
}

public enum ReturnYouTubeDislikeAPI {
    public static let defaultServer = "https://returnyoutubedislikeapi.com/"

    public static func url(videoID: String, server: String) -> URL? {
        var base = server.trimmingCharacters(in: .whitespacesAndNewlines)
        if !base.hasSuffix("/") { base += "/" }
        guard var components = URLComponents(string: base + "votes") else { return nil }
        components.queryItems = [URLQueryItem(name: "videoId", value: videoID)]
        return components.url
    }

    public static func counts(from data: Data) throws -> DislikeCounts {
        try JSONDecoder().decode(DislikeCounts.self, from: data)
    }
}
