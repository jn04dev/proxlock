import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: ProxLockCoordinator?
    private var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let coordinator = ProxLockCoordinator()
        let statusBarController = StatusBarController(coordinator: coordinator)
        self.coordinator = coordinator
        self.statusBarController = statusBarController

        coordinator.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.stop()
    }
}
