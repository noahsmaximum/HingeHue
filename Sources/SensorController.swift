import AppKit
import Combine
import IOKit.ps
import os

let energyLog = Logger(subsystem: "local.hingehue", category: "energy")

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

/// Turns lid movement into effect parameters while spending as little energy as possible:
///
/// - **Idle (lid still):** the sensor pushes one free reading per second (its rate is fixed, even
///   while moving). Each push arms up to 3 evenly spaced direct reads before the next push, so a
///   resting lid is sampled every 250 ms ("Instant") at ¾ the cost of plain polling. Each direct
///   read costs ~0.5 ms of CPU, so this is the dominant idle cost; Balanced/Battery Saver use fewer.
/// - **Moving:** a 60 Hz frame timer reads the sensor directly and glides the hue, then stops
///   itself 1.5 s after the lid settles.
/// - **Nobody looking** (desktop covered by a fullscreen app, displays asleep, paused): reports
///   only record the angle; nothing is rendered until the desktop is visible again.
/// - **Fallback:** if the device ever stops pushing reports, a 4 Hz poll takes over.
@MainActor
final class SensorController: ObservableObject {
    @Published private(set) var rawAngle: Double?
    @Published private(set) var angle: Double = 0
    @Published private(set) var pauseReason: String?

    let effect = EffectModel()
    var hasSensor: Bool { sensor != nil }

    private let sensor = LidAngleSensor()
    private let settings: Settings
    private var frameTimer: Timer?
    private var idlePollTimer: Timer?
    private var idlePollsLeft = 0
    private var fallbackTimer: Timer?
    private var watchdog: Timer?
    private var fastUntil = Date.distantPast
    private var lastReportAt = Date()
    private var initialized = false
    private var screensAsleep = false
    private var visible = true
    private var cancellables = Set<AnyCancellable>()

    /// Live = something on screen depends on the angle right now.
    private var isLive: Bool { pauseReason == nil && visible }

    init(settings: Settings) {
        self.settings = settings

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensAsleep = true; self?.refreshPauseReason() }
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensAsleep = false; self?.refreshPauseReason() }
        }
        NotificationCenter.default.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.refreshPauseReason() } }
        observePowerSource()

        // Re-apply immediately when any setting changes (e.g. dragging the offset slider, pausing).
        settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.refreshPauseReason(); self?.apply() }
            .store(in: &cancellables)

        sensor?.onReport = { [weak self] value in
            MainActor.assumeIsolated { self?.handleReport(value) }
        }
        sensor?.startReports()

        // Cheap safety net: make sure pushed reports are still arriving.
        let dog = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkReportsFlowing() }
        }
        dog.tolerance = 2
        RunLoop.main.add(dog, forMode: .common)
        watchdog = dog

        refreshPauseReason()
        sync()
    }

    /// Called by the app when the desktop windows (or the settings preview) become visible/hidden.
    func setVisible(_ newValue: Bool) {
        guard newValue != visible else { return }
        visible = newValue
        energyLog.info("visible=\(newValue)")
        if newValue { sync() } else { stopFrames() }
    }

    /// Read the sensor right now and jump straight to it (start, wake, unpause, becoming visible).
    private func sync() {
        guard isLive, let raw = sensor?.angle else { return }
        rawAngle = raw
        angle = raw
        initialized = true
        apply()
    }

    // MARK: Sensor input

    private func handleReport(_ value: Double) {
        lastReportAt = Date()
        if fallbackTimer != nil {
            fallbackTimer?.invalidate()
            fallbackTimer = nil
            energyLog.info("reports resumed; fallback polling off")
        }
        noteAngle(value)
        armIdlePolls()
    }

    /// Spread the extra direct reads evenly between pushed reports (which arrive once a second).
    private func armIdlePolls() {
        idlePollTimer?.invalidate()
        idlePollTimer = nil
        let reads = settings.responsiveness.readsPerSecond
        guard isLive, frameTimer == nil, fallbackTimer == nil, reads > 1 else { return }
        let interval = 1.0 / Double(reads)
        idlePollsLeft = reads - 1
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.idlePollsLeft > 0, self.isLive, self.frameTimer == nil else {
                    timer.invalidate()
                    return
                }
                self.idlePollsLeft -= 1
                if let raw = self.sensor?.angle { self.noteAngle(raw) }
            }
        }
        timer.tolerance = interval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        idlePollTimer = timer
    }

    private func noteAngle(_ value: Double) {
        guard value != rawAngle else { return }
        rawAngle = value
        if isLive { startFrames() }
    }

    private func checkReportsFlowing() {
        guard sensor != nil, fallbackTimer == nil, Date().timeIntervalSince(lastReportAt) > 4 else { return }
        energyLog.info("no pushed reports; fallback polling on")
        let timer = Timer(timeInterval: 1.0 / Double(max(settings.responsiveness.readsPerSecond, 2)), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let raw = self.sensor?.angle else { return }
                self.noteAngle(raw)
            }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        fallbackTimer = timer
    }

    // MARK: Motion frames

    private func startFrames() {
        fastUntil = Date().addingTimeInterval(1.5)
        guard frameTimer == nil else { return }
        idlePollTimer?.invalidate()
        idlePollTimer = nil
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.frame() }
        }
        timer.tolerance = 0.002
        RunLoop.main.add(timer, forMode: .common)
        frameTimer = timer
        energyLog.debug("frames on")
    }

    private func stopFrames() {
        guard frameTimer != nil else { return }
        frameTimer?.invalidate()
        frameTimer = nil
        energyLog.debug("frames off")
        armIdlePolls() // keep watching for the next movement until the next pushed report
    }

    private func frame() {
        guard isLive, let raw = sensor?.angle else { stopFrames(); return }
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
        if next == raw && Date() > fastUntil { stopFrames() }
    }

    private func apply() {
        guard initialized, isLive else { return }
        let p = HueMapping.params(angle: angle, settings)
        let old = effect.params
        if abs(p.hue - old.hue) > 0.05 || abs(p.saturation - old.saturation) > 0.002 || abs(p.brightness - old.brightness) > 0.002 {
            effect.params = p
        }
    }

    // MARK: Pause conditions

    private func observePowerSource() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let controller = Unmanaged<SensorController>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { controller.refreshPauseReason() }
        }, context)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    private func refreshPauseReason() {
        let onBattery = (IOPSGetProvidingPowerSourceType(nil)?.takeUnretainedValue() as String?) == "Battery Power"
        let reason: String?
        if sensor == nil { reason = "No lid angle sensor on this Mac" }
        else if settings.paused { reason = "Paused" }
        else if screensAsleep { reason = "Display asleep" }
        else if settings.pauseOnBattery && onBattery { reason = "Paused on battery" }
        else if settings.pauseInLowPower && ProcessInfo.processInfo.isLowPowerModeEnabled { reason = "Paused in Low Power Mode" }
        else { reason = nil }
        guard reason != pauseReason else { return }
        pauseReason = reason
        energyLog.info("pause=\(reason ?? "none")")
        if reason == nil { sync() } else { stopFrames() }
    }
}
