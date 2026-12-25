import Intents

/// "Play … on SourPipe" in one sentence. Unlike the shortcuts of PlaybackIntents, it takes any words,
/// but needs the Siri capability on an App ID of one's own: `SOURPIPE_SIRI=YES` says the build has it.
@MainActor
final class SiriMedia: NSObject {
    static let shared = SiriMedia()
    static var isAvailable: Bool {
        Bundle.main.object(forInfoDictionaryKey: "SourPipeSiri") as? String == "YES"
    }

    private enum Choice {
        case items([InfoItem])
        case search(String)
    }

    /// Chosen while resolving, played when Siri hands the request over.
    private var chosen: [String: Choice] = [:]

    /// Asking without the capability stops the app.
    func start() {
        guard Self.isAvailable else { return }
        INPreferences.requestSiriAuthorization { status in
            NSLog("[siri] authorization %ld", status.rawValue)
            guard status == .authorized else { return }
            Task { @MainActor in Self.shared.shareNames() }
        }
    }

    /// Siri hears a name better when it knows it exists.
    private func shareNames() {
        let names = AppModel.shared.store.library.playlists.map(\.name)
        INVocabulary.shared().setVocabularyStrings(NSOrderedSet(array: names),
                                                   of: .mediaPlaylistTitle)
    }

    private func choice(for intent: INPlayMediaIntent) -> (name: String, choice: Choice) {
        let model = AppModel.shared
        let library = model.store.library
        let search = intent.mediaSearch
        let names = [search?.mediaName, search?.artistName, search?.albumName]
            + (search?.genreNames ?? []) + (search?.moodNames ?? [])
        let request = VoiceRequest(names: names, isPlaylist: search?.mediaType == .playlist,
                                   playlists: library.playlists)
        NSLog("[siri] asked for %@", "\(request)")
        switch request {
        case .resume:
            if let saved = model.player.savedQueue, let current = saved.current {
                return (current.name, .items(Array(saved.items[saved.index...])))
            }
            return ("SourPipe", .items(library.downloadedItems(offline: model.store.offline)))
        case .downloads:
            return ("Downloads", .items(library.downloadedItems(offline: model.store.offline)))
        case .playlist(let id):
            let playlist = library.playlists.first { $0.id == id }
            return (playlist?.name ?? "Playlist", .items(playlist?.items ?? []))
        case .search(let query):
            return (query, .search(query))
        }
    }
}

extension SiriMedia: @preconcurrency INPlayMediaIntentHandling {
    func resolveMediaItems(for intent: INPlayMediaIntent,
                           with completion: @escaping ([INPlayMediaMediaItemResolutionResult]) -> Void) {
        let (name, choice) = choice(for: intent)
        let id: String
        var artist: String?
        switch choice {
        case .items(let items):
            guard let first = items.first else {
                return completion([.unsupported(forReason: .unsupportedMediaType)])
            }
            id = first.url
            artist = first.uploaderName
        case .search(let query):
            // Siri shows nothing while it waits for an answer: take the words now, search after.
            guard NetworkStatus.shared.isOnline else {
                return completion([.unsupported(forReason: .serviceUnavailable)])
            }
            id = "search:" + query
        }
        chosen = [id: choice]
        completion([.success(with: INMediaItem(identifier: id, title: name, type: .music,
                                               artwork: nil, artist: artist))])
    }

    func handle(intent: INPlayMediaIntent, completion: @escaping (INPlayMediaIntentResponse) -> Void) {
        let player = AppModel.shared.player
        switch intent.mediaItems?.first?.identifier.flatMap({ chosen[$0] }) {
        case nil:
            completion(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
        case .search(let query):
            player.searchAndPlay(query)
            completion(INPlayMediaIntentResponse(code: .success, userActivity: nil))
        case .items(let items):
            player.playPlaylist(items, shuffled: intent.playShuffled ?? false, mode: .background)
            Task {
                do {
                    try await player.waitUntilPlaying(seconds: 8)
                    completion(INPlayMediaIntentResponse(code: .success, userActivity: nil))
                } catch {
                    completion(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
                }
            }
        }
    }
}
