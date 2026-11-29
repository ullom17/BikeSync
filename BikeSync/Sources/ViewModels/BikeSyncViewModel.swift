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
    
    // Map Camera & UI Sheets
    @Published public var mapPosition: MapCameraPosition = .userLocation(fallback: .automatic)
    @Published public var isSearchSheetPresented: Bool = false
    @Published public var isPairingSheetPresented: Bool = false
    @Published public var isDropPinModeActive: Bool = false
    
    // Partner Telemetry Readouts
    @Published public var distanceStringToPartner: String = "Solo Mode"
    @Published public var partnerRelativePosition: String = "Tap to Pair Rider"
    @Published public var relativeArrowRotation: Double = 0.0
    @Published public var toastBannerMessage: String?
    
    private var telemetryTimer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var hasCenteredOnInitialGPS = false
    
    public init() {
        radioManager.delegate = self
        audioManager.delegate = self
        
        // Forward nested ObservableObject changes so SwiftUI re-renders immediately
        forwardChildChanges()
        
        locationManager.requestPermissions()
        audioManager.ensureAudioEngineStarted()
        setupTelemetryBroadcastTimer()
        bindLocationAndPartnerUpdates()
    }
    
    private func forwardChildChanges() {
        radioManager.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        
        audioManager.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        
        locationManager.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        
        metricsManager.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        
        navManager.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }
    
    private func setupTelemetryBroadcastTimer() {
        telemetryTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.broadcastCurrentTelemetry()
        }
    }
    
    private func broadcastCurrentTelemetry() {
        let coord = locationManager.effectiveCoordinate
        UIDevice.current.isBatteryMonitoringEnabled = true
        let battery = max(0.0, UIDevice.current.batteryLevel)
        
        let state = PartnerState(
            riderName: radioManager.myRiderName,
            coordinate: coord,
            altitude: locationManager.userLocation?.altitude ?? 0,
            speedMph: locationManager.currentSpeedMph,
            course: locationManager.currentHeadingDegrees,
            isTalking: audioManager.isActivelyTransmitting,
            batteryLevel: battery
        )
        radioManager.broadcastTelemetry(state)
    }
    
    private func bindLocationAndPartnerUpdates() {
        locationManager.$userLocation
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] loc in
                guard let self = self else { return }
                if !self.hasCenteredOnInitialGPS {
                    self.hasCenteredOnInitialGPS = true
                    let region = MKCoordinateRegion(
                        center: loc.coordinate,
                        latitudinalMeters: 800,
                        longitudinalMeters: 800
                    )
                    withAnimation(.easeInOut(duration: 0.5)) {
                        self.mapPosition = .region(region)
                    }
                }
                self.metricsManager.processLocationUpdate(loc)
                if self.metricsManager.isRideActive {
                    self.navManager.recordBreadcrumb(loc)
                }
                self.navManager.updateLiveNavigationProgress(userLocation: loc)
            }
            .store(in: &cancellables)
        
        Publishers.CombineLatest3(locationManager.$userLocation, radioManager.$partnerTelemetry, radioManager.$connectionState)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, partner, state in
                guard let self = self else { return }
                self.recalculatePartnerDisplay(partner: partner, state: state)
            }
            .store(in: &cancellables)
    }
    
    private func recalculatePartnerDisplay(partner: PartnerState?, state: MCSessionState) {
        guard let partner = partner, radioManager.isPaired else {
            if state == .connecting {
                distanceStringToPartner = "Connecting..."
                partnerRelativePosition = radioManager.connectedPartnerName ?? "Partner"
            } else if let lastCoord = radioManager.lastKnownPartnerCoordinate,
                      let lastFeet = locationManager.distanceToPartnerInFeet(lastCoord) {
                distanceStringToPartner = String(format: "Lost • %.0f ft", lastFeet)
                partnerRelativePosition = "Signal Dropped"
            } else {
                let count = radioManager.discoveredRiders.count
                distanceStringToPartner = "Solo Mode"
                partnerRelativePosition = count > 0 ? "\(count) rider\(count == 1 ? "" : "s") nearby" : "Tap to Pair Rider"
            }
            return
        }
        
        if let feet = locationManager.distanceToPartnerInFeet(partner.coordinate) {
            radioManager.updateLastKnownDistance(feet)
            if feet < 1000 {
                distanceStringToPartner = String(format: "%.0f ft", feet)
            } else {
                distanceStringToPartner = String(format: "%.2f mi", feet / 5280.0)
            }
        }
        
        if let relativeAngle = locationManager.relativeAngleToPartner(partner.coordinate) {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                self.relativeArrowRotation = relativeAngle
            }
            
            let name = partner.riderName
            if relativeAngle > 315 || relativeAngle <= 45 {
                partnerRelativePosition = "\(name) • Ahead"
            } else if relativeAngle > 45 && relativeAngle <= 135 {
                partnerRelativePosition = "\(name) • Right"
            } else if relativeAngle > 135 && relativeAngle <= 225 {
                partnerRelativePosition = "\(name) • Behind"
            } else {
                partnerRelativePosition = "\(name) • Left"
            }
        }
    }
    
    // MARK: - Ride Controls
    public func startOrEndRide() {
        if metricsManager.isRideActive {
            let miles = metricsManager.totalDistanceMiles
            let cals = metricsManager.activeCalories
            metricsManager.stopRide()
            healthKit.endCyclingWorkout(totalDistanceMiles: miles, estimatedCalories: cals)
            showToast("Ride Saved • \(String(format: "%.2f mi", miles))")
        } else {
            metricsManager.startRide()
            healthKit.startCyclingWorkout()
            showToast("Ride Started")
        }
    }
    
    // MARK: - Navigation & Camera Controls
    public func recenterOnUser() {
        withAnimation(.easeInOut(duration: 0.4)) {
            mapPosition = .userLocation(fallback: .automatic)
        }
    }
    
    public func frameDestination(_ destination: NavDestination) {
        let start = locationManager.effectiveCoordinate
        let centerLat = (start.latitude + destination.latitude) / 2.0
        let centerLon = (start.longitude + destination.longitude) / 2.0
        let spanLat = max(0.012, abs(start.latitude - destination.latitude) * 1.55)
        let spanLon = max(0.012, abs(start.longitude - destination.longitude) * 1.55)
        
        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: centerLat, longitude: centerLon),
            span: MKCoordinateSpan(latitudeDelta: min(10.0, spanLat), longitudeDelta: min(10.0, spanLon))
        )
        withAnimation(.easeInOut(duration: 0.6)) {
            mapPosition = .region(region)
        }
    }
    
    public func setHomeBaseAsCurrentLocation() {
        let coord = locationManager.effectiveCoordinate
        navManager.setHomeBase(to: coord)
        showToast("Current Location Saved as Home Base")
    }
    
    public func navigateHome() {
        let start = locationManager.effectiveCoordinate
        if navManager.homeBase != nil {
            navManager.navigateToHome(from: start) { [weak self] dest in
                self?.frameDestination(dest)
                self?.radioManager.broadcastDestination(dest)
                self?.showToast("Routing to Home Base")
            }
        } else {
            setHomeBaseAsCurrentLocation()
        }
    }
    
    public func handleMapTapForPinDrop(at coordinate: CLLocationCoordinate2D) {
        guard isDropPinModeActive else { return }
        isDropPinModeActive = false
        let start = locationManager.effectiveCoordinate
        navManager.dropPin(at: coordinate, from: start) { [weak self] dest in
            self?.frameDestination(dest)
            self?.radioManager.broadcastDestination(dest)
        }
        showToast("Dropped Pin • Calculating Route")
    }
    
    public func selectDestinationAndSync(_ dest: NavDestination) {
        let start = locationManager.effectiveCoordinate
        navManager.setDestination(dest, from: start)
        frameDestination(dest)
        radioManager.broadcastDestination(dest)
        showToast("Routing to \(dest.name)")
    }
    
    public func clearDestinationAndSync() {
        navManager.clearDestination()
        radioManager.broadcastClearDestination()
        recenterOnUser()
    }
    
    public func showToast(_ text: String) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            self.toastBannerMessage = text
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { [weak self] in
            if self?.toastBannerMessage == text {
                withAnimation(.easeOut(duration: 0.25)) {
                    self?.toastBannerMessage = nil
                }
            }
        }
    }
}

// MARK: - MultipeerRadioDelegate
extension BikeSyncViewModel: MultipeerRadioDelegate {
    public func radioManager(_ manager: MultipeerRadioManager, didChangeState state: MCSessionState, peerName: String?) {
        if state == .connected, let name = peerName {
            showToast("Paired with \(name)")
        } else if state == .notConnected {
            showToast("Partner Disconnected")
        }
    }
    
    public func radioManager(_ manager: MultipeerRadioManager, didReceiveTelemetry telemetry: PartnerState) {}
    
    public func radioManager(_ manager: MultipeerRadioManager, didReceiveAudioData data: Data) {
        audioManager.playIncomingAudio(data: data)
    }
    
    public func radioManager(_ manager: MultipeerRadioManager, didReceiveSyncedDestination destination: NavDestination) {
        let start = locationManager.effectiveCoordinate
        navManager.setDestination(destination, from: start)
        frameDestination(destination)
        showToast("Partner Synced Route: \(destination.name)")
    }
    
    public func radioManagerDidReceiveClearDestination(_ manager: MultipeerRadioManager) {
        navManager.clearDestination()
        showToast("Partner Cleared Route")
    }
    
    public func radioManagerDidLosePartner(_ manager: MultipeerRadioManager, lastCoordinate: CLLocationCoordinate2D?, lastDistanceFeet: Double?) {
        showToast("⚠️ Signal Lost to Partner")
    }
}

// MARK: - AudioIntercomDelegate
extension BikeSyncViewModel: AudioIntercomDelegate {
    public func audioIntercom(_ intercom: AudioIntercomManager, didCaptureAudioChunk data: Data) {
        radioManager.broadcastAudioChunk(data)
    }
    
    public func audioIntercomDidFinishPTTTransmission(_ intercom: AudioIntercomManager, recordedChunks: [Data]) {
        // If paired with Virtual Demo Partner, echo the transmission back after 0.6s so rider can test audio solo!
        if radioManager.isVirtualPartnerActive && !recordedChunks.isEmpty {
            showToast("Demo Partner Replying...")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self = self else { return }
                self.radioManager.setVirtualPartnerTalking(true)
                self.audioManager.playEchoTransmission(chunks: recordedChunks) { [weak self] in
                    self?.radioManager.setVirtualPartnerTalking(false)
                }
            }
        }
    }
}
