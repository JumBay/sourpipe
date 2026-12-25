import SwiftUI

struct ChannelView: View {
    let serviceId: Int
    let url: String
    let name: String
    @EnvironmentObject private var store: AppStore
    @StateObject private var model = ItemListModel()
    @State private var channel: ChannelDetails?
    @State private var tab: ChannelTab?
    @State private var error: String?
    @State private var about: ChannelAbout?
    @State private var uploads: ChannelUploads?
    @State private var isLoadingAbout = false
    /// The channel's latest videos, once its videos tab has loaded.
    @State private var latestVideos: [SponsorChecks.Video] = []
    @State private var sponsors: SponsorTally?
    @State private var isCountingSponsors = false

    private struct SponsorQuery: Hashable {
        let videos: [SponsorChecks.Video]
        let server: String
    }

    /// nil, so no request at all, unless SponsorBlock is on.
    private var sponsorQuery: SponsorQuery? {
        let settings = store.library.settings
        guard settings.sponsorBlockEnabled, !latestVideos.isEmpty else { return nil }
        return SponsorQuery(videos: latestVideos, server: settings.sponsorBlock.server)
    }

    /// Known at once from most links; a handle's only once the channel has loaded.
    private var youTubeID: String? {
        guard serviceId == 0 else { return nil }
        return YouTubeChannelAPI.channelID(in: channel?.url ?? url)
            ?? YouTubeChannelAPI.channelID(in: url)
    }

    /// A "likes" tab (SoundCloud) lists other people's tracks, which this count says nothing about.
    private var ownSubscriberCount: Int64? {
        tab?.name == "likes" ? nil : channel?.subscriberCount
    }

    var body: some View {
        List {
            HomeTabsSlot()
            if let channel {
                header(channel).id("header")
                if channel.tabs.count > 1 {
                    Picker("Tab", selection: $tab) {
                        ForEach(channel.tabs) { Text($0.name.capitalized).tag(Optional($0)) }
                    }
                }
            }
            if let error {
                StatusView(title: "Could not load this channel", message: error) {
                    Task { await load() }
                }
            }
            if model.items.contains(where: { $0.type == .stream }) {
                PlayAllButtons(items: model.items)
            }
            if let tabError = model.error {
                Text(tabError).font(.footnote).foregroundColor(.secondary)
            }
            ItemListSection(model: model)
                .environment(\.pageSubscriberCount, ownSubscriberCount)
        }
        .listStyle(.plain)
        .readsScrollProxy()
        .overlay {
            if channel == nil && error == nil { ProgressView() }
        }
        .navigationTitle(channel?.name ?? name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if let channel {
                    Button(store.library.isSubscribed(channel.url) ? "Unsubscribe" : "Subscribe") {
                        store.library.toggleSubscription(Subscription(
                            serviceId: channel.serviceId, url: channel.url, name: channel.name,
                            avatar: channel.avatarString,
                            subscriberCount: channel.subscriberCount, checkedAt: Date()))
                    }
                }
            }
        }
        .task { if channel == nil { await load() } }
        .task(id: tab) { await loadTab() }
        .task(id: youTubeID) { await loadAbout() }
        .task(id: sponsorQuery) { await countSponsors() }
    }

    private func header(_ channel: ChannelDetails) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Thumbnail(url: channel.avatars.best(minWidth: 120))
                    .frame(width: 64, height: 64)
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(channel.name).font(.headline)
                    SubscriberCount(count: channel.subscriberCount,
                                    font: .title2.weight(.bold), unitFont: .caption)
                }
            }
            if about != nil || uploads != nil || isLoadingAbout {
                ChannelAboutView(about: about, uploads: uploads, isLoading: isLoadingAbout)
            }
            sponsorCount
            if let description = channel.description, !description.isEmpty {
                ExpandableText(text: description, rowID: "header").foregroundColor(.secondary)
            }
        }
    }

    @ViewBuilder private var sponsorCount: some View {
        if sponsorQuery != nil, let sponsors {
            VStack(alignment: .leading, spacing: 2) {
                Text(sponsors.title).font(.subheadline.weight(.semibold))
                Text(sponsors.note).font(.caption).foregroundColor(.secondary)
            }
            .accessibilityElement(children: .combine)
        } else if isCountingSponsors {
            VStack(alignment: .leading, spacing: 2) {
                Text("Looking for sponsored videos…").font(.subheadline)
                Text(" ").font(.caption)
            }
            .foregroundColor(.secondary)
        }
    }

    private func countSponsors() async {
        sponsors = nil
        guard let query = sponsorQuery else { return }
        isCountingSponsors = true
        let tally = await SponsorChecks.shared.tally(of: query.videos, server: query.server)
        guard !Task.isCancelled else { return }
        sponsors = tally
        isCountingSponsors = false
    }

    /// Beside the channel's own loading, never before it: these numbers can come late or not at all.
    private func loadAbout() async {
        guard let id = youTubeID, about == nil, uploads == nil else { return }
        isLoadingAbout = true
        async let uploads = ChannelServices.uploads(channelID: id)
        about = await ChannelServices.about(channelID: id)
        self.uploads = await uploads
        isLoadingAbout = false
    }

    private func load() async {
        do {
            error = nil
            let details = try await Extractor.channel(serviceId: serviceId, url: url)
            channel = details
            tab = details.tabs.first
            store.remember(details, for: url)
            if details.url != url { store.remember(details, for: details.url) }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func loadTab() async {
        guard let tab else { return }
        let token = tab.token
        await model.load(serviceId: serviceId, source: .channelTab(token: token)) {
            try await Extractor.channelTab(serviceId: serviceId, token: token)
        }
        // Newest first, without the Shorts and lives, which YouTube lists in tabs of their own.
        guard serviceId == 0, tab.name == "videos", self.tab == tab, !Task.isCancelled else { return }
        latestVideos = model.items
            .filter { $0.type == .stream && !$0.isLive && $0.isShort != true }
            .compactMap { item in
                YouTubeChannelAPI.videoID(in: item.url).map {
                    // The extractor gives milliseconds.
                    SponsorChecks.Video(id: $0, uploadedAt: item.uploadDate.map {
                        Date(timeIntervalSince1970: $0 / 1000)
                    })
                }
            }
            .prefix(SponsorTally.videoLimit).map { $0 }
    }
}

/// The channel in numbers, then when and where it started and its links.
private struct ChannelAboutView: View {
    let about: ChannelAbout?
    let uploads: ChannelUploads?
    let isLoading: Bool

    private struct Figure: Identifiable {
        let title: String
        let value: String
        var id: String { title }
    }

    private var figures: [Figure] {
        var figures: [Figure] = []
        if let views = Format.compact(about?.viewCount) {
            figures.append(Figure(title: "Total views", value: views))
        }
        if let uploads {
            figures.append(Figure(title: "Videos", value: Format.exact(uploads.videos)))
            figures.append(Figure(title: "Shorts", value: Format.exact(uploads.shorts)))
            if uploads.streams > 0 {
                figures.append(Figure(title: "Live", value: Format.exact(uploads.streams)))
            }
        } else if !isLoading, let count = about?.videoCount {
            // Too many uploads to split, or the split did not come: only the total is sure.
            figures.append(Figure(title: "Uploads", value: Format.exact(count)))
        }
        return figures
    }

    private var origin: String {
        var parts: [String] = []
        if let joined = about?.joined { parts.append("Created " + joined) }
        if let country = about?.country { parts.append(country) }
        return parts.joined(separator: " • ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 20) {
                ForEach(figures) { figure in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(figure.value).font(.headline.monospacedDigit())
                        Text(figure.title).font(.caption).foregroundColor(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            // Holds the place of the numbers while they load, so that the list does not jump.
            .frame(minHeight: 40, alignment: .topLeading)
            Text(origin.isEmpty ? " " : origin).font(.caption).foregroundColor(.secondary)
            if let links = about?.links, !links.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(links, id: \.self) { link in
                            Link(destination: link.url) { Label(link.title, systemImage: "link") }
                                .accessibilityHint(link.text)
                        }
                    }
                    .buttonStyle(.bordered)
                    .font(.footnote)
                }
            }
        }
    }
}
