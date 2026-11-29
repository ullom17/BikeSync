import Foundation
import MultipeerConnectivity
import CoreLocation
import AVFoundation
import OSLog

private let logger = Logger(subsystem: "com.bikesync.app", category: "MultipeerRadioManager")

public protocol MultipeerRadioDelegate: AnyObject {
    func radioManager(_ manager: MultipeerRadioManager, didChangeState state: MCSessionState, peerID: MCPeerID)
    func radioManager(_ manager: MultipeerRadioManager, didReceiveTelemetry telemetry: PartnerState)
    func radioManager(_ manager: MultipeerRadioManager, didReceiveAudioData data: Data)
    func radioManager(_ manager: MultipeerRadioManager, didReceiveSyncedDestination destination: NavDestination)
    func radioManagerDidReceiveClearDestination(_ manager: MultipeerRadioManager)
    func radioManagerDidLosePartner(_ manager: MultipeerRadioManager, lastCoordinate: CLLocationCoordinate2D?, lastDistanceFeet: Double?)
}

public final class MultipeerRadioManager: NSObject, ObservableObject {
    public static let serviceType = "bikesync"
    
    @Published public private(set) var connectedPeer: MCPeerID?
    @Published public private(set) var connectionState: MCSessionState = .notConnected
    @Published public private(set) var partnerTelemetry: PartnerState?
    @Published public private(set) var lastKnownPartnerCoordinate: CLLocationCoordinate2D?
    @Published public private(set) var lastKnownPartnerDistanceFeet: Double?
    
    public weak var delegate: MultipeerRadioDelegate?
    
    private let myPeerID: MCPeerID
    private var session: MCSession!
    private var advertiser: MCNearbyServiceAdvertiser!
    private var browser: MCNearbyServiceBrowser!
    
    private let speechSynthesizer = AVSpeechSynthesizer()
    
    public init(displayName: String = UIDevice.current.name) {
        self.myPeerID = MCPeerID(displayName: displayName)
        super.init()
        
        self.session = MCSession(peer: myPeerID, securityIdentity: nil, encryptionPreference: .none)
        self.session.delegate = self
        
        self.advertiser = MCNearbyServiceAdvertiser(peer: myPeerID, discoveryInfo: nil, serviceType: Self.serviceType)
        self.advertiser.delegate = self
        
        self.browser = MCNearbyServiceBrowser(peer: myPeerID, serviceType: Self.serviceType)
        self.browser.delegate = self
        
        startServices()
    }
    
    public func startServices() {
        advertiser.startAdvertisingPeer()
        browser.startBrowsingForPeers()
        logger.info("Multipeer radio started.")
    }
    
    public func stopServices() {
        advertiser.stopAdvertisingPeer()
        browser.stopBrowsingForPeers()
        session.disconnect()
    }
    
    public func broadcastTelemetry(_ telemetry: PartnerState) {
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
    
    private func speakAlert(_ text: String) {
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
                self.speakAlert("Partner connected.")
            } else if state == .notConnected && previousState == .connected {
                // Partner lost alert!
                let lastCoord = self.partnerTelemetry?.coordinate
                let lastDist = self.lastKnownPartnerDistanceFeet
                self.lastKnownPartnerCoordinate = lastCoord
                self.connectedPeer = nil
                self.partnerTelemetry = nil
                
                var alertText = "Alert: Partner disconnected."
                if let dist = lastDist {
                    alertText += String(format: " Last seen %.0f feet away.", dist)
                }
                self.speakAlert(alertText)
                self.delegate?.radioManagerDidLosePartner(self, lastCoordinate: lastCoord, lastDistanceFeet: lastDist)
            }
            self.delegate?.radioManager(self, didChangeState: state, peerID: peerID)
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
                    self.speakAlert("New destination synced: \(destination.name)")
                    self.delegate?.radioManager(self, didReceiveSyncedDestination: destination)
                case .clearDestination:
                    self.delegate?.radioManagerDidReceiveClearDestination(self)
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
        invitationHandler(true, self.session)
    }
}

// MARK: - MCNearbyServiceBrowserDelegate
extension MultipeerRadioManager: MCNearbyServiceBrowserDelegate {
    public func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String : String]?) {
        browser.invitePeer(peerID, to: self.session, withContext: nil, timeout: 10)
    }
    
    public func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {}
}
