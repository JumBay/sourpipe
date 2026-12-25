import AppIntents

/// Playback by Siri and Shortcuts. These need no entitlement, so they also work in a car whose
/// screen does not show the app: a Shortcuts automation can run one when CarPlay connects.
/// They play sound only, and never open the app.

struct IntentFailure: Error, CustomLocalizedStringResourceConvertible {
    let localizedStringResource: LocalizedStringResource
    init(_ message: LocalizedStringResource) { localizedStringResource = message }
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
        return .result()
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

struct SourPipeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ResumePlaybackIntent(),
                    phrases: ["Resume \(.applicationName)", "Continue \(.applicationName)"],
                    shortTitle: "Resume", systemImageName: "play.fill")
        AppShortcut(intent: PlayPlaylistIntent(),
                    phrases: ["Play \(\.$playlist) in \(.applicationName)",
                              "Play \(\.$playlist) with \(.applicationName)"],
                    shortTitle: "Play a playlist", systemImageName: "music.note.list")
        AppShortcut(intent: PlayDownloadsIntent(),
                    phrases: ["Play my downloads in \(.applicationName)",
                              "Play \(.applicationName) downloads"],
                    shortTitle: "Play downloads", systemImageName: "arrow.down.circle")
    }
}
