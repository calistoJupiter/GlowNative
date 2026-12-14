import Foundation

extension RGB {
    // Increase saturation and lift colourful midtones while keeping neutrals,
    // pure primaries and black unchanged. Amount 0 is an exact bypass.
    func vivid(_ amount: Double) -> RGB {
        let strength = min(1, max(0, amount))
        guard strength > 0 else { return self }
        let values = [Double(r), Double(g), Double(b)]
        let low = values.min() ?? 0
        let high = values.max() ?? 0
        guard high > low, high > 0 else { return self }
        let saturation = (high - low) / high
        let boostedSaturation = min(1, saturation * (1 + 1.25 * strength))
        let boostedHigh = 255 * pow(high / 255, 1 / (1 + 0.7 * strength * saturation))
        let boostedLow = boostedHigh * (1 - boostedSaturation)
        func channel(_ value: Double) -> UInt8 {
            let normalized = (value - low) / (high - low)
            return UInt8(max(0, min(255, (boostedLow + normalized * (boostedHigh - boostedLow)).rounded())))
        }
        return RGB(r: channel(values[0]), g: channel(values[1]), b: channel(values[2]))
    }

    static func hue(_ phase: Double) -> RGB {
        let h = (phase - floor(phase)) * 6
        let x = UInt8((255 * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1))).rounded())
        switch Int(h) {
        case 0: return RGB(r: 255, g: x, b: 0)
        case 1: return RGB(r: x, g: 255, b: 0)
        case 2: return RGB(r: 0, g: 255, b: x)
        case 3: return RGB(r: 0, g: x, b: 255)
        case 4: return RGB(r: x, g: 0, b: 255)
        default: return RGB(r: 255, g: 0, b: x)
        }
    }
}

enum SoftwareEffect: String, CaseIterable, Identifiable, Hashable {
    case rainbow = "Rainbow Cycle"
    case breathing = "Colour Breathing"
    case neon = "Neon Pulse"
    case aurora = "Aurora"
    case ocean = "Deep Ocean"
    case sunset = "Sunset Glow"
    case police = "Police Red & Blue"

    var id: String { rawValue }
    private func palette(_ colors: [RGB], phase: Double) -> RGB {
        let p = (phase - floor(phase)) * Double(colors.count)
        let index = min(colors.count - 1, Int(p))
        return colors[index].blend(toward: colors[(index + 1) % colors.count], weight: p - Double(index))
    }
    func color(elapsed: Double, speed: Double, base: RGB, vividness: Double) -> RGB {
        let rate = max(5, min(100, speed))
        let phase = elapsed / (1.5 + rate * 0.065)
        let color: RGB
        switch self {
        case .rainbow:
            color = .hue(phase)
        case .breathing:
            // Boost the base before applying the fade so black stays black.
            return base.vivid(vividness).scaled(0.08 + 0.92 * (0.5 - 0.5 * cos(2 * .pi * phase)))
        case .neon:
            color = palette([RGB(r: 255, g: 0, b: 147), RGB(r: 0, g: 70, b: 255),
                             RGB(r: 0, g: 255, b: 230), RGB(r: 146, g: 0, b: 255)], phase: phase)
        case .aurora:
            color = palette([RGB(r: 0, g: 255, b: 100), RGB(r: 0, g: 200, b: 255),
                             RGB(r: 150, g: 0, b: 255)], phase: phase)
        case .ocean:
            color = palette([RGB(r: 0, g: 15, b: 230), RGB(r: 0, g: 160, b: 255),
                             RGB(r: 0, g: 255, b: 170)], phase: phase)
        case .sunset:
            color = palette([RGB(r: 255, g: 20, b: 0), RGB(r: 255, g: 130, b: 0),
                             RGB(r: 255, g: 0, b: 110), RGB(r: 130, g: 0, b: 255)], phase: phase)
        case .police:
            // Deliberately alternate without a rapid strobe or white flash.
            let dwell = 0.65 + rate * 0.0135
            color = elapsed.truncatingRemainder(dividingBy: 2 * dwell) < dwell
                ? RGB(r: 255, g: 0, b: 0) : RGB(r: 0, g: 0, b: 255)
        }
        return color.vivid(vividness)
    }
}

enum EffectSource: String, CaseIterable, Identifiable, Hashable {
    case vivid = "Vivid effects"
    case hardware = "Built-in"
    case music = "Music"
    var id: String { rawValue }
}
