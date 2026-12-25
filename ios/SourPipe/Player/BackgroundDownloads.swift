import BackgroundTasks
import UIKit

/// Asks iOS to keep the app running while downloads the user started are not finished.
///
/// From iOS 26 a continued processing task does it with the screen locked or in another app: iOS
/// shows its progress, and the user or iOS may end it. Before, or when iOS refuses, the app gets
/// the usual half minute. Either way what was fetched is kept, and the queue goes on when the app
/// is opened again.
@MainActor
final class BackgroundDownloads {
    private var continued: BGTask?
    /// The request iOS has not answered yet, or the task now running.
    private var identifier: String?
    private var shortGrant = UIBackgroundTaskIdentifier.invalid
    private var fraction = 0.0
    private var subtitle = ""

    /// Must be called with the app on screen, following what the user did.
    func begin(subtitle: String) {
        self.subtitle = subtitle
        fraction = 0
        guard #available(iOS 26.0, *), identifier == nil,
              UIApplication.shared.applicationState != .background,
              let bundle = Bundle.main.bundleIdentifier else { return }
        // One name for each request: iOS allows a single handler for a name, for the app's life.
        let identifier = "\(bundle).downloads.\(UUID().uuidString)"
        self.identifier = identifier
        let isRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier,
                                                           using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, self.identifier == identifier else {
                    // The downloads finished before iOS answered.
                    return task.setTaskCompleted(success: true)
                }
                NSLog("[download] iOS lets the downloads continue in the background")
                self.continued = task
                task.expirationHandler = { [weak self] in
                    DispatchQueue.main.async { self?.expired(identifier) }
                }
                self.report()
            }
        }
        do {
            guard isRegistered else { return self.identifier = nil }
            try BGTaskScheduler.shared.submit(BGContinuedProcessingTaskRequest(
                identifier: identifier, title: "Downloading", subtitle: subtitle))
        } catch {
            NSLog("[download] no continued task: %@", error.localizedDescription)
            self.identifier = nil
        }
    }

    func update(fraction: Double, subtitle: String) {
        self.fraction = max(self.fraction, fraction)
        self.subtitle = subtitle
        report()
    }

    /// The app leaves the screen with downloads running.
    func appDidEnterBackground() {
        guard shortGrant == .invalid else { return }
        shortGrant = UIApplication.shared.beginBackgroundTask(withName: "Downloads") { [weak self] in
            MainActor.assumeIsolated { self?.endShortGrant() }
        }
    }

    func end() {
        continued?.setTaskCompleted(success: true)
        continued = nil
        identifier = nil
        endShortGrant()
    }

    private func expired(_ identifier: String) {
        guard self.identifier == identifier else { return }
        NSLog("[download] the background task ended early")
        continued?.setTaskCompleted(success: false)
        continued = nil
        self.identifier = nil
    }

    private func endShortGrant() {
        guard shortGrant != .invalid else { return }
        UIApplication.shared.endBackgroundTask(shortGrant)
        shortGrant = .invalid
    }

    private func report() {
        guard #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask else { return }
        task.progress.totalUnitCount = 1000
        task.progress.completedUnitCount = Int64(min(fraction, 1) * 1000)
        if task.subtitle != subtitle { task.updateTitle("Downloading", subtitle: subtitle) }
    }
}
