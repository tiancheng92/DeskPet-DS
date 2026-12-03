import Foundation
import CoreLocation

struct WeatherSnapshot: Codable, Equatable, Sendable {
    let kind: WeatherKind
    let temperatureC: Double
    let updatedAt: Date

    var summary: String {
        String(format: "%@ · %.0f°C", kind.title, temperatureC.rounded())
    }
}

@MainActor
final class WeatherWatch: NSObject, @preconcurrency CLLocationManagerDelegate {
    private let session: URLSession
    private let manager = CLLocationManager()
    private var fetching = false
    private var failures = 0
    private var retryAt = Date.distantPast
    private(set) var current: WeatherSnapshot?
    var onUpdate: ((WeatherSnapshot) -> Void)?

    init(session: URLSession = URLSession(configuration: .ephemeral)) {
        self.session = session
        super.init()
        manager.delegate = self
    }

    nonisolated static func classify(weatherCode: Int, temperatureC: Double, windKmh: Double) -> WeatherKind {
        // WMO Weather interpretation codes (Open-Meteo)
        if [71, 73, 75, 77, 85, 86].contains(weatherCode) { return .snow }
        if [51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 80, 81, 82, 95, 96, 99].contains(weatherCode) { return .rain }
        if temperatureC >= 30 { return .hot }
        if windKmh >= 24 { return .windy }
        return .clear
    }

    /// Delay before the next automatic attempt after `failures` consecutive failures: 30 s doubling up to 30 min.
    nonisolated static func retryDelay(afterFailures failures: Int) -> TimeInterval {
        guard failures > 0 else { return 0 }
        return min(1800, 30 * pow(2, Double(min(failures - 1, 16))))
    }

    func refreshIfNeeded(enabled: Bool, force: Bool = false, now: Date = Date()) {
        guard enabled, !fetching else { return }
        if !force {
            if let current, now.timeIntervalSince(current.updatedAt) < 3600 { return }
            if now < retryAt { return }
        }
        let status = manager.authorizationStatus
        guard status == .authorizedAlways else { return }
        fetching = true
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        manager.requestLocation()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard fetching, let fix = locations.last else { finish(success: false); return }
        let lat = fix.coordinate.latitude
        let lon = fix.coordinate.longitude
        let session = self.session
        Task { @MainActor [weak self] in
            guard let snapshot = try? await Self.fetch(latitude: lat, longitude: lon, session: session) else {
                self?.finish(success: false)
                return
            }
            self?.current = snapshot
            self?.finish(success: true)
            self?.onUpdate?(snapshot)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        finish(success: false)
    }

    private func finish(success: Bool) {
        fetching = false
        failures = success ? 0 : failures + 1
        retryAt = Date().addingTimeInterval(Self.retryDelay(afterFailures: failures))
    }

    nonisolated static func fetch(latitude: Double, longitude: Double, session: URLSession) async throws -> WeatherSnapshot {
        struct Response: Decodable {
            struct Current: Decodable {
                let temperature_2m: Double
                let weather_code: Int
                let wind_speed_10m: Double
            }
            let current: Current
        }
        let urlString = String(format: "https://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f&current=temperature_2m,weather_code,wind_speed_10m",
                               locale: Locale(identifier: "en_US_POSIX"), latitude, longitude)
        guard let url = URL(string: urlString) else { throw ExtensionError("无效的天气查询地址。") }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpShouldHandleCookies = false
        let (data, response) = try await session.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ExtensionError("天气服务暂不可用。") }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        let kind = classify(weatherCode: decoded.current.weather_code,
                            temperatureC: decoded.current.temperature_2m,
                            windKmh: decoded.current.wind_speed_10m)
        return WeatherSnapshot(kind: kind, temperatureC: decoded.current.temperature_2m, updatedAt: Date())
    }
}
