import AppIntents

/// Playback by Siri and Shortcuts. These need no entitlement, so they also work in a car whose
/// screen does not show the app: a Shortcuts automation can run one when CarPlay connects.
/// They play sound only, and never open the app.

struct IntentFailure: Error, CustomLocalizedStringResourceConvertible {
    let localizedStringResource: LocalizedStringResource
    init(_ message: LocalizedStringResource) { localizedStringResource = message }
}

/// Siri asks what to look for: Apple allows no free text in the phrase itself.
struct SearchAndPlayIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Search and play"
    static let description = IntentDescription(
        "Plays the first video found, as audio. The next ones follow, so skipping tries another.")
    static var parameterSummary: some ParameterSummary { Summary("Search and play \(\.$query)") }

    @Parameter(title: "Search text", requestValueDialog: "What do you want to listen to?")
    var query: String

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppModel.shared
        guard NetworkStatus.shared.isOnline else {
            throw IntentFailure("There is no network. Your downloads still play.")
        }
        let videos = try await model.videos(for: query)
        guard let first = videos.first else {
            throw IntentFailure("SourPipe found nothing for that.")
        }
        model.player.playPlaylist(videos, mode: .background)
        try await model.player.waitUntilPlaying()
        return .result(dialog: "Playing \(first.name)")
    }
}

struct ResumePlaybackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Resume playback"
    static let description = IntentDescription("Goes on with what SourPipe played last, as audio.")

    @MainActor func perform() async throws -> some IntentResult {
        let player = AppModel.shared.player
        guard player.current != nil || player.savedQueue != nil else {
            throw IntentFailure("Nothing was played in SourPipe yet.")
        }
        if !player.isPlaying { player.resumePlaying() }
        try await player.waitUntilPlaying()
        return .result()
    }
}

struct PlayPlaylistIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play a playlist"
    static let description = IntentDescription("Plays one of your SourPipe playlists, as audio.")
    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$playlist)") { \.$shuffled }
    }

    @Parameter(title: "Playlist") var playlist: PlaylistEntity
    @Parameter(title: "Shuffle", default: false) var shuffled: Bool

    @MainActor func perform() async throws -> some IntentResult {
        let model = AppModel.shared
        guard let items = model.store.library.playlists.first(where: { $0.id == playlist.id })?.items,
              !items.isEmpty else {
            throw IntentFailure("This playlist is empty.")
        }
        model.player.playPlaylist(items, shuffled: shuffled, mode: .background)
        try await model.player.waitUntilPlaying()
        return .result()
    }
}

struct PlayDownloadsIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play downloads"
    static let description = IntentDescription("Plays what SourPipe downloaded, as audio. Works offline.")
    static var parameterSummary: some ParameterSummary {
        Summary("Play downloads") { \.$shuffled }
    }

    @Parameter(title: "Shuffle", default: true) var shuffled: Bool

    @MainActor func perform() async throws -> some IntentResult {
        let model = AppModel.shared
        let items = model.store.library.downloadedItems(offline: model.store.offline)
        guard !items.isEmpty else { throw IntentFailure("Nothing is downloaded in SourPipe yet.") }
        model.player.playPlaylist(items, shuffled: shuffled, mode: .background)
        try await model.player.waitUntilPlaying()
        return .result()
    }
}

extension PlayerController {
    /// iOS may suspend the app once an intent returns, unless it is heard by then. An intent has
    /// thirty seconds, a request from Siri about ten.
    func waitUntilPlaying(seconds: Int = 20) async throws {
        for _ in 0..<seconds * 4 {
            if state == .ready, isPlaying { return }
            if case .failed = state {
                guard hasNext else { throw IntentFailure("SourPipe could not play this video.") }
                next()
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
    }
}

extension AppModel {
    /// What a voice search plays: the first video found, then the next ones, so that skipping tries
    /// another. Does not wait for `start()`: the list of services is only for the screen.
    func videos(for query: String) async throws -> [InfoItem] {
        let settings = store.library.settings
        try? await Extractor.configure(language: settings.language, country: settings.country)
        let found = try await Extractor.search(serviceId: settings.serviceId, query: query,
                                               filter: nil).items
        let videos = found.filter { $0.type == .stream && !$0.isLive && $0.isShort != true }
        if !videos.isEmpty { store.library.recordSearch(query) }
        return Array(videos.prefix(10))
    }
}

struct PlaylistEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Playlist"
    static let defaultQuery = PlaylistQuery()

    let id: UUID
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(_ playlist: LocalPlaylist) {
        id = playlist.id
        name = playlist.name
    }
}

struct PlaylistQuery: EntityStringQuery {
    @MainActor private var all: [PlaylistEntity] {
        AppModel.shared.store.library.playlists.map(PlaylistEntity.init)
    }

    @MainActor func entities(for identifiers: [UUID]) async throws -> [PlaylistEntity] {
        all.filter { identifiers.contains($0.id) }
    }

    @MainActor func entities(matching string: String) async throws -> [PlaylistEntity] {
        all.filter { $0.name.localizedCaseInsensitiveContains(string) }
    }

    @MainActor func suggestedEntities() async throws -> [PlaylistEntity] { all }
}

/// The French phrases are in fr.lproj/AppShortcuts.strings, one for each phrase here. Siri may keep
/// "search in …" and "play … on …" for its own search and media requests, and answer that the app
/// does not support them: hence the phrases that start with the app or sound like neither.
struct SourPipeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SearchAndPlayIntent(),
                    phrases: ["\(.applicationName) search",
                              "New \(.applicationName) search",
                              "Ask \(.applicationName)",
                              "Search in \(.applicationName)",
                              "Search with \(.applicationName)",
                              "Listen to something in \(.applicationName)"],
                    shortTitle: "Search and play", systemImageName: "magnifyingglass")
        AppShortcut(intent: PlayPlaylistIntent(),
                    phrases: ["\(.applicationName) playlist \(\.$playlist)",
                              "Play \(\.$playlist) in \(.applicationName)",
                              "Play the playlist \(\.$playlist) in \(.applicationName)",
                              "Play a playlist in \(.applicationName)"],
                    shortTitle: "Play a playlist", systemImageName: "music.note.list")
        AppShortcut(intent: PlayDownloadsIntent(),
                    phrases: ["\(.applicationName) downloads",
                              "Play my downloads in \(.applicationName)",
                              "Play \(.applicationName) downloads"],
                    shortTitle: "Play downloads", systemImageName: "arrow.down.circle")
        AppShortcut(intent: ResumePlaybackIntent(),
                    phrases: ["\(.applicationName) resume", "Resume \(.applicationName)",
                              "Continue \(.applicationName)"],
                    shortTitle: "Resume playback", systemImageName: "play.fill")
    }
}
