import Foundation

@main
struct ProtocolTests {
    static func main() {
        // Documented protocol example: brightness 200, message ID 1.
        precondition(GlowProtocol.command(1, 0x87, [200]) == [0x52, 0x42, 0x07, 0x01, 0x87, 0xc8, 0xeb])
        // Documented two-range example.
        precondition(GlowProtocol.command(0x0e, 0x86, [1,0,0,255,65,66,0,0,0,254]) ==
            [0x52,0x42,0x10,0x0e,0x86,1,0,0,255,65,66,0,0,0,254,0xb9])
        let red = RGB(r: 255, g: 0, b: 0)
        let packet = GlowProtocol.frame(1, [red, .black])
        precondition(packet.count == 17)
        precondition(Array(packet.prefix(6)) == [0x53,0x43,0,17,1,0x80])
        precondition(Array(packet[6..<16]) == [1,255,0,0,1,2,0,0,0,2])
        precondition(packet.last == GlowProtocol.checksum(Array(packet.dropLast())))
        let long = GlowProtocol.frame(7, Array(repeating: red, count: 71))
        precondition(long.count == 362)
        let reports = GlowProtocol.reports(long)
        precondition(reports.count == 6 && reports.allSatisfy { $0.count == 64 })
        precondition(Array(reports.flatMap { $0 }.prefix(long.count)) == long)
        precondition(reports.flatMap { $0 }.dropFirst(long.count).allSatisfy { $0 == 0 })
        precondition(red.scaled(0.5) == RGB(r: 128, g: 0, b: 0))
        precondition(GlowProtocol.command(1, 0x82, []) == [0x52, 0x42, 6, 1, 0x82, 0x1d])
        // A synthetic response fixture in the structure used by the official HID client.
        var response = Array(repeating: UInt8(0), count: 64)
        response[0...4] = [0x52, 0x42, 25, 1, 0x82]
        response[5...8] = [0, 5, 1, 27]
        response[11] = 65
        response[21...23] = [1, 9, 4]
        let info = DeviceInfo.parse(response, expectedID: 1)!
        precondition(info.model == "000501" && info.displaySize == 27 && info.ledCount == 65 && info.firmware == "1.9.4")
        precondition(DeviceInfo.parse([0] + response, expectedID: 1) == info)
        precondition(DeviceInfo.parse(response, expectedID: 2) == nil)
        precondition(DeviceInfo.parse(Array(response.prefix(10)), expectedID: 1) == nil)
        let auto = LayoutCatalog.detectedLayout(for: info, startsRight: true)!
        precondition(auto == LEDLayout(left: 17, top: 31, right: 17, startsRight: true))
        precondition(LayoutCatalog.availableSizes(for: info) == [24, 27])
        precondition(LayoutCatalog.layout(for: info, size: 32, startsRight: false) == nil)
        let unknown = DeviceInfo(model: "999999", displaySize: 27, ledCount: 65, firmware: "1.0.0")
        precondition(LayoutCatalog.detectedLayout(for: unknown, startsRight: false) == nil)
        let unset = DeviceInfo(model: "000501", displaySize: 0, ledCount: 71, firmware: "1.0.0")
        precondition(LayoutCatalog.detectedLayout(for: unset, startsRight: false)?.count == 71)
        precondition(USBRecoveryPolicy.retryDelay(attempt: 0, failedReportIndex: 0) == 0.08)
        precondition(USBRecoveryPolicy.retryDelay(attempt: 1, failedReportIndex: 0) == 0.16)
        precondition(USBRecoveryPolicy.retryDelay(attempt: 2, failedReportIndex: 0) == nil)
        precondition(USBRecoveryPolicy.retryDelay(attempt: 0, failedReportIndex: 1) == nil)
        precondition(USBRecoveryPolicy.reconnectDelay(attempt: 0) == 0.5)
        precondition(USBRecoveryPolicy.reconnectDelay(attempt: 3) == 4)
        precondition(USBRecoveryPolicy.reconnectDelay(attempt: 999) == 5)
        precondition(USBRecoveryPolicy.compatible(info, info, frameCount: 65))
        precondition(!USBRecoveryPolicy.compatible(info, info, frameCount: 66))
        precondition(!USBRecoveryPolicy.compatible(info, unset, frameCount: 65))
        precondition(!USBRecoveryPolicy.compatible(info, unknown, frameCount: nil))
        let muted = RGB(r: 100, g: 80, b: 60)
        precondition(muted.vivid(0) == muted)
        precondition(muted.vivid(1).r > muted.r && muted.vivid(1).b < muted.b)
        precondition(RGB.black.vivid(1) == .black)
        precondition(RGB(r: 180, g: 180, b: 180).vivid(1) == RGB(r: 180, g: 180, b: 180))
        precondition(RGB(r: 255, g: 0, b: 0).vivid(1) == red)
        precondition(RGB.hue(0) == red)
        let blue = RGB(r: 0, g: 0, b: 255)
        precondition(SoftwareEffect.police.color(elapsed: 0, speed: 50, base: .black, vividness: 1) == red)
        precondition(SoftwareEffect.police.color(elapsed: 1.5, speed: 50, base: .black, vividness: 1) == blue)
        precondition(SoftwareEffect.police.color(elapsed: 3, speed: 50, base: .black, vividness: 1) == red)
        print("All protocol, device-layout, USB recovery and vivid colour tests passed.")
    }
}
