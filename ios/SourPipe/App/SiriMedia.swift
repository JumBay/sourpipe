import Intents

/// "Play … on SourPipe" in one sentence. Unlike the shortcuts of PlaybackIntents, it takes any words,
/// but needs the Siri capability on an App ID of one's own: `SOURPIPE_SIRI=YES` says the build has it.
@MainActor
final class SiriMedia: NSObject {
    static let shared = SiriMedia()
    static var isAvailable: Bool {
        Bundle.main.object(forInfoDictionaryKey: "SourPipeSiri") as? String == "YES"
    }

    /// Found while resolving, played when Siri hands the request over.
    private var found: [String: [InfoItem]] = [:]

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

    private func items(for intent: INPlayMediaIntent) async throws -> (name: String, items: [InfoItem]) {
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
                return (current.name, Array(saved.items[saved.index...]))
            }
            return ("SourPipe", library.downloadedItems(offline: model.store.offline))
        case .downloads:
            return ("Downloads", library.downloadedItems(offline: model.store.offline))
        case .playlist(let id):
            let playlist = library.playlists.first { $0.id == id }
            return (playlist?.name ?? "Playlist", playlist?.items ?? [])
        case .search(let query):
            let videos = try await model.videos(for: query)
            return (videos.first?.name ?? query, videos)
        }
    }
}

extension SiriMedia: @preconcurrency INPlayMediaIntentHandling {
    func resolveMediaItems(for intent: INPlayMediaIntent,
                           with completion: @escaping ([INPlayMediaMediaItemResolutionResult]) -> Void) {
        Task {
            do {
                let (name, items) = try await items(for: intent)
                guard let first = items.first else {
                    return completion([.unsupported(forReason: .unsupportedMediaType)])
                }
                found = [first.url: items]
                completion([.success(with: INMediaItem(identifier: first.url, title: name,
                                                       type: .music, artwork: nil,
                                                       artist: first.uploaderName))])
            } catch {
                NSLog("[siri] search failed: %@", error.localizedDescription)
                completion([.unsupported(forReason: .serviceUnavailable)])
            }
        }
    }

    func handle(intent: INPlayMediaIntent, completion: @escaping (INPlayMediaIntentResponse) -> Void) {
        guard let id = intent.mediaItems?.first?.identifier, let items = found[id] else {
            return completion(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
        }
        let player = AppModel.shared.player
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
