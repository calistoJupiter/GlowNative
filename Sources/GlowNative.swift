import SwiftUI
import AppKit
import CoreGraphics

@MainActor
final class GlowModel: ObservableObject {
    @Published var connected = false
    @Published var busy = false
    @Published var syncing = false
    @Published var effectRunning = false
    @Published var reconnecting = false
    @Published var status = "Connect a compatible USB light to begin."
    @Published var color = Color(red: 0.24, green: 0.53, blue: 1)
    @Published var brightness = UserDefaults.standard.object(forKey: "brightness") as? Double ?? 0.6
    @Published var speed = UserDefaults.standard.object(forKey: "speed") as? Double ?? 50.0
    @Published var effect = 0
    @Published var effectSource = EffectSource.vivid
    @Published var softwareEffect = SoftwareEffect.rainbow
    @Published var vibrancy = UserDefaults.standard.object(forKey: "vibrancy") as? Double ?? 0.75
    var music: Bool { effectSource == .music }
    @Published var layout = LEDLayout(startsRight: UserDefaults.standard.bool(forKey: "startsRight"))
    @Published var deviceInfo: DeviceInfo?
    @Published var selectedSize = 0
    @Published var layoutNote = "Connect the USB light to detect its layout."
    @Published var confirmed = false
    @Published var smoothing = UserDefaults.standard.object(forKey: "smoothing") as? Double ?? 0.55
    @Published var framesPerSecond = UserDefaults.standard.object(forKey: "fps") as? Double ?? 8.0
    @Published var currentMode = "Idle"
    private let transport = HIDTransport()
    private var syncTask: Task<Void, Never>?

    var layoutFits: Bool {
        guard layout.valid else { return false }
        guard let info = deviceInfo, info.ledCount > 0 else { return true }
        return layout.count <= info.ledCount
    }

    func setCount(_ keyPath: WritableKeyPath<LEDLayout, Int>, _ value: Int) {
        confirmed = false
        layout[keyPath: keyPath] = value
        layoutNote = "Manual layout. Verify the exact physical LED counts."
    }

    func confirmManual(_ value: Bool) {
        confirmed = value && layoutFits
        if confirmed {
            layoutNote = "Manually verified layout."
            saveLayout()
        }
    }

    func savePreferences() {
        let defaults = UserDefaults.standard
        defaults.set(layout.startsRight, forKey: "startsRight")
        defaults.set(brightness, forKey: "brightness")
        defaults.set(vibrancy, forKey: "vibrancy")
        defaults.set(speed, forKey: "speed")
        defaults.set(smoothing, forKey: "smoothing")
        defaults.set(framesPerSecond, forKey: "fps")
    }

    func saveLayout() {
        savePreferences()
        guard confirmed, layoutFits, let info = deviceInfo,
              let data = try? JSONEncoder().encode(layout) else { return }
        UserDefaults.standard.set(data, forKey: info.settingsKey)
    }

    private func detectLayout() async {
        confirmed = false
        deviceInfo = nil
        selectedSize = 0
        layout = LEDLayout(startsRight: UserDefaults.standard.bool(forKey: "startsRight"))
        layoutNote = "Reading the USB controller…"
        guard let info = try? await transport.readDeviceInfo() else {
            layoutNote = "The controller did not return device info. Use manual setup if you know the physical counts."
            status = "USB light connected. Automatic layout detection was unavailable."
            return
        }
        deviceInfo = info
        selectedSize = info.displaySize
        let saved = UserDefaults.standard.data(forKey: info.settingsKey)
            .flatMap { try? JSONDecoder().decode(LEDLayout.self, from: $0) }
        if let saved, saved.valid, info.ledCount > 0, saved.count <= info.ledCount {
            layout = saved
            confirmed = true
            layoutNote = "Restored your saved layout."
        } else if let preset = LayoutCatalog.detectedLayout(for: info, startsRight: layout.startsRight) {
            layout = preset
            confirmed = true
            layoutNote = preset.count == info.ledCount
                ? "Layout detected automatically."
                : "Model-specific layout loaded. Controller reports a different total; use Test layout to check."
        } else {
            layoutNote = LayoutCatalog.availableSizes(for: info).isEmpty
                ? "No matching layout for this model/size. Manual counts are required for this strip."
                : "Choose your strip’s advertised monitor size below. No counting required."
        }
        status = "USB light connected. " + (confirmed ? "Ready for screen sync." : "Layout needs setup.")
    }

    func chooseKitSize(_ size: Int) {
        guard let info = deviceInfo, let preset = LayoutCatalog.layout(for: info, size: size, startsRight: layout.startsRight) else { return }
        selectedSize = size
        layout = preset
        confirmed = true
        layoutNote = "\(size)″ model-specific layout selected. Test to verify the edges."
        saveLayout()
    }

    func detectAgain() {
        run {
            await self.stopAndWait()
            await self.detectLayout()
        }
    }

    private func reconnectUSB(expected: DeviceInfo?, frameCount: Int?, maxAttempts: Int?) async throws {
        connected = false
        guard let expected else {
            await transport.disconnect()
            throw GlowError.unverifiedDevice
        }

        reconnecting = true
        defer { reconnecting = false }
        var attempt = 0
        var lastError: Error = GlowError.notConnected
        while maxAttempts == nil || attempt < (maxAttempts ?? 0) {
            try Task.checkCancellation()
            status = "USB connection interrupted. Reconnecting (attempt \(attempt + 1))…"
            let delay = USBRecoveryPolicy.reconnectDelay(attempt: attempt)
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            do {
                try await transport.connect()
                try Task.checkCancellation()
                guard let actual = try await transport.readDeviceInfo() else {
                    throw GlowError.deviceInfoUnavailable
                }
                try Task.checkCancellation()
                guard USBRecoveryPolicy.compatible(expected, actual, frameCount: frameCount) else {
                    throw GlowError.differentDevice
                }
                deviceInfo = actual
                connected = true
                status = "USB connection restored."
                NSLog("[GlowNative USB] Reconnected and verified controller after \(attempt + 1) attempts")
                return
            } catch {
                await transport.disconnect()
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                if let glowError = error as? GlowError, case .differentDevice = glowError { throw error }
                lastError = error
                NSLog("[GlowNative USB] Reconnect attempt \(attempt + 1) failed: \(error.localizedDescription)")
                attempt += 1
            }
        }
        throw lastError
    }

    // Static commands are retried on the existing handle first. If that
    // fails, reopen the same controller up to three times and replay the
    // whole operation; don't replay only the middle of a frame.
    private func withUSBRecovery(frameCount: Int? = nil, _ action: @MainActor () async throws -> Void) async throws {
        do {
            try await action()
        } catch {
            guard let usbError = error as? GlowError, usbError.isUSBError else { throw error }
            try await reconnectUSB(expected: deviceInfo, frameCount: frameCount, maxAttempts: 3)
            try Task.checkCancellation()
            try await action()
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await action() }
            catch {
                status = error.localizedDescription
                if let glowError = error as? GlowError, glowError.isUSBError { connected = false }
            }
        }
    }

    private func stopAndWait() async {
        syncTask?.cancel()
        await syncTask?.value
        syncTask = nil
        syncing = false
        effectRunning = false
        reconnecting = false
    }

    func connect() {
        run {
            await self.stopAndWait()
            self.connected = false
            self.confirmed = false
            self.deviceInfo = nil
            try await self.transport.connect()
            self.connected = true
            self.currentMode = "Idle"
            await self.detectLayout()
        }
    }
    func disconnect() {
        run {
            await self.stopAndWait()
            await self.transport.disconnect()
            self.connected = false
            self.currentMode = "Idle"
            self.deviceInfo = nil
            self.confirmed = false
            self.layoutNote = "Connect the USB light to detect its layout."
            self.status = "Disconnected."
        }
    }
    var selectedRGB: RGB {
        let c = NSColor(color).usingColorSpace(.sRGB) ?? .white
        func byte(_ x: CGFloat) -> UInt8 { UInt8(max(0, min(255, (x * 255).rounded()))) }
        return RGB(r: byte(c.redComponent), g: byte(c.greenComponent), b: byte(c.blueComponent))
    }

    func applySolid() {
        run {
            await self.stopAndWait()
            let rgb = self.selectedRGB.vivid(self.vibrancy)
            try await self.withUSBRecovery {
                try await self.transport.brightness(self.brightness)
                try await Task.sleep(nanoseconds: 30_000_000)
                try await self.transport.solid(rgb)
            }
            self.currentMode = "Solid colour"
            self.status = "Solid colour sent."
        }
    }
    func applyEffect() {
        if effectSource == .vivid {
            startSoftwareEffect()
            return
        }
        run {
            await self.stopAndWait()
            try await self.withUSBRecovery {
                try await self.transport.effect(self.effect, music: self.music)
                try await Task.sleep(nanoseconds: 30_000_000)
                try await self.transport.brightness(self.brightness)
                try await Task.sleep(nanoseconds: 30_000_000)
                try await self.transport.speed(self.speed, music: self.music)
            }
            self.currentMode = self.music ? "Music" : "Animation"
            self.status = "Built-in effect sent. Firmware controls its colours."
        }
    }
    func startSoftwareEffect() {
        run {
            await self.stopAndWait()
            let selected = self.softwareEffect
            let expected = self.deviceInfo
            self.effectRunning = true
            self.currentMode = selected.rawValue
            self.status = "Running \(selected.rawValue). USB recovery enabled."
            self.syncTask = Task {
                let started = ProcessInfo.processInfo.systemUptime
                var previous: RGB?
                var lastSent = 0.0
                var lastBrightness: Double?
                while !Task.isCancelled {
                    do {
                        if lastBrightness != self.brightness {
                            try await self.transport.brightness(self.brightness)
                            lastBrightness = self.brightness
                            try await Task.sleep(nanoseconds: 30_000_000)
                        }
                        try Task.checkCancellation()
                        let now = ProcessInfo.processInfo.systemUptime
                        let rgb = selected.color(elapsed: now - started, speed: self.speed,
                                                 base: self.selectedRGB, vividness: self.vibrancy)
                        if rgb != previous || now - lastSent >= 2 {
                            try await self.transport.solid(rgb)
                            previous = rgb
                            lastSent = ProcessInfo.processInfo.systemUptime
                        }
                        try await Task.sleep(nanoseconds: 120_000_000)
                    } catch is CancellationError {
                        break
                    } catch {
                        guard let usbError = error as? GlowError, usbError.isUSBError else {
                            self.status = "Effect stopped: \(error.localizedDescription)"
                            break
                        }
                        self.connected = false
                        if Task.isCancelled { break }
                        self.currentMode = "Reconnecting"
                        do {
                            try await self.reconnectUSB(expected: expected, frameCount: nil, maxAttempts: nil)
                            try Task.checkCancellation()
                            previous = nil
                            lastSent = 0
                            lastBrightness = nil
                            self.currentMode = selected.rawValue
                            self.status = "USB reconnected. Effect resumed."
                        } catch is CancellationError {
                            await self.transport.disconnect()
                            self.connected = false
                            break
                        } catch {
                            self.status = "Effect stopped: \(error.localizedDescription)"
                            self.connected = false
                            break
                        }
                    }
                }
                self.effectRunning = false
                self.reconnecting = false
                self.currentMode = "Idle"
            }
        }
    }

    func stopEffect() {
        run {
            await self.stopAndWait()
            self.currentMode = "Idle"
            self.status = self.connected ? "Effect paused. The last colour remains on the strip." : "Effect stopped. Reconnect the USB light to continue."
        }
    }

    func turnOff() {
        run {
            await self.stopAndWait()
            try await self.withUSBRecovery {
                try await self.transport.solid(.black)
            }
            self.currentMode = "Off"
            self.status = "Black sent to the entire strip."
        }
    }
    func testLayout() {
        run {
            await self.stopAndWait()
            guard self.confirmed, self.layoutFits else { throw GlowError.setup }
            self.saveLayout()
            let red = RGB(r: 255, g: 0, b: 0)
            let green = RGB(r: 0, g: 255, b: 0)
            let blue = RGB(r: 0, g: 0, b: 255)
            let left = Array(repeating: red, count: self.layout.left)
            let top = Array(repeating: green, count: self.layout.top)
            let right = Array(repeating: blue, count: self.layout.right)
            try await self.withUSBRecovery(frameCount: self.layout.count) {
                try await self.transport.brightness(self.brightness)
                try await Task.sleep(nanoseconds: 30_000_000)
                try await self.transport.frame(self.layout.startsRight ? right + top + left : left + top + right)
            }
            self.currentMode = "Layout test"
            self.status = "Check: left red, top green, right blue."
        }
    }
    func startSync() {
        run {
            await self.stopAndWait()
            guard self.confirmed, self.layoutFits else { throw GlowError.setup }
            self.saveLayout()
            guard CGPreflightScreenCaptureAccess() else {
                _ = CGRequestScreenCaptureAccess()
                self.status = "Allow GlowNative in Privacy & Security → Screen & System Audio Recording, then quit and reopen."
                return
            }
            let sampler = try await ScreenSampler.mainDisplay()
            let layout = self.layout
            let expected = self.deviceInfo
            self.currentMode = "Screen sync"
            self.syncing = true
            self.status = "Syncing the main display. USB recovery enabled."
            self.syncTask = Task {
                var previous: [RGB]? = nil
                var lastSent = 0.0
                var lastBrightness: Double?

                while !Task.isCancelled {
                    do {
                        if lastBrightness != self.brightness {
                            try await self.transport.brightness(self.brightness)
                            lastBrightness = self.brightness
                            try await Task.sleep(nanoseconds: 30_000_000)
                        }

                        let sampled = try await sampler.colors(layout: layout)
                        let target = sampled.map { $0.vivid(self.vibrancy) }
                        try Task.checkCancellation()
                        let weight = 1 - self.smoothing
                        let next = previous.map { zip($0, target).map { $0.0.blend(toward: $0.1, weight: weight) } } ?? target
                        let now = ProcessInfo.processInfo.systemUptime
                        // Send a periodic full frame even if colours have not
                        // changed, so a dead USB connection is detected promptly.
                        if next != previous || now - lastSent >= 2 {
                            try await self.transport.frame(next)
                            previous = next
                            lastSent = ProcessInfo.processInfo.systemUptime
                        }
                        try await Task.sleep(nanoseconds: UInt64(1_000_000_000 / self.framesPerSecond))
                    } catch is CancellationError {
                        break
                    } catch {
                        guard let usbError = error as? GlowError, usbError.isUSBError else {
                            self.status = "Screen sync stopped: \(error.localizedDescription)"
                            break
                        }
                        self.connected = false
                        if Task.isCancelled { break }

                        // The capture configuration and validated layout stay
                        // intact; never use an old partial frame after reconnect.
                        self.currentMode = "Reconnecting"
                        NSLog("[GlowNative USB] Screen sync interrupted: \(error.localizedDescription)")
                        do {
                            try await self.reconnectUSB(expected: expected, frameCount: layout.count, maxAttempts: nil)
                            try Task.checkCancellation()
                            previous = nil
                            lastSent = 0
                            lastBrightness = nil
                            self.currentMode = "Screen sync"
                            self.status = "USB reconnected. Screen sync resumed."
                        } catch is CancellationError {
                            await self.transport.disconnect()
                            self.connected = false
                            break
                        } catch {
                            self.status = "Screen sync stopped: \(error.localizedDescription)"
                            self.connected = false
                            break
                        }
                    }
                }
                self.reconnecting = false
                self.syncing = false
                self.currentMode = "Idle"
            }
        }
    }
    func stopSync() {
        run {
            await self.stopAndWait()
            self.currentMode = "Idle"
            self.status = self.connected ? "Screen sync paused. The last colours remain on the strip." : "Screen sync paused. Reconnect the USB light to continue."
        }
    }
}

@MainActor
struct GlowView: View {
    @StateObject private var model = GlowModel()
    private var ready: Bool { model.connected && !model.busy }
    private var canSync: Bool { ready && model.layoutFits && model.confirmed }
    @State private var advanced = false
    private let presets: [(name: String, rgb: RGB)] = [
        ("Laser red", RGB(r: 255, g: 0, b: 0)),
        ("Neon orange", RGB(r: 255, g: 70, b: 0)),
        ("Electric yellow", RGB(r: 255, g: 238, b: 0)),
        ("Lime", RGB(r: 145, g: 255, b: 0)),
        ("Laser green", RGB(r: 0, g: 255, b: 0)),
        ("Aqua", RGB(r: 0, g: 255, b: 230)),
        ("Electric blue", RGB(r: 0, g: 65, b: 255)),
        ("Deep blue", RGB(r: 0, g: 0, b: 255)),
        ("UV purple", RGB(r: 132, g: 0, b: 255)),
        ("Hot pink", RGB(r: 255, g: 0, b: 140)),
        ("White", RGB(r: 255, g: 255, b: 255)),
        ("Warm white", RGB(r: 255, g: 185, b: 103))
    ]
    private let hardwareNames = ["Rainbow", "Breathing", "Chase", "Meteor", "Sparkle", "Gradient", "Marquee"]
    private let musicNames = ["Mic pattern A", "Mic pattern B", "Mic pattern C", "Mic pattern D", "Mic pattern E", "Mic pattern F", "Mic pattern G"]
    private func swatch(_ rgb: RGB) -> Color {
        Color(red: Double(rgb.r) / 255, green: Double(rgb.g) / 255, blue: Double(rgb.b) / 255)
    }

    private var globalColorControls: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Brightness")
                    Slider(value: $model.brightness, in: 0.02...1)
                    Text("\(Int(model.brightness * 100))%").monospacedDigit().frame(width: 42)
                }
                HStack {
                    Text("Vibrancy")
                    Slider(value: $model.vibrancy, in: 0...1)
                    Text("\(Int(model.vibrancy * 100))%").monospacedDigit().frame(width: 42)
                }
                Text("Vibrancy boosts solid colours, screen sync and vivid effects.").font(.caption).foregroundStyle(.secondary)
            }.padding(5)
        } label: { Label("Global colour controls", systemImage: "slider.horizontal.3") }
    }

    private var colorControls: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    ColorPicker("Custom colour", selection: $model.color, supportsOpacity: false)
                    Spacer()
                    Text("Output").font(.caption).foregroundStyle(.secondary)
                    RoundedRectangle(cornerRadius: 6)
                        .fill(swatch(model.selectedRGB.vivid(model.vibrancy)))
                        .frame(width: 68, height: 26)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 9) {
                    ForEach(presets.indices, id: \.self) { i in
                        Button {
                            model.color = swatch(presets[i].rgb)
                        } label: {
                            VStack(spacing: 5) {
                                RoundedRectangle(cornerRadius: 7)
                                    .fill(swatch(presets[i].rgb))
                                    .frame(height: 30)
                                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.secondary.opacity(0.4)))
                                Text(presets[i].name)
                                    .font(.caption2)
                                    .lineLimit(1)
                            }
                        }.buttonStyle(.plain).help(presets[i].name)
                    }
                }
                Button("Apply colour") { model.applySolid() }.disabled(!ready)
            }.padding(5)
        } label: { Label("Solid colour", systemImage: "paintpalette") }
    }

    private var effectControls: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Mode", selection: $model.effectSource) {
                    ForEach(EffectSource.allCases) { source in
                        Text(source.rawValue).tag(source)
                    }
                }.pickerStyle(.segmented)
                if model.effectSource == .vivid {
                    Picker("Effect", selection: $model.softwareEffect) {
                        ForEach(SoftwareEffect.allCases) { effect in
                            Text(effect.rawValue).tag(effect)
                        }
                    }
                    if model.softwareEffect == .police {
                        Text("Alternating red and blue. Avoid if sensitive to flashing lights.").font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Picker("Effect", selection: $model.effect) {
                        ForEach(0..<7) { i in
                            Text(model.music ? musicNames[i] : hardwareNames[i]).tag(i)
                        }
                    }
                    Text("Controller patterns and colours can vary with firmware.").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Text(model.music ? "Sensitivity" : "Speed (lower = faster)")
                    Slider(value: $model.speed, in: 5...100, step: 1)
                    Text("\(Int(model.speed))").monospacedDigit()
                }
                HStack {
                    Button("Apply effect") { model.applyEffect() }.disabled(!ready)
                    if model.effectRunning {
                        Button("Stop effect") { model.stopEffect() }
                    }
                }
            }.padding(5)
        } label: { Label("Lighting effects", systemImage: "waveform") }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 19) {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "lightstrip.2.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("GlowNative").font(.system(size: 28, weight: .bold))
                        Text("ROBOBLOQ USB lighting").foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 5) {
                        Label(model.reconnecting ? "Reconnecting…" : (model.connected ? "Connected" : "Disconnected"),
                              systemImage: model.reconnecting ? "arrow.clockwise" : (model.connected ? "checkmark.circle.fill" : "circle"))
                            .foregroundStyle(model.reconnecting ? Color.orange : (model.connected ? Color.green : Color.secondary))
                        Text(model.currentMode).font(.caption).foregroundStyle(.secondary)
                    }
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Button(model.connected ? "Reconnect" : "Connect USB light") { model.connect() }
                                .buttonStyle(.borderedProminent)
                                .disabled(model.reconnecting)
                            Button("Disconnect") { model.disconnect() }.disabled(!model.connected && !model.syncing && !model.effectRunning)
                            Spacer()
                            Button("Turn off") { model.turnOff() }.disabled(!ready)
                        }
                        if let info = model.deviceInfo {
                            Text(info.subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(model.status).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(5)
                } label: { Label("Device", systemImage: "cable.connector") }

                globalColorControls
                colorControls
                effectControls

                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label(model.confirmed ? "Layout ready" : "Layout not configured",
                                  systemImage: model.confirmed ? "checkmark.circle.fill" : "circle.dashed")
                                .font(.headline)
                                .foregroundStyle(model.confirmed ? Color.green : Color.secondary)
                            Spacer()
                            Button("Detect again") { model.detectAgain() }.disabled(!ready || model.syncing)
                        }
                        Text(model.layoutNote).font(.callout).foregroundStyle(.secondary)
                        if let info = model.deviceInfo, !LayoutCatalog.availableSizes(for: info).isEmpty {
                            Picker("LED kit size", selection: Binding(get: { LayoutCatalog.availableSizes(for: info).contains(model.selectedSize) ? model.selectedSize : 0 }, set: { model.chooseKitSize($0) })) {
                                Text("Select kit size").tag(0)
                                ForEach(LayoutCatalog.availableSizes(for: info), id: \.self) { size in
                                    Text("\(size)″").tag(size)
                                }
                            }.disabled(model.syncing || model.busy)
                        }
                        if model.layout.valid {
                            HStack(spacing: 10) {
                                ForEach(0..<4, id: \.self) { index in
                                    let labels = ["Left", "Top", "Right", "Total"]
                                    let counts = [model.layout.left, model.layout.top, model.layout.right, model.layout.count]
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(labels[index]).font(.caption).foregroundStyle(.secondary)
                                        Text("\(counts[index])").font(.title2.monospacedDigit())
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                                }
                            }
                        }
                        Picker("Cable enters (viewed from front)", selection: $model.layout.startsRight) {
                            Text("Bottom left").tag(false)
                            Text("Bottom right").tag(true)
                        }.disabled(model.syncing || model.busy)
                        DisclosureGroup("Advanced: manual layout", isExpanded: $advanced) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Only change these values for a custom strip. Never exceed the actual physical LED count.").font(.caption).foregroundStyle(.secondary)
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text("Left")
                                        TextField("0", value: Binding(get: { model.layout.left }, set: { model.setCount(\.left, $0) }), format: .number)
                                            .textFieldStyle(.roundedBorder)
                                    }
                                    VStack(alignment: .leading) {
                                        Text("Top")
                                        TextField("0", value: Binding(get: { model.layout.top }, set: { model.setCount(\.top, $0) }), format: .number)
                                            .textFieldStyle(.roundedBorder)
                                    }
                                    VStack(alignment: .leading) {
                                        Text("Right")
                                        TextField("0", value: Binding(get: { model.layout.right }, set: { model.setCount(\.right, $0) }), format: .number)
                                            .textFieldStyle(.roundedBorder)
                                    }
                                }
                                Toggle("Use manually verified LED counts", isOn: Binding(get: { model.confirmed }, set: { model.confirmManual($0) }))
                                    .disabled(!model.layoutFits)
                            }.padding(.top, 8)
                        }.disabled(model.syncing || model.busy)
                        HStack {
                            Text("Smoothing")
                            Slider(value: $model.smoothing, in: 0...0.9)
                            Text("\(Int(model.smoothing * 100))%").monospacedDigit()
                        }
                        HStack {
                            Text("Capture rate limit")
                            Slider(value: $model.framesPerSecond, in: 2...12, step: 1)
                            Text("\(Int(model.framesPerSecond)) fps").monospacedDigit().frame(width: 55)
                        }
                        HStack {
                            Button("Test layout") { model.testLayout() }.disabled(!canSync)
                            Button(model.syncing ? "Pause sync" : "Start screen sync") {
                                model.syncing ? model.stopSync() : model.startSync()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.syncing ? model.busy : !canSync)
                        }
                        Text("Main display only. Screen sync automatically retries a verified USB connection. Pause sync to stop reconnecting. Brightness and vibrancy update live during screen sync.").font(.caption).foregroundStyle(.secondary)
                    }.padding(5)
                } label: { Label("Screen sync", systemImage: "display") }

                Text("Independent native utility • USB HID • No network access or telemetry")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(24)
        }
        .frame(minWidth: 560, minHeight: 600)
        .onChange(of: model.layout.startsRight) { _, _ in model.saveLayout() }
        .onChange(of: model.brightness) { _, _ in model.savePreferences() }
        .onChange(of: model.vibrancy) { _, _ in model.savePreferences() }
        .onChange(of: model.speed) { _, _ in model.savePreferences() }
        .onChange(of: model.smoothing) { _, _ in model.savePreferences() }
        .onChange(of: model.framesPerSecond) { _, _ in model.savePreferences() }
        .onChange(of: model.layoutNote) { _, _ in
            if model.connected && !model.confirmed && model.layoutNote != "Reading the USB controller…" {
                advanced = model.deviceInfo.map { LayoutCatalog.availableSizes(for: $0).isEmpty } ?? true
            }
        }
        .disabled(model.busy)
    }
}

@main
struct GlowNativeApp: App {
    var body: some Scene {
        WindowGroup("GlowNative") { GlowView() }
            .defaultSize(width: 650, height: 820)
    }
}
