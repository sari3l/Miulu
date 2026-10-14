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
    private static let masks = NSMapTable<UIWindow, NSNumber>(
        keyOptions: .weakMemory, valueOptions: .strongMemory
    )

    static func orientations(for window: UIWindow?) -> UIInterfaceOrientationMask {
        guard let window, let value = masks.object(forKey: window) else { return .portrait }
        return UIInterfaceOrientationMask(rawValue: value.uintValue)
    }

    func makeUIView(context: Context) -> PolicyView { PolicyView() }

    func updateUIView(_ view: PolicyView, context: Context) {
        view.allowsLandscape = allowsLandscape
    }

    final class PolicyView: UIView {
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
            guard let window, let scene = window.windowScene else { return }
            let mask: UIInterfaceOrientationMask = allowsLandscape ? .allButUpsideDown : .portrait
            masks.setObject(NSNumber(value: mask.rawValue), forKey: window)
            var controller = window.rootViewController
            while let presented = controller?.presentedViewController {
                controller = presented
            }
            controller?.setNeedsUpdateOfSupportedInterfaceOrientations()
            if controller !== window.rootViewController {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
            // Updating the supported mask is enough when the current geometry
            // is already allowed. Request a rotation only when leaving a
            // landscape player for the portrait-only library.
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
