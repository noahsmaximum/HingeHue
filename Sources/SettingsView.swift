import SwiftUI

struct SettingsView: View {
    let model: AppModel
    @ObservedObject var settings: Settings
    @ObservedObject var sensor: SensorController
    @ObservedObject var provider: WallpaperProvider
    @ObservedObject var effect: EffectModel
    @ObservedObject var login: LoginItem

    var body: some View {
        VStack(spacing: 0) {
            livePreview
                .padding([.horizontal, .top], 20)
                .padding(.bottom, 8)
            TabView {
                wallpaperTab.tabItem { Label("Wallpaper", systemImage: "photo.on.rectangle") }
                hingeTab.tabItem { Label("Hinge", systemImage: "laptopcomputer") }
                effectsTab.tabItem { Label("Effects", systemImage: "wand.and.stars") }
                generalTab.tabItem { Label("General", systemImage: "gearshape") }
            }
            .padding([.horizontal, .bottom], 12)
        }
        .frame(width: 640, height: 760)
    }

    // MARK: Live preview header

    private var livePreview: some View {
        HStack(spacing: 20) {
            ZStack {
                if settings.source == .gradient {
                    LinearGradient(colors: settings.gradientPreset.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                } else if let preview = provider.previewImage {
                    Image(nsImage: preview).resizable().scaledToFill()
                } else {
                    Color.black
                }
            }
            .frame(width: 260, height: 162)
            .clipped()
            .hueRotation(.degrees(effect.params.hue))
            .saturation(effect.params.saturation)
            .brightness(effect.params.brightness)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .bottom, spacing: 14) {
                    HingeGauge(angle: sensor.angle, anchor: settings.anchorAngle,
                               minAngle: settings.minAngle, maxAngle: settings.maxAngle,
                               color: hueColor)
                        .frame(width: 96, height: 72)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(format: "%.0f°", sensor.rawAngle ?? 0))
                            .font(.system(size: 30, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        Text(String(format: "hue %+.0f°", normalized(effect.params.hue)))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                if let reason = sensor.pauseReason {
                    Label(reason, systemImage: "pause.circle").foregroundStyle(.orange).font(.callout)
                } else {
                    Text(String(format: "Original colors at %.0f°", settings.anchorAngle))
                        .font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Lock at Current Angle") { model.lockHueAtCurrentAngle() }
                        .help("Make the current lid angle show the wallpaper's original colors (⌃⌥⌘L)")
                    Button("Reset") { model.resetLock() }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var hueColor: Color {
        let h = normalized(effect.params.hue) / 360
        return Color(hue: h < 0 ? h + 1 : h, saturation: 0.8, brightness: 0.9)
    }

    private func normalized(_ degrees: Double) -> Double {
        var d = degrees.truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }

    // MARK: Wallpaper tab

    private var wallpaperTab: some View {
        Form {
            Section {
                Picker("Source", selection: $settings.source) {
                    ForEach(WallpaperSourceKind.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)

                switch settings.source {
                case .system:
                    Text(provider.status).font(.callout).foregroundStyle(.secondary)
                    if !provider.canCapture {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Screen Recording permission needed", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text("HingeHue mirrors the wallpaper macOS is actually showing, so it stays in sync with Shuffle, per-Space and dynamic wallpapers. It only ever captures the wallpaper layer — never your windows.")
                                .font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Button("Grant Screen Recording…") { provider.requestCapturePermission() }
                                Button("Relaunch HingeHue") { model.relaunch() }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    ValueSlider("Check for changes every", value: $settings.checkInterval, in: 1...30, step: 1) {
                        "\(Int($0)) s"
                    }
                    HStack {
                        Button("Refresh Now") { provider.refreshNow() }
                        if let updated = provider.lastUpdated {
                            Text("Updated \(updated.formatted(date: .omitted, time: .standard))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                case .customImage:
                    LabeledContent("Image") {
                        Text(settings.customImagePath.map { ($0 as NSString).lastPathComponent } ?? "None")
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Button("Choose Image…") { model.chooseCustomImage() }
                case .gradient:
                    Picker("Preset", selection: $settings.gradientPreset) {
                        ForEach(GradientPreset.allCases) { Text($0.label).tag($0) }
                    }
                }
            }
            Section("Displays") {
                Toggle("Only on the built-in display", isOn: $settings.builtInOnly)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Hinge tab

    private var hingeTab: some View {
        Form {
            Section("Hue") {
                ValueSlider("Sweep across lid travel", value: $settings.hueRange, in: 15...1080, step: 15) { "\(Int($0))°" }
                ValueSlider("Offset", value: $settings.hueOffset, in: -180...180, step: 1) { String(format: "%+.0f°", $0) }
                Toggle("Reverse direction", isOn: $settings.invert)
            }
            Section {
                ValueSlider("Original colors at", value: $settings.anchorAngle, in: 0...180, step: 1) { "\(Int($0))°" }
                HStack {
                    Button(String(format: "Lock at Current Angle (%.0f°)", sensor.angle)) { model.lockHueAtCurrentAngle() }
                    Button("Reset") { model.resetLock() }
                }
            } header: {
                Text("Lock")
            } footer: {
                Text("At this lid angle the wallpaper keeps its original colors. Moving the lid either way shifts the hue from there. Global shortcuts: ⌃⌥⌘L locks, ⌃⌥⌘U resets.")
            }
            Section {
                ValueSlider("Closed end", value: $settings.minAngle, in: 0...90, step: 1) { "\(Int($0))°" }
                ValueSlider("Open end", value: $settings.maxAngle, in: 45...180, step: 1) { "\(Int($0))°" }
                HStack {
                    Button("Set Closed End to Current") { settings.minAngle = min(sensor.angle.rounded(), settings.maxAngle - 5) }
                    Button("Set Open End to Current") { settings.maxAngle = max(sensor.angle.rounded(), settings.minAngle + 5) }
                }
            } header: {
                Text("Lid Travel")
            } footer: {
                Text("The angle range that maps onto the full hue sweep. Narrow it to get more color change from small movements.")
            }
            Section("Response Curve") {
                Picker("Curve", selection: $settings.curve) {
                    ForEach(ResponseCurve.allCases) { Text($0.label).tag($0) }
                }
                if settings.curve == .stepped {
                    Stepper("Steps: \(settings.steps)", value: $settings.steps, in: 2...24)
                }
                CurveGraph(settings: settings, angle: sensor.angle, color: hueColor)
                    .frame(height: 110)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Effects tab

    private var effectsTab: some View {
        Form {
            Section {
                ValueSlider("Desaturate", value: $settings.saturationAmount, in: 0...1, step: 0.05) { "\(Int($0 * 100))%" }
                ValueSlider("Dim", value: $settings.dimAmount, in: 0...1, step: 0.05) { "\(Int($0 * 100))%" }
            } header: {
                Text("As the Lid Closes")
            } footer: {
                Text("Fades color and brightness toward the closed end of the lid travel, on top of the hue shift.")
            }
            Section {
                ValueSlider("Smoothing", value: $settings.smoothing, in: 0...1, step: 0.05) { "\(Int($0 * 100))%" }
            } header: {
                Text("Motion")
            } footer: {
                Text("Higher values make the color glide more slowly behind the lid.")
            }
        }
        .formStyle(.grouped)
    }

    // MARK: General tab

    private var generalTab: some View {
        Form {
            Section("Startup") {
                Toggle("Launch at login", isOn: Binding(get: { login.enabled }, set: { login.set($0) }))
                if let message = login.message {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Menu Bar") {
                Toggle("Color-wheel icon shows the current hue", isOn: $settings.tintedIcon)
                Toggle("Show lid angle next to the icon", isOn: $settings.showAngleInMenuBar)
            }
            Section("Power") {
                Picker("Responsiveness", selection: $settings.responsiveness) {
                    ForEach(Responsiveness.allCases) { Text($0.label).tag($0) }
                }
                Text(settings.responsiveness.detail).font(.caption).foregroundStyle(.secondary)
                Toggle("Pause", isOn: $settings.paused)
                Toggle("Pause on battery", isOn: $settings.pauseOnBattery)
                Toggle("Pause in Low Power Mode", isOn: $settings.pauseInLowPower)
            }
            Section("Global Shortcuts") {
                LabeledContent("Lock original hue at current angle", value: "⌃⌥⌘L")
                LabeledContent("Reset lock", value: "⌃⌥⌘U")
                LabeledContent("Pause / resume", value: "⌃⌥⌘P")
            }
            Section {
                Button("Reset All Settings", role: .destructive) { settings.resetAll() }
                LabeledContent("Version",
                               value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Components

struct ValueSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String

    init(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>, step: Double,
         format: @escaping (Double) -> String) {
        self.title = title
        self._value = value
        self.range = range
        self.step = step
        self.format = format
    }

    var body: some View {
        LabeledContent(title) {
            HStack {
                Slider(value: $value, in: range, step: step)
                Text(format(value)).monospacedDigit().frame(width: 52, alignment: .trailing)
            }
        }
    }
}

/// Side view of a laptop with the lid drawn at the live angle, plus a dashed line at the lock angle.
struct HingeGauge: View {
    let angle: Double
    let anchor: Double
    let minAngle: Double
    let maxAngle: Double
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let hinge = CGPoint(x: size.width * 0.42, y: size.height - 6)
            let length = min(size.width * 0.55, size.height - 10)
            func point(_ degrees: Double, _ r: Double) -> CGPoint {
                let rad = degrees * .pi / 180
                return CGPoint(x: hinge.x + r * cos(rad), y: hinge.y - r * sin(rad))
            }
            // Travel range arc
            var arc = Path()
            arc.addArc(center: hinge, radius: length * 0.45, startAngle: .degrees(-minAngle),
                       endAngle: .degrees(-maxAngle), clockwise: true)
            ctx.stroke(arc, with: .color(.secondary.opacity(0.5)), lineWidth: 2)
            // Lock angle
            var lock = Path()
            lock.move(to: hinge)
            lock.addLine(to: point(anchor, length))
            ctx.stroke(lock, with: .color(.secondary), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
            // Base
            var base = Path()
            base.move(to: hinge)
            base.addLine(to: point(0, length))
            ctx.stroke(base, with: .color(.primary), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            // Lid
            var lid = Path()
            lid.move(to: hinge)
            lid.addLine(to: point(angle, length))
            ctx.stroke(lid, with: .color(color), style: StrokeStyle(lineWidth: 5, lineCap: .round))
        }
    }
}

/// Plots hue shift against lid angle with the live position marked.
struct CurveGraph: View {
    @ObservedObject var settings: Settings
    let angle: Double
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let maxDeg = 180.0
            let hues = stride(from: 0.0, through: maxDeg, by: 1).map { HueMapping.hue(at: $0, settings) }
            let lo = min(hues.min() ?? 0, -10), hi = max(hues.max() ?? 0, 10)
            func pt(_ a: Double, _ h: Double) -> CGPoint {
                CGPoint(x: a / maxDeg * size.width, y: size.height - (h - lo) / (hi - lo) * size.height)
            }
            // Zero line = original colors
            var zero = Path()
            zero.move(to: pt(0, 0))
            zero.addLine(to: pt(maxDeg, 0))
            ctx.stroke(zero, with: .color(.secondary.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            // Curve
            var line = Path()
            for (i, h) in hues.enumerated() {
                let p = pt(Double(i), h)
                i == 0 ? line.move(to: p) : line.addLine(to: p)
            }
            ctx.stroke(line, with: .color(.accentColor), lineWidth: 2)
            // Live position
            let current = pt(min(max(angle, 0), maxDeg), HueMapping.hue(at: angle, settings))
            ctx.fill(Path(ellipseIn: CGRect(x: current.x - 5, y: current.y - 5, width: 10, height: 10)), with: .color(color))
            ctx.stroke(Path(ellipseIn: CGRect(x: current.x - 5, y: current.y - 5, width: 10, height: 10)),
                       with: .color(.primary.opacity(0.6)), lineWidth: 1)
            // Labels
            ctx.draw(Text("0°").font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: 10, y: size.height - 6))
            ctx.draw(Text("180°").font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: size.width - 16, y: size.height - 6))
        }
    }
}
