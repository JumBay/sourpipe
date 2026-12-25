import AVFoundation
import Foundation

/// Builds playable assets from separate or fragmented files, at their real length.
///
/// YouTube's DASH files are fragmented MP4s whose header already states the full length;
/// AVFoundation adds the fragments on top, so they load at twice their length with nothing in the
/// second half. The segment index (`sidx`) near the start of the file gives the real length.
enum MediaMerge {
    /// Video from `video` (if given) and audio from `audio`, cut to the indexed length.
    /// With `expected` (the service's duration in whole seconds) as a fallback cap.
    static func composition(video: URL?, audio: URL?, expected: Double? = nil) async throws
        -> AVMutableComposition {
        for url in [video, audio].compactMap({ $0 }) { try await checkServed(url) }
        return try await build(video: video, audio: audio, expected: expected)
    }

    /// A composition plays silence, with no error, where its file is refused, and YouTube may give
    /// the start of a file and refuse the rest. So ask for the last byte before trusting it.
    private static func checkServed(_ url: URL) async throws {
        guard !url.isFileURL else { return }
        func ask(_ range: String) async -> HTTPURLResponse? {
            var request = URLRequest(url: url)
            request.setValue(range, forHTTPHeaderField: "Range")
            request.setValue(ExtractorEngine.userAgent, forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 10
            guard let (bytes, response) = try? await URLSession.shared.bytes(for: request) else {
                return nil
            }
            bytes.task.cancel()
            return response as? HTTPURLResponse
        }
        var answer = await ask("bytes=0-1")
        if let total = ByteRange.total(contentRange: answer?.value(forHTTPHeaderField: "Content-Range")) {
            answer = await ask("bytes=\(total - 1)-\(total - 1)")
        }
        // No answer at all is the network's fault, which AVPlayer waits out.
        guard let status = answer?.statusCode, status >= 400 else { return }
        throw ExtractorFailure(kind: "refused", message: "HTTP \(status)")
    }

    private static func build(video: URL?, audio: URL?, expected: Double?) async throws
        -> AVMutableComposition {
        let composition = AVMutableComposition()
        var limit: CMTime?
        if let video {
            let (asset, track, length) = try await track(of: .video, in: video, expected: expected)
            limit = length
            try insert(track, of: asset, length: length, into: composition)
        }
        if let audio {
            let (asset, track, ownLength) = try await track(of: .audio, in: audio, expected: expected)
            let length = limit.map { min($0, ownLength) } ?? ownLength
            try insert(track, of: asset, length: length, into: composition)
        }
        return composition
    }

    /// A track holds its asset weakly: without the asset, inserting it fails with error -11800.
    private static func insert(_ track: AVAssetTrack, of asset: AVAsset, length: CMTime,
                               into composition: AVMutableComposition) throws {
        try withExtendedLifetime(asset) {
            try composition.addMutableTrack(withMediaType: track.mediaType,
                                            preferredTrackID: kCMPersistentTrackID_Invalid)?
                .insertTimeRange(CMTimeRange(start: .zero, duration: length), of: track, at: .zero)
        }
    }

    /// One file as an asset: unchanged if ordinary, cut to its real length if fragmented.
    static func asset(for url: URL, expected: Double? = nil) async throws -> AVAsset {
        try await checkServed(url)
        let plain = AVURLAsset(url: url)
        if await indexedLength(of: url) == nil {
            // No index read (a failed request, say): still cap a length that is clearly doubled.
            guard let expected, expected > 0,
                  let declared = try? await plain.load(.duration).seconds,
                  declared > expected * 1.5 else { return plain }
        }
        let hasVideo = !((try? await plain.loadTracks(withMediaType: .video)) ?? []).isEmpty
        let hasAudio = !((try? await plain.loadTracks(withMediaType: .audio)) ?? []).isEmpty
        // An empty composition would end at once; the plain file fails, and says why.
        guard hasVideo || hasAudio else { return plain }
        return (try? await build(video: hasVideo ? url : nil, audio: hasAudio ? url : nil,
                                 expected: expected)) ?? plain
    }

    /// The sound of an adaptive stream apart from its picture, or nil to play the stream itself.
    static func audioPlaylist(of master: URL) async -> URL? {
        var request = URLRequest(url: master)
        request.timeoutInterval = 8
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return HLSMaster.audio(in: String(decoding: data, as: UTF8.self), base: master)
    }

    /// The indexed length if the file is fragmented, or nil for an ordinary file.
    static func indexedLength(of url: URL) async -> Double? {
        let head: Data?
        if url.isFileURL {
            let handle = try? FileHandle(forReadingFrom: url)
            head = try? handle?.read(upToCount: 256 << 10)
            try? handle?.close()
        } else {
            var request = URLRequest(url: url)
            request.setValue("bytes=0-\((256 << 10) - 1)", forHTTPHeaderField: "Range")
            request.setValue(ExtractorEngine.userAgent, forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 15
            head = try? await URLSession.shared.data(for: request).0
        }
        return head.flatMap(MP4Index.duration(of:))
    }

    private static func track(of type: AVMediaType, in url: URL, expected: Double?) async throws
        -> (AVAsset, AVAssetTrack, CMTime) {
        let asset = AVURLAsset(url: url)
        async let indexed = indexedLength(of: url)
        guard let track = try await asset.loadTracks(withMediaType: type).first else {
            throw ExtractorFailure(kind: "unsupported", message: "No \(type.rawValue) track")
        }
        let declared = try await asset.load(.duration)
        var length = declared
        if let seconds = await indexed {
            length = min(length, CMTime(seconds: seconds, preferredTimescale: 600))
        } else if let expected, expected > 0 {
            length = min(length, CMTime(seconds: expected + 1, preferredTimescale: 600))
        }
        NSLog("[player] %@ track: declared %.1fs, using %.1fs", type.rawValue,
              declared.seconds, length.seconds)
        return (asset, track, length)
    }
}
