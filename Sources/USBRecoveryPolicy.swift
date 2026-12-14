import Foundation

enum USBRecoveryPolicy {
    // A report may have reached the device even when IOKit returns an error.
    // Never repeat a continuation report from the middle of an LED frame.
    static func retryDelay(attempt: Int, failedReportIndex: Int) -> TimeInterval? {
        guard failedReportIndex == 0 else { return nil }
        switch attempt {
        case 0: return 0.08
        case 1: return 0.16
        default: return nil
        }
    }

    static func reconnectDelay(attempt: Int) -> TimeInterval {
        switch attempt {
        case ...0: return 0.5
        case 1: return 1
        case 2: return 2
        case 3: return 4
        default: return 5
        }
    }

    // Verify geometry before resuming. Do not automatically run an old LED
    // layout on a different or unidentified controller after unplug/replug.
    static func compatible(_ expected: DeviceInfo, _ actual: DeviceInfo, frameCount: Int?) -> Bool {
        guard expected.model == actual.model,
              expected.displaySize == actual.displaySize,
              expected.ledCount == actual.ledCount else { return false }
        if let frameCount {
            return actual.ledCount > 0 && frameCount > 0 && frameCount <= min(actual.ledCount, 253)
        }
        return true
    }
}
