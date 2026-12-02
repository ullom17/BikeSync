import Foundation
import UIKit

public enum MapDisplayStyle: String, Codable, CaseIterable, Identifiable {
    case standard = "Standard Street & Trails"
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

public enum MapControlsSide: String, Codable, CaseIterable, Identifiable {
    case right = "Right Side"
    case left = "Left Side"
    
    public var id: String { rawValue }
}

/// Primary Intercom Operating Mode: Classic Walkie-Talkie (PTT) vs Continuous Phone-Call Style (Smart Bike Call)
public enum IntercomOperatingMode: String, Codable, CaseIterable, Identifiable {
    case pushToTalk = "Push-to-Talk (Walkie-Talkie)"
    case liveBikeCall = "Live Bike Call (Phone-Call Mode)"
    
    public var id: String { rawValue }
    
    public var shortLabel: String {
        switch self {
        case .pushToTalk: return "PTT Mode"
        case .liveBikeCall: return "Live Call"
        }
    }
}

/// How BikeSync handles Spotify, Apple Music, Podcasts, or Audiobooks when a voice message arrives
public enum BackgroundAudioMixMode: String, Codable, CaseIterable, Identifiable {
    case duckMusic = "Lower Music Volume (Duck)"
    case pauseMusic = "Pause Music & Auto-Resume"
    case playOver = "Play Over at Full Volume"
    
    public var id: String { rawValue }
}

/// How the main PTT button on screen triggers transmission when in Push-to-Talk mode
public enum PTTTriggerStyle: String, Codable, CaseIterable, Identifiable {
    case holdToTalk = "Hold to Talk"
    case tapToLatch = "1-Tap Talk (0.6s Fast Auto-Stop)"
    
    public var id: String { rawValue }
}

/// Central persistent settings manager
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
    
    @Published public var partnerBatteryAlertEnabled: Bool {
        didSet {
            defaults.set(partnerBatteryAlertEnabled, forKey: "bikesync.partnerBatteryAlertEnabled")
        }
    }
    
    /// Primary Intercom Mode: Push-to-Talk vs Live Bike Call
    @Published public var intercomMode: IntercomOperatingMode {
        didSet {
            defaults.set(intercomMode.rawValue, forKey: "bikesync.intercomMode")
        }
    }
    
    /// Wind-noise gate threshold (0.02 = very sensitive, 0.45 = blocks heavy wind noise in Live Call mode)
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
    
    /// Music & Podcast Mixing Behavior (Duck vs Pause vs Play Over)
    @Published public var backgroundAudioMixMode: BackgroundAudioMixMode {
        didSet {
            defaults.set(backgroundAudioMixMode.rawValue, forKey: "bikesync.backgroundAudioMixMode")
        }
    }
    
    /// PTT Trigger Style (Hold to Talk vs 1-Tap Latch with Fast 0.6s Cutoff)
    @Published public var pttTriggerStyle: PTTTriggerStyle {
        didSet {
            defaults.set(pttTriggerStyle.rawValue, forKey: "bikesync.pttTriggerStyle")
        }
    }
    
    /// Allows tapping the physical Play/Pause stem on AirPods / Shokz / Bluetooth handlebar remote to toggle PTT or Mute hands-free
    @Published public var headsetButtonPTTEnabled: Bool {
        didSet {
            defaults.set(headsetButtonPTTEnabled, forKey: "bikesync.headsetButtonPTTEnabled")
        }
    }
    
    /// Automatically boosts incoming voice & alert volume as your cycling speed increases (10 -> 25+ mph)
    @Published public var speedAdaptiveVolumeEnabled: Bool {
        didSet {
            defaults.set(speedAdaptiveVolumeEnabled, forKey: "bikesync.speedAdaptiveVolumeEnabled")
        }
    }
    
    /// Maximum extra volume multiplier added at 22+ mph (0.15 = +15%, 0.80 = +80%)
    @Published public var speedAdaptiveMaxBoost: Float {
        didSet {
            defaults.set(speedAdaptiveMaxBoost, forKey: "bikesync.speedAdaptiveMaxBoost")
        }
    }
    
    // MARK: - Granular Ride with GPS Style Navigation Audio Prompt Settings
    @Published public var voicePromptsEnabled: Bool {
        didSet {
            defaults.set(voicePromptsEnabled, forKey: "bikesync.voicePromptsEnabled")
        }
    }
    
    @Published public var navAdvanceTurnPromptEnabled: Bool {
        didSet {
            defaults.set(navAdvanceTurnPromptEnabled, forKey: "bikesync.navAdvanceTurnPromptEnabled")
        }
    }
    
    @Published public var navFinalTurnPromptEnabled: Bool {
        didSet {
            defaults.set(navFinalTurnPromptEnabled, forKey: "bikesync.navFinalTurnPromptEnabled")
        }
    }
    
    @Published public var navOffCourseAlertEnabled: Bool {
        didSet {
            defaults.set(navOffCourseAlertEnabled, forKey: "bikesync.navOffCourseAlertEnabled")
        }
    }
    
    @Published public var navAutoRerouteEnabled: Bool {
        didSet {
            defaults.set(navAutoRerouteEnabled, forKey: "bikesync.navAutoRerouteEnabled")
        }
    }
    
    @Published public var navArrivalPromptEnabled: Bool {
        didSet {
            defaults.set(navArrivalPromptEnabled, forKey: "bikesync.navArrivalPromptEnabled")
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
    
    // MARK: - Grade, Elevation, Lap Splits & Weather Individual Toggles
    @Published public var showLiveGradeAndElevationChart: Bool {
        didSet {
            defaults.set(showLiveGradeAndElevationChart, forKey: "bikesync.showLiveGradeAndElevationChart")
        }
    }
    
    @Published public var mileSplitVoiceAnnouncementsEnabled: Bool {
        didSet {
            defaults.set(mileSplitVoiceAnnouncementsEnabled, forKey: "bikesync.mileSplitVoiceAnnouncementsEnabled")
        }
    }
    
    @Published public var showLapSplitButton: Bool {
        didSet {
            defaults.set(showLapSplitButton, forKey: "bikesync.showLapSplitButton")
        }
    }
    
    @Published public var showSunsetCountdown: Bool {
        didSet {
            defaults.set(showSunsetCountdown, forKey: "bikesync.showSunsetCountdown")
        }
    }
    
    @Published public var showWeatherTemperature: Bool {
        didSet {
            defaults.set(showWeatherTemperature, forKey: "bikesync.showWeatherTemperature")
        }
    }
    
    @Published public var showWindHeadwindIndicator: Bool {
        didSet {
            defaults.set(showWindHeadwindIndicator, forKey: "bikesync.showWindHeadwindIndicator")
        }
    }
    
    @Published public var mapControlsSide: MapControlsSide {
        didSet {
            defaults.set(mapControlsSide.rawValue, forKey: "bikesync.mapControlsSide")
        }
    }
    
    @Published public var showQuickAlertButton: Bool {
        didSet {
            defaults.set(showQuickAlertButton, forKey: "bikesync.showQuickAlertButton")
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
        self.partnerBatteryAlertEnabled = defaults.object(forKey: "bikesync.partnerBatteryAlertEnabled") as? Bool ?? true
        
        if let rawIntercom = defaults.string(forKey: "bikesync.intercomMode"),
           let mode = IntercomOperatingMode(rawValue: rawIntercom) {
            self.intercomMode = mode
        } else {
            self.intercomMode = .pushToTalk
        }
        
        self.openMicWindGateThreshold = defaults.object(forKey: "bikesync.openMicWindGateThreshold") as? Float ?? 0.10
        self.incomingVoiceVolumeBoost = defaults.object(forKey: "bikesync.incomingVoiceVolumeBoost") as? Float ?? 1.25
        
        if let rawMix = defaults.string(forKey: "bikesync.backgroundAudioMixMode"),
           let mix = BackgroundAudioMixMode(rawValue: rawMix) {
            self.backgroundAudioMixMode = mix
        } else {
            self.backgroundAudioMixMode = .duckMusic
        }
        
        if let rawPTT = defaults.string(forKey: "bikesync.pttTriggerStyle"),
           let style = PTTTriggerStyle(rawValue: rawPTT) {
            self.pttTriggerStyle = style
        } else {
            self.pttTriggerStyle = .holdToTalk
        }
        
        self.headsetButtonPTTEnabled = defaults.object(forKey: "bikesync.headsetButtonPTTEnabled") as? Bool ?? true
        self.speedAdaptiveVolumeEnabled = defaults.object(forKey: "bikesync.speedAdaptiveVolumeEnabled") as? Bool ?? true
        self.speedAdaptiveMaxBoost = defaults.object(forKey: "bikesync.speedAdaptiveMaxBoost") as? Float ?? 0.40
        
        self.voicePromptsEnabled = defaults.object(forKey: "bikesync.voicePromptsEnabled") as? Bool ?? true
        self.navAdvanceTurnPromptEnabled = defaults.object(forKey: "bikesync.navAdvanceTurnPromptEnabled") as? Bool ?? true
        self.navFinalTurnPromptEnabled = defaults.object(forKey: "bikesync.navFinalTurnPromptEnabled") as? Bool ?? true
        self.navOffCourseAlertEnabled = defaults.object(forKey: "bikesync.navOffCourseAlertEnabled") as? Bool ?? true
        self.navAutoRerouteEnabled = defaults.object(forKey: "bikesync.navAutoRerouteEnabled") as? Bool ?? true
        self.navArrivalPromptEnabled = defaults.object(forKey: "bikesync.navArrivalPromptEnabled") as? Bool ?? true
        
        self.walkieChirpEnabled = defaults.object(forKey: "bikesync.walkieChirpEnabled") as? Bool ?? true
        self.autoPauseEnabled = defaults.object(forKey: "bikesync.autoPauseEnabled") as? Bool ?? true
        self.riderWeightLbs = defaults.object(forKey: "bikesync.riderWeightLbs") as? Double ?? 175.0
        
        self.showLiveGradeAndElevationChart = defaults.object(forKey: "bikesync.showLiveGradeAndElevationChart") as? Bool ?? true
        self.mileSplitVoiceAnnouncementsEnabled = defaults.object(forKey: "bikesync.mileSplitVoiceAnnouncementsEnabled") as? Bool ?? true
        self.showLapSplitButton = defaults.object(forKey: "bikesync.showLapSplitButton") as? Bool ?? true
        self.showSunsetCountdown = defaults.object(forKey: "bikesync.showSunsetCountdown") as? Bool ?? true
        self.showWeatherTemperature = defaults.object(forKey: "bikesync.showWeatherTemperature") as? Bool ?? true
        self.showWindHeadwindIndicator = defaults.object(forKey: "bikesync.showWindHeadwindIndicator") as? Bool ?? true
        
        if let rawSide = defaults.string(forKey: "bikesync.mapControlsSide"),
           let side = MapControlsSide(rawValue: rawSide) {
            self.mapControlsSide = side
        } else {
            self.mapControlsSide = .right
        }
        self.showQuickAlertButton = defaults.object(forKey: "bikesync.showQuickAlertButton") as? Bool ?? true
        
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
