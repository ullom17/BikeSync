import Foundation
import MultipeerConnectivity
import CoreLocation
import AVFoundation
import UIKit
import OSLog

private let logger = Logger(subsystem: "com.bikesync.app", category: "MultipeerRadioManager")

public struct DiscoveredRider: Identifiable, Equatable {
    public var id: String { peerID.displayName }
    public let peerID: MCPeerID
    public let riderName: String
    public let deviceUUID: String
    public let discoveredAt: Date
}

public struct PendingInvitation: Identifiable {
    public let id = UUID()
    public let peerID: MCPeerID
    public let riderName: String
    public let handler: (Bool, MCSession?) -> Void
}

public protocol MultipeerRadioDelegate: AnyObject {
    func radioManager(_ manager: MultipeerRadioManager, didChangeState state: MCSessionState, peerName: String?)
    func radioManager(_ manager: MultipeerRadioManager, didReceiveTelemetry telemetry: PartnerState)
    func radioManager(_ manager: MultipeerRadioManager, didReceiveAudioData data: Data)
    func radioManager(_ manager: MultipeerRadioManager, didReceiveSyncedDestination destination: NavDestination)
    func radioManager(_ manager: MultipeerRadioManager, didReceiveSyncedRidePlan plan: SharedRidePlan)
    func radioManagerDidReceiveClearDestination(_ manager: MultipeerRadioManager)
    func radioManagerDidLosePartner(_ manager: MultipeerRadioManager, lastCoordinate: CLLocationCoordinate2D?, lastDistanceFeet: Double?)
    func radioManager(_ manager: MultipeerRadioManager, didReceiveQuickPing alert: QuickAlertPing, from sender: String)
    func radioManagerDidReceiveSideBySideCalibrationRequest(_ manager: MultipeerRadioManager)
}

public final class MultipeerRadioManager: NSObject, ObservableObject {
    // Fresh Bonjour service channel so iOS mDNSResponder never collides with cached ghost peer records from older builds
    public static let serviceType = "bikesync2"
    private let riderNameKey = "com.bikesync.riderName"
    private let deviceUUIDKey = "com.bikesync.deviceUUID"
    private let savedPartnersKey = "com.bikesync.savedPartners.v2"
    private let archivedPeerIDKey = "com.bikesync.archivedPeerID.v3"
    private let archivedPeerNameKey = "com.bikesync.archivedPeerName.v3"
    
    public let myDeviceUUID: String
    
    @Published public var myRiderName: String {
        didSet {
            UserDefaults.standard.set(myRiderName, forKey: riderNameKey)
        }
    }
    
    @Published public private(set) var discoveredRiders: [DiscoveredRider] = []
    @Published public var savedPartners: [SavedPartner] = []
    @Published public private(set) var connectedPeer: MCPeerID?
    @Published public private(set) var connectedPartnerName: String?
    @Published public private(set) var connectionState: MCSessionState = .notConnected
    @Published public private(set) var pairingStatusMessage: String = "Scanning for nearby cyclists..."
    @Published public private(set) var partnerTelemetry: PartnerState?
    @Published public private(set) var lastKnownPartnerCoordinate: CLLocationCoordinate2D?
    @Published public private(set) var lastKnownPartnerDistanceFeet: Double?
    @Published public var pendingInvitation: PendingInvitation?
    /// Defaults to false so one side initiates and the other side explicitly confirms ("Accept & Pair" / "Decline")
    @Published public var autoAcceptInvitations: Bool = false
    @Published public private(set) var isVirtualPartnerActive: Bool = false
    
    public weak var delegate: MultipeerRadioDelegate?
    
    private var myPeerID: MCPeerID!
    private var session: MCSession!
    private var advertiser: MCNearbyServiceAdvertiser!
    private var browser: MCNearbyServiceBrowser!
    
    private let speechSynthesizer = AVSpeechSynthesizer()
    private var virtualPartnerTimer: Timer?
    private var virtualPartnerAngle: Double = 0.0
    private var lastBaseCoord: CLLocationCoordinate2D?
    private var lastInviteSentTimestamp: TimeInterval = 0
    private var peerDisplayNamesByPeerID: [MCPeerID: String] = [:]
    /// Only true after a real connection succeeds in this session, so initial pairing never collides with background auto-invites
    private var hasConnectedOnceThisSession: Bool = false
    
    public var isPaired: Bool {
        connectionState == .connected || isVirtualPartnerActive
    }
    
    public override init() {
        if let existingUUID = UserDefaults.standard.string(forKey: deviceUUIDKey), !existingUUID.isEmpty {
            self.myDeviceUUID = existingUUID
        } else {
            let newUUID = String(UUID().uuidString.prefix(6)).uppercased()
            UserDefaults.standard.set(newUUID, forKey: deviceUUIDKey)
            self.myDeviceUUID = newUUID
        }
        
        let savedName = UserDefaults.standard.string(forKey: riderNameKey)
        let defaultName: String
        if let saved = savedName, !saved.trimmingCharacters(in: .whitespaces).isEmpty {
            defaultName = saved
        } else {
            let suffix = Int.random(in: 10...99)
            defaultName = "Rider \(suffix)"
            UserDefaults.standard.set(defaultName, forKey: riderNameKey)
        }
        self.myRiderName = defaultName
        super.init()
        
        speechSynthesizer.usesApplicationAudioSession = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
        
        loadSavedPartners()
        setupMultipeerSession(withName: defaultName, forceNewPeerID: false)
    }
    
    // MARK: - Saved / Trusted Partners Persistence
    private func loadSavedPartners() {
        if let data = UserDefaults.standard.data(forKey: savedPartnersKey),
           let decoded = try? JSONDecoder().decode([SavedPartner].self, from: data) {
            self.savedPartners = decoded
        }
    }
    
    private func persistSavedPartners() {
        if let encoded = try? JSONEncoder().encode(savedPartners) {
            UserDefaults.standard.set(encoded, forKey: savedPartnersKey)
        }
    }
    
    public func registerSavedPartner(displayName: String) {
        let clean = cleanDisplayName(displayName)
        DispatchQueue.main.async {
            if let idx = self.savedPartners.firstIndex(where: { $0.displayName == clean }) {
                self.savedPartners[idx].lastConnectedDate = Date()
            } else {
                let partner = SavedPartner(displayName: clean, lastConnectedDate: Date(), autoReconnect: true)
                self.savedPartners.insert(partner, at: 0)
            }
            self.persistSavedPartners()
        }
    }
    
    public func toggleAutoReconnect(for partner: SavedPartner) {
        if let idx = savedPartners.firstIndex(where: { $0.id == partner.id }) {
            savedPartners[idx].autoReconnect.toggle()
            persistSavedPartners()
        }
    }
    
    public func removeSavedPartner(_ partner: SavedPartner) {
        savedPartners.removeAll { $0.id == partner.id }
        persistSavedPartners()
    }
    
    public func isTrustedAutoReconnectPartner(_ displayName: String) -> Bool {
        let clean = cleanDisplayName(displayName)
        return savedPartners.contains { $0.displayName == clean && $0.autoReconnect }
    }
    
    private func cleanDisplayName(_ raw: String) -> String {
        if let range = raw.range(of: " (") {
            return String(raw[..<range.lowerBound])
        }
        return raw
    }
    
    // MARK: - Stable Archived MCPeerID (Apple Recommended Best Practice)
    private func loadOrCreatePeerID(forName safeName: String, forceNew: Bool) -> MCPeerID {
        // Pure ASCII display name with short hardware tag so two phones with the same name or Apple ID never collide
        let targetDisplayName = "\(safeName) (\(myDeviceUUID.prefix(3)))"
        
        if !forceNew,
           let savedDisplayName = UserDefaults.standard.string(forKey: archivedPeerNameKey),
           savedDisplayName == targetDisplayName,
           let data = UserDefaults.standard.data(forKey: archivedPeerIDKey),
           let unarchived = try? NSKeyedUnarchiver.unarchivedObject(ofClass: MCPeerID.self, from: data) {
            return unarchived
        }
        
        let newPeer = MCPeerID(displayName: targetDisplayName)
        if let archived = try? NSKeyedArchiver.archivedData(withRootObject: newPeer, requiringSecureCoding: true) {
            UserDefaults.standard.set(archived, forKey: archivedPeerIDKey)
            UserDefaults.standard.set(targetDisplayName, forKey: archivedPeerNameKey)
        }
        return newPeer
    }
    
    // MARK: - Session Lifecycle
    private func setupMultipeerSession(withName name: String, forceNewPeerID: Bool) {
        let safeName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Cyclist" : name
        self.myPeerID = loadOrCreatePeerID(forName: safeName, forceNew: forceNewPeerID)
        
        self.session = MCSession(peer: myPeerID, securityIdentity: nil, encryptionPreference: .none)
        self.session.delegate = self
        
        self.advertiser = MCNearbyServiceAdvertiser(
            peer: myPeerID,
            discoveryInfo: ["riderName": safeName, "uuid": myDeviceUUID],
            serviceType: Self.serviceType
        )
        self.advertiser.delegate = self
        
        self.browser = MCNearbyServiceBrowser(peer: myPeerID, serviceType: Self.serviceType)
        self.browser.delegate = self
        
        startServices()
    }
    
    public func updateRiderName(_ newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != myRiderName else { return }
        stopServices()
        myRiderName = trimmed
        discoveredRiders.removeAll()
        setupMultipeerSession(withName: trimmed, forceNewPeerID: true)
    }
    
    public func startServices() {
        advertiser?.startAdvertisingPeer()
        browser?.startBrowsingForPeers()
        DispatchQueue.main.async {
            if !self.isPaired && self.connectionState == .notConnected {
                self.pairingStatusMessage = self.discoveredRiders.isEmpty
                    ? "Scanning for nearby cyclists..."
                    : "Found \(self.discoveredRiders.count) cyclist\(self.discoveredRiders.count == 1 ? "" : "s") nearby — tap Pair on ONE phone"
            }
        }
        logger.info("Multipeer radio advertising & scanning as \(self.myPeerID.displayName)")
    }
    
    public func stopServices() {
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        session?.disconnect()
    }
    
    @objc private func handleAppWillEnterForeground() {
        if !isPaired && connectionState == .notConnected {
            restartDiscoveryServices()
        }
    }
    
    /// Restarts Bonjour advertiser & browser without tearing down the active MCSession
    private func restartDiscoveryServices() {
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self = self, !self.isPaired else { return }
            self.startServices()
        }
    }
    
    /// Full clean radio reset: stops advertiser & browser, disconnects session, creates fresh session+advertiser+browser together
    public func rescanForRiders() {
        lastInviteSentTimestamp = 0
        hasConnectedOnceThisSession = false
        stopServices()
        discoveredRiders.removeAll()
        connectionState = .notConnected
        connectedPeer = nil
        connectedPartnerName = nil
        pairingStatusMessage = "Resetting radio & scanning for nearby bikes..."
        
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self = self else { return }
            self.setupMultipeerSession(withName: self.myRiderName, forceNewPeerID: true)
        }
    }
    
    /// Sends a single clean invitation without tearing down the active MCSession
    public func connectToRider(_ rider: DiscoveredRider) {
        if isVirtualPartnerActive {
            stopVirtualPartner()
        }
        guard !session.connectedPeers.contains(rider.peerID) else { return }
        
        // Ignore duplicate tap if an invitation was already sent in the last 4 seconds
        let now = Date().timeIntervalSince1970
        if connectionState == .connecting && (now - lastInviteSentTimestamp) < 4.0 {
            return
        }
        
        lastInviteSentTimestamp = now
        peerDisplayNamesByPeerID[rider.peerID] = rider.riderName
        
        DispatchQueue.main.async {
            self.connectionState = .connecting
            self.connectedPartnerName = rider.riderName
            self.pairingStatusMessage = "Waiting for \(rider.riderName) to tap 'Accept & Pair'..."
        }
        registerSavedPartner(displayName: rider.riderName)
        browser.invitePeer(rider.peerID, to: session, withContext: nil, timeout: 25)
    }
    
    public func respondToInvitation(accept: Bool) {
        guard let invite = pendingInvitation else { return }
        let cleanName = peerDisplayNamesByPeerID[invite.peerID] ?? cleanDisplayName(invite.peerID.displayName)
        if accept {
            if isVirtualPartnerActive { stopVirtualPartner() }
            connectionState = .connecting
            connectedPartnerName = cleanName
            pairingStatusMessage = "Step 2/3: Accepted \(cleanName) — opening link..."
            registerSavedPartner(displayName: cleanName)
            invite.handler(true, session)
        } else {
            invite.handler(false, nil)
        }
        pendingInvitation = nil
    }
    
    public func disconnectPartner() {
        hasConnectedOnceThisSession = false
        if isVirtualPartnerActive {
            stopVirtualPartner()
            return
        }
        session.disconnect()
        DispatchQueue.main.async {
            self.connectionState = .notConnected
            self.connectedPeer = nil
            self.connectedPartnerName = nil
            self.partnerTelemetry = nil
            self.lastKnownPartnerCoordinate = nil
            self.pairingStatusMessage = self.discoveredRiders.isEmpty
                ? "Unpaired • Scanning for nearby cyclists..."
                : "Found \(self.discoveredRiders.count) cyclist\(self.discoveredRiders.count == 1 ? "" : "s") nearby — tap Pair"
            self.delegate?.radioManager(self, didChangeState: .notConnected, peerName: nil)
        }
    }
    
    // MARK: - Virtual Partner (Solo Demo / Testing Mode)
    public func startVirtualPartner(around baseCoordinate: CLLocationCoordinate2D) {
        session.disconnect()
        isVirtualPartnerActive = true
        connectionState = .connected
        connectedPartnerName = "Partner (Demo)"
        pairingStatusMessage = "Paired with Partner (Demo) ✅"
        registerSavedPartner(displayName: "Partner (Demo)")
        speakAlert("Demo partner connected.")
        
        virtualPartnerAngle = 0.0
        updateVirtualPartnerPosition(around: baseCoordinate)
        
        virtualPartnerTimer?.invalidate()
        virtualPartnerTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            guard let self = self, self.isVirtualPartnerActive else { return }
            self.virtualPartnerAngle += 0.25
            let center = self.lastBaseCoord ?? baseCoordinate
            self.updateVirtualPartnerPosition(around: center)
        }
    }
    
    private func updateVirtualPartnerPosition(around center: CLLocationCoordinate2D) {
        lastBaseCoord = center
        let latOffset = 0.00018 * cos(virtualPartnerAngle)
        let lonOffset = 0.00018 * sin(virtualPartnerAngle)
        let coord = CLLocationCoordinate2D(latitude: center.latitude + latOffset, longitude: center.longitude + lonOffset)
        let state = PartnerState(
            riderName: "Partner (Demo)",
            coordinate: coord,
            horizontalAccuracyMeters: 4.0,
            altitude: 1600,
            speedMph: 11.4 + sin(virtualPartnerAngle) * 1.8,
            course: (virtualPartnerAngle.toDegrees()).truncatingRemainder(dividingBy: 360),
            isTalking: false,
            batteryLevel: 0.88
        )
        DispatchQueue.main.async {
            self.partnerTelemetry = state
            self.lastKnownPartnerCoordinate = coord
            self.delegate?.radioManager(self, didReceiveTelemetry: state)
        }
    }
    
    public func stopVirtualPartner() {
        virtualPartnerTimer?.invalidate()
        virtualPartnerTimer = nil
        isVirtualPartnerActive = false
        connectionState = .notConnected
        connectedPartnerName = nil
        partnerTelemetry = nil
        lastKnownPartnerCoordinate = nil
        pairingStatusMessage = "Scanning for nearby cyclists..."
    }
    
    public func setVirtualPartnerTalking(_ talking: Bool) {
        guard isVirtualPartnerActive, let current = partnerTelemetry else { return }
        let updated = PartnerState(
            riderName: current.riderName,
            coordinate: current.coordinate,
            horizontalAccuracyMeters: current.horizontalAccuracyMeters,
            altitude: current.altitude,
            speedMph: current.speedMph,
            course: current.course,
            isTalking: talking,
            batteryLevel: current.batteryLevel
        )
        DispatchQueue.main.async {
            self.partnerTelemetry = updated
        }
    }
    
    // MARK: - Broadcasting & Ride Plan Sync
    public func sendQuickPing(_ alert: QuickAlertPing) {
        if isVirtualPartnerActive {
            speakAlert("Sent alert: \(alert.rawValue)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                guard let self = self, self.isVirtualPartnerActive else { return }
                self.speakAlert("Partner says: All good, keep rolling.")
                self.delegate?.radioManager(self, didReceiveQuickPing: .allGood, from: "Partner (Demo)")
            }
            return
        }
        guard !session.connectedPeers.isEmpty else { return }
        sendMessage(.quickPing(sender: myRiderName, alert: alert))
    }
    
    public func broadcastRidePlan(stops: [NavDestination], activeIndex: Int) {
        guard !stops.isEmpty else { return }
        if isVirtualPartnerActive {
            speakAlert("Shared ride plan with Demo Partner.")
            return
        }
        guard !session.connectedPeers.isEmpty else { return }
        let plan = SharedRidePlan(senderName: myRiderName, stops: stops, activeStopIndex: activeIndex)
        sendMessage(.syncRidePlan(plan))
    }
    
    public func broadcastTelemetry(_ telemetry: PartnerState) {
        lastBaseCoord = telemetry.coordinate
        guard !session.connectedPeers.isEmpty else { return }
        sendMessage(.telemetry(telemetry))
    }
    
    public func broadcastDestination(_ destination: NavDestination) {
        guard !session.connectedPeers.isEmpty else { return }
        sendMessage(.setDestination(destination))
    }
    
    public func broadcastClearDestination() {
        guard !session.connectedPeers.isEmpty else { return }
        sendMessage(.clearDestination)
    }
    
    public func broadcastSideBySideCalibration() {
        guard !session.connectedPeers.isEmpty else { return }
        sendMessage(.calibrateSideBySide)
    }
    
    private func sendMessage(_ message: BikeSyncMessage) {
        do {
            let data = try JSONEncoder().encode(message)
            try session.send(data, toPeers: session.connectedPeers, with: .reliable)
        } catch {
            logger.error("Failed to send message: \(error.localizedDescription)")
        }
    }
    
    public func broadcastAudioChunk(_ audioData: Data) {
        guard !session.connectedPeers.isEmpty else { return }
        do {
            try session.send(audioData, toPeers: session.connectedPeers, with: .unreliable)
        } catch {
            logger.error("Failed to send audio chunk: \(error.localizedDescription)")
        }
    }
    
    public func updateLastKnownDistance(_ feet: Double?) {
        self.lastKnownPartnerDistanceFeet = feet
    }
    
    public func speakAlert(_ text: String) {
        guard AppSettingsManager.shared.voicePromptsEnabled else { return }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = 0.52
        utterance.volume = 1.0
        speechSynthesizer.speak(utterance)
    }
}

// MARK: - MCSessionDelegate
extension MultipeerRadioManager: MCSessionDelegate {
    public func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        DispatchQueue.main.async {
            let cleanName = self.peerDisplayNamesByPeerID[peerID] ?? self.cleanDisplayName(peerID.displayName)
            
            switch state {
            case .connected:
                let wasAlreadyConnected = (self.connectionState == .connected && self.connectedPeer == peerID)
                self.hasConnectedOnceThisSession = true
                self.connectionState = .connected
                self.connectedPeer = peerID
                self.connectedPartnerName = cleanName
                self.pairingStatusMessage = "Step 3/3: Paired with \(cleanName) ✅"
                self.registerSavedPartner(displayName: cleanName)
                if !wasAlreadyConnected {
                    self.speakAlert("Connected to \(cleanName)")
                    self.delegate?.radioManager(self, didChangeState: .connected, peerName: cleanName)
                }
                
            case .connecting:
                if self.session.connectedPeers.isEmpty {
                    self.connectionState = .connecting
                    self.connectedPartnerName = cleanName
                    self.pairingStatusMessage = "Step 2/3: Opening direct radio link with \(cleanName)..."
                }
                
            case .notConnected:
                // If another peer ID in the session is still actively connected, keep the active connection alive
                if let activePeer = self.session.connectedPeers.first {
                    self.connectionState = .connected
                    self.connectedPeer = activePeer
                    let activeName = self.peerDisplayNamesByPeerID[activePeer] ?? self.cleanDisplayName(activePeer.displayName)
                    self.connectedPartnerName = activeName
                    self.pairingStatusMessage = "Paired with \(activeName) ✅"
                    return
                }
                
                let wasConnected = (self.connectionState == .connected)
                self.connectionState = .notConnected
                self.connectedPeer = nil
                self.connectedPartnerName = nil
                
                if wasConnected {
                    let lastCoord = self.partnerTelemetry?.coordinate
                    let lastDist = self.lastKnownPartnerDistanceFeet
                    self.lastKnownPartnerCoordinate = lastCoord
                    self.partnerTelemetry = nil
                    self.pairingStatusMessage = "Signal dropped — scanning to auto-reconnect..."
                    
                    var alertText = "Partner disconnected."
                    if let dist = lastDist, dist > 15 {
                        alertText += String(format: " Last seen %.0f feet away.", dist)
                    }
                    self.speakAlert(alertText)
                    self.delegate?.radioManagerDidLosePartner(self, lastCoordinate: lastCoord, lastDistanceFeet: lastDist)
                    self.delegate?.radioManager(self, didChangeState: .notConnected, peerName: cleanName)
                    
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                        guard let self = self, !self.isPaired && self.connectionState == .notConnected else { return }
                        self.restartDiscoveryServices()
                    }
                } else {
                    self.pairingStatusMessage = "Handshake didn't complete — tap Reset Radio below, then tap Pair"
                }
                
            @unknown default:
                break
            }
        }
    }
    
    public func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        if let message = try? JSONDecoder().decode(BikeSyncMessage.self, from: data) {
            DispatchQueue.main.async {
                switch message {
                case .telemetry(let telemetry):
                    self.partnerTelemetry = telemetry
                    self.lastKnownPartnerCoordinate = telemetry.coordinate
                    self.delegate?.radioManager(self, didReceiveTelemetry: telemetry)
                case .setDestination(let destination):
                    self.speakAlert("Destination synced: \(destination.name)")
                    self.delegate?.radioManager(self, didReceiveSyncedDestination: destination)
                case .syncRidePlan(let plan):
                    self.speakAlert("\(plan.senderName) shared a ride plan with \(plan.stops.count) stops.")
                    self.delegate?.radioManager(self, didReceiveSyncedRidePlan: plan)
                case .clearDestination:
                    self.delegate?.radioManagerDidReceiveClearDestination(self)
                case .quickPing(let sender, let alert):
                    self.speakAlert("\(sender) says: \(alert.rawValue)")
                    self.delegate?.radioManager(self, didReceiveQuickPing: alert, from: sender)
                case .calibrateSideBySide:
                    self.delegate?.radioManagerDidReceiveSideBySideCalibrationRequest(self)
                default:
                    break
                }
            }
        } else {
            delegate?.radioManager(self, didReceiveAudioData: data)
        }
    }
    
    public func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    public func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    public func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}

// MARK: - MCNearbyServiceAdvertiserDelegate
extension MultipeerRadioManager: MCNearbyServiceAdvertiserDelegate {
    public func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        DispatchQueue.main.async {
            let cleanName = self.peerDisplayNamesByPeerID[peerID] ?? self.cleanDisplayName(peerID.displayName)
            self.peerDisplayNamesByPeerID[peerID] = cleanName
            
            // Only auto-accept if the user explicitly enabled autoAcceptInvitations OR if we were already paired with this partner in this active ride session and are recovering from a brief signal drop
            let isMidRideReconnect = self.hasConnectedOnceThisSession && self.isTrustedAutoReconnectPartner(cleanName)
            
            if self.autoAcceptInvitations || isMidRideReconnect {
                if self.isVirtualPartnerActive { self.stopVirtualPartner() }
                self.connectionState = .connecting
                self.connectedPartnerName = cleanName
                self.pairingStatusMessage = "Reconnecting with \(cleanName)..."
                self.registerSavedPartner(displayName: cleanName)
                invitationHandler(true, self.session)
            } else {
                self.pairingStatusMessage = "Incoming request from \(cleanName) — confirm to pair"
                self.pendingInvitation = PendingInvitation(peerID: peerID, riderName: cleanName, handler: invitationHandler)
            }
        }
    }
    
    public func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        logger.error("Advertiser failed to start: \(error.localizedDescription)")
        DispatchQueue.main.async {
            self.pairingStatusMessage = "Check iOS Settings > BikeSync > Local Network is ON"
        }
    }
}

// MARK: - MCNearbyServiceBrowserDelegate
extension MultipeerRadioManager: MCNearbyServiceBrowserDelegate {
    public func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String : String]?) {
        guard peerID != myPeerID else { return }
        let name = info?["riderName"] ?? cleanDisplayName(peerID.displayName)
        let remoteUUID = info?["uuid"] ?? peerID.displayName
        guard remoteUUID != myDeviceUUID else { return }
        
        let rider = DiscoveredRider(peerID: peerID, riderName: name, deviceUUID: remoteUUID, discoveredAt: Date())
        DispatchQueue.main.async {
            self.peerDisplayNamesByPeerID[peerID] = name
            self.discoveredRiders.removeAll { $0.peerID == peerID || $0.deviceUUID == remoteUUID }
            self.discoveredRiders.append(rider)
            
            if !self.isPaired && self.connectionState == .notConnected {
                self.pairingStatusMessage = "Found \(name) nearby — tap Pair on ONE phone"
            }
            
            // ONLY auto-reconnect in the background if we were ALREADY paired during this ride session and temporarily lost signal!
            // Never auto-fire background invitations at app launch while the user is manually pairing!
            if self.hasConnectedOnceThisSession && !self.isPaired && self.connectionState == .notConnected {
                if self.isTrustedAutoReconnectPartner(name) && self.myDeviceUUID < remoteUUID {
                    self.connectToRider(rider)
                }
            }
        }
    }
    
    public func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        DispatchQueue.main.async {
            self.discoveredRiders.removeAll { $0.peerID == peerID }
            if !self.isPaired && self.connectionState == .notConnected {
                self.pairingStatusMessage = self.discoveredRiders.isEmpty
                    ? "Scanning for nearby cyclists..."
                    : "Found \(self.discoveredRiders.count) cyclist\(self.discoveredRiders.count == 1 ? "" : "s") nearby — tap Pair on ONE phone"
            }
        }
    }
    
    public func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        logger.error("Browser failed to start: \(error.localizedDescription)")
        DispatchQueue.main.async {
            self.pairingStatusMessage = "Check iOS Settings > BikeSync > Local Network is ON"
        }
    }
}
