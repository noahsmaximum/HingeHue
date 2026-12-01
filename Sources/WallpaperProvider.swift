import AppKit
import Combine
import ScreenCaptureKit

/// One image shown on one display. The id changes whenever the picture changes, which drives the crossfade.
struct DisplayImage: Equatable {
    let id = UUID()
    let image: NSImage
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}

extension NSImage {
    /// A small copy for UI previews, so the settings window never scales a 5K image per frame.
    func downscaled(maxWidth: CGFloat) -> NSImage {
        guard let cg = cgImage(forProposedRect: nil, context: nil, hints: nil), CGFloat(cg.width) > maxWidth else { return self }
        let height = Int(CGFloat(cg.height) * maxWidth / CGFloat(cg.width))
        guard let ctx = CGContext(data: nil, width: Int(maxWidth), height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return self }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: Int(maxWidth), height: height))
        guard let small = ctx.makeImage() else { return self }
        return NSImage(cgImage: small, size: .zero)
    }
}

/// Supplies the picture each desktop window should hue-shift.
///
/// In "System Wallpaper" mode it stays linked to whatever macOS is actually showing — including
/// Shuffle, dynamic and per-Space wallpapers — by capturing the system's own wallpaper window
/// (owned by WindowManager, one layer below ours) with ScreenCaptureKit.
///
/// Energy rules:
/// - Config changes, Space switches, display changes and wake trigger an immediate refresh.
/// - Periodic checks run **only** when the configured wallpaper can change by itself (Shuffle,
///   dynamic, Aerial) and the desktop is visible. A plain still image is never polled.
/// - Checks are a 64×40 thumbnail of a cached window (no window-list query), backing off
///   when nothing changes, and sleeping until just before the next change once the Shuffle
///   interval has been learned.
@MainActor
final class WallpaperProvider: ObservableObject {
    /// Images keyed by display. Key 0 means "use on every display" (custom image).
    @Published private(set) var images: [CGDirectDisplayID: DisplayImage] = [:]
    @Published private(set) var previewImage: NSImage?
    @Published private(set) var status = ""
    @Published private(set) var canCapture = CGPreflightScreenCaptureAccess()
    @Published private(set) var lastUpdated: Date?

    private let settings: Settings
    private var thumbSignatures: [CGDirectDisplayID: [UInt8]] = [:]
    private var fileURLs: [CGDirectDisplayID: URL] = [:]
    private var cachedWindows: [CGDirectDisplayID: SCWindow] = [:]
    private var pollTimer: Timer?
    private var storeWatcher: DispatchSourceFileSystemObject?
    private var pendingRefresh: Task<Void, Never>?
    private var capturing = false
    private var sourceKey = ""
    private var visible = true
    private var screensAsleep = false
    private var missedWhileHidden = false
    private var wallpaperChangesByItself = true
    private var idlePolls = 0
    private var changeTimes: [Date] = []
    private var cancellables = Set<AnyCancellable>()

    init(settings: Settings) {
        self.settings = settings

        let ws = NSWorkspace.shared.notificationCenter
        for (name, delay) in [(NSWorkspace.activeSpaceDidChangeNotification, 0.8),
                              (NSWorkspace.screensDidWakeNotification, 1.0),
                              (NSWorkspace.didWakeNotification, 1.5)] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if name == NSWorkspace.screensDidWakeNotification { self?.screensAsleep = false }
                    self?.scheduleRefresh(after: delay)
                }
            }
        }
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensAsleep = true; self?.scheduleNextPoll() }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.scheduleRefresh(after: 0.5) } }

        settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.settingsChanged() }
            .store(in: &cancellables)

        wallpaperChangesByItself = Self.systemWallpaperChangesByItself()
        watchWallpaperStore()
        settingsChanged()
    }

    func image(for display: CGDirectDisplayID) -> DisplayImage? {
        images[display] ?? images[0] ?? images.values.first
    }

    /// Called when the desktop windows become visible/hidden (e.g. a fullscreen app covers them).
    func setVisible(_ newValue: Bool) {
        guard newValue != visible else { return }
        visible = newValue
        if newValue && missedWhileHidden {
            missedWhileHidden = false
            refreshNow()
        } else {
            scheduleNextPoll()
        }
    }

    // MARK: Refresh scheduling

    func refreshNow() { scheduleRefresh(after: 0) }

    func scheduleRefresh(after seconds: Double) {
        guard visible || settings.source != .system else { missedWhileHidden = true; return }
        pendingRefresh?.cancel()
        pendingRefresh = Task { [weak self] in
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard !Task.isCancelled else { return }
            await self?.performRefresh()
        }
    }

    private func settingsChanged() {
        let key = "\(settings.source.rawValue)|\(settings.customImagePath ?? "")|\(settings.checkInterval)"
        guard key != sourceKey else { return }
        sourceKey = key
        fileURLs = [:]
        thumbSignatures = [:]
        resetChangeLearning()
        refreshNow()
    }

    private func resetChangeLearning() {
        idlePolls = 0
        changeTimes = []
    }

    /// macOS rewrites this store whenever the wallpaper settings change, so it's an instant trigger.
    private func watchWallpaperStore() {
        let fd = open(Self.storeDirectory, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend, .attrib], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.wallpaperChangesByItself = Self.systemWallpaperChangesByItself()
                self.resetChangeLearning()
                self.scheduleRefresh(after: 1.2)
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        storeWatcher = source
    }

    // MARK: Polling (only for wallpapers that change by themselves)

    private func scheduleNextPoll() {
        pollTimer?.invalidate()
        pollTimer = nil
        guard settings.source == .system, wallpaperChangesByItself, visible, !screensAsleep else { return }

        let base = max(settings.checkInterval, 1)
        // Back off gently (up to 4×) while nothing changes.
        var delay = base * min(1 + Double(idlePolls) / 20, 4)
        // Once the Shuffle interval is known, sleep until just before the next expected change.
        if let period = learnedPeriod, let last = changeTimes.last {
            let untilExpected = last.addingTimeInterval(period - 2).timeIntervalSinceNow
            delay = untilExpected > base ? untilExpected : base
        }
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.poll() }
            }
        }
        timer.tolerance = delay * 0.1
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
        energyLog.debug("next wallpaper check in \(delay, format: .fixed(precision: 1))s")
    }

    /// The Shuffle period, once two consecutive intervals agree.
    private var learnedPeriod: TimeInterval? {
        guard changeTimes.count >= 3 else { return nil }
        let n = changeTimes.count
        let a = changeTimes[n - 1].timeIntervalSince(changeTimes[n - 2])
        let b = changeTimes[n - 2].timeIntervalSince(changeTimes[n - 3])
        guard a > 15, abs(a - b) < 0.15 * a else { return nil }
        return min(a, b)
    }

    private func poll() async {
        defer { scheduleNextPoll() }
        guard settings.source == .system, !capturing else { return }
        canCapture = CGPreflightScreenCaptureAccess()
        if canCapture {
            guard let thumbs = await captureWallpaper(thumbnail: true) else { return }
            let changed = thumbs.contains { id, image in
                guard let old = thumbSignatures[id] else { return true }
                return Self.difference(old, Self.signature(image)) > 3
            }
            if changed {
                idlePolls = 0
                changeTimes = Array((changeTimes + [Date()]).suffix(4))
                if let period = learnedPeriod { energyLog.info("learned shuffle period \(Int(period))s") }
                // Give the system's own crossfade time to finish before taking the full capture.
                scheduleRefresh(after: 1.5)
            } else {
                idlePolls += 1
            }
        } else {
            var urls: [CGDirectDisplayID: URL] = [:]
            for screen in NSScreen.screens {
                urls[screen.displayID] = NSWorkspace.shared.desktopImageURL(for: screen)
            }
            if urls != fileURLs { loadSystemWallpaperFiles() }
        }
    }

    // MARK: Loading

    private func performRefresh() async {
        defer { scheduleNextPoll() }
        switch settings.source {
        case .gradient:
            images = [:]
            status = "Showing gradient"

        case .customImage:
            if let path = settings.customImagePath, let image = NSImage(contentsOfFile: path) {
                images = [0: DisplayImage(image: image)]
                status = "Showing \((path as NSString).lastPathComponent)"
            } else {
                images = [:]
                status = "Choose an image"
            }

        case .system:
            canCapture = CGPreflightScreenCaptureAccess()
            if canCapture, let captured = await captureWallpaper(thumbnail: false, requery: true), !captured.isEmpty {
                var updated: [CGDirectDisplayID: DisplayImage] = [:]
                for (id, cgImage) in captured {
                    updated[id] = DisplayImage(image: NSImage(cgImage: cgImage, size: .zero))
                }
                images = updated
                if let thumbs = await captureWallpaper(thumbnail: true) {
                    thumbSignatures = thumbs.mapValues(Self.signature)
                }
                status = wallpaperChangesByItself
                    ? "Mirroring the system wallpaper (following Shuffle / dynamic changes)"
                    : "Mirroring the system wallpaper (still image — no polling needed)"
            } else {
                loadSystemWallpaperFiles()
            }
        }
        let main = NSScreen.main?.displayID ?? 0
        previewImage = image(for: main)?.image.downscaled(maxWidth: 560)
        lastUpdated = Date()
        energyLog.info("refreshed: \(self.status, privacy: .public)")
    }

    /// Fallback without Screen Recording permission: read the wallpaper file directly.
    private func loadSystemWallpaperFiles() {
        var urls: [CGDirectDisplayID: URL] = [:]
        var sawFolder = false
        for screen in NSScreen.screens {
            let id = screen.displayID
            guard let url = NSWorkspace.shared.desktopImageURL(for: screen) else { continue }
            urls[id] = url
            var fileURL = url
            if url.hasDirectoryPath {
                sawFolder = true
                guard let first = Self.firstImage(in: url) else { continue }
                fileURL = first
            }
            if fileURLs[id] != url || images[id] == nil, let image = NSImage(contentsOf: fileURL) {
                images[id] = DisplayImage(image: image)
            }
        }
        fileURLs = urls
        status = sawFolder
            ? "Shuffle is on. Grant Screen Recording so HingeHue can follow it; until then it shows the folder's first image."
            : "Using the wallpaper file. Grant Screen Recording to follow Shuffle and dynamic wallpapers."
    }

    private static func firstImage(in folder: URL) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentTypeKey])) ?? []
        return files
            .filter { (try? $0.resourceValues(forKeys: [.contentTypeKey]).contentType?.conforms(to: .image)) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .first
    }

    // MARK: Wallpaper configuration

    private static let storeDirectory = NSHomeDirectory() + "/Library/Application Support/com.apple.wallpaper/Store"

    /// True unless every active wallpaper choice is a single still image file. Unknown formats
    /// count as "changes by itself" so we never miss updates.
    private static func systemWallpaperChangesByItself() -> Bool {
        let url = URL(fileURLWithPath: storeDirectory + "/Index.plist")
        guard let data = try? Data(contentsOf: url),
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return true }

        var choices: [[String: Any]] = []
        func collect(_ node: Any) {
            if let dict = node as? [String: Any] {
                if let list = dict["Choices"] as? [[String: Any]] { choices += list }
                dict.values.forEach(collect)
            } else if let array = node as? [Any] {
                array.forEach(collect)
            }
        }
        for (key, value) in root where key != "SystemDefault" { collect(value) }
        guard !choices.isEmpty else { return true }

        let changes = choices.contains { choice in
            guard choice["Provider"] as? String == "com.apple.wallpaper.choice.image",
                  let configData = choice["Configuration"] as? Data,
                  let config = try? PropertyListSerialization.propertyList(from: configData, format: nil) as? [String: Any],
                  let type = config["type"] as? String
            else { return true }
            return type != "imageFile"
        }
        energyLog.info("wallpaper changes by itself: \(changes)")
        return changes
    }

    // MARK: Capture

    /// Captures each display's wallpaper window. Thumbnail polls reuse the cached window list;
    /// a full refresh (or a failure) re-queries it.
    private func captureWallpaper(thumbnail: Bool, requery: Bool = false) async -> [CGDirectDisplayID: CGImage]? {
        capturing = true
        defer { capturing = false }
        do {
            if requery || cachedWindows.isEmpty { try await refreshWindowCache() }
            var result: [CGDirectDisplayID: CGImage] = [:]
            for screen in NSScreen.screens {
                let id = screen.displayID
                guard let window = cachedWindows[id] else { continue }
                let bounds = CGDisplayBounds(id)
                let config = SCStreamConfiguration()
                let scale = screen.backingScaleFactor
                config.width = thumbnail ? 64 : Int(bounds.width * scale)
                config.height = thumbnail ? 40 : Int(bounds.height * scale)
                config.showsCursor = false
                let filter = SCContentFilter(desktopIndependentWindow: window)
                result[id] = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            }
            if result.isEmpty { status = "Couldn't find the system wallpaper window" }
            return result
        } catch {
            cachedWindows = [:]
            status = "Capture failed: \(error.localizedDescription)"
            return nil
        }
    }

    private func refreshWindowCache() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let desktopLevel = Int(CGWindowLevelForKey(.desktopWindow))
        let candidates = content.windows.filter { window in
            let app = window.owningApplication
            let isWindowManager = app?.bundleIdentifier == "com.apple.WindowManager" || app?.applicationName == "WindowManager"
            return isWindowManager && window.windowLayer < desktopLevel
        }
        var map: [CGDirectDisplayID: SCWindow] = [:]
        for screen in NSScreen.screens {
            let bounds = CGDisplayBounds(screen.displayID)
            let matches = candidates.filter { window in
                let overlap = window.frame.intersection(bounds)
                return !overlap.isNull && overlap.width * overlap.height >= bounds.width * bounds.height * 0.9
            }
            map[screen.displayID] = matches.first(where: { $0.isOnScreen }) ?? matches.first
        }
        cachedWindows = map
    }

    /// 16×10 RGBA fingerprint used to notice wallpaper changes cheaply.
    private static func signature(_ image: CGImage) -> [UInt8] {
        let width = 16, height = 10
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixels
    }

    private static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        let total = zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        return Double(total) / Double(a.count)
    }

    // MARK: Permission

    func requestCapturePermission() {
        if !CGRequestScreenCaptureAccess(),
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        canCapture = CGPreflightScreenCaptureAccess()
        if canCapture { refreshNow() }
    }
}
