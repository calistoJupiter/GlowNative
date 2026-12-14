import Foundation

struct RGB: Equatable, Sendable {
    let r: UInt8
    let g: UInt8
    let b: UInt8
    static let black = RGB(r: 0, g: 0, b: 0)
    func scaled(_ factor: Double) -> RGB {
        func channel(_ x: UInt8) -> UInt8 {
            UInt8(max(0, min(255, (Double(x) * factor).rounded())))
        }
        return RGB(r: channel(r), g: channel(g), b: channel(b))
    }
    func blend(toward other: RGB, weight: Double) -> RGB {
        func channel(_ a: UInt8, _ b: UInt8) -> UInt8 {
            UInt8(max(0, min(255, (Double(a) * (1 - weight) + Double(b) * weight).rounded())))
        }
        return RGB(r: channel(r, other.r), g: channel(g, other.g), b: channel(b, other.b))
    }
}

enum GlowProtocol {
    static func checksum(_ bytes: [UInt8]) -> UInt8 {
        bytes.reduce(0, &+)
    }
    static func command(_ id: UInt8, _ opcode: UInt8, _ payload: [UInt8]) -> [UInt8] {
        precondition(payload.count <= 58)
        var packet: [UInt8] = [0x52, 0x42, UInt8(payload.count + 6), id, opcode]
        packet += payload
        packet.append(checksum(packet))
        return packet
    }
    static func solid(_ id: UInt8, _ color: RGB) -> [UInt8] {
        command(id, 0x86, [1, color.r, color.g, color.b, 254])
    }
    static func frame(_ id: UInt8, _ colors: [RGB]) -> [UInt8] {
        precondition((1...253).contains(colors.count))
        let length = 7 + 5 * colors.count
        var packet: [UInt8] = [0x53, 0x43, UInt8(length >> 8), UInt8(length & 255), id, 0x80]
        for (index, c) in colors.enumerated() {
            let n = UInt8(index + 1)
            packet += [n, c.r, c.g, c.b, n]
        }
        packet.append(checksum(packet))
        return packet
    }
    static func reports(_ packet: [UInt8]) -> [[UInt8]] {
        stride(from: 0, to: packet.count, by: 64).map { start in
            var report = Array(packet[start..<min(start + 64, packet.count)])
            report += Array(repeating: 0, count: 64 - report.count)
            return report
        }
    }
}
