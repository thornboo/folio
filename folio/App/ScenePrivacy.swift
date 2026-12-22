import UIKit

/// A SwiftUI overlay below a presented sheet cannot hide that sheet in the
/// task switcher. Cover each scene synchronously without taking key status.
@MainActor
final class ScenePrivacy: NSObject {
    private var covers: [ObjectIdentifier: UIWindow] = [:]

    override init() {
        super.init()
        let center = NotificationCenter.default
        for name in [UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification] {
            center.addObserver(self, selector: #selector(cover(_:)), name: name, object: nil)
        }
        for name in [UIScene.didActivateNotification, UIScene.didDisconnectNotification] {
            center.addObserver(self, selector: #selector(uncover(_:)), name: name, object: nil)
        }
    }

    @objc private func cover(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene else { return }
        let id = ObjectIdentifier(scene)
        guard covers[id] == nil else { return }
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        controller.view.backgroundColor = .systemBackground
        controller.view.accessibilityViewIsModal = true
        window.rootViewController = controller
        window.windowLevel = .alert + 1
        window.isUserInteractionEnabled = false
        window.isHidden = false
        covers[id] = window
    }

    @objc private func uncover(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene else { return }
        covers.removeValue(forKey: ObjectIdentifier(scene))?.isHidden = true
    }
}
