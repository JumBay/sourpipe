import SwiftUI

@main
struct SourPipeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store: AppStore
    @StateObject private var player: PlayerController
    @StateObject private var downloads: DownloadManager
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Shared with the car's screen, which can open without this window.
        let model = AppModel.shared
        _store = StateObject(wrappedValue: model.store)
        _player = StateObject(wrappedValue: model.player)
        _downloads = StateObject(wrappedValue: model.downloads)
    }

    var body: some Scene {
        WindowGroup {
            RootView(player: player, downloads: downloads)
                .environmentObject(store)
                .environmentObject(player)
                .environmentObject(downloads)
                .environment(\.controllers, Controllers(player: player, downloads: downloads))
                .task {
                    await store.start()
                    SiriMedia.shared.start()
                }
                .onAppear { FullScreenController.shared.start(player: player) }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                player.savePosition()
                store.saveNow()
            }
        }
    }
}
