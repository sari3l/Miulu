#if os(iOS)
import CarPlay
import UIKit

@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var coordinator: CarPlayCoordinator?

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        guard let services = CarPlayServices.shared else {
            let template = CPListTemplate(title: "Elk", sections: [])
            template.emptyViewTitleVariants = ["无法加载资料库"]
            template.emptyViewSubtitleVariants = ["请在停车后打开 iPhone 上的 Elk 重试。"]
            interfaceController.setRootTemplate(template, animated: false, completion: nil)
            return
        }
        coordinator?.disconnect()
        let coordinator = CarPlayCoordinator(services: services)
        self.coordinator = coordinator
        coordinator.connect(interfaceController)
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        coordinator?.disconnect()
        coordinator = nil
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        coordinator?.reloadLibrary()
    }
}
#endif
