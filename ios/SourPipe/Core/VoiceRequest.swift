import Foundation

/// What someone asked Siri to play, from the words it understood.
public enum VoiceRequest: Equatable {
    /// Nothing named: "play something".
    case resume
    case downloads
    case playlist(UUID)
    case search(String)

    /// `names` are the title, artist, album and so on, in the order they make a search.
    public init(names: [String?], isPlaylist: Bool = false, playlists: [LocalPlaylist]) {
        var words: [String] = []
        for name in names.compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) })
        where !name.isEmpty && !words.contains(where: { Self.plain($0) == Self.plain(name) }) {
            words.append(name)
        }
        guard !words.isEmpty else { self = .resume; return }
        let query = words.joined(separator: " ")
        var name = Self.plain(query)
        if Self.downloadNames.contains(name) { self = .downloads; return }
        let saysPlaylist = name.hasPrefix("playlist ")
        if saysPlaylist { name = String(name.dropFirst("playlist ".count)) }
        let filled = playlists.filter { !$0.items.isEmpty }
        if let same = filled.first(where: { Self.plain($0.name) == name }) {
            self = .playlist(same.id)
        } else if isPlaylist || saysPlaylist,
                  let close = filled.first(where: { Self.plain($0.name).contains(name) }) {
            self = .playlist(close.id)
        } else {
            self = .search(query)
        }
    }

    private static let downloadNames: Set<String> = [
        "downloads", "my downloads", "downloaded videos",
        "telechargements", "mes telechargements", "les telechargements",
    ]

    private static func plain(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
