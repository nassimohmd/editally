import AppKit
import Sparkle
import SwiftUI

/// In-app updates through Sparkle. Trimtime reads the feed named by SUFeedURL in Info.plist,
/// and installs only downloads signed with the key whose public half is SUPublicEDKey.
@MainActor
final class Updater: NSObject, ObservableObject, SPUStandardUserDriverDelegate {
    static let shared = Updater()

    @Published private(set) var canCheck = false
    @Published private(set) var lastChecked: Date?
    /// False when the build has no feed or no public key, e.g. a local build made before a key existed.
    let isConfigured: Bool

    private var controller: SPUStandardUpdaterController!
    private var observers: [NSKeyValueObservation] = []

    private override init() {
        let info = Bundle.main.infoDictionary ?? [:]
        let feed = (info["SUFeedURL"] as? String) ?? ""
        let key = (info["SUPublicEDKey"] as? String) ?? ""
        isConfigured = !feed.isEmpty && !key.isEmpty
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: isConfigured, updaterDelegate: nil,
                                                  userDriverDelegate: self)
        let updater = controller.updater
        canCheck = isConfigured && updater.canCheckForUpdates
        lastChecked = updater.lastUpdateCheckDate
        observers = [
            updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] u, _ in
                Task { @MainActor in self?.canCheck = (self?.isConfigured ?? false) && u.canCheckForUpdates }
            },
            updater.observe(\.lastUpdateCheckDate, options: [.new]) { [weak self] u, _ in
                Task { @MainActor in self?.lastChecked = u.lastUpdateCheckDate }
            },
        ]
    }

    var automaticallyChecks: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { objectWillChange.send(); controller.updater.automaticallyChecksForUpdates = newValue }
    }

    var automaticallyDownloads: Bool {
        get { controller.updater.automaticallyDownloadsUpdates }
        set { objectWillChange.send(); controller.updater.automaticallyDownloadsUpdates = newValue }
    }

    func checkForUpdates() {
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }

    // Trimtime lives in the menu bar, so bring it forward when Sparkle has something to show;
    // otherwise its update window can open behind the app you're working in.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool,
                                                               forUpdate update: SUAppcastItem,
                                                               state: SPUUserUpdateState) {
        DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
    }
}
