import AppKit
import QuartzCore

/// Axis 1: Time / Day-Night Exterior Skyline
enum CircadianMode: String, CaseIterable {
    case auto = "auto"
    case dawn = "dawn"
    case day = "day"
    case sunset = "sunset"
    case night = "night"
    case off = "off"

    var title: String {
        switch self {
        case .auto: return "跟随当地时间 (自动)"
        case .dawn: return "清晨 (07:00)"
        case .day: return "白天 (13:00)"
        case .sunset: return "黄昏 (18:00)"
        case .night: return "深夜 (23:00)"
        case .off: return "关闭换天"
        }
    }

    var fixedHour: Double? {
        switch self {
        case .auto, .off: return nil
        case .dawn: return 7.0
        case .day: return 13.0
        case .sunset: return 18.0
        case .night: return 23.0
        }
    }
}

/// Axis 3: Independent Interior Lighting Mode (powered by pre-baked ray-traced lightmaps)
enum InteriorLightingMode: String, CaseIterable {
    case auto = "auto"
    case natural = "natural"
    case warmLamps = "warm_lamps"
    case dimFocus = "dim_focus"
    case off = "off"

    var title: String {
        switch self {
        case .auto: return "自动联动"
        case .natural: return "全自然光（关台灯）"
        case .warmLamps: return "开双台灯暖光"
        case .dimFocus: return "暗调护眼专注"
        case .off: return "关闭室内光效"
        }
    }

    var shortLabel: String {
        switch self {
        case .auto: return "自动"
        case .natural: return "关灯自然光"
        case .warmLamps: return "开灯暖光"
        case .dimFocus: return "暗调护眼"
        case .off: return "原图无光效"
        }
    }
}

/// Physically-separated 3-Axis GPU Compositing Controller:
/// - Axis 1 (skyMode): 4 real 2K exterior skylines (dawn/day/sunset/night) masked strictly to window_glass_mask.png
/// - Axis 2 (weather): GPU particle weather (sunny / cloudy / rainy / thunderstorm + double-pulse lightning / snowy)
/// - Axis 3 (interiorLightingMode): Pre-baked ray-traced interior lightmaps (lights_on_add.png via screenBlendMode,
///   lights_off_mul.png via multiplyBlendMode) + subtle sunbeam / floor bounce, 100% independently composable!
@MainActor
final class CircadianLightingController {
    private(set) var mode: CircadianMode = .auto
    private(set) var weather: WeatherCondition = .sunny
    private(set) var interiorLightingMode: InteriorLightingMode = .auto

    var onModeChanged: ((CircadianMode) -> Void)?
    var onInteriorLightingModeChanged: ((InteriorLightingMode) -> Void)?

    private weak var hostLayer: CALayer?

    // MARK: - Window Sky + Weather Stack (strictly masked to full panoramic window_glass_mask.png)
    private let windowContainerLayer = CALayer()
    private let windowMaskLayer = CALayer()
    private let skyDawnLayer = CALayer()
    private let skyDayLayer = CALayer()
    private let skySunsetLayer = CALayer()
    private let skyNightLayer = CALayer()
    private let exteriorWeatherDimLayer = CALayer()
    private let precipitationEmitter = CAEmitterLayer()
    private let glassDropletEmitter = CAEmitterLayer()
    private let lightningWindowFlashLayer = CALayer()

    // MARK: - Pre-Baked Ray-Traced Interior Lighting Stack (Lights ON / Lights OFF)
    private let lightsOffLayer = CALayer()       // multiplyBlendMode (lights_off_mul.png)
    private let lightsOnLayer = CALayer()        // screenBlendMode   (lights_on_add.png)
    private let sunbeamLayer = CAGradientLayer()
    private let floorBounceLayer = CAGradientLayer()
    private let dimFocusVignetteLayer = CAGradientLayer()
    private let lightningFloorFlashLayer = CAGradientLayer()

    // Character-only ambient grading and directional backlighting.
    private let characterAmbientLayer = CALayer()
    private let characterAmbientMask = CALayer()
    private let characterRimLayer = CALayer()
    private let characterRimMask = CALayer()
    private let characterLightningRimLayer = CALayer()
    private let characterLightningRimMask = CALayer()
    private var hasCharacterLightingAssets = false

    private var timer: Timer?
    private var lightningTimer: Timer?
    private var hasWindowMaskAssets = false
    private var hasRaytracedLightmaps = false

    init() {
        if let saved = UserDefaults.standard.string(forKey: "circadian_mode"),
           let parsed = CircadianMode(rawValue: saved) {
            self.mode = parsed
        }
        if let savedInterior = UserDefaults.standard.string(forKey: "interior_lighting_mode"),
           let parsedInterior = InteriorLightingMode(rawValue: savedInterior) {
            self.interiorLightingMode = parsedInterior
        }
        configureLayers()
    }

    private func configureLayers() {
        characterAmbientLayer.compositingFilter = "multiplyBlendMode"
        characterRimLayer.compositingFilter = "screenBlendMode"
        characterLightningRimLayer.compositingFilter = "screenBlendMode"
        characterLightningRimLayer.backgroundColor = NSColor(calibratedRed: 0.55, green: 0.72, blue: 1.0, alpha: 1.0).cgColor
        characterLightningRimLayer.opacity = 0.0
        for (layer, mask) in [
            (characterAmbientLayer, characterAmbientMask),
            (characterRimLayer, characterRimMask),
            (characterLightningRimLayer, characterLightningRimMask)
        ] {
            mask.contentsGravity = .resizeAspectFill
            layer.mask = mask
            layer.opacity = 0.0
        }

        // Window glass masked container
        windowMaskLayer.contentsGravity = .resizeAspectFill
        windowContainerLayer.mask = windowMaskLayer

        for skyLayer in [skyDawnLayer, skyDayLayer, skySunsetLayer, skyNightLayer] {
            skyLayer.contentsGravity = .resizeAspectFill
            skyLayer.opacity = 0.0
            windowContainerLayer.addSublayer(skyLayer)
        }

        exteriorWeatherDimLayer.backgroundColor = NSColor(calibratedRed: 0.08, green: 0.12, blue: 0.20, alpha: 1.0).cgColor
        exteriorWeatherDimLayer.opacity = 0.0
        windowContainerLayer.addSublayer(exteriorWeatherDimLayer)

        precipitationEmitter.emitterShape = .line
        precipitationEmitter.renderMode = .unordered
        windowContainerLayer.addSublayer(precipitationEmitter)

        glassDropletEmitter.emitterShape = .rectangle
        glassDropletEmitter.renderMode = .unordered
        windowContainerLayer.addSublayer(glassDropletEmitter)

        lightningWindowFlashLayer.backgroundColor = NSColor(calibratedRed: 0.80, green: 0.89, blue: 1.0, alpha: 1.0).cgColor
        lightningWindowFlashLayer.compositingFilter = "screenBlendMode"
        lightningWindowFlashLayer.opacity = 0.0
        windowContainerLayer.addSublayer(lightningWindowFlashLayer)

        // Pre-baked ray-traced interior lightmaps
        lightsOffLayer.contentsGravity = .resizeAspectFill
        lightsOffLayer.compositingFilter = "multiplyBlendMode"
        lightsOffLayer.opacity = 0.0

        lightsOnLayer.contentsGravity = .resizeAspectFill
        lightsOnLayer.compositingFilter = "screenBlendMode"
        lightsOnLayer.opacity = 0.0

        // Subtle atmospheric interior layers
        sunbeamLayer.type = .axial
        sunbeamLayer.compositingFilter = "screenBlendMode"
        sunbeamLayer.opacity = 0.0

        floorBounceLayer.type = .axial
        floorBounceLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        floorBounceLayer.endPoint = CGPoint(x: 0.5, y: 0.42)
        floorBounceLayer.compositingFilter = "screenBlendMode"
        floorBounceLayer.opacity = 0.0

        dimFocusVignetteLayer.type = .radial
        dimFocusVignetteLayer.startPoint = CGPoint(x: 0.50, y: 0.54)
        dimFocusVignetteLayer.endPoint = CGPoint(x: 1.05, y: 1.05)
        dimFocusVignetteLayer.compositingFilter = "multiplyBlendMode"
        dimFocusVignetteLayer.colors = [
            NSColor(calibratedWhite: 1.0, alpha: 1.0).cgColor,
            NSColor(calibratedRed: 0.78, green: 0.82, blue: 0.92, alpha: 1.0).cgColor,
            NSColor(calibratedRed: 0.46, green: 0.52, blue: 0.68, alpha: 1.0).cgColor
        ]
        dimFocusVignetteLayer.locations = [0.0, 0.55, 1.0]
        dimFocusVignetteLayer.opacity = 0.0

        lightningFloorFlashLayer.type = .axial
        lightningFloorFlashLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        lightningFloorFlashLayer.endPoint = CGPoint(x: 0.5, y: 0.40)
        lightningFloorFlashLayer.compositingFilter = "screenBlendMode"
        lightningFloorFlashLayer.colors = [
            NSColor(calibratedRed: 0.62, green: 0.78, blue: 1.0, alpha: 0.34).cgColor,
            NSColor(calibratedRed: 0.55, green: 0.72, blue: 1.0, alpha: 0.0).cgColor
        ]
        lightningFloorFlashLayer.opacity = 0.0
    }

    func attach(to parent: CALayer) {
        self.hostLayer = parent
        let allLayers: [CALayer] = [
            characterAmbientLayer,
            windowContainerLayer,
            lightsOffLayer,
            dimFocusVignetteLayer,
            lightsOnLayer,
            floorBounceLayer,
            sunbeamLayer,
            characterRimLayer,
            characterLightningRimLayer,
            lightningFloorFlashLayer
        ]
        for layer in allLayers {
            if layer.superlayer == nil {
                parent.addSublayer(layer)
            }
        }
        layoutSublayers()
        startUpdating()
    }

    /// Loads window_glass_mask.png, 4 real 2K skies, and pre-baked ray-traced lightmaps from the active pack.
    func configurePack(directory: URL) {
        let maskURL = directory.appendingPathComponent("masks/window_glass_mask.png")
        let skiesDir = directory.appendingPathComponent("skies")
        let lightingDir = directory.appendingPathComponent("lighting")

        if let maskImg = loadCGImage(at: maskURL) {
            windowMaskLayer.contents = maskImg
            hasWindowMaskAssets = true
        } else {
            windowMaskLayer.contents = nil
            hasWindowMaskAssets = false
        }

        skyDawnLayer.contents = loadCGImage(at: skiesDir.appendingPathComponent("sky_dawn.jpg"))
        skyDayLayer.contents = loadCGImage(at: skiesDir.appendingPathComponent("sky_day.jpg"))
        skySunsetLayer.contents = loadCGImage(at: skiesDir.appendingPathComponent("sky_sunset.jpg"))
        skyNightLayer.contents = loadCGImage(at: skiesDir.appendingPathComponent("sky_night.jpg"))

        let onImg = loadCGImage(at: lightingDir.appendingPathComponent("lights_on_add.png"))
        let offImg = loadCGImage(at: lightingDir.appendingPathComponent("lights_off_mul.png"))
        lightsOnLayer.contents = onImg
        lightsOffLayer.contents = offImg
        hasRaytracedLightmaps = (onImg != nil && offImg != nil)

        let characterMask = loadCGImage(at: directory.appendingPathComponent("masks/character_lighting_mask.png"))
        let rimMask = loadCGImage(at: directory.appendingPathComponent("masks/character_rim_mask.png"))
        characterAmbientMask.contents = characterMask
        characterRimMask.contents = rimMask
        characterLightningRimMask.contents = rimMask
        hasCharacterLightingAssets = characterMask != nil
        stopLightningSchedule()
        updateLighting(animated: false)
    }

    private func loadCGImage(at url: URL) -> CGImage? {
        guard let nsImage = NSImage(contentsOf: url) else { return nil }
        var rect = CGRect(origin: .zero, size: nsImage.size)
        return nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    func layoutSublayers() {
        guard let bounds = hostLayer?.bounds else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        windowContainerLayer.frame = bounds
        windowMaskLayer.frame = bounds
        for layer in [skyDawnLayer, skyDayLayer, skySunsetLayer, skyNightLayer, exteriorWeatherDimLayer, lightningWindowFlashLayer] {
            layer.frame = bounds
        }
        precipitationEmitter.frame = bounds
        precipitationEmitter.emitterPosition = CGPoint(x: bounds.midX, y: bounds.maxY + 20)
        precipitationEmitter.emitterSize = CGSize(width: bounds.width * 1.15, height: 1)

        glassDropletEmitter.frame = bounds
        glassDropletEmitter.emitterPosition = CGPoint(x: bounds.midX, y: bounds.midY)
        glassDropletEmitter.emitterSize = bounds.size

        for layer in [lightsOffLayer, lightsOnLayer, dimFocusVignetteLayer, floorBounceLayer, sunbeamLayer, lightningFloorFlashLayer] {
            layer.frame = bounds
        }
        for (layer, mask) in [
            (characterAmbientLayer, characterAmbientMask),
            (characterRimLayer, characterRimMask),
            (characterLightningRimLayer, characterLightningRimMask)
        ] {
            layer.frame = bounds
            mask.frame = layer.bounds
        }
        CATransaction.commit()
    }

    // MARK: - Independent Axis Setters

    func setMode(_ newMode: CircadianMode) {
        mode = newMode
        UserDefaults.standard.set(newMode.rawValue, forKey: "circadian_mode")
        updateLighting(animated: true)
        onModeChanged?(newMode)
    }

    func setWeather(_ newWeather: WeatherCondition) {
        weather = newWeather
        updateWeatherParticles()
        updateLighting(animated: true)
    }

    func setInteriorLightingMode(_ newInterior: InteriorLightingMode) {
        interiorLightingMode = newInterior
        UserDefaults.standard.set(newInterior.rawValue, forKey: "interior_lighting_mode")
        updateLighting(animated: true)
        onInteriorLightingModeChanged?(newInterior)
    }

    func startUpdating() {
        timer?.invalidate()
        updateWeatherParticles()
        updateLighting(animated: false)
        timer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateLighting(animated: true)
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        lightningTimer?.invalidate()
        lightningTimer = nil
    }

    func currentSolarHour() -> Double {
        if let fixed = mode.fixedHour { return fixed }
        let comps = Calendar.current.dateComponents([.hour, .minute], from: Date())
        return Double(comps.hour ?? 12) + Double(comps.minute ?? 0) / 60.0
    }

    func resolvedInteriorMode() -> InteriorLightingMode {
        if interiorLightingMode != .auto {
            return interiorLightingMode
        }
        let h = currentSolarHour()
        let isDarkTime = (h < 6.5 || h >= 17.5)
        let isStormy = (weather == .rainy || weather == .thunderstorm)
        return (isDarkTime || isStormy) ? .warmLamps : .natural
    }

    func currentPhaseDescription() -> String {
        if mode == .off { return "原画窗景" }
        let h = currentSolarHour()
        let timeStr = String(format: "%02d:%02d", Int(h) % 24, Int((h.truncatingRemainder(dividingBy: 1.0)) * 60))
        let phase: String
        switch h {
        case 5.5..<9.0: phase = "清晨"
        case 9.0..<16.5: phase = "白天"
        case 16.5..<19.5: phase = "黄昏"
        default: phase = "深夜"
        }
        return mode == .auto ? "\(phase)(\(timeStr))" : "\(phase)·手动"
    }

    // MARK: - Decoupled 3-Axis Compositing Update

    func updateLighting(animated: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 1.1 : 0.0)

        let hour = currentSolarHour()
        let weights = skyWeights(for: hour)

        // AXIS 1: Exterior Skyline (independent of interior lighting)
        if mode == .off || !hasWindowMaskAssets {
            windowContainerLayer.opacity = 0.0
        } else {
            windowContainerLayer.opacity = 1.0
            skyDawnLayer.opacity = Float(weights.dawn)
            skyDayLayer.opacity = Float(weights.day)
            skySunsetLayer.opacity = Float(weights.sunset)
            skyNightLayer.opacity = Float(weights.night)
        }

        // AXIS 2: Exterior Weather Modulation & Lightning (independent of sky & interior lighting)
        switch weather {
        case .sunny: exteriorWeatherDimLayer.opacity = 0.0
        case .cloudy: exteriorWeatherDimLayer.opacity = 0.22
        case .rainy: exteriorWeatherDimLayer.opacity = 0.34
        case .thunderstorm: exteriorWeatherDimLayer.opacity = 0.46
        case .snowy: exteriorWeatherDimLayer.opacity = 0.14
        }

        if weather == .thunderstorm && mode != .off {
            startLightningSchedule()
        } else {
            stopLightningSchedule()
        }

        // AXIS 3: Pre-Baked Ray-Traced Interior Lighting (completely independent!)
        let effectiveInterior = resolvedInteriorMode()
        switch effectiveInterior {
        case .natural:
            lightsOffLayer.opacity = hasRaytracedLightmaps ? 0.92 : 0.0
            lightsOnLayer.opacity = 0.0
            dimFocusVignetteLayer.opacity = Float(weights.night * 0.25)

        case .warmLamps:
            lightsOffLayer.opacity = 0.0
            lightsOnLayer.opacity = hasRaytracedLightmaps ? 0.95 : 0.0
            dimFocusVignetteLayer.opacity = Float(weights.night * 0.58)

        case .dimFocus:
            lightsOffLayer.opacity = hasRaytracedLightmaps ? 0.55 : 0.0
            lightsOnLayer.opacity = hasRaytracedLightmaps ? 0.65 : 0.0
            dimFocusVignetteLayer.opacity = 0.72

        case .off:
            lightsOffLayer.opacity = 0.0
            lightsOnLayer.opacity = 0.0
            dimFocusVignetteLayer.opacity = 0.0

        case .auto:
            break // resolved above
        }

        // Atmospheric sunbeams & localized floor bounce (disabled when interiorLightingMode == .off)
        if effectiveInterior == .off {
            sunbeamLayer.opacity = 0.0
            floorBounceLayer.opacity = 0.0
        } else {
            let sunVisibility: Float = (weather == .sunny) ? 1.0 : (weather == .cloudy ? 0.25 : 0.0)
            let beamIntensity = Float(weights.day * 0.60 + weights.sunset * 0.80 + weights.dawn * 0.30) * sunVisibility
            if weights.sunset > weights.day {
                sunbeamLayer.colors = [
                    NSColor(calibratedRed: 1.0, green: 0.68, blue: 0.32, alpha: 0.24).cgColor,
                    NSColor(calibratedRed: 1.0, green: 0.58, blue: 0.22, alpha: 0.08).cgColor,
                    NSColor(calibratedRed: 1.0, green: 0.50, blue: 0.20, alpha: 0.0).cgColor
                ]
                sunbeamLayer.startPoint = CGPoint(x: 1.0, y: 0.82)
                sunbeamLayer.endPoint = CGPoint(x: 0.20, y: 0.15)
            } else {
                sunbeamLayer.colors = [
                    NSColor(calibratedRed: 1.0, green: 0.98, blue: 0.90, alpha: 0.20).cgColor,
                    NSColor(calibratedRed: 0.94, green: 0.97, blue: 1.0, alpha: 0.06).cgColor,
                    NSColor(calibratedRed: 0.90, green: 0.95, blue: 1.0, alpha: 0.0).cgColor
                ]
                sunbeamLayer.startPoint = CGPoint(x: 0.95, y: 1.0)
                sunbeamLayer.endPoint = CGPoint(x: 0.25, y: 0.18)
            }
            sunbeamLayer.opacity = (mode == .off) ? 0.0 : beamIntensity

            let floorColor: NSColor
            if weights.sunset > 0.35 {
                floorColor = NSColor(calibratedRed: 1.0, green: 0.58, blue: 0.24, alpha: 0.16)
            } else if weights.dawn > 0.35 {
                floorColor = NSColor(calibratedRed: 0.92, green: 0.78, blue: 0.86, alpha: 0.14)
            } else if weights.day > 0.35 {
                floorColor = NSColor(calibratedRed: 0.76, green: 0.88, blue: 1.0, alpha: 0.14)
            } else {
                floorColor = NSColor(calibratedRed: 0.28, green: 0.42, blue: 0.74, alpha: 0.09)
            }
            floorBounceLayer.colors = [
                floorColor.cgColor,
                floorColor.withAlphaComponent(0.0).cgColor
            ]
            floorBounceLayer.opacity = (mode == .off) ? 0.0 : 1.0
        }

        updateCharacterLighting(weights: weights)

        CATransaction.commit()
    }

    // MARK: - Character Environmental Lighting

    private func updateCharacterLighting(weights: (dawn: Double, day: Double, sunset: Double, night: Double)) {
        let interior = resolvedInteriorMode()
        guard hasCharacterLightingAssets, interior != .off else {
            characterAmbientLayer.opacity = 0
            characterRimLayer.opacity = 0
            characterLightningRimLayer.removeAllAnimations()
            characterLightningRimLayer.opacity = 0
            return
        }

        typealias RGB = (r: Double, g: Double, b: Double)
        func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB {
            (a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t)
        }
        func skyColor(_ dawn: RGB, _ day: RGB, _ sunset: RGB, _ night: RGB) -> RGB {
            (
                dawn.r * weights.dawn + day.r * weights.day + sunset.r * weights.sunset + night.r * weights.night,
                dawn.g * weights.dawn + day.g * weights.day + sunset.g * weights.sunset + night.g * weights.night,
                dawn.b * weights.dawn + day.b * weights.day + sunset.b * weights.sunset + night.b * weights.night
            )
        }

        let cloudiness: Double
        switch weather {
        case .sunny: cloudiness = 0.0
        case .cloudy: cloudiness = 0.45
        case .rainy: cloudiness = 0.75
        case .snowy: cloudiness = 0.35
        case .thunderstorm: cloudiness = 1.0
        }

        let lamps: Double
        switch interior {
        case .warmLamps: lamps = 1.0
        case .dimFocus: lamps = 0.65
        case .natural, .off, .auto: lamps = 0.0
        }

        // Multiplicative attenuation preserves skin texture and dark material highlights.
        let skyExposure = weights.dawn * 0.91 + weights.day + weights.sunset * 0.88 + weights.night * 0.56
        let weatherExposure = 1.0 - 0.12 * cloudiness * (1.0 - 0.5 * weights.night)
        let naturalExposure = skyExposure * weatherExposure
        let lampExposure = min(1.0, naturalExposure + (1.0 - naturalExposure) * 0.48 * lamps + 0.025 * lamps)

        var tint = skyColor(
            (1.00, 0.95, 0.96),
            (1.00, 1.00, 1.00),
            (1.00, 0.88, 0.78),
            (0.76, 0.85, 1.00)
        )
        tint = mix(tint, (0.91, 0.96, 1.00), cloudiness * 0.35)
        tint = mix(tint, (1.00, 0.93, 0.82), lamps * 0.75)

        characterAmbientLayer.backgroundColor = NSColor(
            calibratedRed: CGFloat(lampExposure * tint.r),
            green: CGFloat(lampExposure * tint.g),
            blue: CGFloat(lampExposure * tint.b),
            alpha: 1.0
        ).cgColor
        characterAmbientLayer.opacity = 1.0

        var rim = skyColor(
            (1.00, 0.78, 0.82),
            (0.82, 0.91, 1.00),
            (1.00, 0.57, 0.32),
            (0.38, 0.53, 0.90)
        )
        rim = mix(rim, (0.65, 0.76, 0.96), cloudiness * 0.55)
        characterRimLayer.backgroundColor = NSColor(
            calibratedRed: CGFloat(rim.r),
            green: CGFloat(rim.g),
            blue: CGFloat(rim.b),
            alpha: 1.0
        ).cgColor

        let skyRim = weights.dawn * 0.30 + weights.day * 0.25 + weights.sunset * 0.48 + weights.night * 0.22
        let rimOpacity = skyRim * (1.0 - 0.40 * cloudiness) + 0.08 * lamps
        characterRimLayer.opacity = mode == .off ? 0.0 : Float(min(0.65, rimOpacity))
        if mode == .off {
            characterLightningRimLayer.removeAllAnimations()
            characterLightningRimLayer.opacity = 0.0
        }
    }

    // MARK: - GPU Weather Particle Emitters (clipped inside window_glass_mask.png)

    private func updateWeatherParticles() {
        switch weather {
        case .sunny, .cloudy:
            precipitationEmitter.emitterCells = []
            glassDropletEmitter.emitterCells = []

        case .rainy:
            precipitationEmitter.emitterCells = [makeRainCell(heavy: false)]
            glassDropletEmitter.emitterCells = [makeGlassDropletCell(heavy: false)]

        case .thunderstorm:
            precipitationEmitter.emitterCells = [makeRainCell(heavy: true)]
            glassDropletEmitter.emitterCells = [makeGlassDropletCell(heavy: true)]

        case .snowy:
            precipitationEmitter.emitterCells = [makeSnowCell(far: true), makeSnowCell(far: false)]
            glassDropletEmitter.emitterCells = []
        }
    }

    private func makeRainCell(heavy: Bool) -> CAEmitterCell {
        let cell = CAEmitterCell()
        cell.contents = makeStreakImage(width: heavy ? 3 : 2, height: heavy ? 44 : 30)
        cell.birthRate = heavy ? 240 : 120
        cell.lifetime = 1.6
        cell.velocity = heavy ? 1150 : 820
        cell.velocityRange = 220
        cell.emissionLongitude = -.pi / 2.0 - (heavy ? 0.22 : 0.14)
        cell.scale = 0.85
        cell.scaleRange = 0.35
        cell.alphaRange = 0.35
        cell.color = NSColor(calibratedRed: 0.78, green: 0.87, blue: 1.0, alpha: heavy ? 0.65 : 0.48).cgColor
        return cell
    }

    private func makeGlassDropletCell(heavy: Bool) -> CAEmitterCell {
        let cell = CAEmitterCell()
        cell.contents = makeSoftDotImage(diameter: 10)
        cell.birthRate = heavy ? 36 : 18
        cell.lifetime = 4.2
        cell.lifetimeRange = 1.5
        cell.velocity = heavy ? 42 : 24
        cell.velocityRange = 18
        cell.emissionLongitude = -.pi / 2.0
        cell.scale = 0.55
        cell.scaleRange = 0.35
        cell.alphaSpeed = -0.18
        cell.color = NSColor(calibratedRed: 0.86, green: 0.93, blue: 1.0, alpha: heavy ? 0.55 : 0.42).cgColor
        return cell
    }

    private func makeSnowCell(far: Bool) -> CAEmitterCell {
        let cell = CAEmitterCell()
        cell.contents = makeSoftDotImage(diameter: far ? 8 : 16)
        cell.birthRate = far ? 85 : 28
        cell.lifetime = far ? 11.0 : 8.5
        cell.velocity = far ? 95 : 155
        cell.velocityRange = 35
        cell.emissionLongitude = -.pi / 2.0 - 0.12
        cell.emissionRange = 0.35
        cell.xAcceleration = far ? -8 : -16
        cell.scale = far ? 0.55 : 0.85
        cell.scaleRange = 0.3
        cell.color = NSColor(calibratedRed: 0.96, green: 0.98, blue: 1.0, alpha: far ? 0.78 : 0.58).cgColor
        return cell
    }

    private func makeStreakImage(width: Int, height: Int) -> CGImage? {
        let size = NSSize(width: width, height: height)
        let img = NSImage(size: size)
        img.lockFocus()
        let grad = NSGradient(colors: [
            NSColor(calibratedWhite: 1.0, alpha: 0.0),
            NSColor(calibratedWhite: 1.0, alpha: 0.85),
            NSColor(calibratedWhite: 1.0, alpha: 0.15)
        ])
        grad?.draw(in: NSRect(origin: .zero, size: size), angle: 90)
        img.unlockFocus()
        var rect = CGRect(origin: .zero, size: size)
        return img.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    private func makeSoftDotImage(diameter: Int) -> CGImage? {
        let size = NSSize(width: diameter, height: diameter)
        let img = NSImage(size: size)
        img.lockFocus()
        let grad = NSGradient(colors: [
            NSColor(calibratedWhite: 1.0, alpha: 0.95),
            NSColor(calibratedWhite: 1.0, alpha: 0.0)
        ])
        grad?.draw(in: NSRect(origin: .zero, size: size), relativeCenterPosition: .zero)
        img.unlockFocus()
        var rect = CGRect(origin: .zero, size: size)
        return img.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    // MARK: - Thunderstorm Double-Pulse Distant Lightning Flash

    private func startLightningSchedule() {
        guard lightningTimer == nil else { return }
        scheduleNextLightningFlash()
    }

    private func stopLightningSchedule() {
        characterLightningRimLayer.removeAllAnimations()
        characterLightningRimLayer.opacity = 0.0
        lightningTimer?.invalidate()
        lightningTimer = nil
        lightningWindowFlashLayer.removeAllAnimations()
        lightningFloorFlashLayer.removeAllAnimations()
        lightningWindowFlashLayer.opacity = 0.0
        lightningFloorFlashLayer.opacity = 0.0
    }

    private func scheduleNextLightningFlash() {
        lightningTimer?.invalidate()
        let interval = Double.random(in: 5.5...13.0)
        lightningTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.weather == .thunderstorm, self.mode != .off else { return }
                self.triggerDoublePulseLightning()
                self.scheduleNextLightningFlash()
            }
        }
    }

    private func triggerDoublePulseLightning() {
        let winAnim = CAKeyframeAnimation(keyPath: "opacity")
        winAnim.values = [0.0, 0.72, 0.12, 0.55, 0.0]
        winAnim.keyTimes = [0.0, 0.10, 0.24, 0.42, 1.0]
        winAnim.duration = 0.55
        winAnim.isRemovedOnCompletion = true
        lightningWindowFlashLayer.add(winAnim, forKey: "lightningDoublePulse")

        let floorAnim = CAKeyframeAnimation(keyPath: "opacity")
        floorAnim.values = [0.0, 0.85, 0.15, 0.60, 0.0]
        floorAnim.keyTimes = [0.0, 0.10, 0.24, 0.42, 1.0]
        floorAnim.duration = 0.55
        floorAnim.isRemovedOnCompletion = true
        lightningFloorFlashLayer.add(floorAnim, forKey: "lightningFloorPulse")

        if hasCharacterLightingAssets, resolvedInteriorMode() != .off,
           characterLightningRimMask.contents != nil {
            let rimAnim = CAKeyframeAnimation(keyPath: "opacity")
            rimAnim.values = [0.0, 0.32, 0.05, 0.24, 0.0]
            rimAnim.keyTimes = [0.0, 0.10, 0.24, 0.42, 1.0]
            rimAnim.duration = 0.55
            rimAnim.isRemovedOnCompletion = true
            characterLightningRimLayer.add(rimAnim, forKey: "characterLightningRim")
        }
    }

    // MARK: - Smooth 24h Sky Crossfade Weights

    private func skyWeights(for hour: Double) -> (dawn: Double, day: Double, sunset: Double, night: Double) {
        let h = ((hour.truncatingRemainder(dividingBy: 24.0)) + 24.0).truncatingRemainder(dividingBy: 24.0)
        switch h {
        case 5.0..<8.0:
            let t = (h - 5.0) / 3.0
            return (dawn: t, day: 0, sunset: 0, night: 1.0 - t)
        case 8.0..<10.5:
            let t = (h - 8.0) / 2.5
            return (dawn: 1.0 - t, day: t, sunset: 0, night: 0)
        case 10.5..<16.0:
            return (dawn: 0, day: 1.0, sunset: 0, night: 0)
        case 16.0..<18.5:
            let t = (h - 16.0) / 2.5
            return (dawn: 0, day: 1.0 - t, sunset: t, night: 0)
        case 18.5..<20.5:
            let t = (h - 18.5) / 2.0
            return (dawn: 0, day: 0, sunset: 1.0 - t, night: t)
        default:
            return (dawn: 0, day: 0, sunset: 0, night: 1.0)
        }
    }
}
