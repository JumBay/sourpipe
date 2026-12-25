import SwiftUI

extension Format {
    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}

extension DownloadKind {
    var title: String { self == .audio ? "Audio" : "Video" }
    var symbol: String { self == .audio ? "headphones" : "film" }
}

/// Audio or Video, each in its usual format; a check mark when it is already saved.
struct DownloadKindButtons: View {
    let item: InfoItem
    var onChoice: () -> Void = {}
    @EnvironmentObject private var store: AppStore
    @Environment(\.controllers) private var controllers

    var body: some View {
        ForEach(DownloadKind.allCases, id: \.self) { kind in
            let isSaved = store.offline.records(for: [item]).contains {
                $0.isAudio == (kind == .audio)
            }
            Button {
                controllers?.downloads.request([item], kind: kind)
                onChoice()
            } label: {
                Label(isSaved ? kind.title + ", downloaded" : kind.title,
                      systemImage: isSaved ? "checkmark" : kind.symbol)
            }
            .disabled(isSaved)
        }
    }
}

/// Every format a video can be saved in, by name.
struct DownloadFormatButtons: View {
    let details: StreamDetails
    var item: InfoItem?
    var onChoice: () -> Void = {}
    @Environment(\.controllers) private var controllers

    var body: some View {
        let options = PlaybackPlanner.downloadOptions(for: details)
        if options.isEmpty { Text("Nothing downloadable").foregroundColor(.secondary) }
        ForEach(options.indices, id: \.self) { index in
            Button(options[index].label) {
                controllers?.downloads.request([item ?? details.asItem],
                                               kind: options[index].isAudio ? .audio : .video,
                                               label: options[index].label)
                onChoice()
            }
        }
    }
}

/// The video page's button.
struct DownloadMenu: View {
    let details: StreamDetails
    @EnvironmentObject private var store: AppStore

    var body: some View {
        let isSaved = store.offline.record(for: details.asItem) != nil
        Menu {
            DownloadKindButtons(item: details.asItem)
            Menu("Other formats") { DownloadFormatButtons(details: details) }
        } label: {
            Label(isSaved ? "Downloaded" : "Download",
                  systemImage: isSaved ? "arrow.down.circle.fill" : "arrow.down.circle")
        }
    }
}

/// For a video chosen from a list. Audio and Video need nothing more; the exact formats load below.
struct DownloadSheet: View {
    let item: InfoItem
    @Environment(\.dismiss) private var dismiss
    @State private var details: StreamDetails?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section { DownloadKindButtons(item: item) { dismiss() } }
                Section("Other formats") {
                    if let details {
                        DownloadFormatButtons(details: details, item: item) { dismiss() }
                    } else if let error {
                        Text(error).font(.footnote).foregroundColor(.secondary)
                        Button("Try again") { Task { await load() } }
                    } else {
                        HStack { Spacer(); ProgressView(); Spacer() }
                    }
                }
            }
            .navigationTitle(item.name.isEmpty ? "Download" : item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task { if details == nil { await load() } }
        }
        .presentationDetents([.medium, .large])
    }

    private func load() async {
        do {
            error = nil
            details = try await Extractor.stream(serviceId: item.serviceId, url: item.url)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// How far one download is, as a ring.
struct DownloadRing: View {
    @ObservedObject var download: DownloadManager.Active

    var body: some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.3), lineWidth: 2)
            Circle().trim(from: 0, to: download.fraction)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 14, height: 14)
        .accessibilityElement()
        .accessibilityLabel("Downloading")
        .accessibilityValue("\(Int(download.fraction * 100)) percent")
    }
}

/// Whether a playlist's video is on this device, at the end of its row.
struct OfflineMark: View {
    let isSaved: Bool
    let request: DownloadRequest?
    @EnvironmentObject private var downloads: DownloadManager

    var body: some View {
        if let request, let active = downloads.active[request.id] {
            DownloadRing(download: active)
        } else if let symbol {
            Image(systemName: symbol.name)
                .font(.footnote)
                .foregroundColor(.secondary)
                .accessibilityLabel(symbol.label)
        }
    }

    private var symbol: (name: String, label: String)? {
        if let request {
            return request.error == nil ? ("clock", "Waiting to download")
                : ("exclamationmark.circle", "Could not be downloaded")
        }
        return isSaved ? ("arrow.down.circle.fill", "Downloaded") : nil
    }
}

/// One row over a playlist: how much of it is on this device, and what to do about it.
struct OfflineBar: View {
    let items: [InfoItem]
    let download: (DownloadKind) -> Void
    /// Set for a playlist of the library, whose downloads can be removed together.
    var playlistID: UUID?
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var downloads: DownloadManager
    @State private var isRemoving = false

    private var summary: OfflineSummary {
        store.library.offlineSummary(of: items, offline: store.offline)
    }

    var body: some View {
        let summary = summary
        HStack(spacing: 12) {
            if summary.waiting > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    Text(waitingTitle(summary)).font(.footnote)
                    ProgressView(value: Double(summary.saved), total: Double(max(summary.total, 1)))
                    if case .blocked(let message) = downloads.pause {
                        Text(message).font(.caption).foregroundColor(.secondary)
                    }
                }
                if case .blocked = downloads.pause {
                    Button("Resume") { downloads.resume() }.buttonStyle(.bordered)
                }
                Button { downloads.cancel(store.library.downloadRequests(for: items)) } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Cancel the downloads")
            } else {
                if summary.saved > 0 || summary.failed > 0 {
                    status(summary)
                    Spacer(minLength: 0)
                }
                if summary.failed > 0 {
                    Button("Try again") { downloads.retry(store.library.downloadRequests(for: items)) }
                        .buttonStyle(.bordered)
                } else if !summary.isComplete {
                    Menu {
                        kindButtons
                    } label: {
                        Label("Download", systemImage: "arrow.down.circle")
                            .labelStyle(TightLabelStyle())
                            .frame(maxWidth: summary.saved == 0 ? .infinity : nil)
                    }
                    .buttonStyle(.bordered)
                    .disabled(summary.total == 0)
                }
                if summary.saved > 0 { moreMenu(summary) }
            }
        }
        .font(.footnote)
        .listRowSeparator(.hidden)
        .confirmationDialog("Remove these downloads?", isPresented: $isRemoving,
                            titleVisibility: .visible) {
            Button("Remove downloads", role: .destructive) {
                if let playlistID { downloads.removeDownloads(ofPlaylist: playlistID) }
            }
        } message: {
            Text("The playlist stays. Its videos can be downloaded again.")
        }
    }

    @ViewBuilder private var kindButtons: some View {
        ForEach(DownloadKind.allCases, id: \.self) { kind in
            Button { download(kind) } label: { Label(kind.title, systemImage: kind.symbol) }
        }
    }

    private func moreMenu(_ summary: OfflineSummary) -> some View {
        Menu {
            // Audio is there: the picture can still be added.
            if summary.isComplete, items.contains(where: { !store.offline.satisfies(.video, for: $0) }) {
                Button { download(.video) } label: { Label("Download as video", systemImage: "film") }
            }
            if playlistID != nil {
                Button(role: .destructive) { isRemoving = true } label: {
                    Label("Remove downloads", systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle").font(.body)
        }
        .accessibilityLabel("More")
    }

    private func status(_ summary: OfflineSummary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(summary.isComplete ? "Downloaded" : "\(summary.saved) of \(summary.total) downloaded")
            Text(summary.failed > 0
                 ? "\(summary.failed) could not be downloaded" : Format.bytes(summary.bytes))
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private func waitingTitle(_ summary: OfflineSummary) -> String {
        let count = "\(summary.saved) of \(summary.total)"
        switch downloads.pause {
        case .network: return "Waiting for a network, \(count) downloaded"
        case .blocked: return "Paused, \(count) downloaded"
        case nil: return "Downloading, \(count)"
        }
    }
}

/// The queue at the top of the downloads: what runs, what failed, and how many wait.
struct DownloadQueueSection: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var downloads: DownloadManager

    var body: some View {
        let queue = store.library.downloadQueue
        let running = queue.filter { downloads.active[$0.id] != nil }
        let failed = queue.filter { $0.error != nil && downloads.active[$0.id] == nil }
        let waiting = queue.count - running.count - failed.count
        if !queue.isEmpty {
            Section {
                ForEach(running) { request in
                    HStack(spacing: 12) {
                        name(request)
                        Spacer(minLength: 0)
                        if let active = downloads.active[request.id] { DownloadRing(download: active) }
                    }
                    .swipeActions {
                        Button("Cancel", role: .destructive) { downloads.cancel([request]) }
                    }
                }
                if waiting > 0 {
                    HStack {
                        Text(waitingText(waiting)).font(.footnote).foregroundColor(.secondary)
                        Spacer()
                        if case .blocked = downloads.pause {
                            Button("Resume") { downloads.resume() }.buttonStyle(.bordered)
                        }
                    }
                }
                if !running.isEmpty || waiting > 0 {
                    Button("Cancel all", role: .destructive) {
                        downloads.cancel(queue.filter { $0.error == nil })
                    }
                    .font(.footnote)
                }
                ForEach(failed) { request in
                    VStack(alignment: .leading, spacing: 4) {
                        name(request)
                        Text(request.error ?? "").font(.caption).foregroundColor(.secondary)
                    }
                    .swipeActions {
                        Button("Remove", role: .destructive) { downloads.cancel([request]) }
                    }
                }
                if !failed.isEmpty {
                    Button("Try again") { downloads.retry(failed) }
                        .font(.footnote)
                        .foregroundColor(.accentColor)
                }
            }
        }
    }

    private func name(_ request: DownloadRequest) -> some View {
        Text(request.item.name.isEmpty ? request.item.url : request.item.name)
            .font(.footnote)
            .lineLimit(2)
    }

    private func waitingText(_ count: Int) -> String {
        switch downloads.pause {
        case .network: return "\(count) waiting for a network"
        case .blocked(let message): return "\(count) paused. \(message)"
        case nil: return "\(count) waiting"
        }
    }
}
