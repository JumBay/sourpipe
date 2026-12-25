import SwiftUI

/// The video page: player, details, comments and related items.
struct StreamView: View {
    let item: InfoItem
    /// Starts playback when the page opens; the mini player's page passes false.
    var autoplay = true

    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var store: AppStore
    @State private var loaded: StreamDetails?
    @State private var error: String?
    @State private var started = false
    @State private var sponsorship: Sponsorship?

    private struct SponsorshipQuery: Hashable {
        let video: SponsorChecks.Video
        /// nil unless SponsorBlock is on.
        let server: String?
    }

    /// Known from most addresses, so asked beside the details: the answer is mostly there first.
    private var sponsorshipQuery: SponsorshipQuery? {
        guard item.serviceId == 0, !isDownload,
              let id = YouTubeChannelAPI.videoID(in: item.url) ?? details?.id else { return nil }
        let settings = store.library.settings
        return SponsorshipQuery(
            video: SponsorChecks.Video(id: id, uploadedAt: item.uploadDate.map {
                Date(timeIntervalSince1970: $0 / 1000)
            }),
            server: settings.sponsorBlockEnabled ? settings.sponsorBlock.server : nil)
    }

    private var isCurrent: Bool { player.isCurrent(url: item.url) }
    /// A downloaded file plays offline, so the page shows what was saved and fetches nothing.
    private var isDownload: Bool { isCurrent && player.isPlayingDownload }

    /// The player area shows this failure, so the list below must not keep spinning.
    private var hasFailed: Bool {
        if isCurrent, case .failed = player.state { return true }
        return false
    }

    /// What is on screen: the player's copy while this stream is playing.
    private var details: StreamDetails? {
        if isCurrent, let playing = player.details { return playing }
        return loaded
    }

    var body: some View {
        VStack(spacing: 0) {
            playerArea
            List {
                if isDownload, let entry = player.current {
                    DownloadedDetailsSection(item: entry.item)
                } else if let details {
                    StreamDetailsSection(details: details, sponsorship: sponsorship)
                } else if let error, !isCurrent {
                    StatusView(title: "Could not load this stream", message: error) {
                        Task { await load() }
                    }
                } else if !hasFailed {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                }
            }
            .listStyle(.plain)
            .readsScrollProxy()
        }
        .navigationTitle(details?.name ?? item.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if showsVideo {
                    Button {
                        FullScreenController.shared.enter(forced: true)
                    } label: {
                        Label("Full screen", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                }
            }
        }
        .task {
            guard !started else { return }
            started = true
            if isCurrent { return }
            if autoplay {
                player.play(item)
            } else if !isDownload {
                await load()
            }
        }
        .task(id: sponsorshipQuery) { await loadSponsorship() }
        // Coming back to a page after another stream took over: show its details, not a spinner.
        .task(id: isCurrent) {
            if !isCurrent, loaded == nil, started { await load() }
        }
    }

    private func loadSponsorship() async {
        guard let query = sponsorshipQuery else { return sponsorship = nil }
        async let isDeclared = CommunityServices.declaresPaidPromotion(videoID: query.video.id)
        var isReported = false
        if let server = query.server {
            isReported = await SponsorChecks.shared.isReported(query.video, server: server)
        }
        let found = Sponsorship(isDeclared: await isDeclared, isReported: isReported)
        if !Task.isCancelled { sponsorship = found }
    }

    /// The page shows the video itself, which can then go full screen.
    private var showsVideo: Bool {
        isCurrent && !player.isInPopup && !player.isAudioOnly
            && (player.state == .loading || player.state == .ready)
    }

    private var artworkURL: URL? {
        (details?.thumbnails ?? item.thumbnails).best(minWidth: 640)
    }

    @ViewBuilder private var playerArea: some View {
        ZStack {
            Color.black
            if isCurrent {
                switch player.state {
                case .failed(let message):
                    VStack(spacing: 8) {
                        Text(message)
                            .font(.footnote)
                            .foregroundColor(.white)
                            .multilineTextAlignment(.center)
                        Button("Try again") {
                            if isDownload,
                               let record = store.library.downloads.first(where: {
                                   $0.item.url == item.url
                               }) {
                                player.playDownload(record)
                            } else {
                                player.play(item)
                            }
                        }
                            .buttonStyle(.bordered)
                            .tint(.white)
                    }
                    .padding()
                case .idle:
                    EmptyView()
                case .loading, .ready:
                    if player.isInPopup {
                        Thumbnail(url: artworkURL).opacity(0.4)
                        VStack(spacing: 8) {
                            Label("Playing in popup", systemImage: "pip")
                                .foregroundColor(.white)
                            Button("Show here") { player.closePopup() }
                                .buttonStyle(.bordered)
                                .tint(.white)
                        }
                    } else if player.isAudioOnly {
                        Thumbnail(url: artworkURL).opacity(0.5)
                        audioControls
                    } else {
                        VideoPlayerView(player: player.player) { active in
                            player.isInPictureInPicture = active
                        }
                    }
                    if player.state == .loading {
                        ProgressView().tint(.white)
                    }
                }
            } else {
                Thumbnail(url: artworkURL)
                Button {
                    player.play(item)
                } label: {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 56))
                        .foregroundColor(.white)
                }
                .accessibilityLabel("Play")
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .frame(maxWidth: .infinity)
        // Opening the main player takes the video back from the popup.
        .onAppear { if isCurrent { player.closePopup() } }
        .overlay(alignment: .topTrailing) {
            if isCurrent { SkipBanner() }
        }
    }

    /// Audio mode has no system player controls, so it brings its own.
    private var audioControls: some View {
        AudioControls(clock: player.clock)
    }

    private func load() async {
        do {
            error = nil
            loaded = try await Extractor.stream(serviceId: item.serviceId, url: item.url)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct StreamDetailsSection: View {
    let details: StreamDetails
    let sponsorship: Sponsorship?
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var player: PlayerController
    @Environment(\.controllers) private var controllers
    @State private var pane = Pane.related
    @State private var dislikes: DislikeCounts?

    enum Pane: String, CaseIterable {
        case related = "Related", comments = "Comments", queue = "Queue"
    }

    private var isCurrent: Bool { player.isCurrent(url: details.url) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(details.name).font(.headline)
            if let views = Format.views(details.viewCount) {
                ViewsLine(text: views, views: details.isLive ? nil : details.viewCount,
                          subscribers: details.uploaderSubscriberCount)
                    .font(.subheadline)
            }
            Text(statistics).font(.caption).foregroundColor(.secondary)
            if let sponsorship {
                SponsorNote(title: "Sponsored", source: sponsorship.source).padding(.top, 4)
            }
        }
        // On a row that really renders: a List never shows an EmptyView, whose task would not run.
        .task(id: "\(details.url)/\(store.library.settings.dislikesEnabled)") {
            await loadDislikes()
        }
        actionRow
        uploaderRow
        sponsorBlockRows
        if let description = details.description, !description.isEmpty {
            ExpandableText(text: HTMLText.plain(description,
                                                isHTML: details.descriptionType == "html"),
                           rowID: "description")
                .id("description")
        }
        if !details.segments.isEmpty {
            DisclosureGroup("Chapters") {
                ForEach(details.segments, id: \.start) { segment in
                    Button {
                        if isCurrent { player.seek(to: Double(segment.start)) }
                    } label: {
                        HStack {
                            Text(Format.duration(Int64(max(segment.start, 1))))
                                .font(.caption.monospacedDigit())
                            Text(segment.title ?? "")
                                .font(.footnote)
                        }
                    }
                }
            }
        }
        Picker("Section", selection: $pane) {
            ForEach(Pane.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .listRowSeparator(.hidden)
        switch pane {
        case .related:
            ForEach(uniqueRelated) { LinkedItemRow(item: $0) }
        case .comments:
            CommentsSection(serviceId: details.serviceId, url: details.url)
        case .queue:
            QueueSection()
        }
    }

    private func loadDislikes() async {
        let settings = store.library.settings
        var videoID = settings.dislikesEnabled && details.serviceId == 0 ? details.id : nil
        #if DEBUG
        // CI cannot open YouTube videos, so it borrows a known ID on another service's page.
        videoID = UserDefaults.standard.string(forKey: "testDislikeVideoID") ?? videoID
        #endif
        guard let videoID else {
            dislikes = nil
            return
        }
        dislikes = await CommunityServices.dislikes(videoID: videoID, server: settings.dislikesServer)
    }

    @ViewBuilder private var sponsorBlockRows: some View {
        let settings = store.library.settings
        if settings.sponsorBlockEnabled, details.serviceId == 0, let uploader = details.uploaderName {
            if isCurrent, !player.segments.isEmpty {
                DisclosureGroup("SponsorBlock (\(player.segments.count))") {
                    ForEach(player.segments) { segment in
                        Button {
                            player.seek(to: segment.start)
                        } label: {
                            HStack {
                                Text(Format.duration(Int64(max(segment.start, 1))))
                                    .font(.caption.monospacedDigit())
                                Text(segment.category.title).font(.footnote)
                            }
                        }
                    }
                }
            }
            Toggle("Skip segments on this channel", isOn: Binding(
                get: { !settings.sponsorBlock.whitelist.contains(uploader) },
                set: { player.setWhitelisted(!$0, uploader: uploader) }
            ))
            .font(.footnote)
        }
    }

    private var uniqueRelated: [InfoItem] {
        var seen = Set<String>()
        return details.relatedItems.filter { seen.insert($0.id).inserted }
    }

    private var statistics: String {
        var parts: [String] = []
        let likes = (details.likeCount ?? -1) >= 0 ? details.likeCount : dislikes?.likes
        if let likes = Format.compact(likes) { parts.append(likes + " likes") }
        if let count = Format.compact(dislikes?.dislikes) { parts.append(count + " dislikes") }
        if let date = details.textualUploadDate, !date.isEmpty { parts.append(Format.date(date)) }
        if isCurrent, !player.sourceLabel.isEmpty { parts.append(player.sourceLabel) }
        return parts.joined(separator: " • ")
    }

    private var actionRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                if isCurrent, let highlight = player.segments.first(where: \.isHighlight),
                   store.library.settings.sponsorBlock.mode(for: .highlight) != .off {
                    Button {
                        player.seek(to: highlight.start)
                    } label: {
                        Label("Highlight", systemImage: "star")
                    }
                }
                Button {
                    player.setAudioOnly(!player.isAudioOnly)
                } label: {
                    Label(player.isAudioOnly ? "Show video" : "Audio only",
                          systemImage: player.isAudioOnly ? "film" : "headphones")
                }
                Button {
                    if isCurrent {
                        player.setAudioOnly(false)
                        player.popupRequested = true
                    } else {
                        player.play(details.asItem, mode: .popup)
                    }
                } label: {
                    Label("Popup", systemImage: "pip.enter")
                }
                Menu {
                    Picker("Maximum quality", selection: Binding(
                        get: { store.library.settings.maxHeight },
                        set: { player.setMaxHeight($0) }
                    )) {
                        Text("Automatic").tag(0)
                        ForEach([1080, 720, 480, 360, 240], id: \.self) { Text("\($0)p").tag($0) }
                    }
                } label: {
                    Label("Quality", systemImage: "slider.horizontal.3")
                }
                Menu {
                    let options = PlaybackPlanner.downloadOptions(for: details)
                    if options.isEmpty { Text("Nothing downloadable") }
                    ForEach(options.indices, id: \.self) { index in
                        Button(options[index].label) {
                            controllers?.downloads.start(options[index], details: details)
                        }
                    }
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                Menu {
                    AddToPlaylistMenu(item: details.asItem)
                    Button { player.enqueue(details.asItem) } label: {
                        Label("Add to queue", systemImage: "text.append")
                    }
                } label: {
                    Label("Save", systemImage: "text.badge.plus")
                }
                ShareLink(item: details.url) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            }
            .labelStyle(TightLabelStyle())
            .buttonStyle(.bordered)
            .font(.footnote)
        }
        .listRowSeparator(.hidden)
    }

    @ViewBuilder private var uploaderRow: some View {
        if let url = details.uploaderUrl, !url.isEmpty {
            NavigationLink(value: Route.channel(serviceId: details.serviceId, url: url,
                                                name: details.uploaderName ?? "")) {
                HStack {
                    Thumbnail(url: details.uploaderAvatars.best(minWidth: 88))
                        .frame(width: 40, height: 40)
                        .clipShape(Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(details.uploaderName ?? "").font(.subheadline.weight(.medium))
                        SubscriberCount(count: details.uploaderSubscriberCount).font(.footnote)
                    }
                }
            }
        }
    }
}

/// The skip button, or the notice after an automatic skip.
struct SkipBanner: View {
    @EnvironmentObject private var player: PlayerController

    var body: some View {
        Group {
            if let segment = player.recentSkip {
                Button("Skipped \(segment.category.title) • Undo") { player.undoRecentSkip() }
            } else if let segment = player.offeredSkip {
                Button("Skip \(segment.category.title)") { player.acceptOfferedSkip() }
            }
        }
        .buttonStyle(.borderedProminent)
        .font(.caption.weight(.semibold))
        .padding(8)
    }
}

struct QueueSection: View {
    @EnvironmentObject private var player: PlayerController

    var body: some View {
        if player.queue.isEmpty {
            Text("The queue is empty").foregroundColor(.secondary)
        }
        ForEach(player.queue) { entry in
            Button {
                player.jump(to: entry)
            } label: {
                HStack {
                    ItemRow(item: entry.item)
                    if player.current == entry {
                        Image(systemName: "speaker.wave.2.fill").foregroundColor(.accentColor)
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .onDelete { player.removeFromQueue(at: $0) }
    }
}

/// The page behind the mini player.
/// Play controls and a time slider. Watches only the clock, so the rest of the page stays still
/// while the time moves.
struct AudioControls: View {
    @ObservedObject var clock: PlaybackClock
    @EnvironmentObject private var player: PlayerController

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 32) {
                Button { player.previous() } label: { Image(systemName: "backward.end.fill") }
                    .accessibilityLabel("Previous")
                Button { player.skip(by: -10) } label: { Image(systemName: "gobackward.10") }
                    .accessibilityLabel("Back 10 seconds")
                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                }
                .font(.largeTitle)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                Button { player.skip(by: 10) } label: { Image(systemName: "goforward.10") }
                    .accessibilityLabel("Forward 10 seconds")
                Button { player.next() } label: { Image(systemName: "forward.end.fill") }
                    .disabled(!player.hasNext)
                    .accessibilityLabel("Next")
            }
            .font(.title2)
            .foregroundColor(.white)
            if clock.duration > 0 {
                Slider(value: Binding(get: { clock.position }, set: { player.seek(to: $0) }),
                       in: 0...max(clock.duration, 1))
                    .tint(.white)
                    .padding(.horizontal)
                Text("\(Format.duration(Int64(clock.position))) / \(Format.duration(Int64(clock.duration)))")
                    .font(.caption)
                    .foregroundColor(.white)
            }
        }
    }
}

/// The page for a downloaded file: what was saved with it, and no network.
struct DownloadedDetailsSection: View {
    let item: InfoItem
    @EnvironmentObject private var player: PlayerController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.name).font(.headline)
            KeyCount(item: item)
            let subtitle = Format.subtitle(for: item)
            if !subtitle.isEmpty {
                Text(subtitle).font(.caption).foregroundColor(.secondary)
            }
        }
        Label("Playing from download", systemImage: "arrow.down.circle.fill")
            .font(.footnote)
            .foregroundColor(.secondary)
            .listRowSeparator(.hidden)
        if player.queue.count > 1 { QueueSection() }
    }
}

struct NowPlayingScreen: View {
    @EnvironmentObject private var player: PlayerController

    var body: some View {
        if let entry = player.current {
            StreamView(item: entry.item, autoplay: false)
                .id(entry.id)
        } else {
            Text("Nothing is playing").foregroundColor(.secondary)
        }
    }
}
