import CarPlay
import Combine
import MediaPlayer

/// Playlists, downloads, new videos and what was played last, as Apple's audio templates.
/// CarScreens decides what they list; what starts here plays as audio.
@MainActor
final class CarPlayController: NSObject {
    /// A list on the car's screen and what it was last given, so that it is redrawn only on change.
    @MainActor private final class Page {
        let template: CPListTemplate
        let build: @MainActor () -> CarScreen
        var shown: CarScreen?

        init(title: String, symbol: String? = nil, build: @escaping @MainActor () -> CarScreen) {
            template = CPListTemplate(title: title, sections: [])
            if let symbol {
                template.tabTitle = title
                template.tabImage = UIImage(systemName: symbol)
            }
            self.build = build
        }
    }

    private let interface: CPInterfaceController
    private let model: AppModel
    private var store: AppStore { model.store }
    private var player: PlayerController { model.player }
    private let images: CarPlayImages
    private let network = NetworkStatus.shared
    private var pages: [Page] = []
    /// What was pushed over the tabs: a playlist or the queue.
    private var pushed: [Page] = []
    private var subscriptions = Set<AnyCancellable>()
    private var failuresInARow = 0

    init(interface: CPInterfaceController, model: AppModel) {
        self.interface = interface
        self.model = model
        images = CarPlayImages(traits: interface.carTraitCollection)
        super.init()
        interface.delegate = self
        makeTabs()
        setUpNowPlaying()
        observe()
        Task {
            await model.start()
            await loadFeed()
        }
    }

    func disconnect() {
        subscriptions = []
        CPNowPlayingTemplate.shared.remove(self)
        player.savePosition()
        store.saveNow()
    }

    // MARK: Pages

    private var screens: CarScreens {
        var screens = CarScreens(library: store.library, offline: store.offline,
                                 isOnline: network.isOnline, playingURL: player.current?.item.url)
        screens.artwork = { [store] in
            store.localArtwork(for: $0) ?? $0.thumbnails.best(minWidth: 240)
        }
        return screens
    }

    private func makeTabs() {
        pages = [
            Page(title: "Playlists", symbol: "music.note.list") { [unowned self] in
                screens.playlists(resuming: player.savedQueue)
            },
            Page(title: "Downloads", symbol: "arrow.down.circle") { [unowned self] in
                screens.downloads()
            },
            Page(title: "New", symbol: "sparkles") { [unowned self] in
                screens.feed(model.feed.items(in: store.library.subscriptions.map(\.url)),
                             isLoading: model.feed.isLoading || model.feed.updatedAt == nil)
            },
            Page(title: "Recent", symbol: "clock") { [unowned self] in screens.recent() },
        ]
        pages.forEach(refresh)
        let tabs = CPTabBarTemplate(
            templates: Array(pages.prefix(CPTabBarTemplate.maximumTabCount)).map(\.template))
        interface.setRootTemplate(tabs, animated: false) { _, error in
            if let error { NSLog("[carplay] root: %@", error.localizedDescription) }
        }
    }

    private func refreshAll() {
        (pages + pushed).forEach(refresh)
        updateNowPlayingButtons()
    }

    private func refresh(_ page: Page) {
        let screen = page.build()
        guard screen != page.shown else { return }
        page.shown = screen
        let template = page.template
        template.emptyViewTitleVariants = [screen.isLoading ? "Loading…" : screen.emptyTitle]
        template.emptyViewSubtitleVariants = screen.isLoading || screen.emptySubtitle.isEmpty
            ? [] : [screen.emptySubtitle]
        if #available(iOS 18.4, *) { template.showsSpinnerWhileEmpty = screen.isLoading }

        var room = Int(CPListTemplate.maximumItemCount)
        template.updateSections(screen.sections.prefix(Int(CPListTemplate.maximumSectionCount))
            .compactMap { section in
                let rows = section.rows.prefix(room)
                room -= rows.count
                guard !rows.isEmpty else { return nil }
                return CPListSection(items: rows.map(item), header: section.header,
                                     sectionIndexTitle: nil)
            })
    }

    private func item(for row: CarRow) -> CPListItem {
        let item = CPListItem(text: row.title, detailText: row.detail,
                              image: row.image.flatMap(images.cached)
                                  ?? row.symbol.flatMap(CarPlayImages.symbol))
        item.isEnabled = row.isEnabled
        item.isPlaying = row.isPlaying
        item.playingIndicatorLocation = .trailing
        if let progress = row.progress { item.playbackProgress = progress }
        switch row.action {
        case .openPlaylist, .openBookmark: item.accessoryType = .disclosureIndicator
        default: item.accessoryType = row.isRemote ? .cloud : .none
        }
        item.handler = { [weak self] _, done in
            self?.perform(row.action)
            done()
        }
        if let url = row.image, images.cached(url) == nil {
            Task { [images, weak item] in
                if let image = await images.image(url) { item?.setImage(image) }
            }
        }
        return item
    }

    // MARK: Actions

    private func perform(_ action: CarRow.Action) {
        failuresInARow = 0
        switch action {
        case .play(let items, let start):
            // The video already playing goes on; its row only brings back its controls.
            if items.indices.contains(start), player.isCurrent(url: items[start].url) {
                if !player.isPlaying { player.togglePlayPause() }
            } else {
                player.playPlaylist(items, startingAt: start, mode: .background)
            }
            showNowPlaying()
        case .shuffle(let items):
            player.playPlaylist(items, shuffled: true, mode: .background)
            showNowPlaying()
        case .resume:
            player.resumeSavedQueue()
            showNowPlaying()
        case .jump(let index):
            guard player.queue.indices.contains(index) else { return }
            if index != player.index { player.jump(to: player.queue[index]) }
            interface.popTemplate(animated: true, completion: nil)
        case .openPlaylist(let id):
            let name = store.library.playlists.first { $0.id == id }?.name ?? "Playlist"
            push(Page(title: name) { [unowned self] in
                screens.videos(store.library.playlists.first { $0.id == id }?.items ?? [])
            })
        case .openBookmark(let bookmark):
            open(bookmark)
        }
    }

    private func open(_ bookmark: InfoItem) {
        var videos: [InfoItem] = []
        var isLoading = true
        var failure: String?
        let page = Page(title: bookmark.name) { [unowned self] in
            screens.videos(videos, isLoading: isLoading, failure: failure)
        }
        push(page)
        Task { [weak self] in
            do {
                videos = try await Extractor.playlist(serviceId: bookmark.serviceId,
                                                      url: bookmark.url).items
            } catch {
                failure = error.localizedDescription
            }
            isLoading = false
            self?.refresh(page)
        }
    }

    private func push(_ page: Page) {
        refresh(page)
        pushed.append(page)
        interface.pushTemplate(page.template, animated: true) { _, error in
            if let error { NSLog("[carplay] push: %@", error.localizedDescription) }
        }
    }

    private func showNowPlaying() {
        let template = CPNowPlayingTemplate.shared
        guard interface.topTemplate !== template else { return }
        // Pushing a template already in the stack is an error.
        if interface.templates.contains(template) {
            interface.pop(to: template, animated: true, completion: nil)
        } else {
            interface.pushTemplate(template, animated: true) { _, error in
                if let error { NSLog("[carplay] now playing: %@", error.localizedDescription) }
            }
        }
    }

    // MARK: Now Playing

    private func setUpNowPlaying() {
        let template = CPNowPlayingTemplate.shared
        template.add(self)
        template.upNextTitle = "Queue"
        updateNowPlayingButtons()
    }

    private var shownButtons: [Bool]?

    private func updateNowPlayingButtons() {
        let hasQueue = player.queue.count > 1
        guard shownButtons != [hasQueue, player.isShuffled] else { return }
        shownButtons = [hasQueue, player.isShuffled]
        let template = CPNowPlayingTemplate.shared
        template.isUpNextButtonEnabled = hasQueue
        var buttons: [CPNowPlayingButton] = [
            skipButton("gobackward.15", by: -15), skipButton("goforward.30", by: 30),
        ]
        if hasQueue {
            let shuffle = CPNowPlayingShuffleButton { [weak self] _ in
                guard let self else { return }
                player.setShuffled(!player.isShuffled)
            }
            shuffle.isSelected = player.isShuffled
            buttons.insert(shuffle, at: 0)
        }
        template.updateNowPlayingButtons(buttons)
        MPRemoteCommandCenter.shared().changeShuffleModeCommand.currentShuffleType =
            player.isShuffled ? .items : .off
    }

    private func skipButton(_ symbol: String, by seconds: Double) -> CPNowPlayingButton {
        let side = CPNowPlayingButtonMaximumImageSize.height
        let image = UIImage(systemName: symbol, withConfiguration:
            UIImage.SymbolConfiguration(pointSize: side * 0.8)) ?? UIImage()
        return CPNowPlayingImageButton(image: image) { [weak self] _ in
            self?.player.skip(by: seconds)
        }
    }

    // MARK: Changes

    private func observe() {
        // Each publishes before its value changes; the wait also groups what comes together.
        Publishers.MergeMany([
            store.objectWillChange.eraseToAnyPublisher(),
            player.objectWillChange.eraseToAnyPublisher(),
            network.objectWillChange.eraseToAnyPublisher(),
            model.feed.objectWillChange.eraseToAnyPublisher(),
        ])
        .throttle(for: .milliseconds(300), scheduler: DispatchQueue.main, latest: true)
        .sink { [weak self] _ in MainActor.assumeIsolated { self?.refreshAll() } }
        .store(in: &subscriptions)

        network.$isOnline.removeDuplicates().dropFirst().filter { $0 }
            .sink { [weak self] _ in Task { await self?.loadFeed() } }
            .store(in: &subscriptions)

        player.$state.removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in MainActor.assumeIsolated { self?.playerChanged(to: state) } }
            .store(in: &subscriptions)
    }

    private func loadFeed() async {
        guard network.isOnline else { return }
        await model.feed.loadIfNeeded(store.library.subscriptions, settings: store.library.settings,
                                      onChannel: { [store] in store.remember($0, for: $1.url) })
    }

    /// Nobody can look into a failure while driving: go on to the next video, and only say so when
    /// several fail or nothing is left.
    private func playerChanged(to state: PlayerController.State) {
        switch state {
        case .ready:
            failuresInARow = 0
        case .failed(let message):
            NSLog("[carplay] playback failed: %@", message)
            failuresInARow += 1
            if player.hasNext, failuresInARow < 3 {
                player.next()
            } else {
                showFailure()
            }
        case .idle, .loading:
            break
        }
    }

    private func showFailure() {
        guard interface.presentedTemplate == nil else { return }
        let titles = network.isOnline
            ? ["This video can't be played right now. Your downloads still play.", "Can't play this video"]
            : ["You're offline. Your downloads still play.", "You're offline"]
        let ok = CPAlertAction(title: "OK", style: .default) { [weak self] _ in
            self?.interface.dismissTemplate(animated: true, completion: nil)
        }
        interface.presentTemplate(CPAlertTemplate(titleVariants: titles, actions: [ok]),
                                  animated: true, completion: nil)
    }
}

extension CarPlayController: @preconcurrency CPNowPlayingTemplateObserver {
    func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        push(Page(title: "Queue") { [unowned self] in
            screens.queue(player.queue.map(\.item), index: player.index)
        })
    }
}

extension CarPlayController: CPInterfaceControllerDelegate {
    func templateDidDisappear(_ template: CPTemplate, animated: Bool) {
        // Covered by another template, it stays; popped, it goes.
        pushed.removeAll { $0.template === template && !interface.templates.contains(template) }
    }
}
