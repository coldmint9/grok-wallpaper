import Foundation

/// Physically modeled exterior weather conditions rendered inside the window glass mask.
enum WeatherCondition: String, CaseIterable, Codable {
    case sunny
    case cloudy
    case rainy
    case thunderstorm
    case snowy

    var title: String {
        switch self {
        case .sunny: return "晴天 ☀️"
        case .cloudy: return "多云 ☁️"
        case .rainy: return "下雨 🌧️"
        case .thunderstorm: return "雷阵雨 ⛈️"
        case .snowy: return "下雪 ❄️"
        }
    }

    var shortLabel: String {
        switch self {
        case .sunny: return "晴 ☀️"
        case .cloudy: return "阴 ☁️"
        case .rainy: return "雨 🌧️"
        case .thunderstorm: return "雷阵雨 ⛈️"
        case .snowy: return "雪 ❄️"
        }
    }

    /// Maps Open-Meteo WMO weather interpretation codes to local wallpaper weather states.
    static func fromWMOCode(_ code: Int) -> WeatherCondition {
        switch code {
        case 95, 96, 99:
            return .thunderstorm
        case 71, 73, 75, 77, 85, 86:
            return .snowy
        case 51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 80, 81, 82:
            return .rainy
        case 2, 3, 45, 48:
            return .cloudy
        default:
            return .sunny
        }
    }
}

enum WeatherMode: Equatable {
    case auto
    case manual(WeatherCondition)

    var storageValue: String {
        switch self {
        case .auto: return "auto"
        case .manual(let cond): return cond.rawValue
        }
    }

    static func fromStorage(_ raw: String?) -> WeatherMode {
        guard let raw = raw, raw != "auto" else { return .auto }
        if let cond = WeatherCondition(rawValue: raw) {
            return .manual(cond)
        }
        return .auto
    }
}

/// Zero-key real-time local weather service powered by Open-Meteo + coarse IP geolocation.
/// Polls every 30 minutes on a background URLSession with graceful offline fallback.
@MainActor
final class WeatherService {
    private(set) var mode: WeatherMode
    private(set) var liveCondition: WeatherCondition = .sunny
    private(set) var liveLocationName: String?
    private(set) var lastUpdated: Date?

    var onWeatherUpdated: ((WeatherCondition) -> Void)?

    private var refreshTask: Task<Void, Never>?
    private var pollTimer: Timer?
    private let session: URLSession
    private var cachedLatLon: (lat: Double, lon: Double, city: String?)?

    var effectiveCondition: WeatherCondition {
        switch mode {
        case .auto: return liveCondition
        case .manual(let cond): return cond
        }
    }

    init() {
        self.mode = WeatherMode.fromStorage(UserDefaults.standard.string(forKey: "weather_mode"))
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        self.session = URLSession(configuration: config)

        if let savedLat = UserDefaults.standard.object(forKey: "weather_lat") as? Double,
           let savedLon = UserDefaults.standard.object(forKey: "weather_lon") as? Double {
            let savedCity = UserDefaults.standard.string(forKey: "weather_city")
            self.cachedLatLon = (savedLat, savedLon, savedCity)
            self.liveLocationName = savedCity
        }
    }

    func start() {
        stop()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshNow()
            }
        }
        refreshNow()
    }

    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
        pollTimer?.invalidate()
        pollTimer = nil
    }

    func setMode(_ newMode: WeatherMode) {
        mode = newMode
        UserDefaults.standard.set(newMode.storageValue, forKey: "weather_mode")
        onWeatherUpdated?(effectiveCondition)
        if case .auto = newMode {
            refreshNow()
        }
    }

    func refreshNow() {
        guard pollTimer != nil else { return }
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            await self?.fetchLiveWeather()
        }
    }

    func statusDescription() -> String {
        switch mode {
        case .auto:
            let location = liveLocationName.map { " (\($0))" } ?? ""
            return "自动\(location) · \(liveCondition.shortLabel)"
        case .manual(let cond):
            return "手动 · \(cond.shortLabel)"
        }
    }

    // MARK: - Networking

    private func fetchLiveWeather() async {
        do {
            let coords: (lat: Double, lon: Double, city: String?)
            if let cached = cachedLatLon {
                coords = cached
            } else if let resolved = await resolveCoarseLocation() {
                cachedLatLon = resolved
                liveLocationName = resolved.city
                UserDefaults.standard.set(resolved.lat, forKey: "weather_lat")
                UserDefaults.standard.set(resolved.lon, forKey: "weather_lon")
                if let c = resolved.city {
                    UserDefaults.standard.set(c, forKey: "weather_city")
                }
                coords = resolved
            } else {
                // Graceful fallback if offline or blocked
                return
            }

            guard let url = URL(
                string: "https://api.open-meteo.com/v1/forecast?latitude=\(coords.lat)&longitude=\(coords.lon)&current=weather_code,is_day"
            ) else { return }

            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return }

            if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let current = json["current"] as? [String: Any],
               let code = current["weather_code"] as? Int {
                let parsed = WeatherCondition.fromWMOCode(code)
                self.liveCondition = parsed
                self.lastUpdated = Date()
                self.onWeatherUpdated?(self.effectiveCondition)
            }
        } catch {
            NSLog("[WeatherService] Offline or fetch error (keeping last condition): %@", error.localizedDescription)
        }
    }

    private func resolveCoarseLocation() async -> (lat: Double, lon: Double, city: String?)? {
        guard let url = URL(string: "https://get.geojs.io/v1/ip/geo.json") else { return nil }
        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let latStr = json["latitude"] as? String,
               let lonStr = json["longitude"] as? String,
               let lat = Double(latStr),
               let lon = Double(lonStr) {
                let city = json["city"] as? String
                return (lat, lon, city)
            }
        } catch {
            NSLog("[WeatherService] Coarse IP geolocation skipped: %@", error.localizedDescription)
        }
        return nil
    }
}
