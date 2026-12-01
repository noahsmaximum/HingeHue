<p align="center">
  <img src="docs/banner.png" alt="HingeHue — your MacBook's hinge is a color dial" width="100%">
</p>

**HingeHue** is a macOS menu bar app that reads your MacBook's lid angle sensor and uses it to shift the hue of your wallpaper in real time. Tilt the screen back and the desktop sweeps through the color wheel.

It stays linked to whatever macOS is actually showing — including **Shuffle**, per-Space and dynamic wallpapers — so it works with your existing setup instead of replacing it.

## Features

- **Live hue shift** driven by the lid angle, GPU-rendered and smoothed
- **Follows the system wallpaper** — mirrors the real wallpaper layer, so Shuffle, Spaces and dynamic wallpapers stay in sync, with crossfades on change
- **Lock original hue to an angle** — pick the lid angle where your wallpaper shows its true colors; moving either way shifts from there
- **Hue offset**, sweep range (15°–1080°), reverse direction
- **Lid travel calibration** — set the closed/open ends from the current angle
- **Response curves** — linear, ease in/out, S-curve, stepped — with a live graph
- **Extra effects** — desaturate and dim as the lid closes
- **Custom image** or **gradient presets** as alternative sources
- **Menu bar color wheel** that rotates with the current hue
- **Global shortcuts** — ⌃⌥⌘L lock, ⌃⌥⌘U reset lock, ⌃⌥⌘P pause
- **Energy aware** — 60 Hz only while the lid moves; no rendering or wallpaper checks while the desktop is covered or displays sleep; wallpaper polling only for Shuffle/dynamic wallpapers, with interval learning; a Responsiveness setting (Instant ≈0.2% CPU at rest, Balanced ≈0.1%, Battery Saver ≈0.03%); optional pause on battery or in Low Power Mode
- **Launch at login**, multi-display support, built-in-display-only mode

## Requirements

- macOS 14 Sonoma or later
- A MacBook with a lid angle sensor (recent Apple Silicon MacBook Pro / Air models). Not every model has one — run the probe below to check.
- Xcode Command Line Tools (`xcode-select --install`) to build

## Build & run

```bash
git clone https://github.com/noahsmaximum/HingeHue.git
cd HingeHue
./build.sh --run        # build and launch from build/
./build.sh --install    # or copy to ~/Applications and launch
```

Check whether your Mac has the sensor:

```bash
./build/HingeHue.app/Contents/MacOS/HingeHue --probe
```

## Permissions

To follow Shuffle and dynamic wallpapers, HingeHue needs **Screen Recording** permission. It only ever captures the system wallpaper layer — never your windows. Grant it from the Wallpaper tab in Settings, then relaunch. Without it, HingeHue falls back to reading the wallpaper file, which works for a single static image.

## How it works

| Piece | What it does |
| --- | --- |
| [`LidAngleSensor.swift`](Sources/LidAngleSensor.swift) | Reads the hinge angle from the Apple sensor hub HID device (VID `0x05AC`, PID `0x8104`, usage page `0x20`, usage `0x8A`), feature report 1 |
| [`SensorController.swift`](Sources/SensorController.swift) | Adaptive polling, smoothing, pause conditions, angle → hue/saturation/brightness mapping |
| [`WallpaperProvider.swift`](Sources/WallpaperProvider.swift) | Captures the system wallpaper window with ScreenCaptureKit, detects changes via thumbnail fingerprints, watches the wallpaper store |
| [`DesktopWindows.swift`](Sources/DesktopWindows.swift) | One click-through window per display at desktop level — above the system wallpaper, below your icons |
| [`SettingsView.swift`](Sources/SettingsView.swift), [`StatusMenu.swift`](Sources/StatusMenu.swift) | SwiftUI settings window and menu bar UI |

## Credits

Lid angle sensor details from [LidAngleSensor](https://github.com/samhenrigold/LidAngleSensor) by Sam Gold.

## License

[MIT](LICENSE)
