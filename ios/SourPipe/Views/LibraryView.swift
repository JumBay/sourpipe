import SwiftUI

/// Library's pages as tabs across the top, like NewPipe: it opens on the subscriptions.
enum LibraryPage: String, CaseIterable {
    case subscriptions = "Subscriptions"
    case playlists = "Playlists"
    case history = "History"
    case downloads = "Downloads"
}

struct LibraryView: View {
    @State private var selection = LibraryPage.subscriptions

    var body: some View {
        page(selection)
            .id(selection)
            .environment(\.homeTabs, HomeTabs(
                tabs: LibraryPage.allCases.map { HomeTabs.Tab(id: $0, title: $0.rawValue) },
                current: selection,
                select: { if let page = $0.base as? LibraryPage { selection = page } }))
    }

    @ViewBuilder private func page(_ page: LibraryPage) -> some View {
        switch page {
        case .subscriptions: SubscriptionsView()
        case .playlists: PlaylistsView()
        case .history: HistoryView()
        case .downloads: DownloadsView()
        }
    }
}

/// Local playlists and bookmarked ones.
struct PlaylistsView: View {
    @EnvironmentObject private var store: AppStore
    @State private var creating = false
    @State private var newName = ""

    var body: some View {
        List {
            HomeTabsSlot()
            Section("Playlists") {
                ForEach(store.library.playlists) { playlist in
                    NavigationLink(value: Route.localPlaylist(playlist.id)) {
                        VStack(alignment: .leading) {
                            Text(playlist.name)
                            HStack(spacing: 4) {
                                Text("\(playlist.items.count) videos")
                                if store.library.offlineSummary(of: playlist.items,
                                                                offline: store.offline).isComplete {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .accessibilityLabel("Downloaded")
                                }
                            }
                            .font(.caption)
                            .foregroundColor(.secondary)
                        }
                    }
                }
                .onDelete { store.library.playlists.remove(atOffsets: $0) }
                Button {
                    newName = ""
                    creating = true
                } label: {
                    Label("New playlist", systemImage: "plus")
                }
            }
            if !store.library.savedPlaylists.isEmpty {
                Section("Bookmarked playlists") {
                    ForEach(store.library.savedPlaylists) { LinkedItemRow(item: $0) }
                        .onDelete { store.library.savedPlaylists.remove(atOffsets: $0) }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Playlists")
        .alert("New playlist", isPresented: $creating) {
            TextField("Name", text: $newName)
            Button("Create") {
                let name = newName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { store.library.playlists.append(LocalPlaylist(name: name)) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

struct LocalPlaylistView: View {
    let id: UUID
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var downloads: DownloadManager
    @ObservedObject private var network = NetworkStatus.shared
    @State private var isChecked = false
    @State private var renaming = false
    @State private var newName = ""

    private var index: Int? { store.library.playlists.firstIndex { $0.id == id } }
    private var items: [InfoItem] { index.map { store.library.playlists[$0].items } ?? [] }

    var body: some View {
        List {
            if !items.isEmpty {
                PlayAllButtons(items: items)
                OfflineBar(items: items, download: { downloads.request(items, kind: $0) },
                           playlistID: id)
            }
            if let index, isKeptOffline || !store.offline.records(for: items).isEmpty {
                Toggle(isOn: keepsNewVideos(index)) {
                    Text(newVideosKind(index) == .audio ? "Download new videos as audio"
                                                        : "Download new videos")
                }
                .font(.footnote)
            }
            let requests = Dictionary(store.library.downloadRequests(for: items).map {
                (VideoKey.of($0.item), $0)
            }) { first, _ in first }
            ForEach(items) { item in
                let isSaved = store.offline.record(for: item) != nil
                NavigationLink(value: Route.playlistVideo(item, playlist: id)) {
                    HStack {
                        ItemRow(item: item, localArtwork: isSaved ? store.localArtwork(for: item) : nil)
                        OfflineMark(isSaved: isSaved, request: requests[VideoKey.of(item)])
                    }
                    .opacity(network.isOnline || isSaved ? 1 : 0.4)
                }
                .contextMenu { StreamItemMenu(item: item) }
            }
                .onDelete { offsets in
                    if let index { store.library.playlists[index].items.remove(atOffsets: offsets) }
                }
                .onMove { source, destination in
                    if let index {
                        store.library.playlists[index].items.move(fromOffsets: source,
                                                                  toOffset: destination)
                    }
                }
        }
        .listStyle(.plain)
        .refreshable { try? await downloads.refresh(playlist: id) }
        .task {
            guard !isChecked, network.isOnline else { return }
            isChecked = true
            try? await downloads.refresh(playlist: id)
        }
        .navigationTitle(index.map { store.library.playlists[$0].name } ?? "Playlist")
        .toolbar {
            ToolbarItem(placement: .primaryAction) { EditButton() }
            ToolbarItem(placement: .secondaryAction) {
                Button("Rename") {
                    newName = index.map { store.library.playlists[$0].name } ?? ""
                    renaming = true
                }
            }
        }
        .alert("Rename playlist", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let index, !newName.isEmpty { store.library.playlists[index].name = newName }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var isKeptOffline: Bool {
        index.flatMap { store.library.playlists[$0].keepsOffline } != nil
    }

    /// As the rest of the playlist was saved.
    private func newVideosKind(_ index: Int) -> DownloadKind {
        store.library.playlists[index].keepsOffline
            ?? (store.offline.records(for: items).contains { !$0.isAudio } ? .video : .audio)
    }

    /// Turning it on also downloads what is missing now.
    private func keepsNewVideos(_ index: Int) -> Binding<Bool> {
        Binding(get: { isKeptOffline }, set: { isOn in
            let kind = newVideosKind(index)
            store.library.playlists[index].keepsOffline = isOn ? kind : nil
            if isOn { downloads.request(items, kind: kind) }
        })
    }
}

struct HistoryView: View {
    @EnvironmentObject private var store: AppStore
    @State private var confirming = false

    var body: some View {
        List {
            HomeTabsSlot()
            ForEach(store.library.history) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    LinkedItemRow(item: entry.item)
                    if let count = entry.repeatCount, count > 1 {
                        Text("Played \(count) times").font(.caption2).foregroundColor(.secondary)
                    }
                }
            }
            .onDelete { store.library.history.remove(atOffsets: $0) }
        }
        .listStyle(.plain)
        .navigationTitle("History")
        .overlay {
            if store.library.history.isEmpty {
                Text("Nothing watched yet").foregroundColor(.secondary)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Clear", role: .destructive) { confirming = true }
                    .disabled(store.library.history.isEmpty)
            }
        }
        .confirmationDialog("Clear the watch history?", isPresented: $confirming) {
            Button("Clear history", role: .destructive) { store.library.history = [] }
        }
    }
}

struct DownloadsView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var player: PlayerController
    @State private var isDeletingAll = false

    var body: some View {
        let records = store.library.downloads
        List {
            HomeTabsSlot()
            DownloadQueueSection()
            if !records.isEmpty {
                PlayAllButtons(items: records.map(\.item))
                Text(Format.bytes(store.offline.bytes(of: records)) + " on this device")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .listRowSeparator(.hidden)
            }
            ForEach(records) { record in
                let isThere = store.offline.has(record)
                Button {
                    if isThere {
                        let playable = records.filter(store.offline.has)
                        player.playDownloads(playable,
                                             startingAt: playable.firstIndex(of: record) ?? 0)
                    } else {
                        downloads.request([record.item], kind: record.isAudio ? .audio : .video)
                    }
                } label: {
                    VStack(alignment: .leading) {
                        ItemRow(item: record.item, localArtwork: store.localArtwork(for: record.item))
                        Text(caption(record, isThere: isThere))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu { StreamItemMenu(item: record.item) }
                .swipeActions {
                    Button("Delete", role: .destructive) { downloads.delete([record]) }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Downloads")
        .overlay {
            if store.library.downloadQueue.isEmpty && records.isEmpty {
                Text("Nothing downloaded yet").foregroundColor(.secondary)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Delete all", role: .destructive) { isDeletingAll = true }
                    .disabled(records.isEmpty)
            }
        }
        .confirmationDialog("Delete every download?", isPresented: $isDeletingAll,
                            titleVisibility: .visible) {
            Button("Delete all", role: .destructive) { downloads.delete(records) }
        } message: {
            Text("Playlists and history stay.")
        }
    }

    private func caption(_ record: DownloadRecord, isThere: Bool) -> String {
        guard isThere else { return "File missing. Tap to download it again." }
        return record.label + ", " + Format.bytes(store.offline.files[record.fileName] ?? 0)
    }
}
