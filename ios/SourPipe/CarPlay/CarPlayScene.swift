import CarPlay

/// The car's screen. iOS may launch the app for it alone, with no window on the iPhone.
/// CarPlay only shows apps with Apple's entitlement (see AGENTS.md): without it, nothing here runs.
final class CarPlayScene: UIResponder, CPTemplateApplicationSceneDelegate {
    private var controller: CarPlayController?

    func templateApplicationScene(_ scene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController) {
        NSLog("[carplay] connected")
        controller = CarPlayController(interface: interfaceController, model: .shared)
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene,
                                  didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        NSLog("[carplay] disconnected")
        controller?.disconnect()
        controller = nil
    }
}
