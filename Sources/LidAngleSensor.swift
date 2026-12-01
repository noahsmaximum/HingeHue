import Foundation
import IOKit.hid

/// Reads the MacBook lid ("hinge") angle from the built-in sensor hub.
/// The sensor shows up as an Apple SPU HID device (VID 0x05AC, PID 0x8104)
/// on the Sensor usage page (0x20) with the Orientation usage (0x8A).
/// Report 1 holds the angle in degrees as a little-endian UInt16 at bytes 1–2.
///
/// Two ways to read it:
/// - `angle` asks the device directly (a feature report) — used for smooth 60 Hz tracking while the lid moves.
/// - `onReport` is pushed by the device itself (input reports, ~1 Hz while still), so the app can sit idle
///   with no polling timer and still notice the first movement.
final class LidAngleSensor {
    private let manager: IOHIDManager
    private var device: IOHIDDevice?
    private let reportBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 16)

    /// Called on the main run loop whenever the device pushes an input report.
    var onReport: ((Double) -> Void)?

    init?() {
        manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match: [String: Any] = [
            kIOHIDVendorIDKey: 0x05AC,
            kIOHIDProductIDKey: 0x8104,
            kIOHIDPrimaryUsagePageKey: 0x0020,
            kIOHIDPrimaryUsageKey: 0x008A,
        ]
        IOHIDManagerSetDeviceMatching(manager, match as CFDictionary)
        guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess,
              let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else { return nil }

        // Pick the first device that actually answers the feature report.
        for candidate in devices where IOHIDDeviceOpen(candidate, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess {
            if Self.read(candidate) != nil { device = candidate; break }
            IOHIDDeviceClose(candidate, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        if device == nil { return nil }
    }

    deinit {
        if let device {
            IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        reportBuffer.deallocate()
    }

    /// Current lid angle in degrees (0 = closed, ~130+ = fully open), or nil on read failure.
    var angle: Double? { device.flatMap(Self.read) }

    /// Start receiving pushed input reports on the main run loop.
    func startReports() {
        guard let device else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(device, reportBuffer, 16, { context, _, _, _, _, report, length in
            guard let context, length >= 3 else { return }
            let sensor = Unmanaged<LidAngleSensor>.fromOpaque(context).takeUnretainedValue()
            sensor.onReport?(Double(UInt16(report[2]) << 8 | UInt16(report[1])))
        }, context)
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    }

    private static func read(_ device: IOHIDDevice) -> Double? {
        var report = [UInt8](repeating: 0, count: 8)
        var length = CFIndex(report.count)
        let result = IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 1, &report, &length)
        guard result == kIOReturnSuccess, length >= 3 else { return nil }
        return Double(UInt16(report[2]) << 8 | UInt16(report[1]))
    }
}
