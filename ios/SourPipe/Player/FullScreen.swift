import AVKit
import SwiftUI
import UIKit

/// Turning the phone sideways while a video page is on screen opens the video full screen, and
/// turning it back upright closes it, as in NewPipe and the YouTube app. It is the app's own full
/// screen rather than AVKit's, so that it can carry a close button and the brightness bar.
/// A vertical video, such as a Short, opens upright from the full screen button.
@MainActor
final class FullScreenController {
    static let shared = FullScreenController()

    private weak var player: PlayerController?
    /// The video pages' players: the one on top of the screen decides whether rotating counts.
    private var pagePlayers: [WeakPlayerViewController] = []
    private weak var presented: FullScreenViewController?
    /// How the next close turns the screen: see `exit`. AVKit's own close button counts as ours.
    private var holdPortraitOnClose = true
    private var observers: [NSObjectProtocol] = []
    /// While AVKit's own full screen is up, rotating is AVKit's business.
    var isInSystemFullScreen = false

    var isPresented: Bool { presented != nil }
    var isVideoVertical: Bool { player?.isVertical ?? false }

    func start(player: PlayerController) {
        guard observers.isEmpty else { return }
        self.player = player
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.deviceRotated() }
        })
        // The phone gets its own brightness back whenever the app is not in front.
        observers.append(center.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { Brightness.shared.giveBack() }
        })
        observers.append(center.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.isPresented == true { Brightness.shared.reapply() }
            }
        })
    }

    /// Called by each video page's player when it is made.
    func register(_ controller: AVPlayerViewController) {
        pagePlayers.removeAll { $0.value == nil }
        pagePlayers.append(WeakPlayerViewController(value: controller))
        // A page opened while the phone is already sideways goes full screen once it is shown.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, self.isInterfaceLandscape else { return }
            self.enter(forced: false)
        }
    }

    private func deviceRotated() {
        let orientation = UIDevice.current.orientation
        if orientation == .portrait {
            Orientation.releasePortraitHold()
            // An upright full screen was not opened by turning the phone, so this does not close it.
            if let presented, !presented.isUpright { exit(holdPortrait: false) }
        } else if orientation.isLandscape, !Orientation.isHoldingPortrait {
            enter(forced: false)
        }
    }

    /// `forced` is the full screen button: it also works with rotation lock on, by turning the
    /// screen sideways itself. For a vertical video it keeps the screen upright instead.
    func enter(forced: Bool) {
        guard presented == nil, !isInSystemFullScreen,
              UIApplication.shared.applicationState == .active,
              let player, !player.isAudioOnly, !player.isInPopup, !player.isInPictureInPicture,
              player.state == .loading || player.state == .ready,
              let page = visiblePagePlayer(), let top = topController(above: page) else { return }
        let upright = forced && player.isVertical
        let screen = FullScreenViewController(player: player, upright: upright, close: { [weak self] in
            self?.exit(holdPortrait: true)
        }, onShape: { [weak self] isVertical in
            self?.videoShapeChanged(isVertical: isVertical)
        })
        screen.onDismissed = { [weak self, weak screen] in
            guard let self, let screen else { return }
            self.closed(screen)
        }
        screen.modalPresentationStyle = .fullScreen
        screen.modalTransitionStyle = .crossDissolve
        screen.view.tintColor = page.view.window?.tintColor
        screen.overrideUserInterfaceStyle = .dark
        presented = screen
        Orientation.enterFullScreen(upright: upright)
        top.present(screen, animated: true)
        NSLog("[player] full screen (%@, %@)", forced ? "button" : "rotation",
              upright ? "upright" : "sideways")
    }

    /// The queue moved on to a video of the other shape. A phone held sideways keeps its screen.
    private func videoShapeChanged(isVertical: Bool) {
        guard let screen = presented, !screen.isBeingDismissed, screen.isUpright != isVertical,
              !(isVertical && UIDevice.current.orientation.isLandscape) else { return }
        screen.isUpright = isVertical
        Orientation.enterFullScreen(upright: isVertical)
    }

    /// `holdPortrait`: the close button, which may be pressed with the phone still sideways; the
    /// screen then stays upright until the phone is turned upright too, instead of reopening.
    func exit(holdPortrait: Bool) {
        guard let screen = presented, !screen.isBeingDismissed else { return }
        holdPortraitOnClose = holdPortrait
        screen.dismiss(animated: true)
    }

    /// Once the full screen is gone, however it was closed: the sideways-only screen would refuse
    /// to turn upright while still presented.
    private func closed(_ screen: UIViewController) {
        guard presented === screen else { return }
        presented = nil
        Brightness.shared.leavePlayer()
        let hold = holdPortraitOnClose && UIDevice.current.orientation.isLandscape
        holdPortraitOnClose = true
        Orientation.exitFullScreen(holdPortrait: hold)
    }

    private var isInterfaceLandscape: Bool {
        visiblePagePlayer()?.view.window?.windowScene?.interfaceOrientation.isLandscape ?? false
    }

    /// The video page player on screen: in a window, and not covered by a sheet or another page.
    private func visiblePagePlayer() -> AVPlayerViewController? {
        for entry in pagePlayers.reversed() {
            guard let controller = entry.value, let view = controller.viewIfLoaded,
                  view.window != nil, let top = topController(above: controller),
                  view.isDescendant(of: top.view) else { continue }
            return controller
        }
        return nil
    }

    private func topController(above controller: UIViewController) -> UIViewController? {
        var top = controller.view.window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}

private struct WeakPlayerViewController {
    weak var value: AVPlayerViewController?
}

/// The full screen: the video in SwiftUI, and above it, in UIKit, the button to leave full screen
/// and the brightness bar. They are UIKit views beside the player rather than SwiftUI buttons
/// over it, because AVKit's own views would take their taps.
private final class FullScreenViewController: UIViewController {
    var onDismissed: () -> Void = {}
    /// Portrait for a vertical video, else landscape.
    var isUpright: Bool
    private let video: UIHostingController<AnyView>
    private let controls: FullScreenControls

    init(player: PlayerController, upright: Bool, close: @escaping () -> Void,
         onShape: @escaping (_ isVertical: Bool) -> Void) {
        isUpright = upright
        let controls = FullScreenControls(close: close) { [weak player] in player?.isPlaying ?? false }
        self.controls = controls
        video = UIHostingController(rootView: AnyView(
            FullScreenPlayerView(player: player, close: close, onTap: { [weak controls] onControl in
                controls?.videoTapped(onControl: onControl)
            }, onShape: onShape)
            .environmentObject(player)
        ))
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        addChild(video)
        video.view.backgroundColor = .black
        video.view.frame = view.bounds
        video.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(video.view)
        video.didMove(toParent: self)
        controls.frame = view.bounds
        controls.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(controls)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed { onDismissed() }
    }

    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var prefersStatusBarHidden: Bool { true }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        isUpright ? .portrait : .landscape
    }
}

/// The video on its own, as on the video page, with SponsorBlock's skip button.
private struct FullScreenPlayerView: View {
    @ObservedObject var player: PlayerController
    let close: () -> Void
    let onTap: (Bool) -> Void
    let onShape: (Bool) -> Void

    /// nil until the video plays: before that, its shape can be a guess.
    private var shape: Bool? { player.state == .ready ? player.isVertical : nil }
    private var mustClose: Bool { player.current == nil || player.isAudioOnly || player.isInPopup }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoPlayerView(player: player.player, kind: .fullScreen, onTap: onTap) { active in
                player.isInPictureInPicture = active
            }
            .ignoresSafeArea()
            if player.state == .loading {
                ProgressView().tint(.white)
            }
            if case .failed(let message) = player.state {
                Text(message)
                    .font(.footnote)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .padding()
            }
        }
        .overlay(alignment: .topTrailing) { SkipBanner().padding(.top, 8) }
        .onChange(of: mustClose) { if $0 { close() } }
        .onChange(of: shape) { if let isVertical = $0 { onShape(isVertical) } }
    }
}

/// The buttons down the left side. They come and go with AVKit's controls: a tap on the video
/// shows or hides them, they hide a few seconds later while the video plays, and stay while it
/// is paused.
private final class FullScreenControls: UIView {
    private let close: () -> Void
    private let exitButton = FullScreenControls.roundButton("arrow.down.right.and.arrow.up.left",
                                                            label: "Exit full screen")
    private let sunButton = FullScreenControls.roundButton("sun.max", label: "Brightness")
    private let buttons = UIStackView()
    private let panel = UIStackView()
    private let autoButton = UIButton(type: .system)
    private let slider = UISlider()
    private lazy var sliderTouch = SliderTouch(slider)
    private var hideTimer: Timer?
    private let isPlaying: () -> Bool
    private var isShown = false
    private var isPanelOpen = false
    private var rowCenter: NSLayoutConstraint?

    init(close: @escaping () -> Void, isPlaying: @escaping () -> Bool) {
        self.close = close
        self.isPlaying = isPlaying
        super.init(frame: .zero)
        backgroundColor = .clear

        exitButton.addAction(UIAction { [weak self] _ in self?.close() }, for: .primaryActionTriggered)
        sunButton.addAction(UIAction { [weak self] _ in self?.toggleBrightness() },
                            for: .primaryActionTriggered)
        buttons.axis = .vertical
        buttons.spacing = 16
        // Hidden at first, as AVKit's controls are: the first tap shows both.
        buttons.alpha = 0
        buttons.addArrangedSubview(exitButton)
        buttons.addArrangedSubview(sunButton)

        var auto = UIButton.Configuration.filled()
        auto.title = "Auto"
        auto.cornerStyle = .capsule
        auto.buttonSize = .mini
        auto.titleLineBreakMode = .byClipping
        autoButton.configuration = auto
        autoButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        autoButton.setContentHuggingPriority(.required, for: .horizontal)
        autoButton.accessibilityHint = "Gives the phone its own brightness back"
        autoButton.addAction(UIAction { [weak self] _ in
            Brightness.shared.auto()
            self?.refreshBrightness()
            self?.show()
        }, for: .primaryActionTriggered)

        slider.minimumValue = 0
        slider.maximumValue = 1
        slider.minimumTrackTintColor = .white
        slider.accessibilityLabel = "Brightness"
        slider.transform = CGAffineTransform(rotationAngle: -.pi / 2)
        slider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            Brightness.shared.set(CGFloat(self.slider.value))
            self.refreshBrightness()
            self.show()
        }, for: .valueChanged)
        // The bar's time on screen starts again when the finger leaves it.
        sliderTouch.addAction(UIAction { [weak self] _ in self?.show() },
                              for: [.touchUpInside, .touchUpOutside, .touchCancel])
        // A rotated slider keeps its unrotated frame for layout: it sits in a holder the other way.
        let holder = sliderTouch
        holder.translatesAutoresizingMaskIntoConstraints = false
        slider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            holder.widthAnchor.constraint(equalToConstant: 52),
            holder.heightAnchor.constraint(equalToConstant: 150),
            slider.widthAnchor.constraint(equalToConstant: 150),
            slider.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            slider.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
        ])

        panel.axis = .vertical
        panel.alignment = .center
        panel.spacing = 10
        panel.isLayoutMarginsRelativeArrangement = true
        panel.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10,
                                                                 trailing: 10)
        panel.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        panel.layer.cornerRadius = 16
        panel.addArrangedSubview(autoButton)
        panel.addArrangedSubview(Self.icon("sun.max.fill"))
        panel.addArrangedSubview(holder)
        panel.addArrangedSubview(Self.icon("sun.min"))
        // Shown and hidden by its alpha, never by `isHidden` in a stack view: animating that one can
        // leave the bar drawn but hidden for UIKit, so on screen for good and deaf to touches.
        panel.alpha = 0

        buttons.translatesAutoresizingMaskIntoConstraints = false
        panel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(buttons)
        addSubview(panel)
        let rowCenter = buttons.centerYAnchor.constraint(equalTo: centerYAnchor)
        self.rowCenter = rowCenter
        NSLayoutConstraint.activate([
            buttons.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 8),
            rowCenter,
            panel.leadingAnchor.constraint(equalTo: buttons.trailingAnchor, constant: 12),
            panel.centerYAnchor.constraint(equalTo: buttons.centerYAnchor),
        ])
        refreshBrightness()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Upright, AVKit's skip and pause buttons take the whole width in the middle: stay above them.
    override func layoutSubviews() {
        rowCenter?.constant = bounds.height > bounds.width ? -170 : 0
        super.layoutSubviews()
    }

    /// Touches outside the buttons go through to the video and AVKit's controls.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }

    /// A tap on one of AVKit's controls keeps them up; elsewhere it shows or hides them, as AVKit
    /// does with its own.
    func videoTapped(onControl: Bool) {
        if onControl || !isShown { show() } else { hide() }
    }

    func show() {
        isShown = true
        fade(0.2)
        hideTimer?.invalidate()
        // The brightness bar stays longer: it is being used.
        hideTimer = Timer.scheduledTimer(withTimeInterval: isPanelOpen ? 7 : 3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hideIfPlaying() }
        }
    }

    /// AVKit keeps its controls up while the video is paused, and so do these. They also stay while
    /// a finger is on the brightness bar.
    private func hideIfPlaying() {
        if isPlaying(), !sliderTouch.isTracking { hide() } else { show() }
    }

    private func hide() {
        isShown = false
        isPanelOpen = false
        hideTimer?.invalidate()
        fade(0.3)
    }

    private func toggleBrightness() {
        refreshBrightness()
        isPanelOpen.toggle()
        show()
    }

    /// Brings what is on screen in line with `isShown` and `isPanelOpen`, from wherever a previous
    /// animation got to. The bar is never there without the buttons.
    private func fade(_ duration: TimeInterval) {
        UIView.animate(withDuration: duration, delay: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.buttons.alpha = self.isShown ? 1 : 0
            self.panel.alpha = self.isShown && self.isPanelOpen ? 1 : 0
        }
    }

    private func refreshBrightness() {
        let brightness = Brightness.shared
        slider.value = Float(brightness.level)
        sunButton.configuration?.image = UIImage(systemName: brightness.isManual ? "sun.max.fill"
                                                                                 : "sun.max")
        autoButton.configuration?.baseBackgroundColor = brightness.isManual
            ? UIColor.white.withAlphaComponent(0.2) : .white
        autoButton.configuration?.baseForegroundColor = brightness.isManual ? .white : .black
        autoButton.accessibilityTraits = brightness.isManual ? .button : [.button, .selected]
    }

    private static func roundButton(_ systemImage: String, label: String) -> UIButton {
        var configuration = UIButton.Configuration.filled()
        configuration.image = UIImage(systemName: systemImage)
        configuration.preferredSymbolConfigurationForImage =
            UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        configuration.cornerStyle = .capsule
        configuration.baseBackgroundColor = UIColor.black.withAlphaComponent(0.45)
        configuration.baseForegroundColor = .white
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = label
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44),
        ])
        return button
    }

    private static func icon(_ systemImage: String) -> UIImageView {
        let view = UIImageView(image: UIImage(systemName: systemImage))
        view.tintColor = .white
        return view
    }
}

/// Holds a slider and takes its touches, to follow the finger from anywhere along the bar, where
/// UISlider wants it on the thumb. The slider itself stays for its looks and for VoiceOver.
private final class SliderTouch: UIControl {
    private let slider: UISlider

    init(_ slider: UISlider) {
        self.slider = slider
        super.init(frame: .zero)
        addSubview(slider)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        super.hitTest(point, with: event) == nil ? nil : self
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        follow(touch)
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        follow(touch)
        return true
    }

    private func follow(_ touch: UITouch) {
        let track = slider.trackRect(forBounds: slider.bounds)
        let thumb = slider.thumbRect(forBounds: slider.bounds, trackRect: track,
                                     value: slider.value).width
        // In the slider's own coordinates, which turn with it.
        let along = touch.location(in: slider).x - track.minX - thumb / 2
        let position = min(1, max(0, along / max(1, track.width - thumb)))
        slider.value = slider.minimumValue
            + (slider.maximumValue - slider.minimumValue) * Float(position)
        slider.sendActions(for: .valueChanged)
    }
}

/// The screen brightness chosen in the player. iOS lets an app set the brightness but not turn
/// the phone's automatic brightness on or off, so Auto means giving back the brightness the phone
/// had, which iOS then keeps adjusting as usual.
@MainActor
final class Brightness: ObservableObject {
    static let shared = Brightness()

    /// nil is Auto.
    @Published private(set) var manual: CGFloat?
    /// The phone's brightness before the player changed it.
    private var original: CGFloat?

    var isManual: Bool { manual != nil }
    var level: CGFloat { manual ?? screen?.brightness ?? 0.5 }

    private var screen: UIScreen? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
    }

    func set(_ value: CGFloat) {
        let clamped = min(1, max(0, value))
        if original == nil { original = screen?.brightness }
        manual = clamped
        screen?.brightness = clamped
    }

    func auto() {
        manual = nil
        giveBack()
    }

    /// Leaving the player: Auto again, and the phone's brightness back.
    func leavePlayer() {
        auto()
    }

    /// The app leaves the foreground: the phone's brightness back, the choice kept for later.
    func giveBack() {
        guard let original else { return }
        screen?.brightness = original
        self.original = nil
    }

    func reapply() {
        guard let manual else { return }
        if original == nil { original = screen?.brightness }
        screen?.brightness = manual
    }
}
