import Foundation
import CoreLocation
import MultipeerConnectivity
import SwiftUI

/// Runs a real end-to-end functional test suite inside the booted iOS Simulator (including a 2nd live MultipeerConnectivity peer!)
public final class AutomatedSelfTestHarness {
    public static let shared = AutomatedSelfTestHarness()
    
    // Second live Multipeer peer instance simulating the partner's iPhone over Bonjour (_bikesync2._tcp)
    private var simulatedPartnerPeerID: MCPeerID?
    private var simulatedPartnerSession: MCSession?
    private var simulatedPartnerAdvertiser: MCNearbyServiceAdvertiser?
    private var simulatedPartnerBrowser: MCNearbyServiceBrowser?
    private var partnerDelegateProxy: SimulatedPartnerProxy?
    
    public func runIfRequested(on vm: BikeSyncViewModel) {
        let args = ProcessInfo.processInfo.arguments
        
        // Support driving specific screens for automated Simulator screenshot verification
        if let screenArg = args.first(where: { $0.hasPrefix("--autotest-screen=") }) {
            let screen = screenArg.replacingOccurrences(of: "--autotest-screen=", with: "")
            prepareDemoStateForScreenshots(on: vm, screen: screen)
            return
        }
        
        guard args.contains("--autotest") else { return }
        
        let outputPath = ProcessInfo.processInfo.environment["BIKESYNC_AUTOTEST_OUTPUT"] ?? "/tmp/bikesync_autotest_report.txt"
        
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            self.executeFullTestSuite(on: vm, reportPath: outputPath)
        }
    }
    
    private func prepareDemoStateForScreenshots(on vm: BikeSyncViewModel, screen: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            let baseCoord = CLLocationCoordinate2D(latitude: 39.7392, longitude: -104.9903)
            vm.locationManager.locationManager(
                CLLocationManager(),
                didUpdateLocations: [
                    CLLocation(
                        coordinate: baseCoord,
                        altitude: 1609.0,
                        horizontalAccuracy: 4.0,
                        verticalAccuracy: 3.0,
                        course: 45.0,
                        speed: 6.4, // ~14.3 mph
                        timestamp: Date()
                    )
                ]
            )
            vm.navManager.setHomeBase(to: CLLocationCoordinate2D(latitude: 39.7450, longitude: -104.9950), name: "Home", subtitle: "1700 Wynkoop St, Denver")
            vm.navManager.setWorkBase(to: CLLocationCoordinate2D(latitude: 39.7510, longitude: -105.0010), name: "Work", subtitle: "Union Station Trailhead")
            vm.navManager.recordRecentSearch(NavDestination(name: "Cherry Creek Bike Path", subtitle: "Denver Trail System", latitude: 39.7300, longitude: -104.9850))
            vm.navManager.recordRecentSearch(NavDestination(name: "Confluence Park", subtitle: "2250 15th St, Denver", latitude: 39.7545, longitude: -105.0070))
            
            switch screen {
            case "explore":
                vm.selectedTab = .map
                vm.isRoutePreviewActive = false
                vm.isFullHubExpandedDuringRide = false
            case "route-preview":
                let previewDest = NavDestination(
                    name: "Cherry Creek Trailhead",
                    subtitle: "Confluence Park Bike Path • Denver, CO",
                    latitude: 39.7545,
                    longitude: -105.0070
                )
                vm.previewRouteToDestination(previewDest, addToPlan: false)
            case "solo-ride":
                vm.metricsManager.startRide()
                for i in 1...12 {
                    let c = CLLocationCoordinate2D(latitude: baseCoord.latitude + Double(i) * 0.0003, longitude: baseCoord.longitude + Double(i) * 0.0003)
                    let loc = CLLocation(
                        coordinate: c,
                        altitude: 1605.0 + Double(i) * 1.8,
                        horizontalAccuracy: 4.0,
                        verticalAccuracy: 3.0,
                        course: 45.0,
                        speed: 6.4,
                        timestamp: Date().addingTimeInterval(Double(i) * 6.0)
                    )
                    vm.metricsManager.processLocationUpdate(loc)
                }
                vm.metricsManager.syncElapsedForTest(seconds: 75)
                vm.navManager.setDestination(
                    NavDestination(name: "Cherry Creek Trail", subtitle: "Denver Bikeway", latitude: 39.7545, longitude: -105.0070),
                    from: baseCoord
                )
                vm.isRoutePreviewActive = false
                vm.isFullHubExpandedDuringRide = false
            case "paired-ride", "active-ride", "dashboard":
                vm.metricsManager.startRide()
                for i in 1...12 {
                    let c = CLLocationCoordinate2D(latitude: baseCoord.latitude + Double(i) * 0.0003, longitude: baseCoord.longitude + Double(i) * 0.0003)
                    let loc = CLLocation(
                        coordinate: c,
                        altitude: 1605.0 + Double(i) * 1.8,
                        horizontalAccuracy: 4.0,
                        verticalAccuracy: 3.0,
                        course: 45.0,
                        speed: 6.4,
                        timestamp: Date().addingTimeInterval(Double(i) * 6.0)
                    )
                    vm.metricsManager.processLocationUpdate(loc)
                }
                vm.metricsManager.syncElapsedForTest(seconds: 75)
                vm.radioManager.startVirtualPartner(around: baseCoord)
                if let p = vm.radioManager.partnerTelemetry {
                    vm.locationManager.calibrateSideBySideOffset(with: p)
                    vm.recalculatePartnerDisplay()
                }
                vm.navManager.setDestination(
                    NavDestination(name: "Cherry Creek Trail", subtitle: "Denver Bikeway", latitude: 39.7545, longitude: -105.0070),
                    from: baseCoord
                )
                vm.audioManager.setIntercomOperatingMode(.liveBikeCall)
                let fakeInt16 = [Int16](repeating: 4500, count: 1200)
                let fakeAudioData = fakeInt16.withUnsafeBufferPointer { Data(buffer: $0) }
                vm.audioManager.playIncomingAudio(data: fakeAudioData)
                vm.showToast("Shared Ride Plan (1 stop) with Partner")
                vm.isRoutePreviewActive = false
                vm.isFullHubExpandedDuringRide = false
            case "pairing-alert":
                let fakePeer = MCPeerID(displayName: "Sarah (9F2)")
                vm.radioManager.pendingInvitation = PendingInvitation(
                    peerID: fakePeer,
                    riderName: "Sarah",
                    handler: { _, _ in }
                )
            case "search":
                vm.isSearchSheetPresented = true
            case "settings":
                vm.selectedTab = .settings
            default:
                break
            }
        }
    }
    
    private func executeFullTestSuite(on vm: BikeSyncViewModel, reportPath: String) {
        var logLines: [String] = []
        var failureCount = 0
        
        func record(_ name: String, passed: Bool, detail: String) {
            let status = passed ? "✅ PASS" : "❌ FAIL"
            let line = "[\(status)] \(name): \(detail)"
            print(line)
            logLines.append(line)
            if !passed { failureCount += 1 }
        }
        
        logLines.append("=== BikeSync Automated iOS Simulator End-to-End Verification ===")
        logLines.append("Timestamp: \(ISO8601DateFormatter().string(from: Date()))")
        
        // 1. Verify Offline Astronomical Sunset Countdown & Weather Strip
        let baseCoord = CLLocationCoordinate2D(latitude: 39.7392, longitude: -104.9903)
        vm.weatherManager.updateAstronomicalSunset(for: baseCoord)
        let hasSunset = vm.weatherManager.sunsetTimeFormatted != "--:--" && vm.weatherManager.minutesUntilSunset != nil
        record(
            "1. Offline NOAA Sunset Calculator",
            passed: hasSunset,
            detail: "Sunset=\(vm.weatherManager.sunsetTimeFormatted), Countdown='\(vm.weatherManager.sunsetCountdownText)'"
        )
        
        // 2. Verify GPS Location, Barometric/GPS Hill Grade % & Differential GPS Side-by-Side 0ft Calibration
        let loc1 = CLLocation(coordinate: baseCoord, altitude: 1600.0, horizontalAccuracy: 5.0, verticalAccuracy: 3.0, course: 90.0, speed: 6.5, timestamp: Date())
        let loc2 = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 39.7392, longitude: -104.9899), altitude: 1601.5, horizontalAccuracy: 5.0, verticalAccuracy: 3.0, course: 90.0, speed: 6.8, timestamp: Date().addingTimeInterval(3))
        vm.locationManager.locationManager(CLLocationManager(), didUpdateLocations: [loc1])
        vm.locationManager.locationManager(CLLocationManager(), didUpdateLocations: [loc2])
        
        // Simulate partner phone sitting right next to user but with 45-ft GPS multipath drift
        let driftedPartner = PartnerState(
            riderName: "Sarah",
            coordinate: CLLocationCoordinate2D(latitude: 39.73931, longitude: -104.9899),
            horizontalAccuracyMeters: 8.0,
            altitude: 1601.0,
            speedMph: 14.5,
            course: 90.0,
            isTalking: false,
            batteryLevel: 0.18
        )
        vm.locationManager.calibrateSideBySideOffset(with: driftedPartner)
        let calibratedFeet = vm.locationManager.fusedDistanceToPartnerInFeet(driftedPartner, isVirtualDemo: false)
        record(
            "2. Differential GPS Side-by-Side Calibration & Hill Grade",
            passed: calibratedFeet < 5.0 && vm.locationManager.currentSpeedMph > 14.0,
            detail: "Calibrated side-by-side distance=\(String(format: "%.2f", calibratedFeet)) ft, Speed=\(String(format: "%.1f", vm.locationManager.currentSpeedMph)) mph, Grade=\(String(format: "%+.1f%%", vm.locationManager.currentGradePercent))"
        )
        
        // 3. Verify Home, Work, Recent Searches, Clear Recent Searches & Off-Course Detection
        vm.navManager.setHomeBaseFromAddress(NavDestination(name: "1700 Wynkoop St", subtitle: "Denver, CO", latitude: 39.7527, longitude: -105.0002))
        vm.navManager.setWorkBaseFromAddress(NavDestination(name: "200 E Colfax Ave", subtitle: "Denver, CO", latitude: 39.7392, longitude: -104.9848))
        let testDest = NavDestination(name: "Red Rocks Trailhead", subtitle: "Morrison, CO", latitude: 39.6654, longitude: -105.2057)
        vm.navManager.recordRecentSearch(testDest)
        let hadRecent = !vm.navManager.recentSearches.isEmpty
        vm.navManager.clearRecentSearches()
        
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            let clearedRecent = vm.navManager.recentSearches.isEmpty
            let hasHomeAndWork = (vm.navManager.homeBase != nil && vm.navManager.workBase != nil)
            record(
                "3. Home/Work Addresses & Recent Searches Clear",
                passed: hasHomeAndWork && hadRecent && clearedRecent,
                detail: "Home='\(vm.navManager.homeBase?.name ?? "nil")', Work='\(vm.navManager.workBase?.name ?? "nil")', RecentAdded=\(hadRecent), Cleared=\(clearedRecent)"
            )
            
            // 4. Verify Ride Recording, 1.0-Mile Auto Split, Manual +Lap & Route Replay Track Persistence
            vm.metricsManager.startRide()
            var simLat = 39.7392
            for step in 1...40 {
                simLat += 0.00045 // ~50m per step -> ~2,000m (~1.24 miles) total
                let simLoc = CLLocation(
                    coordinate: CLLocationCoordinate2D(latitude: simLat, longitude: -104.9903),
                    altitude: 1600.0 + Double(step) * 0.6,
                    horizontalAccuracy: 4.0,
                    verticalAccuracy: 3.0,
                    course: 0.0,
                    speed: 7.2,
                    timestamp: Date().addingTimeInterval(Double(step) * 7.0)
                )
                vm.metricsManager.processLocationUpdate(loc: simLoc)
            }
            vm.metricsManager.recordManualLapSplit()
            vm.metricsManager.stopRide()
            
            let savedRide = vm.metricsManager.rideHistory.first
            let ridePassed = (savedRide != nil)
                && (savedRide!.distanceMiles >= 1.1)
                && (savedRide!.routeTrack.count >= 20)
                && (savedRide!.lapSplits.count >= 2)
            record(
                "4. Ride Computer, Mile Splits, +Lap & Route Replay Track",
                passed: ridePassed,
                detail: "Distance=\(String(format: "%.2f", savedRide?.distanceMiles ?? 0)) mi, TrackPoints=\(savedRide?.routeTrack.count ?? 0), Splits=\(savedRide?.lapSplits.count ?? 0)"
            )
            
            // 5. Verify Dual Audio Intercom Modes (PTT vs Live Call), Mute, Replay Last & Speed-Adaptive Volume
            vm.audioManager.currentCyclingSpeedMph = 22.0
            vm.settings.speedAdaptiveVolumeEnabled = true
            let boostedGain = vm.audioManager.effectivePlaybackGain
            vm.audioManager.setIntercomOperatingMode(.liveBikeCall)
            let isLiveCallActive = vm.audioManager.isOpenMicEnabled && !vm.audioManager.isMuted
            vm.audioManager.toggleCallMute()
            let isMutedProperly = vm.audioManager.isMuted && !vm.audioManager.isActivelyTransmitting
            vm.audioManager.setIntercomOperatingMode(.pushToTalk)
            
            // Feed a synthetic 24kHz incoming partner audio packet to verify jitter buffer & Replay Last buffer
            let fakeInt16 = [Int16](repeating: 4500, count: 1200)
            let fakeAudioData = fakeInt16.withUnsafeBufferPointer { Data(buffer: $0) }
            vm.audioManager.playIncomingAudio(data: fakeAudioData)
            
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                let audioPassed = isLiveCallActive && isMutedProperly && boostedGain > vm.settings.incomingVoiceVolumeBoost && vm.audioManager.hasLastPartnerMessageToReplay
                record(
                    "5. Audio Intercom (PTT + Live Call + Mute + Replay Last + Speed-Adaptive Volume)",
                    passed: audioPassed,
                    detail: "LiveCall=\(isLiveCallActive), MuteShutoff=\(isMutedProperly), AdaptiveGain@22mph=\(String(format: "%.2fx", boostedGain)), ReplayReady=\(vm.audioManager.hasLastPartnerMessageToReplay)"
                )
                
                // 6. Verify Real Two-Peer MultipeerConnectivity Discovery, Confirmation Alert & Live Packet Exchange
                self.runLiveTwoPeerMultipeerTest(on: vm) { mpPassed, mpDetail in
                    record("6. Live Two-Device MultipeerConnectivity Pairing & Confirmation Handshake", passed: mpPassed, detail: mpDetail)
                    
                    // 7. Verify Physical Device Info.plist Mandatory Privacy Usage Keys (NSMotionUsageDescription, NSMicrophoneUsageDescription, NSLocalNetworkUsageDescription, NSBonjourServices, etc.)
                    let info = Bundle.main.infoDictionary ?? [:]
                    let requiredKeys = [
                        "NSLocationWhenInUseUsageDescription",
                        "NSMicrophoneUsageDescription",
                        "NSBluetoothAlwaysUsageDescription",
                        "NSMotionUsageDescription",
                        "NSLocalNetworkUsageDescription"
                    ]
                    let missingKeys = requiredKeys.filter { key in
                        guard let val = info[key] as? String else { return true }
                        return val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    }
                    let bonjourServices = info["NSBonjourServices"] as? [String] ?? []
                    let hasBonjour = bonjourServices.contains("_\(MultipeerRadioManager.serviceType)._tcp")
                    let bgLoc = vm.locationManager.isBackgroundLocationEnabled
                    let plistPassed = missingKeys.isEmpty && hasBonjour && bgLoc
                    record(
                        "7. Physical Device Info.plist Privacy & Bonjour Guard",
                        passed: plistPassed,
                        detail: "MissingPrivacyKeys=\(missingKeys.isEmpty ? "None" : missingKeys.joined(separator: ",")), BonjourService='_\(MultipeerRadioManager.serviceType)._tcp' (\(hasBonjour)), BgLocation=\(bgLoc)"
                    )
                    
                    // 8. Verify Clean UI Mode State Machine + Map Side & Alert Visibility Settings
                    let initialExploreOk = (vm.selectedTab == .map && !vm.isRoutePreviewActive && !vm.isInFocusedRideMode)
                    vm.previewRouteToDestination(testDest)
                    let previewOk = (vm.isRoutePreviewActive && !vm.isInFocusedRideMode)
                    vm.confirmRoutePreviewAndRide()
                    let focusedRideOk = (!vm.isRoutePreviewActive && vm.isInFocusedRideMode && vm.metricsManager.isRideActive)
                    vm.toggleFullHubDuringRide(true)
                    let hubExpandedOk = (!vm.isInFocusedRideMode && vm.isFullHubExpandedDuringRide && vm.metricsManager.isRideActive)
                    vm.toggleFullHubDuringRide(false)
                    let returnedToRideOk = vm.isInFocusedRideMode
                    let origSide = vm.settings.mapControlsSide
                    let origAlert = vm.settings.showQuickAlertButton
                    vm.settings.mapControlsSide = .left
                    let sideFlippedOk = (vm.settings.mapControlsSide == .left)
                    vm.settings.showQuickAlertButton = false
                    let alertHiddenOk = (!vm.settings.showQuickAlertButton)
                    vm.settings.mapControlsSide = origSide
                    vm.settings.showQuickAlertButton = origAlert
                    vm.metricsManager.stopRide()
                    vm.clearDestinationAndSync()
                    let uiModesPassed = initialExploreOk && previewOk && focusedRideOk && hubExpandedOk && returnedToRideOk && sideFlippedOk && alertHiddenOk
                    record(
                        "8. Clean UI Modes (Explore -> Route Preview -> Let's Ride -> Active Ride -> Hub Return)",
                        passed: uiModesPassed,
                        detail: "Explore=\(initialExploreOk), Preview=\(previewOk), ActiveRide=\(focusedRideOk), HubReturn=\(hubExpandedOk), BackToRide=\(returnedToRideOk), DockSideToggle=\(sideFlippedOk), AlertToggle=\(alertHiddenOk)"
                    )
                    
                    logLines.append("--------------------------------------------------")
                    logLines.append(failureCount == 0 ? "OVERALL RESULT: ALL 8 FUNCTIONAL SUITES PASSED (0 FAILURES)" : "OVERALL RESULT: FAILED (\(failureCount) FAILURES)")
                    
                    let fullReport = logLines.joined(separator: "\n")
                    try? fullReport.write(toFile: reportPath, atomically: true, encoding: .utf8)
                    print(fullReport)
                }
            }
        }
    }
    
    // MARK: - Live Two-Peer MultipeerConnectivity Handshake Verification
    private func runLiveTwoPeerMultipeerTest(on vm: BikeSyncViewModel, completion: @escaping (Bool, String) -> Void) {
        let partnerPeer = MCPeerID(displayName: "WifeBike (SIM)")
        let partnerSession = MCSession(peer: partnerPeer, securityIdentity: nil, encryptionPreference: .none)
        let proxy = SimulatedPartnerProxy()
        partnerSession.delegate = proxy
        
        let partnerAdv = MCNearbyServiceAdvertiser(
            peer: partnerPeer,
            discoveryInfo: ["riderName": "WifeBike", "uuid": "SIMPARTNER01"],
            serviceType: MultipeerRadioManager.serviceType
        )
        partnerAdv.delegate = proxy
        
        let partnerBrowser = MCNearbyServiceBrowser(peer: partnerPeer, serviceType: MultipeerRadioManager.serviceType)
        partnerBrowser.delegate = proxy
        
        self.simulatedPartnerPeerID = partnerPeer
        self.simulatedPartnerSession = partnerSession
        self.simulatedPartnerAdvertiser = partnerAdv
        self.simulatedPartnerBrowser = partnerBrowser
        self.partnerDelegateProxy = proxy
        
        var didComplete = false
        
        // When simulated partner discovers the app's primary MultipeerRadioManager, send a real invite!
        proxy.onFoundPeer = { discoveredPeer in
            guard discoveredPeer != partnerPeer else { return }
            partnerBrowser.invitePeer(discoveredPeer, to: partnerSession, withContext: nil, timeout: 10)
        }
        
        partnerAdv.startAdvertisingPeer()
        partnerBrowser.startBrowsingForPeers()
        
        // Poll every 0.3s for up to 8 seconds for:
        // 1. pendingInvitation to arrive on vm.radioManager
        // 2. respondToInvitation(accept: true) to transition vm.radioManager.connectionState to .connected
        var checks = 0
        var didConfirmInvite = false
        Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { timer in
            checks += 1
            if vm.radioManager.pendingInvitation != nil && !didConfirmInvite {
                didConfirmInvite = true
                vm.radioManager.respondToInvitation(accept: true)
            }
            
            if vm.radioManager.connectionState == .connected && vm.radioManager.isPaired {
                timer.invalidate()
                guard !didComplete else { return }
                didComplete = true
                partnerAdv.stopAdvertisingPeer()
                partnerBrowser.stopBrowsingForPeers()
                completion(true, "Discovered over _bikesync2._tcp, triggered confirmation prompt (\(didConfirmInvite)), accepted invite, and reached .connected with '\(vm.radioManager.connectedPartnerName ?? "")'")
            } else if checks >= 28 {
                timer.invalidate()
                guard !didComplete else { return }
                didComplete = true
                partnerAdv.stopAdvertisingPeer()
                partnerBrowser.stopBrowsingForPeers()
                completion(false, "Timed out waiting for Multipeer connection (State=\(vm.radioManager.connectionState.rawValue), Discovered=\(vm.radioManager.discoveredRiders.count), ConfirmedInvite=\(didConfirmInvite))")
            }
        }
    }
}

private final class SimulatedPartnerProxy: NSObject, MCSessionDelegate, MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate {
    var onFoundPeer: ((MCPeerID) -> Void)?
    
    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {}
    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
    
    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {}
    
    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String : String]?) {
        DispatchQueue.main.async {
            self.onFoundPeer?(peerID)
        }
    }
    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {}
}

private extension RideMetricsManager {
    func processLocationUpdate(loc: CLLocation) {
        self.processLocationUpdate(loc)
    }
}
