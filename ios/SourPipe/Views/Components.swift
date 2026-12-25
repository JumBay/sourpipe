import SwiftUI

struct Thumbnail: View {
    let url: URL?

    var body: some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFill()
            default:
                Rectangle().fill(Color.secondary.opacity(0.2))
            }
        }
        .clipped()
    }
}

struct ItemRow: View {
    let item: InfoItem
    /// The picture saved with a download, shown instead of the service's.
    var localArtwork: URL?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Beside the picture, the largest text sizes would leave room for a word a line.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            artwork
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                KeyCount(item: item)
                let subtitle = Format.subtitle(for: item)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var artwork: some View {
        if item.type == .channel {
            Thumbnail(url: item.thumbnails.best(minWidth: 120))
                .frame(width: 64, height: 64)
                .clipShape(Circle())
                .frame(width: 128)
        } else {
            ZStack(alignment: .bottomTrailing) {
                Thumbnail(url: localArtwork ?? item.thumbnails.best(minWidth: 240))
                    .frame(width: 128, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                if let badge {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(item.isLive ? Color.red : Color.black.opacity(0.75))
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                        .padding(4)
                }
            }
        }
    }

    private var badge: String? {
        if item.isLive { return "LIVE" }
        if item.type == .playlist { return Format.compact(item.streamCount) }
        guard let duration = item.duration, duration > 0 else { return nil }
        return Format.duration(duration)
    }
}

/// A stream's views or a channel's subscribers, on a line of their own so that they read at a
/// glance down a list.
struct KeyCount: View {
    let item: InfoItem
    @EnvironmentObject private var store: AppStore
    @Environment(\.pageSubscriberCount) private var pageSubscriberCount

    var body: some View {
        if item.type == .stream, let views = Format.views(item.viewCount) {
            // A live stream's count is who watches now, not views. The subscribers are only counts
            // already known: a row never makes a request for one.
            ViewsLine(text: views, views: item.isLive ? nil : item.viewCount,
                      subscribers: pageSubscriberCount
                          ?? store.library.subscriberCount(ofChannel: item.uploaderUrl))
                .font(.footnote)
        } else if item.type == .channel {
            SubscriberCount(count: item.subscriberCount).font(.footnote)
        }
    }
}

/// "1.3M subscribers", quieter than the channel's name above it. Empty when the count is unknown.
struct SubscriberCount: View {
    let count: Int64?

    var body: some View {
        if let text = Format.subscribers(count) {
            Text(text).foregroundColor(.secondary)
        }
    }
}

private struct ScrollProxyKey: EnvironmentKey {
    static let defaultValue: ScrollViewProxy? = nil
}

extension EnvironmentValues {
    var scrollProxy: ScrollViewProxy? {
        get { self[ScrollProxyKey.self] }
        set { self[ScrollProxyKey.self] = newValue }
    }
}

extension View {
    /// Around a list whose rows hold an `ExpandableText`, so that closing one can scroll to it.
    func readsScrollProxy() -> some View {
        ScrollViewReader { proxy in environment(\.scrollProxy, proxy) }
    }
}

/// A few lines of a long text, with a button to open and close it when it does not fit.
struct ExpandableText: View {
    let text: String
    /// The id of the list row that holds it: closing a long text scrolls back there, instead of
    /// leaving the reader far down the list.
    let rowID: String
    @Environment(\.scrollProxy) private var scrollProxy
    var lineLimit = 3
    @State private var isExpanded = false
    @State private var shownHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    private var isCut: Bool { fullHeight > shownHeight + 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .lineLimit(isExpanded ? nil : lineLimit)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .background(height { shownHeight = $0 })
                .background(alignment: .top) {
                    // The whole text at the same width, only to know whether some of it is hidden.
                    Text(text)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(height { fullHeight = $0 })
                        .hidden()
                        .accessibilityHidden(true)
                }
            if isExpanded || isCut {
                Button(isExpanded ? "Show less" : "Show more") {
                    withAnimation {
                        isExpanded.toggle()
                        if !isExpanded { scrollProxy?.scrollTo(rowID) }
                    }
                }
                .buttonStyle(.borderless)
                .font(.footnote.weight(.semibold))
                .foregroundColor(.accentColor)
            }
        }
        .font(.footnote)
    }

    private func height(_ report: @escaping (CGFloat) -> Void) -> some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear { report(proxy.size.height) }
                .onChange(of: proxy.size.height) { report($0) }
        }
    }
}

/// "12K views · 2.6× subs": a video's views, then the same as a multiple of its channel's
/// subscribers when both are known. On two lines where one is too narrow, never cut.
struct ViewsLine: View {
    let text: String
    let views: Int64?
    let subscribers: Int64?

    var body: some View {
        if let reach = Format.reach(views: views, subscribers: subscribers) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    count
                    Text(" · ").foregroundColor(.secondary)
                    multiple(reach)
                }
                VStack(alignment: .leading, spacing: 2) {
                    count
                    multiple(reach)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text + ", " + reach.replacingOccurrences(of: "×", with: " times")
                + " the channel's subscribers")
        } else {
            count
        }
    }

    private var count: some View { Text(text).fontWeight(.semibold) }

    private func multiple(_ reach: String) -> some View {
        Text(reach + " subs").foregroundColor(.secondary)
    }
}

/// The icon close to its text: inside a list, the usual style lines icons up in a wide column, even
/// in a button.
struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

/// What is known of sponsors, with its source underneath: on a video, or over a channel's latest.
struct SponsorNote: View {
    let title: String
    let source: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "megaphone").foregroundColor(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(source).font(.caption).foregroundColor(.secondary)
            }
        }
        .font(.footnote)
        .accessibilityElement(children: .combine)
    }
}

private struct PageSubscriberCountKey: EnvironmentKey {
    static let defaultValue: Int64? = nil
}

extension EnvironmentValues {
    /// On a channel's page, that channel's subscribers, for the rows of its own videos.
    var pageSubscriberCount: Int64? {
        get { self[PageSubscriberCountKey.self] }
        set { self[PageSubscriberCountKey.self] = newValue }
    }
}

/// A row that opens the item, with NewPipe's long-press actions in its context menu.
struct LinkedItemRow: View {
    let item: InfoItem
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let route = Route(item) {
            NavigationLink(value: route) {
                ItemRow(item: item)
            }
            .contextMenu {
                if item.type == .stream {
                    StreamItemMenu(item: item)
                } else {
                    ShareLink(item: item.url) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    if let url = URL(string: item.url) {
                        Button { openURL(url) } label: {
                            Label("Open in browser", systemImage: "safari")
                        }
                    }
                }
            }
        }
    }
}

struct AddToPlaylistMenu: View {
    let item: InfoItem
    @EnvironmentObject private var store: AppStore

    var body: some View {
        Menu {
            ForEach(store.library.playlists) { playlist in
                Button(playlist.name) {
                    store.add(item, toPlaylist: playlist.id)
                }
            }
            Button {
                store.library.playlists.append(LocalPlaylist(
                    name: "Playlist \(store.library.playlists.count + 1)", items: [item]))
            } label: {
                Label("New playlist", systemImage: "plus")
            }
        } label: {
            Label("Add to playlist", systemImage: "text.badge.plus")
        }
    }
}

struct StatusView: View {
    let title: String
    let message: String
    var retry: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundColor(.secondary)
            Text(title).font(.headline)
            Text(message)
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            CaptchaSolveButton(retry: retry)
            if let retry {
                Button("Try again") { retry() }
                    .buttonStyle(.bordered)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Paged item list state shared by the search, kiosk, playlist and channel screens.
@MainActor
final class ItemListModel: ObservableObject {
    @Published var items: [InfoItem] = []
    @Published var error: String?
    @Published var isLoading = false
    @Published var nextPage: PageToken?

    private var moreSource: Extractor.MoreSource?
    private var serviceId = 0
    private var generation = 0

    /// With no `source`, paging continues as a kiosk from the URL the first page reports.
    func load(serviceId: Int, source: Extractor.MoreSource?,
              _ fetch: @escaping () async throws -> ItemPage) async {
        generation += 1
        let current = generation
        self.serviceId = serviceId
        moreSource = source
        isLoading = true
        error = nil
        items = []
        nextPage = nil
        do {
            let page = try await fetch()
            guard current == generation else { return }
            items = Self.deduplicated(page.items)
            nextPage = page.nextPage
            if moreSource == nil, let url = page.url { moreSource = .kiosk(url: url) }
            if items.isEmpty, let first = page.errors?.first { error = first }
        } catch {
            guard current == generation else { return }
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    func set(items: [InfoItem], next: PageToken?, serviceId: Int, source: Extractor.MoreSource) {
        generation += 1
        self.items = Self.deduplicated(items)
        nextPage = next
        self.serviceId = serviceId
        moreSource = source
        isLoading = false
        error = nil
    }

    func loadMore() async {
        guard let page = nextPage, let source = moreSource, !isLoading else { return }
        let current = generation
        isLoading = true
        defer { if current == generation { isLoading = false } }
        do {
            let result = try await Extractor.more(serviceId: serviceId, source: source, page: page)
            guard current == generation else { return }
            let known = Set(items.map(\.id))
            items += Self.deduplicated(result.items).filter { !known.contains($0.id) }
            nextPage = result.nextPage
        } catch {
            guard current == generation else { return }
            // The loaded items are still useful; just stop paging.
            nextPage = nil
        }
    }

    /// SwiftUI lists misbehave on duplicate ids, and services do repeat items across a page.
    private static func deduplicated(_ items: [InfoItem]) -> [InfoItem] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.id).inserted }
    }
}

struct ItemListSection: View {
    @ObservedObject var model: ItemListModel
    @EnvironmentObject private var store: AppStore

    private var visibleItems: [InfoItem] {
        store.library.settings.hideShorts ? model.items.filter { $0.isShort != true } : model.items
    }

    var body: some View {
        ForEach(visibleItems) { item in
            LinkedItemRow(item: item)
        }
        if model.nextPage != nil {
            HStack {
                Spacer()
                ProgressView()
                Spacer()
            }
            .task(id: model.items.count) { await model.loadMore() }
        }
    }
}
