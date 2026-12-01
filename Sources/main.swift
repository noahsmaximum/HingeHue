import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Probe mode: `HingeHue --probe` prints the lid angle until Ctrl-C.

if CommandLine.arguments.contains("--probe") {
    guard let sensor = LidAngleSensor() else {
        print("No lid angle sensor found on this Mac.")
        exit(1)
    }
    while true {
        print(String(format: "lid angle: %.0f°", sensor.angle ?? -1))
        fflush(stdout)
        usleep(200_000)
    }
}

// MARK: - App model: owns the pieces and the user-facing actions.

@MainActor
final class LoginItem: ObservableObject {
    @Published private(set) var enabled = SMAppService.mainApp.status == .enabled
    @Published private(set) var message: String?

    func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            message = nil
        } catch {
            message = error.localizedDescription
        }
        let status = SMAppService.mainApp.status
        enabled = status == .enabled
        if status == .requiresApproval { message = "Approve HingeHue in System Settings › General › Login Items." }
    }
}

@MainActor
final class AppModel {
    let settings = Settings.shared
    let sensor: SensorController
    let provider: WallpaperProvider
    let login = LoginItem()

    private var desktopVisible = true
    private var settingsVisible = false

    init() {
        sensor = SensorController(settings: settings)
        provider = WallpaperProvider(settings: settings)
    }

    // Only spend energy on rendering and polling while something on screen shows it.
    func setDesktopVisible(_ visible: Bool) {
        desktopVisible = visible
        provider.setVisible(visible)
        sensor.setVisible(desktopVisible || settingsVisible)
    }

    func setSettingsVisible(_ visible: Bool) {
        settingsVisible = visible
        sensor.setVisible(desktopVisible || settingsVisible)
    }

    /// Make the current lid angle show the wallpaper's original colors.
    func lockHueAtCurrentAngle() {
        settings.anchorAngle = sensor.angle.rounded()
        settings.hueOffset = 0
    }

    func resetLock() {
        settings.anchorAngle = settings.minAngle
        settings.hueOffset = 0
    }

    func togglePause() { settings.paused.toggle() }

    func chooseCustomImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.customImagePath = url.path
        settings.source = .customImage
    }

    func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.7; /usr/bin/open \"$0\"", path]
        try? task.run()
        NSApp.terminate(nil)
    }
}

// MARK: - App delegate

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var model: AppModel!
    private var desktop: DesktopWindowController!
    private var menu: StatusMenuController!
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        model = AppModel()
        desktop = DesktopWindowController(model: model)
        menu = StatusMenuController(model: model, openSettings: { [weak self] in self?.showSettings() })

        let hotKeys = HotKeyCenter.shared
        hotKeys.register(key: .l) { [weak self] in self?.model.lockHueAtCurrentAngle() }
        hotKeys.register(key: .u) { [weak self] in self?.model.resetLock() }
        hotKeys.register(key: .p) { [weak self] in self?.model.togglePause() }

        // First run: open settings so the user sees the permission prompt and options.
        if !UserDefaults.standard.bool(forKey: "hasLaunched") {
            UserDefaults.standard.set(true, forKey: "hasLaunched")
            showSettings()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    func showSettings() {
        if settingsWindow == nil {
            let view = SettingsView(model: model, settings: model.settings, sensor: model.sensor,
                                    provider: model.provider, effect: model.sensor.effect, login: model.login)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "HingeHue"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            window.setFrameAutosaveName("HingeHueSettings")
            window.delegate = self
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        model.setSettingsVisible(window.occlusionState.contains(.visible))
    }

    /// Tear the settings UI down on close so it stops observing (and redrawing) in the background.
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        model.setSettingsVisible(false)
        DispatchQueue.main.async { [weak self] in self?.settingsWindow = nil }
    }
}

// MARK: - Entry point

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory) // menu-bar only, no Dock icon
    app.run()
}
