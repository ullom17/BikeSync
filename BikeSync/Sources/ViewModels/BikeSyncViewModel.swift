import Foundation
import SwiftUI
import CoreLocation
import MultipeerConnectivity
import MapKit
import Combine
import UIKit

public enum AppTab: String, CaseIterable, Identifiable {
    case map = "Map"
    case partners = "Partners"
    case logbook = "Logbook"
    case settings = "Settings"
    public var id: String { rawValue }
}

public final class BikeSyncViewModel: ObservableObject {
    public var settings = AppSettingsManager.shared
    public var radioManager = MultipeerRadioManager()
    public var audioManager = AudioIntercomManager()
    public var locationManager = LocationManager()
    public var metricsManager = RideMetricsManager()
    public var navManager = NavigationManager()
    public var weatherManager = WeatherAndDaylightManager()
    public var healthKit = HealthKitService.shared
    
    // Navigation Tabs & Mode State Machine
    @Published public var selectedTab: AppTab = .map
    @Published public var isRoutePreviewActive: Bool = false
    @Published public var isFullHubExpandedDuringRide: Bool = false
    @Published public var isSearchAddStopMode: Bool = false
    
    public var isInFocusedRideMode: Bool {
        metricsManager.isRideActive && !isRoutePreviewActive && !isFullHubExpandedDuringRide
    }
    
    // Map Camera (Stays in hardware-accelerated .userLocation follow mode by default)
    @Published public var mapPosition: MapCameraPosition = .userLocation(followsHeading: false, fallback: .automatic)
    @Published public var isSearchSheetPresented: Bool = false
    @Published public var isPairingSheetPresented: Bool = false
    @Published public var isSettingsSheetPresented: Bool = false
    @Published public var isLogbookSheetPresented: Bool = false
    @Published public var isRouteStepsSheetPresented: Bool = false
    @Published public var isDropPinModeActive: Bool = false
    
    // Throttled Partner Telemetry Readouts
    @Published public var distanceStringToPartner: String = "Solo Mode"
    @Published public var partnerRelativePosition: String = "Tap to Pair Rider"
    @Published public var relativeArrowRotation: Double = 0.0
    @Published public var isPartnerExceedingDistanceAlert: Bool = false
    @Published public var displayedPartnerCoordinate: CLLocationCoordinate2D?
    @Published public var displayedPartnerName: String = "Partner"
    @Published public var displayedPartnerSpeedMph: Double = 0.0
    @Published public var displayedPartnerIsTalking: Bool = false
    @Published public var displayedPartnerBatteryPercent: Int?
    @Published public var toastBannerMessage: String?
    
    private var telemetryTimer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var lastDistanceWarningTime: TimeInterval = 0
    private var lastBatteryWarningLevel: Int = 100
    private var lastMapPartnerCoordUpdateTime: TimeInterval = 0
    private var hasSnappedToInitialTrailZoom: Bool = false
    private var lastCameraGlideTimestamp: TimeInterval = 0
    private var lastCameraCenterCoordinate: CLLocationCoordinate2D?
    private var lastProgrammaticCameraTimestamp: TimeInterval = 0
    /// True when the map camera should continuously follow the rider at their chosen trail zoom level
    public var isCameraFollowingUser: Bool = true
    /// Default trail-level camera altitude distance in meters (~380m = detailed trail & street view, 3x closer than standard city zoom)
    public var currentCameraDistanceMeters: Double = 380.0
    private let notificationHaptic = UINotificationFeedbackGenerator()
    
    /// Coordinates for the live Bike-to-Bike dashed tether line on the map (using DGPS-corrected partner coordinate)
    public var bikeToBikeTetherCoordinates: [CLLocationCoordinate2D] {
        guard radioManager.isPaired,
              let myCoord = locationManager.userLocation?.coordinate,
              let partnerCoord = displayedPartnerCoordinate else { return [] }
        return [myCoord, partnerCoord]
    }
    
    public var bikeToBikeMidpoint: CLLocationCoordinate2D? {
        guard radioManager.isPaired,
              let myCoord = locationManager.userLocation?.coordinate,
              let partnerCoord = displayedPartnerCoordinate else { return nil }
        return CLLocationCoordinate2D(
            latitude: (myCoord.latitude + partnerCoord.latitude) / 2.0,
            longitude: (myCoord.longitude + partnerCoord.longitude) / 2.0
        )
    }
    
    public init() {
        radioManager.delegate = self
        audioManager.delegate = self
        
        // Only forward low-frequency settings & navigation changes to the main container
        // High-frequency audio, speedometer, and timer updates are observed directly by their isolated subviews!
        settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        
        navManager.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        
        navManager.onSpeakTurnInstruction = { [weak self] instruction in
            self?.radioManager.speakAlert(instruction)
        }
        
        metricsManager.onSplitRecorded = { [weak self] split in
            guard let self = self else { return }
            let label = split.isAutoMileSplit ? "Mile \(split.lapNumber)" : "Lap \(split.lapNumber)"
            self.showToast("🏁 \(label) • \(split.formattedDuration) (\(String(format: "%.1f mph", split.averageSpeedMph)))")
            if self.settings.mileSplitVoiceAnnouncementsEnabled {
                let mins = split.durationSeconds / 60
                let secs = split.durationSeconds % 60
                let timeSpeech = mins > 0 ? "\(mins) minutes \(secs) seconds" : "\(secs) seconds"
                self.radioManager.speakAlert("\(label) completed. Time: \(timeSpeech). Average speed: \(String(format: "%.1f", split.averageSpeedMph)) miles per hour.")
            }
        }
        
        settings.applyIdleTimer()
        mapPosition = .userLocation(followsHeading: settings.followHeadingMode, fallback: .automatic)
        locationManager.requestPermissions()
        setupTelemetryBroadcastTimer()
        bindLocationAndPartnerUpdates()
    }
    
    private func setupTelemetryBroadcastTimer() {
        // Broadcast telemetry every 0.6s (nearly 3x faster responsiveness for partner movements)
        telemetryTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            self?.broadcastCurrentTelemetry()
        }
    }
    
    private func broadcastCurrentTelemetry() {
        guard radioManager.connectionState == .connected, !radioManager.isVirtualPartnerActive else { return }
        let coord = locationManager.effectiveCoordinate
        let accuracy = max(1.0, locationManager.userLocation?.horizontalAccuracy ?? 10.0)
        let alt = locationManager.userLocation?.altitude ?? 0.0
        
        UIDevice.current.isBatteryMonitoringEnabled = true
        let battery = max(0.0, UIDevice.current.batteryLevel)
        
        let state = PartnerState(
            riderName: radioManager.myRiderName,
            coordinate: coord,
            horizontalAccuracyMeters: accuracy,
            altitude: alt,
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
                if !self.isRoutePreviewActive {
                    if !self.hasSnappedToInitialTrailZoom && loc.horizontalAccuracy > 0 && loc.horizontalAccuracy < 100 {
                        self.hasSnappedToInitialTrailZoom = true
                        self.isCameraFollowingUser = true
                        self.applyTrailZoomCamera(at: loc.coordinate, isContinuousGlide: false)
                    } else if self.isCameraFollowingUser {
                        self.applyTrailZoomCamera(at: loc.coordinate, isContinuousGlide: true)
                    }
                }
                self.audioManager.currentCyclingSpeedMph = self.locationManager.currentSpeedMph
                self.weatherManager.updateLocationAndHeading(
                    coordinate: loc.coordinate,
                    headingDegrees: self.locationManager.currentHeadingDegrees
                )
                self.metricsManager.processLocationUpdate(loc)
                if self.metricsManager.isRideActive {
                    self.navManager.recordBreadcrumb(loc)
                }
                self.navManager.updateLiveNavigationProgress(userLocation: loc)
                self.recalculatePartnerDisplay()
            }
            .store(in: &cancellables)
        
        navManager.$routeCoordinates
            .receive(on: DispatchQueue.main)
            .sink { [weak self] coords in
                guard let self = self else { return }
                if self.isRoutePreviewActive && coords.count >= 2 {
                    self.frameCoordinatesOnMap(coords)
                }
            }
            .store(in: &cancellables)
        
        locationManager.$currentHeadingDegrees
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self = self else { return }
                if self.settings.followHeadingMode && self.isCameraFollowingUser && !self.isRoutePreviewActive && self.locationManager.currentSpeedMph <= 2.8 {
                    self.applyTrailZoomCamera(isContinuousGlide: false)
                }
                self.recalculatePartnerDisplay()
            }
            .store(in: &cancellables)
        
        radioManager.$partnerTelemetry
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.recalculatePartnerDisplay()
            }
            .store(in: &cancellables)
        
        radioManager.$connectionState
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.recalculatePartnerDisplay()
            }
            .store(in: &cancellables)
        
        radioManager.$discoveredRiders
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.recalculatePartnerDisplay()
            }
            .store(in: &cancellables)
        
        radioManager.$pendingInvitation
            .receive(on: DispatchQueue.main)
            .sink { [weak self] invite in
                guard let self = self else { return }
                if invite != nil {
                    self.notificationHaptic.notificationOccurred(.warning)
                }
                self.objectWillChange.send()
            }
            .store(in: &cancellables)
    }
    
    public func recalculatePartnerDisplay() {
        let state = radioManager.connectionState
        audioManager.isCurrentlyPairedWithRealPartner = (state == .connected && !radioManager.isVirtualPartnerActive)
        
        guard let partner = radioManager.partnerTelemetry, radioManager.isPaired else {
            isPartnerExceedingDistanceAlert = false
            displayedPartnerCoordinate = nil
            displayedPartnerBatteryPercent = nil
            let count = radioManager.discoveredRiders.count
            if radioManager.isPaired {
                distanceStringToPartner = "Paired ✅"
                partnerRelativePosition = "\(radioManager.connectedPartnerName ?? "Partner") • Syncing GPS"
            } else if state == .connecting {
                distanceStringToPartner = "Linking..."
                partnerRelativePosition = radioManager.connectedPartnerName ?? "Connecting"
            } else if count > 0 {
                distanceStringToPartner = "Rider Found"
                partnerRelativePosition = "Tap to Pair (\(count) nearby)"
            } else if let lastCoord = radioManager.lastKnownPartnerCoordinate,
                      let lastFeet = locationManager.distanceToCoordinateInFeet(lastCoord) {
                distanceStringToPartner = String(format: "Lost • %.0f ft", lastFeet)
                partnerRelativePosition = "Tap to Reconnect"
            } else {
                distanceStringToPartner = "Solo Mode"
                partnerRelativePosition = "Tap to Pair Rider"
            }
            return
        }
        
        // Use Sensor-Fused Distance (Differential GPS + Accuracy Circle Compensation + BLE RSSI)
        let feet = locationManager.fusedDistanceToPartnerInFeet(
            partner,
            isVirtualDemo: radioManager.isVirtualPartnerActive
        )
        radioManager.updateLastKnownDistance(feet)
        
        let newDistStr: String
        if feet <= 5.0 {
            newDistStr = "< 5 ft"
        } else if feet < 1000 {
            newDistStr = String(format: "%.0f ft", feet)
        } else {
            newDistStr = String(format: "%.2f mi", feet / 5280.0)
        }
        if distanceStringToPartner != newDistStr {
            distanceStringToPartner = newDistStr
        }
        
        let threshold = settings.partnerDistanceAlertFeet
        if threshold > 0 && feet > threshold {
            if !isPartnerExceedingDistanceAlert { isPartnerExceedingDistanceAlert = true }
            let now = Date().timeIntervalSince1970
            if (now - lastDistanceWarningTime) > 35.0 {
                lastDistanceWarningTime = now
                showToast("⚠️ \(partner.riderName) is \(Int(feet)) ft away")
                radioManager.speakAlert("\(partner.riderName) is \(Int(feet)) feet away.")
            }
        } else if isPartnerExceedingDistanceAlert {
            isPartnerExceedingDistanceAlert = false
        }
        
        // Partner Battery Percentage & Low-Battery Warning Alert
        let partnerBattPct = Int(round(max(0.0, min(1.0, partner.batteryLevel)) * 100.0))
        if partnerBattPct > 0 {
            if displayedPartnerBatteryPercent != partnerBattPct {
                displayedPartnerBatteryPercent = partnerBattPct
            }
            if settings.partnerBatteryAlertEnabled {
                if partnerBattPct <= 10 && lastBatteryWarningLevel > 10 {
                    lastBatteryWarningLevel = 10
                    showToast("🪫 \(partner.riderName)'s battery is critically low (\(partnerBattPct)%)")
                    radioManager.speakAlert("Warning: \(partner.riderName)'s phone battery is critically low at \(partnerBattPct) percent.")
                } else if partnerBattPct <= 20 && lastBatteryWarningLevel > 20 {
                    lastBatteryWarningLevel = 20
                    showToast("🔋 \(partner.riderName)'s battery is low (\(partnerBattPct)%)")
                    radioManager.speakAlert("\(partner.riderName)'s phone battery is at \(partnerBattPct) percent.")
                } else if partnerBattPct > 25 {
                    lastBatteryWarningLevel = 100
                }
            }
        }
        
        let correctedCoord = radioManager.isVirtualPartnerActive
            ? partner.coordinate
            : locationManager.correctedPartnerCoordinate(for: partner)
        
        // Throttle Map Marker Coordinate updates to avoid reconstructing Map annotations more than once per second
        let now = Date().timeIntervalSince1970
        if displayedPartnerCoordinate == nil || (now - lastMapPartnerCoordUpdateTime) >= 0.8 {
            lastMapPartnerCoordUpdateTime = now
            displayedPartnerCoordinate = correctedCoord
            displayedPartnerName = partner.riderName
            displayedPartnerSpeedMph = partner.speedMph
            displayedPartnerIsTalking = partner.isTalking
        }
        
        if feet <= 6.0 && !radioManager.isVirtualPartnerActive {
            partnerRelativePosition = "Side-by-Side • \(String(format: "%.0f mph", partner.speedMph))"
        } else if let relativeAngle = locationManager.relativeAngleToPartner(correctedCoord) {
            if abs(self.relativeArrowRotation - relativeAngle) >= 3.0 {
                self.relativeArrowRotation = relativeAngle
            }
            
            let speedStr = String(format: "%.0f mph", partner.speedMph)
            let newPosStr: String
            if relativeAngle > 315 || relativeAngle <= 45 {
                newPosStr = "Ahead • \(speedStr)"
            } else if relativeAngle > 45 && relativeAngle <= 135 {
                newPosStr = "Right • \(speedStr)"
            } else if relativeAngle > 135 && relativeAngle <= 225 {
                newPosStr = "Behind • \(speedStr)"
            } else {
                newPosStr = "Left • \(speedStr)"
            }
            if partnerRelativePosition != newPosStr {
                partnerRelativePosition = newPosStr
            }
        }
    }
    
    /// Zeroes out any GPS multipath discrepancy when the two bikes/phones are right next to each other
    public func calibrateSideBySideZeroDistance(broadcastToPartner: Bool = true) {
        if let partner = radioManager.partnerTelemetry {
            locationManager.calibrateSideBySideOffset(with: partner)
            recalculatePartnerDisplay()
            showToast("Calibrated Side-by-Side Distance (< 3 ft)")
        } else {
            showToast("Pair with Partner First to Calibrate")
        }
        if broadcastToPartner && radioManager.isPaired {
            radioManager.broadcastSideBySideCalibration()
        }
    }
    
    // MARK: - Ride Controls
    public func startOrEndRide() {
        isFullHubExpandedDuringRide = false
        isRoutePreviewActive = false
        if metricsManager.isRideActive {
            let miles = metricsManager.totalDistanceMiles
            let cals = metricsManager.activeCalories
            metricsManager.stopRide()
            healthKit.endCyclingWorkout(totalDistanceMiles: miles, estimatedCalories: cals)
            showToast("Ride Saved to Logbook • \(String(format: "%.2f mi", miles))")
        } else {
            selectedTab = .map
            navManager.clearBreadcrumbs()
            metricsManager.startRide()
            healthKit.startCyclingWorkout()
            recenterOnUser()
            showToast("Ride Started")
        }
    }
    
    // MARK: - Navigation, Trail Zoom, Compass & Smooth Camera Controls
    public func applyTrailZoomCamera(at coord: CLLocationCoordinate2D? = nil, isContinuousGlide: Bool = false) {
        let targetCoord = coord ?? locationManager.effectiveCoordinate
        let heading = settings.followHeadingMode ? locationManager.currentHeadingDegrees : 0.0
        let pitch = settings.followHeadingMode ? 28.0 : 0.0
        let now = Date().timeIntervalSince1970
        
        if isContinuousGlide {
            if locationManager.currentSpeedMph < 1.0, let lastCenter = lastCameraCenterCoordinate {
                let d = CLLocation(latitude: lastCenter.latitude, longitude: lastCenter.longitude)
                    .distance(from: CLLocation(latitude: targetCoord.latitude, longitude: targetCoord.longitude))
                if d < 0.8 {
                    return
                }
            }
            
            let rawDelta = lastCameraGlideTimestamp > 0 ? (now - lastCameraGlideTimestamp) : 1.05
            let glideDuration = min(1.20, max(0.55, rawDelta + 0.06))
            lastCameraGlideTimestamp = now
            lastCameraCenterCoordinate = targetCoord
            lastProgrammaticCameraTimestamp = now
            
            withAnimation(.linear(duration: glideDuration)) {
                mapPosition = .camera(
                    MapCamera(
                        centerCoordinate: targetCoord,
                        distance: currentCameraDistanceMeters,
                        heading: heading,
                        pitch: pitch
                    )
                )
            }
        } else {
            lastCameraCenterCoordinate = targetCoord
            lastProgrammaticCameraTimestamp = now
            withAnimation(.easeInOut(duration: 0.35)) {
                mapPosition = .camera(
                    MapCamera(
                        centerCoordinate: targetCoord,
                        distance: currentCameraDistanceMeters,
                        heading: heading,
                        pitch: pitch
                    )
                )
            }
        }
    }
    
    public func userDidManuallyPanMap() {
        isCameraFollowingUser = false
    }
    
    public func handleMapCameraEnded(distance: Double) {
        let now = Date().timeIntervalSince1970
        guard (now - lastProgrammaticCameraTimestamp) > 0.6, !isRoutePreviewActive, distance > 0 else {
            return
        }
        currentCameraDistanceMeters = min(28000.0, max(90.0, distance))
    }
    
    public func zoomInMap() {
        isCameraFollowingUser = true
        currentCameraDistanceMeters = max(90.0, currentCameraDistanceMeters * 0.58)
        applyTrailZoomCamera()
    }
    
    public func zoomOutMap() {
        isCameraFollowingUser = true
        currentCameraDistanceMeters = min(28000.0, currentCameraDistanceMeters * 1.75)
        applyTrailZoomCamera()
    }
    
    public func recenterOnUser() {
        isCameraFollowingUser = true
        currentCameraDistanceMeters = 380.0
        applyTrailZoomCamera()
    }
    
    public func frameBothRidersOnMap() {
        guard let partnerCoord = displayedPartnerCoordinate ?? radioManager.lastKnownPartnerCoordinate,
              let myCoord = locationManager.userLocation?.coordinate else {
            recenterOnUser()
            showToast("Waiting for GPS Lock")
            return
        }
        isCameraFollowingUser = false
        let centerLat = (myCoord.latitude + partnerCoord.latitude) / 2.0
        let centerLon = (myCoord.longitude + partnerCoord.longitude) / 2.0
        let spanLat = max(0.0018, abs(myCoord.latitude - partnerCoord.latitude) * 2.2)
        let spanLon = max(0.0018, abs(myCoord.longitude - partnerCoord.longitude) * 2.2)
        
        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: centerLat, longitude: centerLon),
            span: MKCoordinateSpan(latitudeDelta: min(5.0, spanLat), longitudeDelta: min(5.0, spanLon))
        )
        lastProgrammaticCameraTimestamp = Date().timeIntervalSince1970
        withAnimation(.easeInOut(duration: 0.45)) {
            mapPosition = .region(region)
        }
        showToast("Framing Both Bikes on Map")
    }
    
    public func toggleHeadingFollowMode() {
        settings.followHeadingMode.toggle()
        isCameraFollowingUser = true
        applyTrailZoomCamera()
        showToast(settings.followHeadingMode ? "Heading-Up Active (Rotates With Phone Direction)" : "North-Up Active (Locked to North)")
    }
    
    public func cycleMapStyle() {
        settings.cycleMapStyle()
        showToast("Map Style: \(settings.mapStyle.rawValue)")
    }
    
    public func frameCoordinatesOnMap(_ coords: [CLLocationCoordinate2D]) {
        guard !coords.isEmpty else { return }
        var allCoords = coords
        if let userCoord = locationManager.userLocation?.coordinate {
            allCoords.append(userCoord)
        }
        guard let first = allCoords.first else { return }
        var minLat = first.latitude
        var maxLat = first.latitude
        var minLon = first.longitude
        var maxLon = first.longitude
        for c in allCoords {
            minLat = min(minLat, c.latitude)
            maxLat = max(maxLat, c.latitude)
            minLon = min(minLon, c.longitude)
            maxLon = max(maxLon, c.longitude)
        }
        let spanLat = min(10.0, max(0.008, (maxLat - minLat) * 1.75))
        let spanLon = min(10.0, max(0.008, (maxLon - minLon) * 1.55))
        let centerLat = ((minLat + maxLat) / 2.0) - (spanLat * 0.14)
        let centerLon = (minLon + maxLon) / 2.0
        isCameraFollowingUser = false
        lastProgrammaticCameraTimestamp = Date().timeIntervalSince1970
        withAnimation(.easeInOut(duration: 0.45)) {
            mapPosition = .region(
                MKCoordinateRegion(
                    center: CLLocationCoordinate2D(latitude: centerLat, longitude: centerLon),
                    span: MKCoordinateSpan(latitudeDelta: spanLat, longitudeDelta: spanLon)
                )
            )
        }
    }
    
    public func previewRouteToDestination(_ dest: NavDestination, addToPlan: Bool = false) {
        let start = locationManager.effectiveCoordinate
        selectedTab = .map
        isFullHubExpandedDuringRide = false
        isDropPinModeActive = false
        
        if addToPlan && metricsManager.isRideActive && !isRoutePreviewActive {
            navManager.addStopToRidePlan(dest, from: start)
            shareCurrentRidePlanWithPartner()
            showToast("Added Stop #\(navManager.ridePlanStops.count): \(dest.name)")
            return
        }
        
        if addToPlan {
            navManager.addStopToRidePlan(dest, from: start)
        } else {
            navManager.setDestination(dest, from: start)
        }
        isCameraFollowingUser = false
        isRoutePreviewActive = true
        frameDestination(dest)
    }
    
    public func confirmRoutePreviewAndRide() {
        isRoutePreviewActive = false
        isFullHubExpandedDuringRide = false
        selectedTab = .map
        shareCurrentRidePlanWithPartner()
        if !metricsManager.isRideActive {
            navManager.clearBreadcrumbs()
            metricsManager.startRide()
            healthKit.startCyclingWorkout()
        }
        recenterOnUser()
        showToast("Let's Ride! Navigation Active")
    }
    
    public func cancelRoutePreview() {
        isRoutePreviewActive = false
        if !metricsManager.isRideActive {
            navManager.clearDestination()
        }
        recenterOnUser()
    }
    
    public func openAddStopSearch() {
        isSearchAddStopMode = true
        isSearchSheetPresented = true
    }
    
    public func openGeneralSearch() {
        isSearchAddStopMode = false
        isSearchSheetPresented = true
    }
    
    public func toggleFullHubDuringRide(_ expanded: Bool) {
        isFullHubExpandedDuringRide = expanded
        if !expanded {
            selectedTab = .map
            recenterOnUser()
        }
    }
    
    public func frameDestination(_ destination: NavDestination) {
        let start = locationManager.effectiveCoordinate
        frameCoordinatesOnMap([start, destination.coordinate])
    }
    
    public func setHomeBaseAsCurrentLocation() {
        let coord = locationManager.effectiveCoordinate
        navManager.setHomeBase(to: coord)
        showToast("Current Location Saved as Home")
    }
    
    public func setWorkBaseAsCurrentLocation() {
        let coord = locationManager.effectiveCoordinate
        navManager.setWorkBase(to: coord)
        showToast("Current Location Saved as Work")
    }
    
    public func navigateHome() {
        if let home = navManager.homeBase {
            previewRouteToDestination(home, addToPlan: false)
        } else {
            selectedTab = .settings
            if metricsManager.isRideActive {
                isFullHubExpandedDuringRide = true
            }
        }
    }
    
    public func navigateWork() {
        if let work = navManager.workBase {
            previewRouteToDestination(work, addToPlan: false)
        } else {
            selectedTab = .settings
            if metricsManager.isRideActive {
                isFullHubExpandedDuringRide = true
            }
        }
    }
    
    public func handleMapTapForPinDrop(at coordinate: CLLocationCoordinate2D) {
        guard isDropPinModeActive else { return }
        isDropPinModeActive = false
        let start = locationManager.effectiveCoordinate
        let addAsStop = metricsManager.isRideActive && !navManager.ridePlanStops.isEmpty
        navManager.dropPin(at: coordinate, from: start, addToPlan: addAsStop) { [weak self] _ in
            if addAsStop {
                self?.shareCurrentRidePlanWithPartner()
            }
        }
        if addAsStop {
            showToast("Added Pin as Stop #\(navManager.ridePlanStops.count + 1)")
        } else {
            isCameraFollowingUser = false
            isRoutePreviewActive = true
            selectedTab = .map
            frameCoordinatesOnMap([start, coordinate])
            showToast("Previewing Route to Dropped Pin")
        }
    }
    
    public func selectDestinationAndSync(_ dest: NavDestination, addToPlan: Bool = false) {
        previewRouteToDestination(dest, addToPlan: addToPlan)
    }
    
    public func advanceToNextRidePlanStop() {
        navManager.advanceToNextStop(from: locationManager.effectiveCoordinate)
        shareCurrentRidePlanWithPartner()
    }
    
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
        self.toastBannerMessage = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { [weak self] in
            if self?.toastBannerMessage == text {
                self?.toastBannerMessage = nil
            }
        }
    }
}

// MARK: - MultipeerRadioDelegate
extension BikeSyncViewModel: MultipeerRadioDelegate {
    public func radioManager(_ manager: MultipeerRadioManager, didChangeState state: MCSessionState, peerName: String?) {
        if state == .connected, let name = peerName {
            locationManager.resetDGPSCalibration()
            locationManager.setBLEProximityRangingActive(!manager.isVirtualPartnerActive)
            if !manager.isVirtualPartnerActive {
                audioManager.isLoopbackTestEnabled = false
                broadcastCurrentTelemetry()
            }
            // If user selected Live Bike Call mode, automatically activate the hands-free voice call upon pairing
            if settings.intercomMode == .liveBikeCall && !audioManager.isOpenMicEnabled {
                audioManager.setIntercomOperatingMode(.liveBikeCall)
            }
            recalculatePartnerDisplay()
            showToast("Paired with \(name) ✅")
            if !navManager.ridePlanStops.isEmpty || navManager.currentDestination != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    self?.shareCurrentRidePlanWithPartner()
                }
            }
        } else if state == .notConnected {
            locationManager.setBLEProximityRangingActive(false)
            locationManager.resetDGPSCalibration()
            // Automatically shut down Live Call open mic when unpaired so the iOS orange mic dot turns off
            if audioManager.isOpenMicEnabled {
                audioManager.toggleOpenMic()
            }
            recalculatePartnerDisplay()
            if let name = peerName {
                showToast("\(name) Disconnected")
            }
        }
    }
    
    public func radioManager(_ manager: MultipeerRadioManager, didReceiveTelemetry telemetry: PartnerState) {}
    
    public func radioManager(_ manager: MultipeerRadioManager, didReceiveAudioData data: Data) {
        audioManager.playIncomingAudio(data: data)
    }
    
    public func radioManager(_ manager: MultipeerRadioManager, didReceiveSyncedDestination destination: NavDestination) {
        let start = locationManager.effectiveCoordinate
        navManager.setDestination(destination, from: start)
        showToast("Partner Synced Route: \(destination.name)")
    }
    
    public func radioManager(_ manager: MultipeerRadioManager, didReceiveSyncedRidePlan plan: SharedRidePlan) {
        let start = locationManager.effectiveCoordinate
        navManager.applySharedRidePlan(plan, from: start)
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
    
    public func radioManagerDidReceiveSideBySideCalibrationRequest(_ manager: MultipeerRadioManager) {
        calibrateSideBySideZeroDistance(broadcastToPartner: false)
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
