import AppKit
import Combine
import SwiftUI

struct WallpaperView: View {
    let displayID: CGDirectDisplayID
    @ObservedObject var provider: WallpaperProvider
    @ObservedObject var effect: EffectModel
    @ObservedObject var settings: Settings

    var body: some View {
        GeometryReader { geo in
            let item = provider.image(for: displayID)
            ZStack {
                if settings.source == .gradient {
                    LinearGradient(colors: settings.gradientPreset.colors,
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                        .id(settings.gradientPreset)
                        .transition(.opacity)
                } else if let item {
                    Image(nsImage: item.image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .id(item.id)
                        .transition(.opacity)
                } else {
                    Color.black
                }
            }
            .animation(.easeInOut(duration: 0.8), value: item?.id)
            .animation(.easeInOut(duration: 0.8), value: settings.gradientPreset)
            .frame(width: geo.size.width, height: geo.size.height)
            .hueRotation(.degrees(effect.params.hue))
            .saturation(effect.params.saturation)
            .brightness(effect.params.brightness)
        }
        .ignoresSafeArea()
    }
}

/// One borderless, click-through window per display, sitting at desktop level
/// (above the system wallpaper, below desktop icons) on every Space.
@MainActor
final class DesktopWindowController {
    private let model: AppModel
    private var windows: [NSWindow] = []
    private var builtInOnly: Bool
    private var cancellables = Set<AnyCancellable>()

    init(model: AppModel) {
        self.model = model
        builtInOnly = model.settings.builtInOnly
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.rebuild() } }
        // When every desktop window is covered (fullscreen app, locked screen), stop rendering and polling.
        NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.reportVisibility() } }
        model.settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                guard let self, self.builtInOnly != self.model.settings.builtInOnly else { return }
                self.builtInOnly = self.model.settings.builtInOnly
                self.rebuild()
            }
            .store(in: &cancellables)
        rebuild()
    }

    func rebuild() {
        windows.forEach { $0.orderOut(nil) }
        let screens = NSScreen.screens.filter { !builtInOnly || CGDisplayIsBuiltin($0.displayID) != 0 }
        windows = screens.map { screen in
            let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            window.ignoresMouseEvents = true
            window.isReleasedWhenClosed = false
            window.hasShadow = false
            window.backgroundColor = .black
            window.contentView = NSHostingView(rootView: WallpaperView(
                displayID: screen.displayID, provider: model.provider,
                effect: model.sensor.effect, settings: model.settings))
            window.setFrame(screen.frame, display: true)
            window.orderBack(nil)
            return window
        }
        DispatchQueue.main.async { [weak self] in self?.reportVisibility() }
    }

    private func reportVisibility() {
        model.setDesktopVisible(windows.contains { $0.occlusionState.contains(.visible) })
    }
}
