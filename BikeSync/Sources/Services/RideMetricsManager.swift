import Foundation
import CoreLocation
import Combine

public final class RideMetricsManager: ObservableObject {
    @Published public private(set) var isRideActive: Bool = false
    @Published public private(set) var isPaused: Bool = false
    @Published public private(set) var isAutoPaused: Bool = false
    
    // Core Ride Metrics
    @Published public private(set) var elapsedSeconds: Int = 0
    @Published public private(set) var movingSeconds: Int = 0
    @Published public private(set) var totalDistanceMiles: Double = 0.0
    @Published public private(set) var currentSpeedMph: Double = 0.0
    @Published public private(set) var maxSpeedMph: Double = 0.0
    @Published public private(set) var averageSpeedMph: Double = 0.0
    @Published public private(set) var elevationGainFeet: Double = 0.0
    @Published public private(set) var activeCalories: Double = 0.0
    
    private var timer: Timer?
    private var lastLocation: CLLocation?
    private var consecutiveSlowSeconds: Int = 0
    
    private let autoPauseThresholdMph: Double = 1.8
    
    public init() {}
    
    public func startRide() {
        isRideActive = true
        isPaused = false
        isAutoPaused = false
        elapsedSeconds = 0
        movingSeconds = 0
        totalDistanceMiles = 0.0
        maxSpeedMph = 0.0
        averageSpeedMph = 0.0
        elevationGainFeet = 0.0
        activeCalories = 0.0
        lastLocation = nil
        
        startTimer()
    }
    
    public func pauseRide() {
        isPaused = true
    }
    
    public func resumeRide() {
        isPaused = false
    }
    
    public func stopRide() {
        isRideActive = false
        isPaused = false
        isAutoPaused = false
        timer?.invalidate()
        timer = nil
    }
    
    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }
    
    private func tick() {
        guard isRideActive, !isPaused else { return }
        elapsedSeconds += 1
        
        if !isAutoPaused {
            movingSeconds += 1
            if movingSeconds > 0 {
                averageSpeedMph = (totalDistanceMiles / Double(movingSeconds)) * 3600.0
            }
            // Rough cycling calorie estimate: ~35-40 kcal per mile depending on speed
            activeCalories = totalDistanceMiles * 38.0
        }
    }
    
    /// Feeds new GPS location from LocationManager
    public func processLocationUpdate(_ location: CLLocation) {
        guard isRideActive, !isPaused else { return }
        
        let speedMps = max(0, location.speed)
        let speedMph = speedMps * 2.23694
        self.currentSpeedMph = speedMph
        
        if speedMph > maxSpeedMph {
            maxSpeedMph = speedMph
        }
        
        // Auto-pause detection
        if speedMph < autoPauseThresholdMph {
            consecutiveSlowSeconds += 1
            if consecutiveSlowSeconds >= 4 && !isAutoPaused {
                isAutoPaused = true
            }
        } else {
            consecutiveSlowSeconds = 0
            if isAutoPaused {
                isAutoPaused = false
            }
        }
        
        // Distance and Elevation calculation
        if let last = lastLocation {
            let distanceMeters = location.distance(from: last)
            // Filter GPS jitter (< 1.5m)
            if distanceMeters > 1.5 && distanceMeters < 100 {
                let distanceMiles = distanceMeters * 0.000621371
                totalDistanceMiles += distanceMiles
                
                let altDiff = location.altitude - last.altitude
                if altDiff > 0.5 {
                    elevationGainFeet += (altDiff * 3.28084)
                }
            }
        }
        lastLocation = location
    }
    
    // Formatted helper strings
    public var formattedElapsedTime: String {
        formatSeconds(elapsedSeconds)
    }
    
    public var formattedMovingTime: String {
        formatSeconds(movingSeconds)
    }
    
    private func formatSeconds(_ seconds: Int) -> String {
        let hrs = seconds / 3600
        let mins = (seconds % 3600) / 60
        let secs = seconds % 60
        if hrs > 0 {
            return String(format: "%d:%02d:%02d", hrs, mins, secs)
        } else {
            return String(format: "%02d:%02d", mins, secs)
        }
    }
}
