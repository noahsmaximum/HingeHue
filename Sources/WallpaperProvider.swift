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

/// Supplies the picture each desktop window should hue-shift.
///
/// In "System Wallpaper" mode it stays linked to whatever macOS is actually showing — including
/// Shuffle, dynamic and per-Space wallpapers — by capturing the system's own wallpaper window
/// (owned by WindowManager, one layer below ours) with ScreenCaptureKit. A tiny thumbnail is
/// compared every few seconds; a change triggers a full-resolution recapture. Without Screen
/// Recording permission it falls back to the wallpaper file, which can't follow Shuffle.
@MainActor
final class WallpaperProvider: ObservableObject {
    /// Images keyed by display. Key 0 means "use on every display" (custom image).
    @Published private(set) var images: [CGDirectDisplayID: DisplayImage] = [:]
    @Published private(set) var status = ""
    @Published private(set) var canCapture = CGPreflightScreenCaptureAccess()
    @Published private(set) var lastUpdated: Date?

    private let settings: Settings
    private var thumbSignatures: [CGDirectDisplayID: [UInt8]] = [:]
    private var fileURLs: [CGDirectDisplayID: URL] = [:]
    private var pollTimer: Timer?
    private var storeWatcher: DispatchSourceFileSystemObject?
    private var pendingRefresh: Task<Void, Never>?
    private var capturing = false
    private var sourceKey = ""
    private var cancellables = Set<AnyCancellable>()

    init(settings: Settings) {
        self.settings = settings

        let ws = NSWorkspace.shared.notificationCenter
        for (name, delay) in [(NSWorkspace.activeSpaceDidChangeNotification, 0.8),
                              (NSWorkspace.screensDidWakeNotification, 1.0),
                              (NSWorkspace.didWakeNotification, 1.5)] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRefresh(after: delay) }
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.scheduleRefresh(after: 0.5) } }

        settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.settingsChanged() }
            .store(in: &cancellables)

        watchWallpaperStore()
        settingsChanged()
    }

    func image(for display: CGDirectDisplayID) -> DisplayImage? {
        images[display] ?? images[0] ?? images.values.first
    }

    // MARK: Refresh scheduling

    func refreshNow() { scheduleRefresh(after: 0) }

    func scheduleRefresh(after seconds: Double) {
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
        refreshNow()
        restartPolling()
    }

    private func restartPolling() {
        pollTimer?.invalidate()
        guard settings.source == .system else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: max(settings.checkInterval, 1), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.poll() }
            }
        }
    }

    /// macOS rewrites this store whenever the wallpaper settings change, so it's an instant trigger.
    private func watchWallpaperStore() {
        let path = NSHomeDirectory() + "/Library/Application Support/com.apple.wallpaper/Store"
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend, .attrib], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.scheduleRefresh(after: 1.2) }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        storeWatcher = source
    }

    // MARK: Loading

    private func performRefresh() async {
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
            if canCapture, let captured = await captureWallpaper(thumbnail: false), !captured.isEmpty {
                var updated: [CGDirectDisplayID: DisplayImage] = [:]
                for (id, cgImage) in captured {
                    updated[id] = DisplayImage(image: NSImage(cgImage: cgImage, size: .zero))
                }
                images = updated
                if let thumbs = await captureWallpaper(thumbnail: true) {
                    thumbSignatures = thumbs.mapValues(Self.signature)
                }
                status = "Mirroring the system wallpaper (follows Shuffle, Spaces & dynamic wallpapers)"
            } else {
                loadSystemWallpaperFiles()
            }
        }
        lastUpdated = Date()
    }

    private func poll() async {
        guard settings.source == .system, !capturing else { return }
        canCapture = CGPreflightScreenCaptureAccess()
        if canCapture {
            guard let thumbs = await captureWallpaper(thumbnail: true) else { return }
            let changed = thumbs.contains { id, image in
                guard let old = thumbSignatures[id] else { return true }
                return Self.difference(old, Self.signature(image)) > 3
            }
            // Give the system's own crossfade time to finish before taking the full capture.
            if changed { scheduleRefresh(after: 1.5) }
        } else {
            var urls: [CGDirectDisplayID: URL] = [:]
            for screen in NSScreen.screens {
                urls[screen.displayID] = NSWorkspace.shared.desktopImageURL(for: screen)
            }
            if urls != fileURLs { loadSystemWallpaperFiles() }
        }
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

    // MARK: Capture

    private func captureWallpaper(thumbnail: Bool) async -> [CGDirectDisplayID: CGImage]? {
        capturing = true
        defer { capturing = false }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let desktopLevel = Int(CGWindowLevelForKey(.desktopWindow))
            let candidates = content.windows.filter { window in
                let app = window.owningApplication
                let isWindowManager = app?.bundleIdentifier == "com.apple.WindowManager" || app?.applicationName == "WindowManager"
                return isWindowManager && window.windowLayer < desktopLevel
            }

            var result: [CGDirectDisplayID: CGImage] = [:]
            for screen in NSScreen.screens {
                let id = screen.displayID
                let bounds = CGDisplayBounds(id)
                let matches = candidates.filter { window in
                    let overlap = window.frame.intersection(bounds)
                    return !overlap.isNull && overlap.width * overlap.height >= bounds.width * bounds.height * 0.9
                }
                guard let window = matches.first(where: { $0.isOnScreen }) ?? matches.first else { continue }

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
            status = "Capture failed: \(error.localizedDescription)"
            return nil
        }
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
