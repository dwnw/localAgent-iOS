import Foundation
import UIKit

enum ModelDownloadSession {
    static let identifier = "com.dwnw.localagent.model-downloads"
}

/// Bridges UIKit's background URLSession completion handler with the model
/// downloader's `URLSession` delegate. Handles races in either callback order.
final class BackgroundSessionCompletionStore: @unchecked Sendable {
    static let shared = BackgroundSessionCompletionStore()

    private let lock = NSLock()
    private var handlers: [String: () -> Void] = [:]
    private var finishedIdentifiers: Set<String> = []

    func store(_ handler: @escaping () -> Void, for identifier: String) {
        lock.lock()
        if finishedIdentifiers.remove(identifier) != nil {
            lock.unlock()
            DispatchQueue.main.async { handler() }
            return
        }
        handlers[identifier] = handler
        lock.unlock()
    }

    func finish(for identifier: String) {
        lock.lock()
        if let handler = handlers.removeValue(forKey: identifier) {
            lock.unlock()
            DispatchQueue.main.async { handler() }
        } else {
            finishedIdentifiers.insert(identifier)
            lock.unlock()
        }
    }
}

@MainActor
final class LocalAgentAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Warm up the background download session early so URLSession events
        // are delivered even when the app is relaunched in the background.
        _ = ModelManager.shared
        return true
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        _ = ModelManager.shared
        BackgroundSessionCompletionStore.shared.store(completionHandler, for: identifier)
    }
}
