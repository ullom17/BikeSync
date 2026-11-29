import Foundation
import SwiftUI
import CoreLocation
import MultipeerConnectivity
import MapKit
import Combine

public final class BikeSyncViewModel: ObservableObject {
    @Published public var radioManager = MultipeerRadioManager()
    @Published public var audioManager = AudioIntercomManager()
    @Published public var locationManager = LocationManager()
    @Published public var metricsManager = RideMetricsManager()
    @Published public var navManager = NavigationManager()
    @Published public var healthKit = HealthKitService.shared
    
    // UI state
    @Published public var distanceStringToPartner: String = "Searching..."
    @Published public var partnerRelativePosition: String = "No Signal"
    @Published public var relativeArrowRotation: Double = 0.0
    @Published public var isSearchSheetPresented: Bool = false
    @Published public var isDroppingPinMode: Bool = false
    
    private var telemetryTimer: Timer?
    private var cancellables = Set<AnyCancellable>()
    
    public init() {
        radioManager.delegate = self
        audioManager.delegate = self
        locationManager.requestPermissions()
        
        setupTelemetryBroadcastTimer()
        bindLocationUpdates()
    }
    
    private func setupTelemetryBroadcastTimer() {
        telemetryTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.broadcastCurrentTelemetry()
        }
    }
    
    private func broadcastCurrentTelemetry() {
        guard let loc = locationManager.userLocation else { return }
        UIDevice.current.isBatteryMonitoringEnabled = true
        let battery = UIDevice.current.batteryLevel
        
        let state = PartnerState(
            coordinate: loc.coordinate,
            altitude: loc.altitude,
            speedMph: locationManager.currentSpeedMph,
            course: locationManager.userHeading?.trueHeading ?? loc.course,
            isTalking: audioManager.shouldTransmitAudio,
            batteryLevel: battery
        )
        radioManager.broadcastTelemetry(state)
    }
    
    private func bindLocationUpdates() {
        // Feed location to Metrics and Breadcrumb services
        locationManager.$userLocation
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] loc in
                guard let self = self else { return }
                self.metricsManager.processLocationUpdate(loc)
                self.navManager.recordBreadcrumb(loc)
            }
            .store(in: &cancellables)
        
        // Recalculate partner distance and heading
        Publishers.CombineLatest(locationManager.$userLocation, radioManager.$partnerTelemetry)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] myLoc, partner in
                guard let self = self else { return }
                guard let _ = myLoc, let partner = partner else {
                    if self.radioManager.connectionState == .connected {
                        self.distanceStringToPartner = "Acquiring GPS..."
                        self.partnerRelativePosition = "Connected"
                    } else if let lastCoord = self.radioManager.lastKnownPartnerCoordinate,
                              let lastFeet = self.locationManager.distanceToPartnerInFeet(lastCoord) {
                        self.distanceStringToPartner = String(format: "Last seen: %.0f ft", lastFeet)
                        self.partnerRelativePosition = "Signal Lost"
                    } else {
                        self.distanceStringToPartner = "Out of Range"
                        self.partnerRelativePosition = "Searching..."
                    }
                    return
                }
                
                if let feet = self.locationManager.distanceToPartnerInFeet(partner.coordinate) {
                    self.radioManager.updateLastKnownDistance(feet)
                    if feet < 5280 {
                        self.distanceStringToPartner = String(format: "%.0f ft away", feet)
                    } else {
                        self.distanceStringToPartner = String(format: "%.1f miles", feet / 5280.0)
                    }
                }
                
                if let relativeAngle = self.locationManager.relativeAngleToPartner(partner.coordinate) {
                    self.relativeArrowRotation = relativeAngle
                    
                    if relativeAngle > 315 || relativeAngle <= 45 {
                        self.partnerRelativePosition = "Ahead of you"
                    } else if relativeAngle > 45 && relativeAngle <= 135 {
                        self.partnerRelativePosition = "To your right"
                    } else if relativeAngle > 135 && relativeAngle <= 225 {
                        self.partnerRelativePosition = "Behind you"
                    } else {
                        self.partnerRelativePosition = "To your left"
                    }
                }
            }
            .store(in: &cancellables)
    }
    
    // MARK: - Ride Control & HealthKit Sync
    public func toggleRide() {
        if metricsManager.isRideActive {
            // End Ride & Save to Apple Health
            let miles = metricsManager.totalDistanceMiles
            let cals = metricsManager.activeCalories
            metricsManager.stopRide()
            healthKit.endCyclingWorkout(totalDistanceMiles: miles, estimatedCalories: cals)
        } else {
            // Start Ride & Begin HealthKit Workout
            metricsManager.startRide()
            healthKit.startCyclingWorkout()
        }
    }
    
    // MARK: - Navigation Actions & Peer Sync
    public func setHomeBaseAsCurrentLocation() {
        guard let myLoc = locationManager.userLocation?.coordinate else { return }
        navManager.setHomeBase(to: myLoc, name: "Home Base")
    }
    
    public func navigateHome() {
        guard let myLoc = locationManager.userLocation?.coordinate else { return }
        navManager.navigateToHome(from: myLoc)
        if let home = navManager.homeBase {
            radioManager.broadcastDestination(home)
        }
    }
    
    public func setDestinationAndSync(_ dest: NavDestination) {
        guard let myLoc = locationManager.userLocation?.coordinate else { return }
        navManager.setDestination(dest, from: myLoc)
        radioManager.broadcastDestination(dest)
    }
    
    public func clearDestinationAndSync() {
        navManager.clearDestination()
        radioManager.broadcastClearDestination()
    }
}

// MARK: - MultipeerRadioDelegate
extension BikeSyncViewModel: MultipeerRadioDelegate {
    public func radioManager(_ manager: MultipeerRadioManager, didChangeState state: MCSessionState, peerID: MCPeerID) {}
    public func radioManager(_ manager: MultipeerRadioManager, didReceiveTelemetry telemetry: PartnerState) {}
    public func radioManager(_ manager: MultipeerRadioManager, didReceiveAudioData data: Data) {
        audioManager.playIncomingAudio(data: data)
    }
    
    public func radioManager(_ manager: MultipeerRadioManager, didReceiveSyncedDestination destination: NavDestination) {
        if let myLoc = locationManager.userLocation?.coordinate {
            navManager.setDestination(destination, from: myLoc)
        }
    }
    
    public func radioManagerDidReceiveClearDestination(_ manager: MultipeerRadioManager) {
        navManager.clearDestination()
    }
    
    public func radioManagerDidLosePartner(_ manager: MultipeerRadioManager, lastCoordinate: CLLocationCoordinate2D?, lastDistanceFeet: Double?) {}
}

// MARK: - AudioIntercomDelegate
extension BikeSyncViewModel: AudioIntercomDelegate {
    public func audioIntercom(_ intercom: AudioIntercomManager, didCaptureAudioChunk data: Data) {
        radioManager.broadcastAudioChunk(data)
    }
    
    public func audioIntercom(_ intercom: AudioIntercomManager, audioLevelDidChange level: Float) {}
}
