#if os(iOS)
import SwiftUI
import UIKit
import OSLog
import Intents

final class IOSAppDelegate: NSObject, UIApplicationDelegate {
    private let mediaIntentHandler = SystemMediaIntentHandler()

    func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
        intent is INPlayMediaIntent ? mediaIntentHandler : nil
    }

    // The scene-delegate replacement is iOS 27-only; iOS 26 uses this callback.
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        IOSOrientationPolicy.orientations(for: window)
    }
}

/// Limits rotation per window without replacing SwiftUI's scene or navigation host.
struct IOSOrientationPolicy: UIViewRepresentable {
    let allowsLandscape: Bool
    private static let policies = NSMapTable<UIWindow, NSHashTable<PolicyView>>(
        keyOptions: .weakMemory, valueOptions: .strongMemory
    )

    static func orientations(for window: UIWindow?) -> UIInterfaceOrientationMask {
        guard let window else { return .portrait }
        // Combine the requirements of all mounted surfaces in this window.
        let allowsLandscape = policies.object(forKey: window)?.allObjects.contains { $0.allowsLandscape } == true
        return allowsLandscape ? .allButUpsideDown : .portrait
    }

    func makeUIView(context: Context) -> PolicyView { PolicyView() }

    func updateUIView(_ view: PolicyView, context: Context) {
        view.allowsLandscape = allowsLandscape
    }

    static func dismantleUIView(_ view: PolicyView, coordinator: ()) {
        view.unregister()
    }

    final class PolicyView: UIView {
        private weak var registeredWindow: UIWindow?
        var allowsLandscape = false {
            didSet {
                if oldValue != allowsLandscape { updateOrientations() }
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateOrientations()
        }

        private func updateOrientations() {
            if registeredWindow !== window { unregister() }
            guard let window else { return }
            let registrations = policies.object(forKey: window) ?? NSHashTable<PolicyView>.weakObjects()
            registrations.add(self)
            policies.setObject(registrations, forKey: window)
            registeredWindow = window
            Self.applyOrientations(to: window)
        }

        func unregister() {
            guard let window = registeredWindow else { return }
            policies.object(forKey: window)?.remove(self)
            registeredWindow = nil
            Self.applyOrientations(to: window)
        }

        private static func applyOrientations(to window: UIWindow) {
            guard let scene = window.windowScene else { return }
            let mask = IOSOrientationPolicy.orientations(for: window)
            var controller = window.rootViewController
            while let presented = controller?.presentedViewController {
                controller = presented
            }
            controller?.setNeedsUpdateOfSupportedInterfaceOrientations()
            if controller !== window.rootViewController {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
            // Request a rotation only if the current geometry is no longer
            // supported by the remaining window policies.
            let orientation = scene.effectiveGeometry.interfaceOrientation
            let currentMask = UIInterfaceOrientationMask(rawValue: 1 << orientation.rawValue)
            guard orientation != .unknown, mask.intersection(currentMask).isEmpty else { return }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
                Logger(subsystem: "app.eonsen.elk", category: "Orientation")
                    .debug("Orientation request declined: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
#endif
