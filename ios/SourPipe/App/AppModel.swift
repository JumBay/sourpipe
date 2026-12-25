import Foundation

/// What the iPhone's window and the car's screen share. Either may be the only one open.
@MainActor
final class AppModel {
    static let shared = AppModel()

    let store: AppStore
    let player: PlayerController
    let downloads: DownloadManager
    let feed = FeedModel()

    private init() {
        // Thumbnails load through the shared cache, which is tiny by default, so scrolling back
        // fetched and decoded them again.
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 256 << 20)
        store = AppStore()
        player = PlayerController(store: store)
        downloads = DownloadManager(store: store)
    }

    func start() async {
        if store.services.isEmpty { await store.start() }
    }
}
