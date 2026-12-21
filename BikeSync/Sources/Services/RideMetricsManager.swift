import Foundation
import CoreLocation
import UIKit

/// Single recorded GPS breadcrumb point for interactive Post-Ride Route Replay Map & Elevation Profile
public struct RecordedTrackPoint: Codable, Equatable, Identifiable {
    public var id: Double { timestamp }
    public let latitude: Double
    public let longitude: Double
    public let altitudeFeet: Double
    public let speedMph: Double
    public let timestamp: TimeInterval
    
    public init(latitude: Double, longitude: Double, altitudeFeet: Double, speedMph: Double, timestamp: TimeInterval = Date().timeIntervalSince1970) {
        self.latitude = latitude
        self.longitude = longitude
        self.altitudeFeet = altitudeFeet
        self.speedMph = speedMph
        self.timestamp = timestamp
    }
    
    public var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

/// Mile Split or Manual Lap entry stored inside each ride
public struct RideLapSplit: Codable, Equatable, Identifiable {
    public let id: UUID
    public let lapNumber: Int
    public let isAutoMileSplit: Bool
    public let distanceMiles: Double
    public let durationSeconds: Int
    public let averageSpeedMph: Double
    public let elevationGainFeet: Double
    
    public init(
        id: UUID = UUID(),
        lapNumber: Int,
        isAutoMileSplit: Bool,
        distanceMiles: Double,
        durationSeconds: Int,
        averageSpeedMph: Double,
        elevationGainFeet: Double
    ) {
        self.id = id
        self.lapNumber = lapNumber
        self.isAutoMileSplit = isAutoMileSplit
        self.distanceMiles = distanceMiles
        self.durationSeconds = durationSeconds
        self.averageSpeedMph = averageSpeedMph
        self.elevationGainFeet = elevationGainFeet
    }
    
    public var formattedDuration: String {
        let mins = durationSeconds / 60
        let secs = durationSeconds % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

public struct CompletedRideSummary: Codable, Equatable, Identifiable {
    public let id: UUID
    public let date: Date
    public let distanceMiles: Double
    public let movingSeconds: Int
    public let elapsedSeconds: Int
    public let movingTimeFormatted: String
    public let elapsedTimeFormatted: String
    public let averageSpeedMph: Double
    public let maxSpeedMph: Double
    public let elevationGainFeet: Double
    public let caloriesBurned: Double
    public let routeTrack: [RecordedTrackPoint]
    public let lapSplits: [RideLapSplit]
    
    public init(
        id: UUID = UUID(),
        date: Date,
        distanceMiles: Double,
        movingSeconds: Int,
        elapsedSeconds: Int,
        movingTimeFormatted: String,
        elapsedTimeFormatted: String,
        averageSpeedMph: Double,
        maxSpeedMph: Double,
        elevationGainFeet: Double,
        caloriesBurned: Double,
        routeTrack: [RecordedTrackPoint] = [],
        lapSplits: [RideLapSplit] = []
    ) {
        self.id = id
        self.date = date
        self.distanceMiles = distanceMiles
        self.movingSeconds = movingSeconds
        self.elapsedSeconds = elapsedSeconds
        self.movingTimeFormatted = movingTimeFormatted
        self.elapsedTimeFormatted = elapsedTimeFormatted
        self.averageSpeedMph = averageSpeedMph
        self.maxSpeedMph = maxSpeedMph
        self.elevationGainFeet = elevationGainFeet
        self.caloriesBurned = caloriesBurned
        self.routeTrack = routeTrack
        self.lapSplits = lapSplits
    }
}

public final class RideMetricsManager: ObservableObject {
    private let rideHistoryKey = "com.bikesync.rideHistory.v3"
    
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
    
    // Live Elevation Profile Sparkline & Current Ride Splits
    @Published public private(set) var liveElevationProfileFeet: [Double] = []
    @Published public private(set) var currentRideTrack: [RecordedTrackPoint] = []
    @Published public private(set) var currentRideSplits: [RideLapSplit] = []
    
    @Published public var lastRideSummary: CompletedRideSummary?
    @Published public var rideHistory: [CompletedRideSummary] = []
    
    /// Callback invoked when an automatic 1.0-mile split or manual lap is recorded
    public var onSplitRecorded: ((RideLapSplit) -> Void)?
    
    private var timer: Timer?
    private var lastTickTimestamp: Date?
    private var lastLocation: CLLocation?
    private var lastTrackRecordLocation: CLLocation?
    private var consecutiveSlowSeconds: Int = 0
    
    // Split / Lap accumulators
    private var lastSplitDistanceMiles: Double = 0.0
    private var lastSplitMovingSeconds: Int = 0
    private var lastSplitElevationFeet: Double = 0.0
    private var nextAutoMileTarget: Int = 1
    
    private let haptic = UINotificationFeedbackGenerator()
    private let autoPauseThresholdMph: Double = 1.5
    
    public init() {
        loadRideHistory()
    }
    
    // MARK: - Persistent Ride Logbook
    private func loadRideHistory() {
        if let data = UserDefaults.standard.data(forKey: rideHistoryKey),
           let saved = try? JSONDecoder().decode([CompletedRideSummary].self, from: data) {
            self.rideHistory = saved
        } else if let legacyData = UserDefaults.standard.data(forKey: "com.bikesync.rideHistory.v2"),
                  let legacy = try? JSONDecoder().decode([CompletedRideSummary].self, from: legacyData) {
            self.rideHistory = legacy
        }
    }
    
    private func persistRideHistory() {
        if let encoded = try? JSONEncoder().encode(rideHistory) {
            UserDefaults.standard.set(encoded, forKey: rideHistoryKey)
        }
    }
    
    public func deleteRideFromHistory(_ ride: CompletedRideSummary) {
        rideHistory.removeAll { $0.id == ride.id }
        persistRideHistory()
    }
    
    public func deleteRides(at offsets: IndexSet) {
        rideHistory.remove(atOffsets: offsets)
        persistRideHistory()
    }
    
    public func clearAllRideHistory() {
        rideHistory.removeAll()
        persistRideHistory()
    }
    
    public var lifetimeMiles: Double {
        rideHistory.reduce(0) { $0 + $1.distanceMiles }
    }
    
    public var lifetimeCalories: Double {
        rideHistory.reduce(0) { $0 + $1.caloriesBurned }
    }
    
    public var lifetimeElevationFeet: Double {
        rideHistory.reduce(0) { $0 + $1.elevationGainFeet }
    }
    
    // MARK: - Active Ride Lifecycle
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
        lastTrackRecordLocation = nil
        consecutiveSlowSeconds = 0
        
        liveElevationProfileFeet.removeAll()
        currentRideTrack.removeAll()
        currentRideSplits.removeAll()
        lastSplitDistanceMiles = 0.0
        lastSplitMovingSeconds = 0
        lastSplitElevationFeet = 0.0
        nextAutoMileTarget = 1
        lastTickTimestamp = Date()
        
        startTimer()
    }
    
    public func togglePause() {
        guard isRideActive else { return }
        haptic.notificationOccurred(.warning)
        isPaused.toggle()
        if !isPaused {
            lastTickTimestamp = Date()
        }
    }
    
    /// Manual +Lap Button Action
    public func recordManualLapSplit() {
        guard isRideActive else { return }
        haptic.notificationOccurred(.success)
        let lapDist = max(0.01, totalDistanceMiles - lastSplitDistanceMiles)
        let lapSecs = max(1, movingSeconds - lastSplitMovingSeconds)
        let lapAvgSpeed = (lapDist / Double(lapSecs)) * 3600.0
        let lapElev = max(0.0, elevationGainFeet - lastSplitElevationFeet)
        
        let split = RideLapSplit(
            lapNumber: currentRideSplits.count + 1,
            isAutoMileSplit: false,
            distanceMiles: lapDist,
            durationSeconds: lapSecs,
            averageSpeedMph: lapAvgSpeed,
            elevationGainFeet: lapElev
        )
        currentRideSplits.append(split)
        lastSplitDistanceMiles = totalDistanceMiles
        lastSplitMovingSeconds = movingSeconds
        lastSplitElevationFeet = elevationGainFeet
        onSplitRecorded?(split)
    }
    
    public func stopRide() {
        guard isRideActive else { return }
        haptic.notificationOccurred(.success)
        
        let summary = CompletedRideSummary(
            date: Date(),
            distanceMiles: totalDistanceMiles,
            movingSeconds: movingSeconds,
            elapsedSeconds: elapsedSeconds,
            movingTimeFormatted: formattedMovingTime,
            elapsedTimeFormatted: formattedElapsedTime,
            averageSpeedMph: averageSpeedMph,
            maxSpeedMph: maxSpeedMph,
            elevationGainFeet: elevationGainFeet,
            caloriesBurned: activeCalories,
            routeTrack: currentRideTrack,
            lapSplits: currentRideSplits
        )
        
        isRideActive = false
        isPaused = false
        isAutoPaused = false
        timer?.invalidate()
        timer = nil
        
        self.rideHistory.insert(summary, at: 0)
        self.persistRideHistory()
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
        let now = Date()
        let delta = max(1, min(600, Int(round(now.timeIntervalSince(lastTickTimestamp ?? now)))))
        lastTickTimestamp = now
        elapsedSeconds += delta
        
        if !isAutoPaused {
            movingSeconds += delta
            if movingSeconds >= 3 && totalDistanceMiles > 0 {
                let rawAvg = (totalDistanceMiles / Double(movingSeconds)) * 3600.0
                averageSpeedMph = maxSpeedMph > 0.5 ? min(rawAvg, maxSpeedMph) : min(rawAvg, 45.0)
            }
            let weightFactor = max(0.6, AppSettingsManager.shared.riderWeightLbs / 175.0)
            activeCalories = ((totalDistanceMiles * 38.0) + (Double(movingSeconds) * 0.08)) * weightFactor
        }
    }

    public func syncElapsedForTest(seconds: Int) {
        guard seconds > 0 else { return }
        elapsedSeconds = seconds
        movingSeconds = seconds
        if totalDistanceMiles > 0 {
            let rawAvg = (totalDistanceMiles / Double(movingSeconds)) * 3600.0
            averageSpeedMph = maxSpeedMph > 0.5 ? min(rawAvg, maxSpeedMph) : min(rawAvg, 45.0)
        }
        let weightFactor = max(0.6, AppSettingsManager.shared.riderWeightLbs / 175.0)
        activeCalories = ((totalDistanceMiles * 38.0) + (Double(movingSeconds) * 0.08)) * weightFactor
    }
    
    public func processLocationUpdate(_ location: CLLocation) {
        let speedMps = max(0, location.speed)
        let speedMph = speedMps * 2.23694
        self.currentSpeedMph = speedMph
        let altFeet = location.altitude * 3.28084
        
        // Maintain live elevation sparkline even before Start Ride is tapped
        if liveElevationProfileFeet.isEmpty {
            liveElevationProfileFeet.append(altFeet)
        }
        
        guard isRideActive, !isPaused else { return }
        
        if speedMph > maxSpeedMph {
            maxSpeedMph = speedMph
        }
        
        if AppSettingsManager.shared.autoPauseEnabled && totalDistanceMiles > 0.01 && speedMph < autoPauseThresholdMph {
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
                
                // Record Route Replay point & Elevation Profile sample every ~12 meters
                if lastTrackRecordLocation == nil || location.distance(from: lastTrackRecordLocation!) >= 12.0 {
                    lastTrackRecordLocation = location
                    if currentRideTrack.count < 3000 {
                        currentRideTrack.append(
                            RecordedTrackPoint(
                                latitude: location.coordinate.latitude,
                                longitude: location.coordinate.longitude,
                                altitudeFeet: altFeet,
                                speedMph: speedMph
                            )
                        )
                    }
                    liveElevationProfileFeet.append(altFeet)
                    if liveElevationProfileFeet.count > 80 {
                        liveElevationProfileFeet.removeFirst()
                    }
                }
                
                // Check Automatic 1.0-Mile Split Milestone
                if totalDistanceMiles >= Double(nextAutoMileTarget) {
                    let lapDist = max(0.1, totalDistanceMiles - lastSplitDistanceMiles)
                    let lapSecs = max(1, movingSeconds - lastSplitMovingSeconds)
                    let lapAvgSpeed = (lapDist / Double(lapSecs)) * 3600.0
                    let lapElev = max(0.0, elevationGainFeet - lastSplitElevationFeet)
                    
                    let split = RideLapSplit(
                        lapNumber: nextAutoMileTarget,
                        isAutoMileSplit: true,
                        distanceMiles: lapDist,
                        durationSeconds: lapSecs,
                        averageSpeedMph: lapAvgSpeed,
                        elevationGainFeet: lapElev
                    )
                    currentRideSplits.append(split)
                    lastSplitDistanceMiles = totalDistanceMiles
                    lastSplitMovingSeconds = movingSeconds
                    lastSplitElevationFeet = elevationGainFeet
                    nextAutoMileTarget += 1
                    onSplitRecorded?(split)
                }
            }
        } else {
            lastTrackRecordLocation = location
            currentRideTrack.append(
                RecordedTrackPoint(
                    latitude: location.coordinate.latitude,
                    longitude: location.coordinate.longitude,
                    altitudeFeet: altFeet,
                    speedMph: speedMph
                )
            )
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
