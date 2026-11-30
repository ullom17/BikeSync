import Foundation
import CoreLocation
import OSLog

private let logger = Logger(subsystem: "com.bikesync.app", category: "WeatherAndDaylightManager")

/// Computes 100% offline astronomical sunset countdowns from GPS coordinates and fetches live temperature & headwind/tailwind telemetry
public final class WeatherAndDaylightManager: ObservableObject {
    @Published public private(set) var sunsetTimeFormatted: String = "--:--"
    @Published public private(set) var sunsetCountdownText: String = "Sunset --"
    @Published public private(set) var minutesUntilSunset: Int?
    
    @Published public private(set) var temperatureFahrenheit: Int?
    @Published public private(set) var weatherSymbolName: String = "sun.max.fill"
    @Published public private(set) var windSpeedMph: Double?
    @Published public private(set) var windFromDegrees: Double?
    @Published public private(set) var relativeWindSummary: String = "Wind --"
    
    private var lastWeatherFetchCoord: CLLocationCoordinate2D?
    private var lastWeatherFetchTime: TimeInterval = 0
    private var lastSolarCalcTime: TimeInterval = 0
    private var currentSunsetDate: Date?
    private var refreshTimer: Timer?
    private var latestCoordinate = CLLocationCoordinate2D(latitude: 39.7392, longitude: -104.9903)
    private var latestHeadingDegrees: Double = 0.0
    
    public init() {
        updateAstronomicalSunset(for: latestCoordinate)
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.updateAstronomicalSunset(for: self.latestCoordinate)
        }
    }
    
    public func updateLocationAndHeading(coordinate: CLLocationCoordinate2D, headingDegrees: Double) {
        self.latestCoordinate = coordinate
        self.latestHeadingDegrees = headingDegrees
        
        let now = Date().timeIntervalSince1970
        if (now - lastSolarCalcTime) >= 20.0 {
            lastSolarCalcTime = now
            updateAstronomicalSunset(for: coordinate)
        }
        
        updateRelativeWindLabel(riderHeading: headingDegrees)
        
        // Fetch live weather at most once every 10 minutes or if moved > 4 km
        let movedFar: Bool = {
            guard let prev = lastWeatherFetchCoord else { return true }
            let l1 = CLLocation(latitude: prev.latitude, longitude: prev.longitude)
            let l2 = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            return l1.distance(from: l2) > 4000
        }()
        
        if movedFar || (now - lastWeatherFetchTime) > 600 {
            lastWeatherFetchTime = now
            lastWeatherFetchCoord = coordinate
            fetchLiveWeather(for: coordinate)
        }
    }
    
    // MARK: - 100% Offline Astronomical Sunset Calculation (NOAA Solar Equations)
    public func updateAstronomicalSunset(for coord: CLLocationCoordinate2D, date: Date = Date()) {
        guard let sunset = Self.calculateSunsetDate(latitude: coord.latitude, longitude: coord.longitude, on: date) else {
            return
        }
        self.currentSunsetDate = sunset
        
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        let formattedTime = formatter.string(from: sunset)
        
        let diffSeconds = sunset.timeIntervalSince(date)
        let diffMinutes = Int(round(diffSeconds / 60.0))
        
        let countdownStr: String
        if diffMinutes > 0 {
            let hrs = diffMinutes / 60
            let mins = diffMinutes % 60
            if hrs > 0 {
                countdownStr = "\(hrs)h \(mins)m to \(formattedTime)"
            } else {
                countdownStr = "\(mins)m to Sunset (\(formattedTime))"
            }
        } else if diffMinutes >= -45 {
            countdownStr = "Dusk • Set \(abs(diffMinutes))m ago"
        } else {
            countdownStr = "Night • Set \(formattedTime)"
        }
        
        DispatchQueue.main.async {
            self.sunsetTimeFormatted = formattedTime
            self.sunsetCountdownText = countdownStr
            self.minutesUntilSunset = diffMinutes
        }
    }
    
    private static func calculateSunsetDate(latitude: Double, longitude: Double, on date: Date) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let dayOfYear = Double(calendar.ordinality(of: .day, in: .year, for: date) ?? 180)
        
        // Fractional year gamma in radians
        let gamma = (2.0 * .pi / 365.0) * (dayOfYear - 1.0 + 0.5)
        
        // Equation of time (in minutes)
        let eqTime = 229.18 * (0.000075
            + 0.001868 * cos(gamma)
            - 0.032077 * sin(gamma)
            - 0.014615 * cos(2.0 * gamma)
            - 0.040849 * sin(2.0 * gamma))
        
        // Solar declination angle (in radians)
        let decl = 0.006918
            - 0.399912 * cos(gamma)
            + 0.070257 * sin(gamma)
            - 0.006758 * cos(2.0 * gamma)
            + 0.000907 * sin(2.0 * gamma)
            - 0.002697 * cos(3.0 * gamma)
            + 0.00148 * sin(3.0 * gamma)
        
        let latRad = latitude * .pi / 180.0
        let zenithRad = 90.833 * .pi / 180.0
        
        let cosHourAngle = (cos(zenithRad) / (cos(latRad) * cos(decl))) - (tan(latRad) * tan(decl))
        let clampedCos = max(-0.999, min(0.999, cosHourAngle))
        let hourAngleDeg = acos(clampedCos) * 180.0 / .pi
        
        // UTC sunset minutes from midnight
        let utcSunsetMinutes = 720.0 - 4.0 * (longitude - hourAngleDeg) - eqTime
        let tzOffsetMinutes = Double(TimeZone.current.secondsFromGMT(for: date)) / 60.0
        var localSunsetMinutes = utcSunsetMinutes + tzOffsetMinutes
        while localSunsetMinutes < 0 { localSunsetMinutes += 1440.0 }
        while localSunsetMinutes >= 1440.0 { localSunsetMinutes -= 1440.0 }
        
        let startOfDay = calendar.startOfDay(for: date)
        return startOfDay.addingTimeInterval(localSunsetMinutes * 60.0)
    }
    
    // MARK: - Live Weather & Relative Headwind / Tailwind Calculation
    private func updateRelativeWindLabel(riderHeading: Double) {
        guard let speed = windSpeedMph, let windFrom = windFromDegrees else { return }
        let roundedSpeed = Int(round(speed))
        if roundedSpeed <= 1 {
            DispatchQueue.main.async {
                self.relativeWindSummary = "Calm (\(roundedSpeed) mph)"
            }
            return
        }
        
        // Meteorological windFrom is the compass direction the wind blows FROM.
        // If rider heading == windFrom (within ±50°), rider is riding directly into a Headwind.
        var angleDiff = abs(riderHeading - windFrom).truncatingRemainder(dividingBy: 360.0)
        if angleDiff > 180.0 { angleDiff = 360.0 - angleDiff }
        
        let windType: String
        if angleDiff <= 50.0 {
            windType = "Headwind"
        } else if angleDiff >= 130.0 {
            windType = "Tailwind"
        } else {
            windType = "Crosswind"
        }
        
        let summary = "\(roundedSpeed) mph \(windType)"
        DispatchQueue.main.async {
            if self.relativeWindSummary != summary {
                self.relativeWindSummary = summary
            }
        }
    }
    
    private func fetchLiveWeather(for coord: CLLocationCoordinate2D) {
        let urlStr = String(
            format: "https://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f&current=temperature_2m,weather_code,wind_speed_10m,wind_direction_10m&temperature_unit=fahrenheit&wind_speed_unit=mph",
            coord.latitude,
            coord.longitude
        )
        guard let url = URL(string: urlStr) else { return }
        
        URLSession.shared.dataTask(with: url) { [weak self] data, _, error in
            guard let self = self, let data = data, error == nil else { return }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let current = json["current"] as? [String: Any] else { return }
            
            let temp = current["temperature_2m"] as? Double
            let windSpd = current["wind_speed_10m"] as? Double
            let windDir = current["wind_direction_10m"] as? Double
            let code = current["weather_code"] as? Int ?? 0
            
            DispatchQueue.main.async {
                if let t = temp {
                    self.temperatureFahrenheit = Int(round(t))
                }
                if let ws = windSpd {
                    self.windSpeedMph = ws
                }
                if let wd = windDir {
                    self.windFromDegrees = wd
                }
                self.weatherSymbolName = Self.sfSymbolForWeatherCode(code)
                self.updateRelativeWindLabel(riderHeading: self.latestHeadingDegrees)
            }
        }.resume()
    }
    
    private static func sfSymbolForWeatherCode(_ code: Int) -> String {
        switch code {
        case 0: return "sun.max.fill"
        case 1, 2: return "cloud.sun.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51...67, 80...82: return "cloud.rain.fill"
        case 71...77, 85, 86: return "cloud.snow.fill"
        case 95...99: return "cloud.bolt.rain.fill"
        default: return "cloud.sun.fill"
        }
    }
}
