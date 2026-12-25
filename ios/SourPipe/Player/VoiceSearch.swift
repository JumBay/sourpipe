import AVFoundation
import MediaPlayer

/// A search asked by voice, with nothing on screen to follow it: a soft sound says it goes on, the
/// lock screen and the car show the words, and a failure is spoken.
extension PlayerController {
    func searchAndPlay(_ query: String) {
        searchTask?.cancel()
        savePosition()
        player.pause()
        searching = query
        startedByVoice = true
        // Sound from the start also keeps the app awake: iOS suspends one that is silent.
        activateAudioSession()
        searchSound.start()
        beginLoadingGrant()
        updateNowPlaying()
        Task { [weak self] in
            // Siri may hold the sound for a moment after it hands over.
            while let self, self.searching == query {
                if !self.searchSound.isPlaying {
                    self.activateAudioSession()
                    self.searchSound.start()
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        searchTask = Task { [weak self] in
            do {
                let videos = try await AppModel.shared.videos(for: query)
                guard let self, !Task.isCancelled else { return }
                guard !videos.isEmpty else {
                    throw IntentFailure("SourPipe found nothing for that.")
                }
                self.searching = nil
                self.playPlaylist(videos, mode: .background)
                try await self.waitUntilPlaying()
                self.searchSound.stop()
                self.startedByVoice = false
            } catch {
                guard let self, !Task.isCancelled else { return }
                NSLog("[siri] search failed: %@", error.localizedDescription)
                self.cancelSearch()
                self.searchSound.stop()
                self.startedByVoice = false
                let failure = error as? IntentFailure ?? IntentFailure("The search failed. Try again.")
                self.searchSound.say(String(localized: failure.localizedStringResource))
            }
        }
    }

    /// Does nothing once the search has found something to play.
    func cancelSearch() {
        guard searching != nil else { return }
        searchTask?.cancel()
        searchSound.stop()
        searching = nil
        startedByVoice = false
        endLoadingGrant()
        if current == nil { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
        updateNowPlaying()
    }

    func showSearching(_ query: String) {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: String(localized: "Searching…"),
            MPMediaItemPropertyArtist: query,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0,
        ]
    }
}

@MainActor
final class SearchSound {
    private lazy var player: AVAudioPlayer? = {
        let player = try? AVAudioPlayer(data: Self.wave)
        player?.numberOfLoops = -1
        return player
    }()
    private let voice = AVSpeechSynthesizer()

    func start() {
        voice.stopSpeaking(at: .immediate)
        player?.currentTime = 0
        player?.play()
    }

    var isPlaying: Bool { player?.isPlaying == true }
    func stop() { player?.stop() }

    func say(_ text: String) {
        let words = AVSpeechUtterance(string: text)
        words.voice = AVSpeechSynthesisVoice(language: Bundle.main.preferredLocalizations.first)
        voice.speak(words)
    }

    /// Two soft notes, then a pause.
    private static let wave: Data = {
        let rate = 22_050.0
        let length = Int(rate * 1.8)
        var samples = [Int16](repeating: 0, count: length)
        for (start, pitch) in [(0.0, 659.25), (0.16, 987.77)] {
            for index in 0..<Int(rate * 0.5) {
                let time = Double(index) / rate
                let level = min(time / 0.01, 1) * exp(-time * 9) * 0.12
                let value = sin(2 * .pi * pitch * time) * level * Double(Int16.max)
                samples[Int(start * rate) + index] += Int16(value)
            }
        }
        func bytes<T: FixedWidthInteger>(_ value: T) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        let size = UInt32(length * 2)
        var data = Data("RIFF".utf8) + bytes(size + 36) + Data("WAVEfmt ".utf8)
        data += bytes(UInt32(16)) + bytes(UInt16(1)) + bytes(UInt16(1)) + bytes(UInt32(rate))
        data += bytes(UInt32(rate) * 2) + bytes(UInt16(2)) + bytes(UInt16(16))
        data += Data("data".utf8) + bytes(size)
        for sample in samples { data += bytes(sample) }
        return data
    }()
}
