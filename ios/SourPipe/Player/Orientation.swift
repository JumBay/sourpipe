import Intents
import UIKit

/// Full screen video is landscape, even with rotation lock on, except that a vertical video opened
/// by the button is upright, and stays so however the phone is held.
/// The app delegate reports `mask`; changing it and asking the scene to rotate does the rest.
@MainActor
enum Orientation {
    private(set) static var mask: UIInterfaceOrientationMask = defaultMask

    private static var defaultMask: UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
    }

    /// iPad full screen already fits either way, so only phones are forced.
    private static var applies: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    static func enterFullScreen(upright: Bool = false) {
        guard applies else { return }
        isHoldingPortrait = false
        set(upright ? .portrait : .landscape, request: upright ? .portrait : .landscape)
    }

    /// With `holdPortrait`, the screen stays upright while the phone is still sideways, until
    /// `releasePortraitHold`: leaving full screen by its button must not turn straight back.
    static func exitFullScreen(holdPortrait: Bool = false) {
        guard applies else { return }
        isHoldingPortrait = holdPortrait
        set(holdPortrait ? .portrait : defaultMask, request: .portrait)
    }

    private(set) static var isHoldingPortrait = false

    /// The phone is upright again: it may rotate as usual.
    static func releasePortraitHold() {
        guard isHoldingPortrait else { return }
        isHoldingPortrait = false
        set(defaultMask, request: .portrait)
    }

    private static func set(_ newMask: UIInterfaceOrientationMask,
                            request: UIInterfaceOrientationMask) {
        mask = newMask
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                var controller = window.rootViewController
                while let current = controller {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = current.presentedViewController
                }
            }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: request)) { error in
                NSLog("[player] rotation refused: %@", error.localizedDescription)
            }
        }
        NSLog("[player] orientation mask %lu", newMask.rawValue)
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated { Orientation.mask }
    }

    func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
        intent is INPlayMediaIntent ? MainActor.assumeIsolated { SiriMedia.shared } : nil
    }
}
