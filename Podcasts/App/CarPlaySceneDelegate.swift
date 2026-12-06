import CarPlay
import OSLog

@MainActor final class CarPlaySceneDelegate: NSObject, CPTemplateApplicationSceneDelegate {
    private var interface: CarPlayInterface?

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didConnect controller: CPInterfaceController) {
        AppLog.ui.notice("CarPlay connected")
        interface?.disconnect()
        interface = nil
        guard !AIAvailability.ineligible else {
            Self.showUnavailable("This iPhone is not supported", on: controller)
            return
        }
        guard let store = AppDelegate.store else {
            AppLog.ui.error("CarPlay library unavailable")
            Self.showUnavailable("Library unavailable", on: controller)
            return
        }
        interface = CarPlayInterface(store: store, controller: controller)
        store.launch()
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnectInterfaceController controller: CPInterfaceController) {
        AppLog.ui.notice("CarPlay disconnected")
        guard interface?.controller === controller else { return }
        interface?.disconnect()
        interface = nil
    }

    private static func showUnavailable(_ message: String, on controller: CPInterfaceController) {
        let list = CPListTemplate(title: Branding.name, sections: [])
        list.emptyViewTitleVariants = [message]
        controller.setRootTemplate(list, animated: false, completion: CarPlayInterface.logTemplateResult)
    }
}
