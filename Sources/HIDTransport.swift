import Foundation
import IOKit
import IOKit.hid
import CoreFoundation

enum GlowError: LocalizedError {
    case missingDevice, multipleDevices, notConnected, hid(String, IOReturn), noDisplay, setup
    case deviceInfoUnavailable, differentDevice, unverifiedDevice
    var isUSBError: Bool {
        switch self {
        case .missingDevice, .multipleDevices, .notConnected, .hid, .deviceInfoUnavailable: return true
        default: return false
        }
    }
    var errorDescription: String? {
        switch self {
        case .missingDevice: return "No supported USB light found (1A86:FE07)."
        case .multipleDevices: return "Multiple compatible interfaces found. Connect just one strip."
        case .notConnected: return "Connect to the light first."
        case .hid(let action, let code): return "\(action) failed (0x\(String(UInt32(bitPattern: code), radix: 16))). Unplug and reconnect the strip if needed."
        case .deviceInfoUnavailable: return "The reconnected controller did not return its device information."
        case .differentDevice: return "The controller or LED count changed. Reconnect manually to confirm its layout."
        case .unverifiedDevice: return "The previous strip could not be identified. Reconnect manually before sending more commands."
        case .noDisplay: return "The main display could not be captured."
        case .setup: return "Enter the exact LED counts and confirm the layout before starting screen sync."
        }
    }
}

// The receive buffer and callback context live for the transport's lifetime.
private final class DeviceProbe {
    let capacity = 4096
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    var expectedID: UInt8 = 0
    var result: DeviceInfo?
    init() { buffer.initialize(repeating: 0, count: capacity) }
    deinit { buffer.deinitialize(count: capacity); buffer.deallocate() }
}

final class HIDTransport: @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.glownative.hid")
    private var manager: IOHIDManager?
    private var device: IOHIDDevice?
    private var sequence: UInt8 = 1
    private let probe = DeviceProbe()

    private func perform<T>(_ action: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try action()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
    private func closeOnQueue() {
        if let manager { IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone)) }
        manager = nil
        device = nil
    }
    func connect() async throws {
        try await perform {
            self.closeOnQueue()
            let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
            let matching: [String: Int] = [
                kIOHIDVendorIDKey: 0x1a86,
                kIOHIDProductIDKey: 0xfe07,
                kIOHIDPrimaryUsagePageKey: 0xff00
            ]
            IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
            let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            guard result == kIOReturnSuccess else { throw GlowError.hid("Opening USB HID", result) }
            let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
            guard devices.count == 1, let device = devices.first else {
                IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
                throw devices.isEmpty ? GlowError.missingDevice : GlowError.multipleDevices
            }
            self.manager = manager
            self.device = device
            self.sequence = 1
            NSLog("[GlowNative USB] Connected to HID controller")
        }
    }
    func disconnect() async {
        _ = try? await perform { self.closeOnQueue() }
    }
    /// Read-only RB device information request; it does not alter firmware or LED count.
    /// Receive interrupt input on a short-lived run-loop on the same serialized HID queue.
    func readDeviceInfo() async throws -> DeviceInfo? {
        try await perform { () throws -> DeviceInfo? in
            guard let device = self.device else { throw GlowError.notConnected }
            guard let loop = CFRunLoopGetCurrent() else { return nil }
            let mode = RunLoop.Mode.default.rawValue as CFString
            let probe = self.probe
            IOHIDDeviceRegisterInputReportCallback(device, probe.buffer, probe.capacity, {
                context, result, _, _, _, report, length in
                guard result == kIOReturnSuccess, let context = context, length > 0, length <= 4096 else { return }
                let probe = Unmanaged<DeviceProbe>.fromOpaque(context).takeUnretainedValue()
                let bytes = Array(UnsafeBufferPointer(start: report, count: length))
                if let decoded = DeviceInfo.parse(bytes, expectedID: probe.expectedID) {
                    probe.result = decoded
                }
            }, Unmanaged.passUnretained(probe).toOpaque())
            IOHIDDeviceScheduleWithRunLoop(device, loop, mode)
            defer { IOHIDDeviceUnscheduleFromRunLoop(device, loop, mode) }

            for _ in 0..<2 {
                let id = self.sequence
                self.sequence = id == 254 ? 1 : id + 1
                probe.expectedID = id
                probe.result = nil
                let report = GlowProtocol.reports(GlowProtocol.command(id, 0x82, []))[0]
                let status = report.withUnsafeBufferPointer { buffer in
                    IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, buffer.baseAddress!, buffer.count)
                }
                // Leave the existing connection open if the optional query isn't supported.
                guard status == kIOReturnSuccess else { return nil }
                let deadline = ProcessInfo.processInfo.systemUptime + 1.0
                while probe.result == nil && ProcessInfo.processInfo.systemUptime < deadline {
                    _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
                }
                if let result = probe.result { return result }
            }
            return nil
        }
    }
    private func send(_ build: @escaping (UInt8) -> [UInt8]) async throws {
        try await perform {
            guard let device = self.device else { throw GlowError.notConnected }
            var attempt = 0
            while true {
                // A retry always starts a new complete packet and message ID.
                let id = self.sequence
                self.sequence = id == 254 ? 1 : id + 1
                let reports = GlowProtocol.reports(build(id))
                var failed: (index: Int, code: IOReturn)?
                for (index, report) in reports.enumerated() {
                    let status = report.withUnsafeBufferPointer { p in
                        IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, p.baseAddress!, p.count)
                    }
                    if status != kIOReturnSuccess {
                        failed = (index, status)
                        break
                    }
                }
                guard let failure = failed else {
                    if attempt > 0 { NSLog("[GlowNative USB] Write recovered after \(attempt) retries") }
                    return
                }
                let code = String(UInt32(bitPattern: failure.code), radix: 16)
                NSLog("[GlowNative USB] Write error 0x\(code), report \(failure.index + 1)/\(reports.count), attempt \(attempt + 1)")
                if let delay = USBRecoveryPolicy.retryDelay(attempt: attempt, failedReportIndex: failure.index) {
                    attempt += 1
                    Thread.sleep(forTimeInterval: delay)
                    continue
                }
                // After a partial frame or repeated error, close this handle.
                // The model will reopen the device and resend a complete frame.
                self.closeOnQueue()
                throw GlowError.hid("Sending report", failure.code)
            }
        }
    }
    func solid(_ rgb: RGB) async throws { try await send { GlowProtocol.solid($0, rgb) } }
    func frame(_ colors: [RGB]) async throws { try await send { GlowProtocol.frame($0, colors) } }
    func effect(_ index: Int, music: Bool) async throws {
        try await send { GlowProtocol.command($0, 0x85, [music ? 3 : 2, UInt8(index)]) }
    }
    func brightness(_ value: Double) async throws {
        let v = UInt8(max(5, min(255, (value * 255).rounded())))
        try await send { GlowProtocol.command($0, 0x87, [v]) }
    }
    func speed(_ value: Double, music: Bool) async throws {
        let v = UInt8(max(5, min(100, value.rounded())))
        try await send { GlowProtocol.command($0, music ? 0x8b : 0x8a, [v]) }
    }
}
