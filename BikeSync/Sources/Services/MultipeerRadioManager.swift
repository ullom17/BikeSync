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
    public let discoveredAt: Date
}

public struct PendingInvitation: Identifiable {
    public let id = UUID()
    public let peerID: MCPeerID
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
    public static let serviceType = "bikesync"
    private let riderNameKey = "com.bikesync.riderName"
    private let savedPartnersKey = "com.bikesync.savedPartners.v2"
    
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
    @Published public private(set) var partnerTelemetry: PartnerState?
    @Published public private(set) var lastKnownPartnerCoordinate: CLLocationCoordinate2D?
    @Published public private(set) var lastKnownPartnerDistanceFeet: Double?
    @Published public var pendingInvitation: PendingInvitation?
    @Published public var autoAcceptInvitations: Bool = true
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
    
    public var isPaired: Bool {
        connectionState == .connected || isVirtualPartnerActive
    }
    
    public override init() {
        let savedName = UserDefaults.standard.string(forKey: riderNameKey)
        let defaultName: String
        if let saved = savedName, !saved.trimmingCharacters(in: .whitespaces).isEmpty {
            defaultName = saved
        } else {
            let suffix = Int.random(in: 10...99)
            defaultName = "Rider #\(suffix)"
        }
        self.myRiderName = defaultName
        super.init()
        
        loadSavedPartners()
        setupMultipeerSession(withName: defaultName)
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
        DispatchQueue.main.async {
            if let idx = self.savedPartners.firstIndex(where: { $0.displayName == displayName }) {
                self.savedPartners[idx].lastConnectedDate = Date()
            } else {
                let partner = SavedPartner(displayName: displayName, lastConnectedDate: Date(), autoReconnect: true)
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
        savedPartners.contains { $0.displayName == displayName && $0.autoReconnect }
    }
    
    // MARK: - Session Lifecycle
    private func setupMultipeerSession(withName name: String) {
        let safeName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Cyclist" : name
        self.myPeerID = MCPeerID(displayName: safeName)
        
        self.session = MCSession(peer: myPeerID, securityIdentity: nil, encryptionPreference: .none)
        self.session.delegate = self
        
        self.advertiser = MCNearbyServiceAdvertiser(
            peer: myPeerID,
            discoveryInfo: ["riderName": safeName],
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
        setupMultipeerSession(withName: trimmed)
    }
    
    public func startServices() {
        advertiser?.startAdvertisingPeer()
        browser?.startBrowsingForPeers()
        logger.info("Multipeer radio advertising & scanning as \(self.myRiderName)")
    }
    
    public func stopServices() {
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        session?.disconnect()
    }
    
    public func rescanForRiders() {
        discoveredRiders.removeAll()
        browser?.stopBrowsingForPeers()
        advertiser?.stopAdvertisingPeer()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.startServices()
        }
    }
    
    public func connectToRider(_ rider: DiscoveredRider) {
        if isVirtualPartnerActive {
            stopVirtualPartner()
        }
        DispatchQueue.main.async {
            self.connectionState = .connecting
            self.connectedPartnerName = rider.riderName
        }
        registerSavedPartner(displayName: rider.riderName)
        browser.invitePeer(rider.peerID, to: session, withContext: nil, timeout: 15)
    }
    
    public func respondToInvitation(accept: Bool) {
        guard let invite = pendingInvitation else { return }
        if accept {
            if isVirtualPartnerActive { stopVirtualPartner() }
            connectionState = .connecting
            connectedPartnerName = invite.peerID.displayName
            registerSavedPartner(displayName: invite.peerID.displayName)
            invite.handler(true, session)
        } else {
            invite.handler(false, nil)
        }
        pendingInvitation = nil
    }
    
    public func disconnectPartner() {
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
        }
    }
    
    // MARK: - Virtual Partner (Solo Demo / Testing Mode)
    public func startVirtualPartner(around baseCoordinate: CLLocationCoordinate2D) {
        session.disconnect()
        isVirtualPartnerActive = true
        connectionState = .connected
        connectedPartnerName = "Partner (Demo)"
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
    }
    
    public func setVirtualPartnerTalking(_ talking: Bool) {
        guard isVirtualPartnerActive, let current = partnerTelemetry else { return }
        let updated = PartnerState(
            riderName: current.riderName,
            coordinate: current.coordinate,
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
            let previousState = self.connectionState
            self.connectionState = state
            
            if state == .connected {
                self.connectedPeer = peerID
                self.connectedPartnerName = peerID.displayName
                self.registerSavedPartner(displayName: peerID.displayName)
                self.speakAlert("Connected to \(peerID.displayName)")
            } else if state == .notConnected && previousState == .connected {
                let lastCoord = self.partnerTelemetry?.coordinate
                let lastDist = self.lastKnownPartnerDistanceFeet
                self.lastKnownPartnerCoordinate = lastCoord
                self.connectedPeer = nil
                self.connectedPartnerName = nil
                self.partnerTelemetry = nil
                
                var alertText = "Partner disconnected."
                if let dist = lastDist {
                    alertText += String(format: " Last seen %.0f feet away.", dist)
                }
                self.speakAlert(alertText)
                self.delegate?.radioManagerDidLosePartner(self, lastCoordinate: lastCoord, lastDistanceFeet: lastDist)
            }
            self.delegate?.radioManager(self, didChangeState: state, peerName: peerID.displayName)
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
            if self.autoAcceptInvitations || self.isTrustedAutoReconnectPartner(peerID.displayName) {
                if self.isVirtualPartnerActive { self.stopVirtualPartner() }
                self.connectionState = .connecting
                self.connectedPartnerName = peerID.displayName
                self.registerSavedPartner(displayName: peerID.displayName)
                invitationHandler(true, self.session)
            } else {
                self.pendingInvitation = PendingInvitation(peerID: peerID, handler: invitationHandler)
            }
        }
    }
}

// MARK: - MCNearbyServiceBrowserDelegate
extension MultipeerRadioManager: MCNearbyServiceBrowserDelegate {
    public func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String : String]?) {
        let name = info?["riderName"] ?? peerID.displayName
        let rider = DiscoveredRider(peerID: peerID, riderName: name, discoveredAt: Date())
        DispatchQueue.main.async {
            if !self.discoveredRiders.contains(where: { $0.peerID == peerID }) {
                self.discoveredRiders.append(rider)
            }
            if !self.isPaired && self.connectionState == .notConnected && self.isTrustedAutoReconnectPartner(name) {
                if self.myRiderName < name {
                    self.connectToRider(rider)
                }
            }
        }
    }
    
    public func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        DispatchQueue.main.async {
            self.discoveredRiders.removeAll { $0.peerID == peerID }
        }
    }
}
