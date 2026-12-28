import Foundation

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

/// Axis 3: Independent Interior Lighting Mode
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

@MainActor
final class CircadianLightingController {
    private(set) var mode: CircadianMode = .auto
    private(set) var weather: WeatherCondition = .sunny
    private(set) var interiorLightingMode: InteriorLightingMode = .auto

    var onModeChanged: ((CircadianMode) -> Void)?
    var onInteriorLightingModeChanged: ((InteriorLightingMode) -> Void)?

    private var timer: Timer?
    private(set) var renderer: OfficeLighting?

    init() {
        if let saved = UserDefaults.standard.string(forKey: "circadian_mode"),
           let parsed = CircadianMode(rawValue: saved) {
            self.mode = parsed
        }
        if let savedInterior = UserDefaults.standard.string(forKey: "interior_lighting_mode"),
           let parsedInterior = InteriorLightingMode(rawValue: savedInterior) {
            self.interiorLightingMode = parsedInterior
        }
    }

    func configurePack(renderer: OfficeLighting?) {
        self.renderer = renderer
        updateLighting()
    }

    // MARK: - Independent Axis Setters

    func setMode(_ newMode: CircadianMode) {
        mode = newMode
        UserDefaults.standard.set(newMode.rawValue, forKey: "circadian_mode")
        updateLighting()
        onModeChanged?(newMode)
    }

    func setWeather(_ newWeather: WeatherCondition) {
        weather = newWeather
        updateLighting()
    }

    func setInteriorLightingMode(_ newInterior: InteriorLightingMode) {
        interiorLightingMode = newInterior
        UserDefaults.standard.set(newInterior.rawValue, forKey: "interior_lighting_mode")
        updateLighting()
        onInteriorLightingModeChanged?(newInterior)
    }

    func startUpdating() {
        timer?.invalidate()
        updateLighting()
        timer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateLighting()
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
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

    private func updateLighting() {
        if let renderer { applyScene(to: renderer) }
    }

    func applyScene(to renderer: OfficeLighting) {
        let w = skyWeights(for: currentSolarHour())
        renderer.setScene(mode: mode, weights: [w.dawn,w.day,w.sunset,w.night],
                           weather: weather, interior: resolvedInteriorMode())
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
