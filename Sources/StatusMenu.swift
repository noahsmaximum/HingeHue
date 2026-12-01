import AppKit
import Combine

/// NSMenuItem that runs a closure.
final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = .command, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
        keyEquivalentModifierMask = modifiers
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { handler() }
}

@MainActor
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let model: AppModel
    private let openSettings: () -> Void
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let readout = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let lockInfo = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let wallpaperInfo = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var pauseItem: ActionItem!
    private var sourceItems: [WallpaperSourceKind: NSMenuItem] = [:]
    private var rangeItems: [Double: NSMenuItem] = [:]
    private var lastIconHue = Double.nan
    private var lastIconPaused = false
    private var lastTitle = ""
    private var cancellables = Set<AnyCancellable>()

    private static let globalMods: NSEvent.ModifierFlags = [.control, .option, .command]

    init(model: AppModel, openSettings: @escaping () -> Void) {
        self.model = model
        self.openSettings = openSettings
        super.init()
        buildMenu()

        let s = model.settings, sensor = model.sensor
        Publishers.Merge3(
            sensor.effect.objectWillChange,
            sensor.objectWillChange,
            s.objectWillChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.updateButton() }
            .store(in: &cancellables)
        updateButton()
    }

    private func buildMenu() {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        for info in [readout, lockInfo, wallpaperInfo] { info.isEnabled = false; menu.addItem(info) }
        menu.addItem(.separator())

        menu.addItem(ActionItem("Lock Original Hue at Current Angle", key: "l", modifiers: Self.globalMods) { [weak self] in
            self?.model.lockHueAtCurrentAngle()
        })
        menu.addItem(ActionItem("Reset Lock", key: "u", modifiers: Self.globalMods) { [weak self] in
            self?.model.resetLock()
        })
        pauseItem = ActionItem("Pause", key: "p", modifiers: Self.globalMods) { [weak self] in self?.model.togglePause() }
        menu.addItem(pauseItem)
        menu.addItem(.separator())

        let sourceMenu = NSMenu()
        for kind in WallpaperSourceKind.allCases {
            let item = ActionItem(kind.label) { [weak self] in
                guard let self else { return }
                if kind == .customImage && self.model.settings.customImagePath == nil {
                    self.model.chooseCustomImage()
                } else {
                    self.model.settings.source = kind
                }
            }
            sourceItems[kind] = item
            sourceMenu.addItem(item)
        }
        sourceMenu.addItem(.separator())
        sourceMenu.addItem(ActionItem("Choose Image…") { [weak self] in self?.model.chooseCustomImage() })
        sourceMenu.addItem(ActionItem("Refresh Wallpaper", key: "r") { [weak self] in self?.model.provider.refreshNow() })
        let sourceItem = NSMenuItem(title: "Wallpaper", action: nil, keyEquivalent: "")
        sourceItem.submenu = sourceMenu
        menu.addItem(sourceItem)

        let rangeMenu = NSMenu()
        for degrees in [90.0, 180.0, 360.0, 720.0] {
            let item = ActionItem("\(Int(degrees))° across full lid travel") { [weak self] in
                self?.model.settings.hueRange = degrees
            }
            rangeItems[degrees] = item
            rangeMenu.addItem(item)
        }
        let rangeItem = NSMenuItem(title: "Hue Sweep", action: nil, keyEquivalent: "")
        rangeItem.submenu = rangeMenu
        menu.addItem(rangeItem)

        menu.addItem(.separator())
        menu.addItem(ActionItem("Settings…", key: ",") { [weak self] in self?.openSettings() })
        menu.addItem(ActionItem("Quit HingeHue", key: "q") { NSApp.terminate(nil) })
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let s = model.settings, sensor = model.sensor
        if let reason = sensor.pauseReason {
            readout.title = reason
        } else {
            readout.title = String(format: "Lid %.0f°  →  hue %+.0f°", sensor.rawAngle ?? 0, sensor.effect.params.hue)
        }
        lockInfo.title = s.hueOffset == 0
            ? String(format: "Original colors at %.0f°", s.anchorAngle)
            : String(format: "Original colors at %.0f°, offset %+.0f°", s.anchorAngle, s.hueOffset)
        wallpaperInfo.title = model.provider.status
        wallpaperInfo.isHidden = model.provider.status.isEmpty
        pauseItem.state = s.paused ? .on : .off
        for (kind, item) in sourceItems { item.state = kind == s.source ? .on : .off }
        for (degrees, item) in rangeItems { item.state = degrees == s.hueRange ? .on : .off }
    }

    // MARK: Menu bar button

    private func updateButton() {
        guard let button = statusItem.button else { return }
        let s = model.settings
        let paused = model.sensor.pauseReason != nil
        let hue = model.sensor.effect.params.hue

        if s.tintedIcon {
            if lastIconHue.isNaN || abs(hue - lastIconHue) > 2 || paused != lastIconPaused {
                button.image = Self.hueDot(hue: hue, dimmed: paused)
                lastIconHue = hue
                lastIconPaused = paused
            }
        } else if !lastIconHue.isNaN || button.image == nil {
            let image = NSImage(systemSymbolName: paused ? "pause.circle" : "paintpalette", accessibilityDescription: "HingeHue")
            image?.isTemplate = true
            button.image = image
            lastIconHue = .nan
        }

        let title = s.showAngleInMenuBar && !paused ? String(format: " %.0f°", model.sensor.rawAngle ?? 0) : ""
        if title != lastTitle {
            button.title = title
            lastTitle = title
        }
    }

    /// A small color wheel rotated by the current hue shift, with the "original" red marker at the top.
    private static func hueDot(hue: Double, dimmed: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let circle = rect.insetBy(dx: 2, dy: 2)
            ctx.saveGState()
            ctx.addEllipse(in: circle)
            ctx.clip()
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let slices = 72
            for i in 0..<slices {
                let a0 = CGFloat(i) / CGFloat(slices) * 2 * .pi + .pi / 2
                ctx.move(to: center)
                ctx.addArc(center: center, radius: rect.width, startAngle: a0,
                           endAngle: a0 + 2 * .pi / CGFloat(slices) + 0.02, clockwise: false)
                ctx.closePath()
                var h = (Double(i) / Double(slices) + hue / 360).truncatingRemainder(dividingBy: 1)
                if h < 0 { h += 1 }
                ctx.setFillColor(NSColor(hue: CGFloat(h), saturation: 0.8, brightness: 0.95, alpha: 1).cgColor)
                ctx.fillPath()
            }
            ctx.restoreGState()
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.35).cgColor)
            ctx.setLineWidth(1)
            ctx.strokeEllipse(in: circle.insetBy(dx: 0.5, dy: 0.5))
            return true
        }
        guard dimmed else { return image }
        let faded = NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.35)
            return true
        }
        return faded
    }
}
