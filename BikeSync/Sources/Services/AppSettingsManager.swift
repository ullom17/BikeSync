import Foundation
import UIKit

public enum MapDisplayStyle: String, Codable, CaseIterable, Identifiable {
    case standard = "Standard Street"
    case hybrid = "Satellite + Trails"
    case satellite = "Pure Satellite"
    
    public var id: String { rawValue }
    
    public var icon: String {
        switch self {
        case .standard: return "map.fill"
        case .hybrid: return "globe.americas.fill"
        case .satellite: return "sparkles"
        }
    }
}

/// Central persistent settings manager for screen wake, audio squelch, alerts, and rider profile
public final class AppSettingsManager: ObservableObject {
    public static let shared = AppSettingsManager()
    
    private let defaults = UserDefaults.standard
    
    @Published public var keepScreenAwake: Bool {
        didSet {
            defaults.set(keepScreenAwake, forKey: "bikesync.keepScreenAwake")
            applyIdleTimer()
        }
    }
    
    @Published public var mapStyle: MapDisplayStyle {
        didSet {
            defaults.set(mapStyle.rawValue, forKey: "bikesync.mapStyle")
        }
    }
    
    @Published public var followHeadingMode: Bool {
        didSet {
            defaults.set(followHeadingMode, forKey: "bikesync.followHeadingMode")
        }
    }
    
    @Published public var partnerDistanceAlertFeet: Double {
        didSet {
            defaults.set(partnerDistanceAlertFeet, forKey: "bikesync.partnerDistanceAlertFeet")
        }
    }
    
    /// Wind-noise gate threshold (0.02 = very sensitive, 0.45 = blocks heavy wind noise in Open Mic mode)
    @Published public var openMicWindGateThreshold: Float {
        didSet {
            defaults.set(openMicWindGateThreshold, forKey: "bikesync.openMicWindGateThreshold")
        }
    }
    
    /// Incoming partner voice volume boost (0.5x to 2.0x)
    @Published public var incomingVoiceVolumeBoost: Float {
        didSet {
            defaults.set(incomingVoiceVolumeBoost, forKey: "bikesync.incomingVoiceVolumeBoost")
        }
    }
    
    @Published public var voicePromptsEnabled: Bool {
        didSet {
            defaults.set(voicePromptsEnabled, forKey: "bikesync.voicePromptsEnabled")
        }
    }
    
    @Published public var walkieChirpEnabled: Bool {
        didSet {
            defaults.set(walkieChirpEnabled, forKey: "bikesync.walkieChirpEnabled")
        }
    }
    
    @Published public var autoPauseEnabled: Bool {
        didSet {
            defaults.set(autoPauseEnabled, forKey: "bikesync.autoPauseEnabled")
        }
    }
    
    @Published public var riderWeightLbs: Double {
        didSet {
            defaults.set(riderWeightLbs, forKey: "bikesync.riderWeightLbs")
        }
    }
    
    public init() {
        self.keepScreenAwake = defaults.object(forKey: "bikesync.keepScreenAwake") as? Bool ?? true
        if let rawStyle = defaults.string(forKey: "bikesync.mapStyle"),
           let style = MapDisplayStyle(rawValue: rawStyle) {
            self.mapStyle = style
        } else {
            self.mapStyle = .standard
        }
        self.followHeadingMode = defaults.object(forKey: "bikesync.followHeadingMode") as? Bool ?? false
        self.partnerDistanceAlertFeet = defaults.object(forKey: "bikesync.partnerDistanceAlertFeet") as? Double ?? 250.0
        self.openMicWindGateThreshold = defaults.object(forKey: "bikesync.openMicWindGateThreshold") as? Float ?? 0.10
        self.incomingVoiceVolumeBoost = defaults.object(forKey: "bikesync.incomingVoiceVolumeBoost") as? Float ?? 1.25
        self.voicePromptsEnabled = defaults.object(forKey: "bikesync.voicePromptsEnabled") as? Bool ?? true
        self.walkieChirpEnabled = defaults.object(forKey: "bikesync.walkieChirpEnabled") as? Bool ?? true
        self.autoPauseEnabled = defaults.object(forKey: "bikesync.autoPauseEnabled") as? Bool ?? true
        self.riderWeightLbs = defaults.object(forKey: "bikesync.riderWeightLbs") as? Double ?? 175.0
        
        applyIdleTimer()
    }
    
    public func applyIdleTimer() {
        DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = self.keepScreenAwake
        }
    }
    
    public func cycleMapStyle() {
        switch mapStyle {
        case .standard: mapStyle = .hybrid
        case .hybrid: mapStyle = .satellite
        case .satellite: mapStyle = .standard
        }
    }
}
