import AppKit
import Combine
import IOKit.ps

/// The visual adjustment applied to every wallpaper window.
struct EffectParams: Equatable {
    var hue: Double = 0          // degrees
    var saturation: Double = 1   // multiplier
    var brightness: Double = 0   // additive, -1…1
}

/// Pure mapping from lid angle + settings to effect parameters.
@MainActor
enum HueMapping {
    /// Linear lid progress in [0, 1] across the configured travel range.
    static func linearProgress(_ angle: Double, _ s: Settings) -> Double {
        let lo = min(s.minAngle, s.maxAngle - 1)
        let hi = max(s.maxAngle, lo + 1)
        return min(max((angle - lo) / (hi - lo), 0), 1)
    }

    static func curvedProgress(_ angle: Double, _ s: Settings) -> Double {
        s.curve.apply(linearProgress(angle, s), steps: s.steps)
    }

    static func hue(at angle: Double, _ s: Settings) -> Double {
        let delta = curvedProgress(angle, s) - curvedProgress(s.anchorAngle, s)
        return delta * s.hueRange * (s.invert ? -1 : 1) + s.hueOffset
    }

    static func params(angle: Double, _ s: Settings) -> EffectParams {
        let closedness = 1 - linearProgress(angle, s)
        return EffectParams(
            hue: hue(at: angle, s),
            saturation: 1 - s.saturationAmount * closedness,
            brightness: -0.6 * s.dimAmount * closedness)
    }
}

/// Observed by the wallpaper windows; kept separate so UI-only state doesn't redraw them.
@MainActor
final class EffectModel: ObservableObject {
    @Published var params = EffectParams()
}

/// Polls the lid sensor (fast while it's moving, slow when still), smooths the reading,
/// handles pause conditions and publishes effect parameters.
@MainActor
final class SensorController: ObservableObject {
    @Published private(set) var rawAngle: Double?
    @Published private(set) var angle: Double = 0
    @Published private(set) var pauseReason: String?

    let effect = EffectModel()
    var hasSensor: Bool { sensor != nil }

    private let sensor = LidAngleSensor()
    private let settings: Settings
    private var timer: Timer?
    private var interval: TimeInterval = 0
    private var fastUntil = Date.distantPast
    private var initialized = false
    private var screensAsleep = false
    private var onBattery = false
    private var lastPowerCheck = Date.distantPast
    private var cancellables = Set<AnyCancellable>()

    init(settings: Settings) {
        self.settings = settings
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensAsleep = true }
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensAsleep = false; self?.tick() }
        }
        // Re-apply immediately when any mapping setting changes (e.g. dragging the offset slider).
        settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.apply(); self?.tick() }
            .store(in: &cancellables)
        tick()
    }

    private func schedule(_ newInterval: TimeInterval) {
        guard newInterval != interval || timer == nil else { return }
        interval = newInterval
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: newInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        updatePauseReason()
        guard pauseReason == nil, let raw = sensor?.angle else {
            schedule(1.0)
            return
        }
        if raw != rawAngle {
            rawAngle = raw
            fastUntil = Date().addingTimeInterval(1.5)
        }
        var next = raw
        if initialized {
            let alpha = 1 - settings.smoothing * 0.92
            next = angle + (raw - angle) * alpha
            if abs(raw - next) < 0.05 { next = raw }
        }
        initialized = true
        if next != angle { angle = next }
        apply()
        schedule(Date() < fastUntil || next != raw ? 1.0 / 60.0 : 0.25)
    }

    private func apply() {
        guard initialized, pauseReason == nil else { return }
        let p = HueMapping.params(angle: angle, settings)
        let old = effect.params
        if abs(p.hue - old.hue) > 0.05 || abs(p.saturation - old.saturation) > 0.002 || abs(p.brightness - old.brightness) > 0.002 {
            effect.params = p
        }
    }

    private func updatePauseReason() {
        if Date().timeIntervalSince(lastPowerCheck) > 5 {
            lastPowerCheck = Date()
            let source = IOPSGetProvidingPowerSourceType(nil)?.takeUnretainedValue() as String?
            onBattery = source == "Battery Power"
        }
        let reason: String?
        if sensor == nil { reason = "No lid angle sensor on this Mac" }
        else if settings.paused { reason = "Paused" }
        else if screensAsleep { reason = "Display asleep" }
        else if settings.pauseOnBattery && onBattery { reason = "Paused on battery" }
        else if settings.pauseInLowPower && ProcessInfo.processInfo.isLowPowerModeEnabled { reason = "Paused in Low Power Mode" }
        else { reason = nil }
        if reason != pauseReason { pauseReason = reason }
    }
}
