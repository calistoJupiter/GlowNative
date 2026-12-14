import Foundation

struct LEDLayout: Equatable, Codable {
    var left = 0
    var top = 0
    var right = 0
    var startsRight = false
    var count: Int { [left, top, right].reduce(0) { $0 + min(254, max(0, $1)) } }
    var valid: Bool {
        (1...253).contains(left) && (1...253).contains(top) && (1...253).contains(right) && count <= 253
    }
}

struct DeviceInfo: Equatable {
    let model: String
    let displaySize: Int
    let ledCount: Int
    let firmware: String

    static func parse(_ raw: [UInt8], expectedID: UInt8) -> DeviceInfo? {
        // macOS normally excludes report ID 0; tolerate a leading zero from other firmware.
        let bytes = raw.first == 0 ? Array(raw.dropFirst()) : raw
        guard bytes.count >= 24, bytes[0] == 0x52, bytes[1] == 0x42,
              bytes[3] == expectedID, bytes[4] == 0x82,
              bytes[2] >= 24, Int(bytes[2]) <= bytes.count else { return nil }
        let model = bytes[5...7].map { String(format: "%02x", Int($0)) }.joined()
        guard model != "040404", model != "ffffff", model != "000000" else { return nil }
        let fw = bytes[21...23].map { String($0) }.joined(separator: ".")
        return DeviceInfo(model: model, displaySize: Int(bytes[8]), ledCount: Int(bytes[11]), firmware: fw)
    }

    var settingsKey: String { "layout.\(model).\(displaySize).\(ledCount)" }
    var subtitle: String {
        let size = displaySize > 0 ? " • \(displaySize)″ kit" : ""
        return "Model \(model)\(size) • \(ledCount) reported LEDs • Firmware \(firmware)"
    }
}

enum LayoutCatalog {
    // Preset facts from the hardware catalogue in SyncLight 2.22.1.
    // Values are top, side; the utility supports three-sided installations.
    private static let a = [24: [26,14], 27: [31,17], 32: [37,20], 34: [41,15]]
    private static let b = [24: [30,16], 27: [30,16], 32: [36,19], 34: [36,19]]
    private static let c = [24: [26,14], 27: [29,17], 32: [35,20], 34: [41,17]]
    private static let d = [24: [27,15], 27: [30,18], 32: [36,21], 34: [42,18]]
    private static let e = [24: [25,13], 27: [31,16], 32: [37,20], 34: [41,15]]
    private static let sizes: [String: [Int: [Int]]] = [
        "000003": b, "000004": b,
        "000200": [24:[26,14],27:[31,17],32:[37,20],34:[37,20]],
        "000300": [24:[26,14],27:[29,18],32:[37,18],34:[43,14]],
        "000304": [24:[31,17],27:[37,19],32:[43,21],34:[47,19]],
        "000501": a, "000503": a, "000603": c,
        "000606": [24:[26,14],27:[26,14],32:[26,14],34:[26,14]],
        "000609": [24:[29,17],27:[29,17],28:[36,18],32:[35,20],34:[41,17]],
        "00060c": d, "00060d": [24:[27,15],27:[30,18],28:[37,19],32:[36,21],34:[42,18]],
        "000a00": a, "000800": [24:[24,14],27:[31,17],32:[37,20],34:[41,15]],
        "000b00": [24:[16,9],27:[19,11],32:[23,13],34:[25,9]],
        "000e00": a, "001000": [24:[13,7],27:[15,9],32:[18,10],34:[18,10],42:[30,15]],
        "001100": [24:[27,15],27:[30,18],32:[36,21],34:[42,18],49:[69,20]],
        "001101": [24:[27,15],27:[30,18],32:[36,21],34:[42,18],49:[69,20]],
        "001300": [24:[30,16],27:[30,16],32:[36,19]],
        "001400": [24:[26,14],27:[29,17],32:[35,20],34:[35,20]],
        "001500": e, "001501": [24:[25,13],27:[31,16],32:[37,20]],
        "001600": c, "001700": [22:[24,12],24:[27,15],27:[32,18],32:[37,21],34:[42,16],50:[60,36]],
        "001702": a, "001800": [24:[26,14],27:[26,14],32:[36,20],34:[36,20]],
        "001b03": a, "001e00": c, "001e01": c
    ]

    static func availableSizes(for info: DeviceInfo) -> [Int] {
        guard let options = sizes[info.model], info.ledCount > 0 else { return [] }
        return options.keys.filter { size in
            guard let pair = options[size] else { return false }
            return pair[0] + 2 * pair[1] <= min(253, info.ledCount)
        }.sorted()
    }

    static func layout(for info: DeviceInfo, size: Int, startsRight: Bool) -> LEDLayout? {
        guard availableSizes(for: info).contains(size), let pair = sizes[info.model]?[size] else { return nil }
        return LEDLayout(left: pair[1], top: pair[0], right: pair[1], startsRight: startsRight)
    }

    static func detectedLayout(for info: DeviceInfo, startsRight: Bool) -> LEDLayout? {
        guard let options = sizes[info.model], info.ledCount > 0 else { return nil }
        func layout(_ pair: [Int]) -> LEDLayout {
            LEDLayout(left: pair[1], top: pair[0], right: pair[1], startsRight: startsRight)
        }
        if let pair = options[info.displaySize] {
            let proposed = layout(pair)
            // Never choose a preset that exceeds the controller's reported LED count.
            if proposed.valid && proposed.count <= info.ledCount { return proposed }
        }
        // For an unspecified/incorrect display size, use a unique geometry matching the count.
        let matches = options.values.map(layout).filter { $0.valid && $0.count == info.ledCount }
        if let first = matches.first, matches.allSatisfy({ $0 == first }) { return first }
        return nil
    }
}
