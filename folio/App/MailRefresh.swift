import BackgroundTasks
import UIKit

@MainActor
final class MailRefreshDelegate: NSObject, UIApplicationDelegate {
    private let scenePrivacy = ScenePrivacy()

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        MailRefresh.register()
        return true
    }
}

@MainActor
enum MailRefresh {
    private static let identifier = "com.thornboo.folio.mail.refresh"
    private static var registered: Bool?
    private static var pending = false

    private static var enabled: Bool {
        #if DEBUG
            if LedgerSession.live.isolatedFixture != nil { return false }
        #endif
        return registered == true
    }

    fileprivate static func register() {
        // Even a cold launch without a scene must register before launch finishes.
        guard registered == nil else { return }
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            run(task)
        }
    }

    @discardableResult
    static func schedule() -> Bool {
        guard enabled else { return false }
        // Replacing a queued request on every activation would postpone it indefinitely.
        if pending { return true }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 4 * 60 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
            pending = true
            return true
        } catch {
            return false
        }
    }

    static func cancel() {
        guard enabled else { return }
        // A previous process may have submitted the pending request.
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        pending = false
    }

    private static func run(_ task: BGTask) {
        pending = false
        let worker = Task { @MainActor in
            var success = false
            defer { task.setTaskCompleted(success: success && !Task.isCancelled) }
            guard enabled, !Task.isCancelled, UIApplication.shared.isProtectedDataAvailable else { return }
            success = await LedgerSession.live.refreshMailInBackground()
        }
        task.expirationHandler = { @Sendable in worker.cancel() }
        // Reserve the next opportunity even if the phone is currently locked.
        schedule()
    }
}
