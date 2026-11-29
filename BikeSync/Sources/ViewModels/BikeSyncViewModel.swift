import Foundation
import SwiftUI
import CoreLocation
import MultipeerConnectivity
import MapKit
import Combine
import UIKit

public final class BikeSyncViewModel: ObservableObject {
    @Published public var settings = AppSettingsManager.shared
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
    @Published public var isSettingsSheetPresented: Bool = false
    @Published public var isLogbookSheetPresented: Bool = false
    @Published public var isRouteStepsSheetPresented: Bool = false
    @Published public var isDropPinModeActive: Bool = false
    
    // Partner Telemetry Readouts
    @Published public var distanceStringToPartner: String = "Solo Mode"
    @Published public var partnerRelativePosition: String = "Tap to Pair Rider"
    @Published public var relativeArrowRotation: Double = 0.0
    @Published public var isPartnerExceedingDistanceAlert: Bool = false
    @Published public var toastBannerMessage: String?
    
    private var telemetryTimer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var hasCenteredOnInitialGPS = false
    private var lastDistanceWarningTime: TimeInterval = 0
    private let notificationHaptic = UINotificationFeedbackGenerator()
    
    /// Coordinates for the live Bike-to-Bike dashed tether line on the map
    public var bikeToBikeTetherCoordinates: [CLLocationCoordinate2D] {
        guard radioManager.isPaired, let partner = radioManager.partnerTelemetry else { return [] }
        return [locationManager.effectiveCoordinate, partner.coordinate]
    }
    
    /// Midpoint coordinate between both bikes for displaying the floating distance badge on the tether line
    public var bikeToBikeMidpoint: CLLocationCoordinate2D? {
        guard radioManager.isPaired, let partner = radioManager.partnerTelemetry else { return nil }
        let myCoord = locationManager.effectiveCoordinate
        return CLLocationCoordinate2D(
            latitude: (myCoord.latitude + partner.coordinate.latitude) / 2.0,
            longitude: (myCoord.longitude + partner.coordinate.longitude) / 2.0
        )
    }
    
    public init() {
        radioManager.delegate = self
        audioManager.delegate = self
        
        forwardChildChanges()
        
        navManager.onSpeakTurnInstruction = { [weak self] instruction in
            self?.radioManager.speakAlert(instruction)
        }
        
        settings.applyIdleTimer()
        locationManager.requestPermissions()
        audioManager.ensureAudioEngineStarted()
        setupTelemetryBroadcastTimer()
        bindLocationAndPartnerUpdates()
    }
    
    private func forwardChildChanges() {
        settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        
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
                        latitudinalMeters: 750,
                        longitudinalMeters: 750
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
            isPartnerExceedingDistanceAlert = false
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
            
            let threshold = settings.partnerDistanceAlertFeet
            if threshold > 0 && feet > threshold {
                isPartnerExceedingDistanceAlert = true
                let now = Date().timeIntervalSince1970
                if (now - lastDistanceWarningTime) > 35.0 {
                    lastDistanceWarningTime = now
                    showToast("⚠️ \(partner.riderName) is \(Int(feet)) ft away")
                    radioManager.speakAlert("\(partner.riderName) is \(Int(feet)) feet away.")
                }
            } else {
                isPartnerExceedingDistanceAlert = false
            }
        }
        
        if let relativeAngle = locationManager.relativeAngleToPartner(partner.coordinate) {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                self.relativeArrowRotation = relativeAngle
            }
            
            let speedStr = String(format: "%.0f mph", partner.speedMph)
            if relativeAngle > 315 || relativeAngle <= 45 {
                partnerRelativePosition = "Ahead • \(speedStr)"
            } else if relativeAngle > 45 && relativeAngle <= 135 {
                partnerRelativePosition = "Right • \(speedStr)"
            } else if relativeAngle > 135 && relativeAngle <= 225 {
                partnerRelativePosition = "Behind • \(speedStr)"
            } else {
                partnerRelativePosition = "Left • \(speedStr)"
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
            showToast("Ride Saved to Logbook • \(String(format: "%.2f mi", miles))")
        } else {
            navManager.clearBreadcrumbs()
            metricsManager.startRide()
            healthKit.startCyclingWorkout()
            showToast("Ride Started")
        }
    }
    
    // MARK: - Navigation, Ride Plan Sync & Camera Controls
    public func recenterOnUser() {
        withAnimation(.easeInOut(duration: 0.4)) {
            mapPosition = .userLocation(followsHeading: settings.followHeadingMode, fallback: .automatic)
        }
    }
    
    /// Zooms the map camera to frame BOTH your bike and your partner's bike simultaneously
    public func frameBothRidersOnMap() {
        guard let partnerCoord = radioManager.partnerTelemetry?.coordinate ?? radioManager.lastKnownPartnerCoordinate else {
            recenterOnUser()
            showToast("No Partner Location Available Yet")
            return
        }
        let myCoord = locationManager.effectiveCoordinate
        let centerLat = (myCoord.latitude + partnerCoord.latitude) / 2.0
        let centerLon = (myCoord.longitude + partnerCoord.longitude) / 2.0
        let spanLat = max(0.0025, abs(myCoord.latitude - partnerCoord.latitude) * 2.2)
        let spanLon = max(0.0025, abs(myCoord.longitude - partnerCoord.longitude) * 2.2)
        
        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: centerLat, longitude: centerLon),
            span: MKCoordinateSpan(latitudeDelta: min(5.0, spanLat), longitudeDelta: min(5.0, spanLon))
        )
        withAnimation(.easeInOut(duration: 0.55)) {
            mapPosition = .region(region)
        }
        showToast("Framing Both Bikes on Map")
    }
    
    public func toggleHeadingFollowMode() {
        settings.followHeadingMode.toggle()
        withAnimation(.easeInOut(duration: 0.4)) {
            mapPosition = .userLocation(followsHeading: settings.followHeadingMode, fallback: .automatic)
        }
        showToast(settings.followHeadingMode ? "3D Course-Up Compass Active" : "North-Up Map Active")
    }
    
    public func cycleMapStyle() {
        settings.cycleMapStyle()
        showToast("Map Style: \(settings.mapStyle.rawValue)")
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
                self?.shareCurrentRidePlanWithPartner()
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
        let addAsStop = !navManager.ridePlanStops.isEmpty
        navManager.dropPin(at: coordinate, from: start, addToPlan: addAsStop) { [weak self] dest in
            self?.frameDestination(dest)
            self?.shareCurrentRidePlanWithPartner()
        }
        showToast(addAsStop ? "Added Pin as Stop #\(navManager.ridePlanStops.count + 1)" : "Dropped Pin • Calculating Route")
    }
    
    public func selectDestinationAndSync(_ dest: NavDestination, addToPlan: Bool = false) {
        let start = locationManager.effectiveCoordinate
        if addToPlan {
            navManager.addStopToRidePlan(dest, from: start)
            showToast("Added Stop #\(navManager.ridePlanStops.count): \(dest.name)")
        } else {
            navManager.setDestination(dest, from: start)
            showToast("Routing to \(dest.name)")
        }
        frameDestination(dest)
        shareCurrentRidePlanWithPartner()
    }
    
    public func advanceToNextRidePlanStop() {
        navManager.advanceToNextStop(from: locationManager.effectiveCoordinate)
        if let current = navManager.currentDestination {
            frameDestination(current)
        }
        shareCurrentRidePlanWithPartner()
    }
    
    /// Explicitly pushes the entire active Ride Plan (all stops + active leg) to the paired partner
    public func shareCurrentRidePlanWithPartner() {
        if !navManager.ridePlanStops.isEmpty {
            radioManager.broadcastRidePlan(
                stops: navManager.ridePlanStops,
                activeIndex: navManager.activeStopIndex
            )
            if radioManager.isPaired {
                showToast("Shared Ride Plan (\(navManager.ridePlanStops.count) stop\(navManager.ridePlanStops.count == 1 ? "" : "s")) with Partner")
            }
        } else if let dest = navManager.currentDestination {
            radioManager.broadcastRidePlan(stops: [dest], activeIndex: 0)
            if radioManager.isPaired {
                showToast("Shared Route with Partner")
            }
        }
    }
    
    public func clearDestinationAndSync() {
        navManager.clearDestination()
        radioManager.broadcastClearDestination()
        recenterOnUser()
    }
    
    public func sendQuickPingToPartner(_ alert: QuickAlertPing) {
        radioManager.sendQuickPing(alert)
        showToast("Sent to Partner: \(alert.rawValue)")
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
            // Automatically share active Ride Plan when a partner connects mid-ride so both riders are on the same page!
            if !navManager.ridePlanStops.isEmpty || navManager.currentDestination != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    self?.shareCurrentRidePlanWithPartner()
                }
            }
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
    
    public func radioManager(_ manager: MultipeerRadioManager, didReceiveSyncedRidePlan plan: SharedRidePlan) {
        let start = locationManager.effectiveCoordinate
        navManager.applySharedRidePlan(plan, from: start)
        if let activeDest = navManager.currentDestination {
            frameDestination(activeDest)
        }
        showToast("📋 \(plan.senderName) Shared Ride Plan (\(plan.stops.count) stop\(plan.stops.count == 1 ? "" : "s"))")
    }
    
    public func radioManagerDidReceiveClearDestination(_ manager: MultipeerRadioManager) {
        navManager.clearDestination()
        showToast("Partner Cleared Ride Plan")
    }
    
    public func radioManagerDidLosePartner(_ manager: MultipeerRadioManager, lastCoordinate: CLLocationCoordinate2D?, lastDistanceFeet: Double?) {
        notificationHaptic.notificationOccurred(.error)
        showToast("⚠️ Signal Lost to Partner")
    }
    
    public func radioManager(_ manager: MultipeerRadioManager, didReceiveQuickPing alert: QuickAlertPing, from sender: String) {
        notificationHaptic.notificationOccurred(.warning)
        showToast("🔔 \(sender): \(alert.rawValue)")
    }
}

// MARK: - AudioIntercomDelegate
extension BikeSyncViewModel: AudioIntercomDelegate {
    public func audioIntercom(_ intercom: AudioIntercomManager, didCaptureAudioChunk data: Data) {
        radioManager.broadcastAudioChunk(data)
    }
    
    public func audioIntercomDidFinishPTTTransmission(_ intercom: AudioIntercomManager, recordedChunks: [Data]) {
        if radioManager.isVirtualPartnerActive && !recordedChunks.isEmpty {
            showToast("Demo Partner Replying (HD Voice)...")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self = self else { return }
                self.radioManager.setVirtualPartnerTalking(true)
                self.audioManager.playEchoTransmission(chunks: recordedChunks) { [weak self] in
                    self?.radioManager.setVirtualPartnerTalking(false)
                }
            }
        }
    }
}
