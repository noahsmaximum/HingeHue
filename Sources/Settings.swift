import SwiftUI

enum WallpaperSourceKind: String, CaseIterable, Identifiable {
    case system, customImage, gradient
    var id: Self { self }
    var label: String {
        switch self {
        case .system: return "System Wallpaper"
        case .customImage: return "Custom Image"
        case .gradient: return "Gradient"
        }
    }
}

enum GradientPreset: String, CaseIterable, Identifiable {
    case aurora, sunset, ocean, spectrum
    var id: Self { self }
    var label: String { rawValue.capitalized }
    var colors: [Color] {
        switch self {
        case .aurora: return [Color(red: 0.08, green: 0.04, blue: 0.25), .purple, .teal, .green]
        case .sunset: return [.indigo, .pink, .orange, .yellow]
        case .ocean: return [Color(red: 0, green: 0.08, blue: 0.22), .blue, .cyan, .mint]
        case .spectrum: return [.red, .orange, .yellow, .green, .blue, .purple]
        }
    }
}

enum ResponseCurve: String, CaseIterable, Identifiable {
    case linear, easeIn, easeOut, smooth, stepped
    var id: Self { self }
    var label: String {
        switch self {
        case .linear: return "Linear"
        case .easeIn: return "Ease In"
        case .easeOut: return "Ease Out"
        case .smooth: return "S-Curve"
        case .stepped: return "Stepped"
        }
    }
    /// Maps lid progress t ∈ [0, 1] to effect progress ∈ [0, 1].
    func apply(_ t: Double, steps: Int) -> Double {
        switch self {
        case .linear: return t
        case .easeIn: return t * t
        case .easeOut: return 1 - (1 - t) * (1 - t)
        case .smooth: return t * t * (3 - 2 * t)
        case .stepped:
            let n = Double(max(steps, 2))
            return min((t * n).rounded(.down), n - 1) / (n - 1)
        }
    }
}

/// How quickly the first movement of a resting lid is noticed. The sensor pushes one free reading
/// per second; each extra reading costs ~0.5 ms of CPU.
enum Responsiveness: String, CaseIterable, Identifiable {
    case instant, balanced, batterySaver
    var id: Self { self }
    var label: String {
        switch self {
        case .instant: return "Instant"
        case .balanced: return "Balanced"
        case .batterySaver: return "Battery Saver"
        }
    }
    /// Readings per second while the lid is still (including the free pushed one).
    var readsPerSecond: Int {
        switch self {
        case .instant: return 4
        case .balanced: return 2
        case .batterySaver: return 1
        }
    }
    var detail: String {
        switch self {
        case .instant: return "Reacts within ¼ s. About 0.2% CPU while the lid is still."
        case .balanced: return "Reacts within ½ s. About 0.1% CPU while the lid is still."
        case .batterySaver: return "Reacts within 1 s. About 0.03% CPU while the lid is still."
        }
    }
}

/// All user preferences, persisted to UserDefaults.
@MainActor
final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard

    // Wallpaper
    @Published var source = WallpaperSourceKind.system { didSet { d.set(source.rawValue, forKey: "source") } }
    @Published var customImagePath: String? { didSet { d.set(customImagePath, forKey: "customImagePath") } }
    @Published var gradientPreset = GradientPreset.aurora { didSet { d.set(gradientPreset.rawValue, forKey: "gradientPreset") } }
    @Published var builtInOnly = false { didSet { d.set(builtInOnly, forKey: "builtInOnly") } }
    @Published var checkInterval = 3.0 { didSet { d.set(checkInterval, forKey: "checkInterval") } }

    // Hinge → hue mapping
    /// Degrees of hue swept across the whole lid travel range.
    @Published var hueRange = 360.0 { didSet { d.set(hueRange, forKey: "hueRange") } }
    /// The lid angle at which the wallpaper shows its original colors (before `hueOffset`).
    @Published var anchorAngle = 0.0 { didSet { d.set(anchorAngle, forKey: "anchorAngle") } }
    /// Constant hue shift added on top of the angle mapping.
    @Published var hueOffset = 0.0 { didSet { d.set(hueOffset, forKey: "hueOffset") } }
    @Published var invert = false { didSet { d.set(invert, forKey: "invert") } }
    @Published var curve = ResponseCurve.linear { didSet { d.set(curve.rawValue, forKey: "curve") } }
    @Published var steps = 6 { didSet { d.set(steps, forKey: "steps") } }
    @Published var minAngle = 0.0 { didSet { d.set(minAngle, forKey: "minAngle") } }
    @Published var maxAngle = 130.0 { didSet { d.set(maxAngle, forKey: "maxAngle") } }

    // Effects
    @Published var saturationAmount = 0.0 { didSet { d.set(saturationAmount, forKey: "saturationAmount") } }
    @Published var dimAmount = 0.0 { didSet { d.set(dimAmount, forKey: "dimAmount") } }
    @Published var smoothing = 0.5 { didSet { d.set(smoothing, forKey: "smoothing") } }

    // General
    @Published var paused = false { didSet { d.set(paused, forKey: "paused") } }
    @Published var tintedIcon = true { didSet { d.set(tintedIcon, forKey: "tintedIcon") } }
    @Published var showAngleInMenuBar = false { didSet { d.set(showAngleInMenuBar, forKey: "showAngleInMenuBar") } }
    @Published var pauseOnBattery = false { didSet { d.set(pauseOnBattery, forKey: "pauseOnBattery") } }
    @Published var pauseInLowPower = true { didSet { d.set(pauseInLowPower, forKey: "pauseInLowPower") } }
    @Published var responsiveness = Responsiveness.instant { didSet { d.set(responsiveness.rawValue, forKey: "responsiveness") } }

    private init() { load() }

    private func load() {
        func num(_ key: String, _ fallback: Double) -> Double { d.object(forKey: key) as? Double ?? fallback }
        func flag(_ key: String, _ fallback: Bool) -> Bool { d.object(forKey: key) as? Bool ?? fallback }

        source = WallpaperSourceKind(rawValue: d.string(forKey: "source") ?? "") ?? .system
        customImagePath = d.string(forKey: "customImagePath") ?? d.string(forKey: "imagePath") // v1 key
        gradientPreset = GradientPreset(rawValue: d.string(forKey: "gradientPreset") ?? "") ?? .aurora
        builtInOnly = flag("builtInOnly", false)
        checkInterval = num("checkInterval", 3)

        hueRange = num("hueRange", 360)
        anchorAngle = num("anchorAngle", 0)
        hueOffset = num("hueOffset", 0)
        invert = flag("invert", false)
        curve = ResponseCurve(rawValue: d.string(forKey: "curve") ?? "") ?? .linear
        steps = d.object(forKey: "steps") as? Int ?? 6
        minAngle = num("minAngle", 0)
        maxAngle = num("maxAngle", 130)

        saturationAmount = num("saturationAmount", 0)
        dimAmount = num("dimAmount", 0)
        smoothing = num("smoothing", 0.5)

        paused = flag("paused", false)
        tintedIcon = flag("tintedIcon", true)
        showAngleInMenuBar = flag("showAngleInMenuBar", false)
        pauseOnBattery = flag("pauseOnBattery", false)
        pauseInLowPower = flag("pauseInLowPower", true)
        responsiveness = Responsiveness(rawValue: d.string(forKey: "responsiveness") ?? "") ?? .instant
    }

    func resetAll() {
        if let domain = Bundle.main.bundleIdentifier { d.removePersistentDomain(forName: domain) }
        load()
    }
}
