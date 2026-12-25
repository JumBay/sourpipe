import AVFoundation
import Combine
import Foundation

/// The queue kept between launches: iOS often closes the app between two drives.
@MainActor
final class QueueKeeper {
    private(set) var saved: SavedQueue?
    private var watcher: AnyCancellable?

    private nonisolated static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("queue.json")
    }

    init() {
        saved = (try? Data(contentsOf: Self.fileURL))
            .flatMap { try? JSONDecoder().decode(SavedQueue.self, from: $0) }
    }

    /// An emptied queue is not saved: closing the player leaves something to come back to.
    func watch(_ player: PlayerController) {
        watcher = player.$queue.combineLatest(player.$index)
            .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
            .sink { [weak self] entries, index in
                guard let queue = SavedQueue(items: entries.map(\.item), index: index) else { return }
                MainActor.assumeIsolated { self?.save(queue) }
            }
    }

    private func save(_ queue: SavedQueue) {
        guard queue != saved else { return }
        saved = queue
        Task.detached(priority: .utility) {
            try? JSONEncoder().encode(queue).write(to: Self.fileURL, options: .atomic)
        }
    }
}

extension PlayerController {
    var savedQueue: SavedQueue? { keeper.saved }

    /// Does nothing while something is loaded. Audio only: no video page is open.
    func resumeSavedQueue() {
        guard queue.isEmpty, let saved = savedQueue else { return }
        playPlaylist(saved.items, startingAt: saved.index, mode: .background)
    }

    /// The system pauses for a call or a spoken direction and says when to go on; AVPlayer leaves
    /// going on to the app.
    func observeInterruptions() -> NSObjectProtocol {
        var wasPlaying = false
        return NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            let info = note.userInfo ?? [:]
            let type = (info[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init)
            let options = AVAudioSession.InterruptionOptions(
                rawValue: info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated {
                guard let self else { return }
                switch type {
                case .began:
                    // The pause may have been published already, but not yet handled.
                    wasPlaying = self.isPlaying || self.player.timeControlStatus != .paused
                    self.savePosition()
                case .ended:
                    let isAsked = self.startedByVoice && (self.current != nil || self.searching != nil)
                    if wasPlaying && options.contains(.shouldResume) || isAsked { self.resumePlaying() }
                    wasPlaying = false
                    self.startedByVoice = false
                default:
                    break
                }
            }
        }
    }
}
