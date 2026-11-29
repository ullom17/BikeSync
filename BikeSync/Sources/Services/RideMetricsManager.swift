import Foundation
import CoreLocation
import UIKit

public struct CompletedRideSummary: Identifiable {
    public let id = UUID()
    public let date: Date
    public let distanceMiles: Double
    public let movingTimeFormatted: String
    public let elapsedTimeFormatted: String
    public let averageSpeedMph: Double
    public let maxSpeedMph: Double
    public let elevationGainFeet: Double
    public let caloriesBurned: Double
}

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
    @Published public var lastRideSummary: CompletedRideSummary?
    
    private var timer: Timer?
    private var lastLocation: CLLocation?
    private var consecutiveSlowSeconds: Int = 0
    private let haptic = UINotificationFeedbackGenerator()
    
    private let autoPauseThresholdMph: Double = 1.5
    
    public init() {}
    
    public func startRide() {
        haptic.notificationOccurred(.success)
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
        consecutiveSlowSeconds = 0
        
        startTimer()
    }
    
    public func togglePause() {
        guard isRideActive else { return }
        haptic.notificationOccurred(.warning)
        isPaused.toggle()
    }
    
    public func stopRide() {
        guard isRideActive else { return }
        haptic.notificationOccurred(.success)
        
        let summary = CompletedRideSummary(
            date: Date(),
            distanceMiles: totalDistanceMiles,
            movingTimeFormatted: formattedMovingTime,
            elapsedTimeFormatted: formattedElapsedTime,
            averageSpeedMph: averageSpeedMph,
            maxSpeedMph: maxSpeedMph,
            elevationGainFeet: elevationGainFeet,
            caloriesBurned: activeCalories
        )
        
        isRideActive = false
        isPaused = false
        isAutoPaused = false
        timer?.invalidate()
        timer = nil
        self.lastRideSummary = summary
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
            if movingSeconds > 0 && totalDistanceMiles > 0 {
                averageSpeedMph = (totalDistanceMiles / Double(movingSeconds)) * 3600.0
            }
            // Cycling calorie burn estimate (~38 kcal/mile + baseline active effort)
            activeCalories = (totalDistanceMiles * 38.0) + (Double(movingSeconds) * 0.08)
        }
    }
    
    public func processLocationUpdate(_ location: CLLocation) {
        let speedMps = max(0, location.speed)
        let speedMph = speedMps * 2.23694
        self.currentSpeedMph = speedMph
        
        guard isRideActive, !isPaused else { return }
        
        if speedMph > maxSpeedMph {
            maxSpeedMph = speedMph
        }
        
        // Auto-pause only after rider has started moving at least once
        if totalDistanceMiles > 0.01 && speedMph < autoPauseThresholdMph {
            consecutiveSlowSeconds += 1
            if consecutiveSlowSeconds >= 5 && !isAutoPaused {
                isAutoPaused = true
            }
        } else {
            consecutiveSlowSeconds = 0
            if isAutoPaused {
                isAutoPaused = false
            }
        }
        
        if let last = lastLocation {
            let distanceMeters = location.distance(from: last)
            if distanceMeters > 1.5 && distanceMeters < 150 {
                let distanceMiles = distanceMeters * 0.000621371
                totalDistanceMiles += distanceMiles
                
                let altDiff = location.altitude - last.altitude
                if altDiff > 0.5 && altDiff < 30 {
                    elevationGainFeet += (altDiff * 3.28084)
                }
            }
        }
        lastLocation = location
    }
    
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
