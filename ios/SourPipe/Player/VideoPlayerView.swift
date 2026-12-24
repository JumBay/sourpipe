import AVKit
import SwiftUI
import UIKit

/// The system player UI: controls, AirPlay, speed menu and Picture in Picture.
struct VideoPlayerView: UIViewControllerRepresentable {
    /// The video page's player, or the one of the app's own full screen.
    enum Kind {
        case page, fullScreen
    }

    let player: AVPlayer
    var kind = Kind.page
    /// Full screen: any tap on the video, which also shows or hides AVKit's controls. True when
    /// it landed on one of those controls, which then stay.
    var onTap: (_ onControl: Bool) -> Void = { _ in }
    var onPictureInPicture: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(kind: kind, onTap: onTap, onPictureInPicture: onPictureInPicture)
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.updatesNowPlayingInfoCenter = false
        controller.delegate = context.coordinator
        context.coordinator.attach(controller, player: player)
        switch kind {
        case .page:
            FullScreenController.shared.register(controller)
            #if DEBUG
            context.coordinator.enterFullScreenForTesting()
            #endif
        case .fullScreen:
            context.coordinator.observeTaps(on: controller.view)
        }
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if context.coordinator.detached == false, controller.player !== player {
            controller.player = player
        }
    }

    /// iOS pauses a player whose video is on screen when the app leaves the foreground. Detaching
    /// it keeps the audio going; during Picture in Picture it must stay attached.
    final class Coordinator: NSObject, AVPlayerViewControllerDelegate, UIGestureRecognizerDelegate {
        private weak var controller: AVPlayerViewController?
        private let kind: Kind
        private let onTap: (Bool) -> Void
        private var player: AVPlayer?
        private var observers: [NSObjectProtocol] = []
        private var inPictureInPicture = false
        var detached = false
        private let onPictureInPicture: (Bool) -> Void

        init(kind: Kind, onTap: @escaping (Bool) -> Void,
             onPictureInPicture: @escaping (Bool) -> Void) {
            self.kind = kind
            self.onTap = onTap
            self.onPictureInPicture = onPictureInPicture
        }

        /// Sees taps without taking them from AVKit's controls.
        func observeTaps(on view: UIView) {
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            view.addGestureRecognizer(tap)
        }

        @objc private func tapped(_ tap: UITapGestureRecognizer) {
            guard let root = tap.view else { return }
            var view = root.hitTest(tap.location(in: root), with: nil)
            var onControl = false
            // AVKit's controls have no public classes: a control, or a view named like a button or
            // a slider. Not "Controls": the view holding all of them covers the whole video.
            while let current = view, current !== root, !onControl {
                let name = String(describing: type(of: current))
                onControl = current is UIControl
                    || ["Button", "Slider", "Scrubber"].contains { name.contains($0) }
                view = current.superview
            }
            onTap(onControl)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        func attach(_ controller: AVPlayerViewController, player: AVPlayer) {
            self.controller = controller
            self.player = player
            let center = NotificationCenter.default
            observers.append(center.addObserver(
                forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
            ) { [weak self] _ in
                guard let self, !self.inPictureInPicture else { return }
                self.detached = true
                self.controller?.player = nil
            })
            observers.append(center.addObserver(
                forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.detached = false
                self.controller?.player = self.player
            })
        }

        deinit {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
        }

        func playerViewControllerWillStartPictureInPicture(_ c: AVPlayerViewController) {
            inPictureInPicture = true
            onPictureInPicture(true)
        }

        func playerViewControllerDidStopPictureInPicture(_ c: AVPlayerViewController) {
            inPictureInPicture = false
            onPictureInPicture(false)
        }

        func playerViewController(
            _ controller: AVPlayerViewController,
            willBeginFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator
        ) {
            FullScreenController.shared.isInSystemFullScreen = true
            let kind = kind
            coordinator.animate(alongsideTransition: nil) { context in
                if context.isCancelled {
                    FullScreenController.shared.isInSystemFullScreen = false
                } else if kind == .page {
                    // The app's own full screen has already turned the screen as needed.
                    Orientation.enterFullScreen(upright: FullScreenController.shared.isVideoVertical)
                }
            }
        }

        func playerViewController(
            _ controller: AVPlayerViewController,
            willEndFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator
        ) {
            let kind = kind
            coordinator.animate(alongsideTransition: nil) { context in
                // A cancelled swipe leaves the video full screen.
                guard !context.isCancelled else { return }
                FullScreenController.shared.isInSystemFullScreen = false
                if kind == .page { Orientation.exitFullScreen() }
            }
        }

        #if DEBUG
        /// CI: `-testFullscreen YES` enters full screen as the button would, through AVKit's
        /// own method, which has no public name. Debug builds only.
        func enterFullScreenForTesting() {
            guard UserDefaults.standard.bool(forKey: "testFullscreen"), let controller else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak controller] in
                let selector = NSSelectorFromString("enterFullScreenAnimated:completionHandler:")
                guard let controller, controller.responds(to: selector) else {
                    NSLog("[player] cannot enter full screen for the test")
                    return
                }
                typealias Enter = @convention(c) (AnyObject, Selector, Bool, AnyObject?) -> Void
                unsafeBitCast(controller.method(for: selector), to: Enter.self)(
                    controller, selector, true, nil)
                NSLog("[player] entered full screen for the test")
            }
        }
        #endif
    }
}
