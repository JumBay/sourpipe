import Foundation
import SwiftUI

/// The persistent library, observed by the UI and saved as one JSON file.
@MainActor
final class AppStore: ObservableObject {
    @Published var library: LibraryData {
        didSet {
            scheduleSave()
            if library.downloads != oldValue.downloads { refreshOffline() }
        }
    }
    /// The downloads whose file is there. Files can delete one while the app is away, so this is
    /// read again each time the app comes back.
    @Published private(set) var offline = OfflineIndex()
    @Published var services: [ServiceInfo] = []
    @Published var startupError: String?

    private var saveTask: Task<Void, Never>?

    nonisolated static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// What is not a user document stays out of the Files app.
    nonisolated static var support: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private nonisolated static var fileURL: URL { support.appendingPathComponent("library.json") }

    /// A folder for what can be downloaded again: gigabytes of it have no place in a backup.
    nonisolated static func createFolder(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    nonisolated static func file(of record: DownloadRecord) -> URL {
        documents.appendingPathComponent(record.fileName)
    }

    nonisolated static func artworkFile(of record: DownloadRecord) -> URL {
        support.appendingPathComponent("Artwork/\(record.id.uuidString).jpg")
    }

    /// The file is there but iOS keeps it locked: the iPhone restarted and was not unlocked since,
    /// and the car or the lock screen launched the app. Nothing may be saved over it.
    private var isLocked = false
    private var unlockObserver: NSObjectProtocol?

    init() {
        let data = try? Data(contentsOf: Self.fileURL)
        if data == nil, FileManager.default.fileExists(atPath: Self.fileURL.path) {
            isLocked = true
            library = LibraryData()
            unlockObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil,
                queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.loadUnlocked() } }
        } else if let data,
           let loaded = try? JSONDecoder().decode(LibraryData.self, from: data) {
            library = loaded
        } else {
            // A file that exists but cannot be read must survive the next save.
            if FileManager.default.fileExists(atPath: Self.fileURL.path) {
                let keep = Self.fileURL.deletingLastPathComponent()
                    .appendingPathComponent("library-unreadable-\(UUID().uuidString).json")
                try? FileManager.default.moveItem(at: Self.fileURL, to: keep)
            }
            var fresh = LibraryData()
            if let language = Locale.current.languageCode { fresh.settings.language = language }
            if let region = Locale.current.regionCode { fresh.settings.country = region }
            library = fresh
        }
        refreshOffline()
    }

    // MARK: Offline

    func refreshOffline() {
        var files: [String: Int64] = [:]
        let folder = Self.documents.appendingPathComponent("Downloads", isDirectory: true)
        for file in (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? [] {
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            files["Downloads/" + file.lastPathComponent] = Int64(size)
        }
        let index = OfflineIndex(records: library.downloads, files: files)
        if index != offline { offline = index }
    }

    /// The picture saved with a download, or nil.
    func localArtwork(for item: InfoItem) -> URL? {
        for record in offline.records(for: [item]) {
            let file = Self.artworkFile(of: record)
            if FileManager.default.fileExists(atPath: file.path) { return file }
        }
        return nil
    }

    func add(_ item: InfoItem, toPlaylist id: UUID) {
        library.add(item, toPlaylist: id)
        if let kind = library.playlists.first(where: { $0.id == id })?.keepsOffline {
            library.requestDownloads([item], kind: kind, offline: offline)
        }
    }

    private func loadUnlocked() {
        guard isLocked, let data = try? Data(contentsOf: Self.fileURL),
              let loaded = try? JSONDecoder().decode(LibraryData.self, from: data) else { return }
        library = loaded
        saveTask?.cancel()
        isLocked = false
        refreshOffline()
    }

    func start() async {
        do {
            try await Extractor.configure(language: library.settings.language,
                                          country: library.settings.country)
            services = try await Extractor.services()
            startupError = nil
        } catch {
            startupError = error.localizedDescription
        }
    }

    var currentService: ServiceInfo? {
        services.first { $0.id == library.settings.serviceId } ?? services.first
    }

    func applyLocalization() {
        let settings = library.settings
        Task { try? await Extractor.configure(language: settings.language, country: settings.country) }
    }

    private func scheduleSave() {
        guard !isLocked else { return }
        saveTask?.cancel()
        let snapshot = library
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            await Task.detached(priority: .utility) {
                if let data = try? JSONEncoder().encode(snapshot) {
                    try? data.write(to: Self.fileURL, options: .atomic)
                }
            }.value
        }
    }

    /// For when the app is about to be suspended and a delayed save might never run.
    func saveNow() {
        guard !isLocked else { return }
        saveTask?.cancel()
        if let data = try? JSONEncoder().encode(library) {
            try? data.write(to: Self.fileURL, options: .atomic)
        }
    }
}
