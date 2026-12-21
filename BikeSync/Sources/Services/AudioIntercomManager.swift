import Foundation
import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit
import OSLog

private let logger = Logger(subsystem: "com.bikesync.app", category: "AudioIntercomManager")

/// Native iOS Bluetooth / AirPlay Audio Route Selector Button
public struct BluetoothAudioRoutePicker: UIViewRepresentable {
    public init() {}
    
    public func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = UIColor(red: 0.0, green: 0.88, blue: 1.0, alpha: 1.0)
        picker.activeTintColor = UIColor(red: 0.05, green: 0.92, blue: 0.52, alpha: 1.0)
        picker.prioritizesVideoDevices = false
        return picker
    }
    
    public func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

public protocol AudioIntercomDelegate: AnyObject {
    func audioIntercom(_ intercom: AudioIntercomManager, didCaptureAudioChunk data: Data)
    func audioIntercomDidFinishPTTTransmission(_ intercom: AudioIntercomManager, recordedChunks: [Data])
}

public final class AudioIntercomManager: NSObject, ObservableObject {
    public static let sampleRate: Double = 24000.0
    
    // UI State (Always updated on Main Thread)
    @Published public var isOpenMicEnabled: Bool = false
    @Published public var isPushToTalkPressed: Bool = false
    @Published public var isLatchedHandsFreePTT: Bool = false
    @Published public var isMuted: Bool = false
    @Published public var isRunningSettingsMicTest: Bool = false
    @Published public var isHeadsetConnected: Bool = false
    @Published public var audioRouteDescription: String = "Speaker"
    @Published public var currentInputLevel: Float = 0.0
    @Published public var audioBands: [Float] = Array(repeating: 0.14, count: 12)
    /// Off by default on main screen; headset/mic testing is now triggered explicitly from Settings
    @Published public var isLoopbackTestEnabled: Bool = false
    @Published public var micPermissionGranted: Bool = false
    @Published public var isVoiceGateOpen: Bool = false
    @Published public var isPlayingBackAudio: Bool = false
    @Published public var isReceivingPartnerVoice: Bool = false
    @Published public var hasLastPartnerMessageToReplay: Bool = false
    
    public weak var delegate: AudioIntercomDelegate?
    
    /// Set by ViewModel so PTT knows whether to auto-play back a local mic test when riding solo
    public var isCurrentlyPairedWithRealPartner: Bool = false {
        didSet {
            if isCurrentlyPairedWithRealPartner && !oldValue {
                audioQueue.async { [weak self] in
                    self?.ensurePlaybackEngineOnQueue()
                }
            }
        }
    }
    /// Live cycling speed in mph used for Speed-Adaptive Volume Boost
    public var currentCyclingSpeedMph: Double = 0.0
    
    // Dedicated high-priority background queue so AVAudioSession / AVAudioEngine NEVER block the main UI thread
    private let audioQueue = DispatchQueue(label: "com.bikesync.audioEngineQueue", qos: .userInteractive)
    
    // Unified Audio Engine (never attaches .inputNode tap unless PTT/Open Mic is actively transmitting, so iOS Mic Indicator stays OFF when idle)
    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var isPlaybackReady = false
    private var isMicHardwareActive = false
    
    // Fast lock-free flags read by the real-time audio thread
    private var isCapturingFlag: Bool = false
    private var isPTTFlag: Bool = false
    private var isLatchedPTTFlag: Bool = false
    private var isOpenMicFlag: Bool = false
    private var isPlayingBackFlag: Bool = false
    private var suppressMicCaptureUntil: TimeInterval = 0
    
    // Auto-silence cutoff tracking for 1-Tap Latch / Headset Button PTT
    private var latchStartTimestamp: TimeInterval = 0
    private var latchLastSpeechTimestamp: TimeInterval = 0
    private var latchHasDetectedSpeech: Bool = false
    
    private let playbackFormat = AVAudioFormat(standardFormatWithSampleRate: AudioIntercomManager.sampleRate, channels: 1)!
    private var cachedRisingChirp: AVAudioPCMBuffer?
    private var cachedFallingChirp: AVAudioPCMBuffer?
    
    // Pre-allocated recording buffers (accessed on audioQueue)
    private var recordedPTTFloats: [Float] = []
    private var recordedNetworkChunks: [Data] = []
    
    // Replay Last Partner Voice Message buffer
    private var currentIncomingPartnerFloats: [Float] = []
    private var lastCompletedPartnerFloats: [Float] = []
    
    // Adaptive Jitter Buffer for incoming live partner voice
    private var incomingJitterQueue: [AVAudioPCMBuffer] = []
    private var isJitterBuffering: Bool = false
    private var lastIncomingAudioTimestamp: TimeInterval = 0
    private var incomingVoiceResetWorkItem: DispatchWorkItem?
    private var jitterFlushWorkItem: DispatchWorkItem?
    
    private var lastVoiceAboveGateTimestamp: TimeInterval = 0
    private var lastUIUpdateTimestamp: TimeInterval = 0
    private var lastFilteredSample: Float = 0.0
    
    private let hapticRigid = UIImpactFeedbackGenerator(style: .rigid)
    private let hapticSoft = UIImpactFeedbackGenerator(style: .light)
    
    public var isActivelyTransmitting: Bool {
        guard !isMuted else { return false }
        return isOpenMicEnabled || isPushToTalkPressed
    }
    
    /// Dynamic volume multiplier combining user's manual Partner Voice Volume Boost + Speed-Adaptive Wind Volume Boost
    public var effectivePlaybackGain: Float {
        let baseBoost = AppSettingsManager.shared.incomingVoiceVolumeBoost
        guard AppSettingsManager.shared.speedAdaptiveVolumeEnabled else { return baseBoost }
        let speed = Float(max(0.0, currentCyclingSpeedMph))
        // Scale linearly from 0% extra boost at 8 mph to 100% of speedAdaptiveMaxBoost at 22 mph
        let speedFactor = min(1.0, max(0.0, (speed - 8.0) / 14.0))
        let extraMultiplier = 1.0 + (speedFactor * AppSettingsManager.shared.speedAdaptiveMaxBoost)
        return min(2.6, baseBoost * extraMultiplier)
    }
    
    public override init() {
        super.init()
        hapticRigid.prepare()
        hapticSoft.prepare()
        
        cachedRisingChirp = Self.makeChirpBuffer(format: playbackFormat, rising: true)
        cachedFallingChirp = Self.makeChirpBuffer(format: playbackFormat, rising: false)
        
        monitorAudioRouteChanges()
        setupHeadsetRemoteCommandCenterPTT()
        
        updateRouteDescriptionOnMain()
        
        let isScreenshotMode = ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--autotest") })
        if !isScreenshotMode {
            AVAudioApplication.requestRecordPermission { [weak self] granted in
                guard let self = self else { return }
                DispatchQueue.main.async {
                    self.micPermissionGranted = granted
                }
            }
        }
    }
    
    // MARK: - Hands-Free Headset Stem / Handlebar Media Button PTT (MPRemoteCommandCenter)
    private func setupHeadsetRemoteCommandCenterPTT() {
        let commandCenter = MPRemoteCommandCenter.shared()
        
        let handler: (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus = { [weak self] _ in
            guard let self = self, AppSettingsManager.shared.headsetButtonPTTEnabled else {
                return .commandFailed
            }
            DispatchQueue.main.async {
                self.toggleHandsFreeLatchedPTT()
            }
            return .success
        }
        
        commandCenter.togglePlayPauseCommand.isEnabled = true
        commandCenter.togglePlayPauseCommand.addTarget(handler: handler)
        commandCenter.nextTrackCommand.isEnabled = true
        commandCenter.nextTrackCommand.addTarget(handler: handler)
    }
    
    /// Toggles 1-Tap Hands-Free Latched PTT (or toggles Mute if currently in Live Bike Call mode)
    public func toggleHandsFreeLatchedPTT() {
        if isOpenMicEnabled {
            toggleCallMute()
            return
        }
        if isPushToTalkPressed {
            isLatchedHandsFreePTT = false
            isLatchedPTTFlag = false
            endPushToTalk()
        } else {
            isLatchedHandsFreePTT = true
            isLatchedPTTFlag = true
            let now = Date().timeIntervalSince1970
            latchStartTimestamp = now
            latchLastSpeechTimestamp = now
            latchHasDetectedSpeech = false
            beginPushToTalk()
        }
    }
    
    /// Sets or switches between Push-to-Talk Mode and Live Bike Call Mode
    public func setIntercomOperatingMode(_ mode: IntercomOperatingMode) {
        AppSettingsManager.shared.intercomMode = mode
        switch mode {
        case .pushToTalk:
            if isOpenMicEnabled {
                toggleOpenMic()
            }
        case .liveBikeCall:
            isMuted = false
            if !isOpenMicEnabled {
                toggleOpenMic()
            }
        }
    }
    
    /// 1-Tap Mute / Unmute during Live Bike Call mode (shuts off microphone hardware while muted)
    public func toggleCallMute() {
        hapticRigid.impactOccurred()
        isMuted.toggle()
        let muted = isMuted
        if muted {
            isCapturingFlag = false
            isVoiceGateOpen = false
            resetVisualizer()
            audioQueue.async { [weak self] in
                guard let self = self else { return }
                self.stopMicCaptureOnQueue()
                self.playChirpOnAudioQueue(rising: false)
                self.audioQueue.asyncAfter(deadline: .now() + 0.25) {
                    self.restoreBackgroundMusicIfIdleOnQueue()
                }
            }
        } else if isOpenMicEnabled {
            isCapturingFlag = true
            audioQueue.async { [weak self] in
                guard let self = self else { return }
                self.startMicCaptureOnQueue()
                self.playChirpOnAudioQueue(rising: true)
            }
        }
    }
    
    // MARK: - Background Music / Podcast Mixing (Duck vs Pause & Auto-Resume vs Play Over)
    private func playbackCategoryOptionsForUserSetting() -> AVAudioSession.CategoryOptions {
        switch AppSettingsManager.shared.backgroundAudioMixMode {
        case .duckMusic:
            return [.mixWithOthers, .duckOthers]
        case .pauseMusic:
            // Omitting .mixWithOthers pauses Spotify / Apple Music / Podcasts while voice plays
            return []
        case .playOver:
            return [.mixWithOthers]
        }
    }
    
    private func ensurePlaybackEngineOnQueue() {
        if isPlaybackReady, let engine = audioEngine, engine.isRunning {
            return
        }
        
        audioEngine?.stop()
        audioEngine = nil
        playerNode = nil
        isPlaybackReady = false
        
        let session = AVAudioSession.sharedInstance()
        do {
            if isMicHardwareActive {
                var opts: AVAudioSession.CategoryOptions = [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker]
                if AppSettingsManager.shared.backgroundAudioMixMode == .duckMusic {
                    opts.insert(.mixWithOthers)
                    opts.insert(.duckOthers)
                } else if AppSettingsManager.shared.backgroundAudioMixMode == .playOver {
                    opts.insert(.mixWithOthers)
                }
                // Use .voiceChat mode when mic is active to engage Apple's hardware Acoustic Echo Canceller (AEC) & Voice Isolation DSP
                try session.setCategory(.playAndRecord, mode: .voiceChat, options: opts)
            } else {
                try session.setCategory(.playback, mode: .default, options: playbackCategoryOptionsForUserSetting())
            }
            try session.setPreferredIOBufferDuration(0.02)
            try session.setActive(true)
        } catch {
            logger.error("AVAudioSession playback setup error: \(error.localizedDescription)")
        }
        
        updateRouteDescriptionOnMain()
        
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
        
        engine.prepare()
        do {
            try engine.start()
            player.play()
            self.audioEngine = engine
            self.playerNode = player
            self.isPlaybackReady = true
        } catch {
            logger.error("Playback AVAudioEngine start error: \(error.localizedDescription)")
        }
    }
    
    /// Deactivates our audio session with .notifyOthersOnDeactivation when voice ends (when not paired) so Spotify/Apple Music restores volume or auto-resumes!
    private func restoreBackgroundMusicIfIdleOnQueue() {
        guard !isMicHardwareActive && !isPlayingBackFlag && !isReceivingPartnerVoice && !isCurrentlyPairedWithRealPartner else { return }
        audioEngine?.stop()
        audioEngine = nil
        playerNode = nil
        isPlaybackReady = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    
    // MARK: - On-Demand Microphone Capture Engine (Active ONLY During PTT or Open Mic)
    private func startMicCaptureOnQueue() {
        // Skip redundant hardware boot if user already released PTT or muted/closed Live Call before audioQueue reached this block
        let shouldRunMic = isPTTFlag || (isOpenMicFlag && !isMuted)
        guard shouldRunMic, !isMicHardwareActive else { return }
        
        if audioEngine != nil {
            audioEngine?.inputNode.removeTap(onBus: 0)
            audioEngine?.stop()
            audioEngine = nil
            playerNode = nil
            isPlaybackReady = false
        }
        
        isMicHardwareActive = true
        
        let session = AVAudioSession.sharedInstance()
        do {
            var opts: AVAudioSession.CategoryOptions = [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker]
            if AppSettingsManager.shared.backgroundAudioMixMode == .duckMusic {
                opts.insert(.mixWithOthers)
                opts.insert(.duckOthers)
            } else if AppSettingsManager.shared.backgroundAudioMixMode == .playOver {
                opts.insert(.mixWithOthers)
            }
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: opts)
            try session.setPreferredSampleRate(48000.0)
            try session.setPreferredIOBufferDuration(0.02)
            try session.setActive(true)
        } catch {
            logger.error("AVAudioSession playAndRecord switch error: \(error.localizedDescription)")
        }
        
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
        
        let inputNode = engine.inputNode
        let hwFormat = inputNode.inputFormat(forBus: 0)
        
        guard hwFormat.sampleRate > 0 && hwFormat.channelCount > 0 else {
            logger.error("Invalid microphone input format")
            isMicHardwareActive = false
            ensurePlaybackEngineOnQueue()
            return
        }
        
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: hwFormat) { [weak self] buffer, _ in
            guard let self = self, self.isCapturingFlag else { return }
            self.processCapturedBuffer(buffer, hardwareSampleRate: hwFormat.sampleRate)
        }
        
        engine.prepare()
        do {
            try engine.start()
            player.play()
            self.audioEngine = engine
            self.playerNode = player
            self.isPlaybackReady = true
            updateRouteDescriptionOnMain()
            logger.info("Unified microphone + playback audio engine started.")
        } catch {
            logger.error("Failed to start unified audioEngine: \(error.localizedDescription)")
            self.isMicHardwareActive = false
            self.audioEngine = nil
            self.playerNode = nil
            self.isPlaybackReady = false
        }
    }
    
    private func stopMicCaptureOnQueue() {
        guard isMicHardwareActive else { return }
        isMicHardwareActive = false
        
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        playerNode = nil
        isPlaybackReady = false
        
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: playbackCategoryOptionsForUserSetting())
            try session.setActive(true)
        } catch {
            logger.error("AVAudioSession restore to playback error: \(error.localizedDescription)")
        }
        
        ensurePlaybackEngineOnQueue()
        updateRouteDescriptionOnMain()
    }
    
    // MARK: - Instant Zero-Latency UI Actions
    public func toggleOpenMic() {
        hapticRigid.impactOccurred()
        if isPushToTalkPressed {
            isLatchedHandsFreePTT = false
            isLatchedPTTFlag = false
            isPushToTalkPressed = false
            isPTTFlag = false
        }
        isOpenMicEnabled.toggle()
        let enabled = isOpenMicEnabled
        isOpenMicFlag = enabled
        isCapturingFlag = enabled || isPTTFlag
        
        if enabled {
            audioQueue.async { [weak self] in
                guard let self = self else { return }
                self.startMicCaptureOnQueue()
                self.playChirpOnAudioQueue(rising: true)
            }
        } else {
            isVoiceGateOpen = false
            resetVisualizer()
            audioQueue.async { [weak self] in
                guard let self = self else { return }
                if !self.isPTTFlag {
                    self.stopMicCaptureOnQueue()
                }
                self.playChirpOnAudioQueue(rising: false)
                self.audioQueue.asyncAfter(deadline: .now() + 0.25) {
                    self.restoreBackgroundMusicIfIdleOnQueue()
                }
            }
        }
    }
    
    public func beginPushToTalk() {
        guard !isPushToTalkPressed else { return }
        hapticRigid.impactOccurred(intensity: 1.0)
        
        isPushToTalkPressed = true
        isVoiceGateOpen = true
        isPTTFlag = true
        isCapturingFlag = true
        
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.recordedPTTFloats.removeAll(keepingCapacity: true)
            self.recordedNetworkChunks.removeAll(keepingCapacity: true)
            self.startMicCaptureOnQueue()
            self.suppressMicCaptureUntil = Date().timeIntervalSince1970 + 0.09
            self.playChirpOnAudioQueue(rising: true)
        }
    }
    
    public func endPushToTalk() {
        guard isPushToTalkPressed else { return }
        hapticSoft.impactOccurred(intensity: 0.8)
        
        isPushToTalkPressed = false
        isLatchedHandsFreePTT = false
        isLatchedPTTFlag = false
        if !isOpenMicEnabled {
            isVoiceGateOpen = false
            resetVisualizer()
        }
        
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.isPTTFlag = false
            self.isCapturingFlag = self.isOpenMicFlag
            
            if !self.isOpenMicFlag {
                self.stopMicCaptureOnQueue()
            }
            
            self.suppressMicCaptureUntil = Date().timeIntervalSince1970 + 0.09
            self.playChirpOnAudioQueue(rising: false)
            
            let capturedChunks = self.recordedNetworkChunks
            let capturedFloats = self.recordedPTTFloats
            self.recordedNetworkChunks.removeAll(keepingCapacity: true)
            self.recordedPTTFloats.removeAll(keepingCapacity: true)
            
            // Only play back local echo if the user explicitly started the Settings Headset Test or toggled Loopback Test in Settings
            let shouldPlayEcho = (self.isLoopbackTestEnabled || self.isRunningSettingsMicTest) && !capturedFloats.isEmpty
            
            if shouldPlayEcho {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    self?.playContiguousFloatSamples(capturedFloats) {
                        self?.isRunningSettingsMicTest = false
                    }
                }
            } else {
                self.audioQueue.asyncAfter(deadline: .now() + 0.25) {
                    self.restoreBackgroundMusicIfIdleOnQueue()
                }
            }
            
            if !capturedChunks.isEmpty {
                DispatchQueue.main.async {
                    self.delegate?.audioIntercomDidFinishPTTTransmission(self, recordedChunks: capturedChunks)
                }
            }
        }
    }
    
    /// Dedicated 3-Second Microphone & Headset Voice Check inside Settings & Garage
    public func runThreeSecondHeadsetMicTest() {
        guard !isRunningSettingsMicTest && !isPushToTalkPressed else { return }
        isRunningSettingsMicTest = true
        beginPushToTalk()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { [weak self] in
            guard let self = self, self.isRunningSettingsMicTest else { return }
            self.endPushToTalk()
        }
    }
    
    /// Replays the most recent incoming partner voice message ("What did you say?")
    public func replayLastPartnerVoiceMessage() {
        hapticRigid.impactOccurred()
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            let samples = self.lastCompletedPartnerFloats.isEmpty ? self.currentIncomingPartnerFloats : self.lastCompletedPartnerFloats
            guard !samples.isEmpty else { return }
            self.playContiguousFloatSamples(samples) {}
        }
    }
    
    /// Dedicated 1-Tap Audio System Test (Plays a crystal-clear HD test tone to verify headset/speaker volume)
    public func runQuickSpeakerAndHeadsetTest() {
        hapticRigid.impactOccurred()
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.ensurePlaybackEngineOnQueue()
            self.playChirpOnAudioQueue(rising: true)
            self.audioQueue.asyncAfter(deadline: .now() + 0.15) {
                self.playChirpOnAudioQueue(rising: false)
            }
            self.audioQueue.asyncAfter(deadline: .now() + 0.45) {
                self.restoreBackgroundMusicIfIdleOnQueue()
            }
        }
    }
    
    // MARK: - Real-Time Microphone Buffer Processing
    private func processCapturedBuffer(_ buffer: AVAudioPCMBuffer, hardwareSampleRate: Double) {
        let now = Date().timeIntervalSince1970
        guard now >= suppressMicCaptureUntil && !isPlayingBackFlag else { return }
        
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 1, let floatData = buffer.floatChannelData?[0] else { return }
        
        var sumSquares: Float = 0.0
        var count: Int = 0
        var idx = 0
        while idx < frameLength {
            let s = floatData[idx]
            sumSquares += s * s
            count += 1
            idx += 4
        }
        let rms = sqrt(sumSquares / Float(max(1, count)))
        let normalizedLevel = min(1.0, max(0.04, rms * 8.0))
        
        let gateThreshold = AppSettingsManager.shared.openMicWindGateThreshold
        var shouldPassGate = false
        
        if isPTTFlag {
            shouldPassGate = true
            // Fast 0.65s auto-silence cutoff when using 1-Tap Latch or Headset Button PTT:
            if isLatchedPTTFlag {
                if normalizedLevel >= max(0.08, gateThreshold) {
                    latchHasDetectedSpeech = true
                    latchLastSpeechTimestamp = now
                } else {
                    let silenceDuration = now - latchLastSpeechTimestamp
                    let totalElapsed = now - latchStartTimestamp
                    if (latchHasDetectedSpeech && silenceDuration >= 0.65) || (!latchHasDetectedSpeech && totalElapsed >= 3.0) {
                        isLatchedPTTFlag = false
                        DispatchQueue.main.async { [weak self] in
                            self?.endPushToTalk()
                        }
                        return
                    }
                }
            }
        } else if isOpenMicFlag && !isMuted {
            // If using the built-in iPhone speaker (no headset) while partner voice is actively playing out loud,
            // prevent speaker-to-mic acoustic feedback loop; when wearing a headset, full-duplex simultaneous speech is allowed!
            if isReceivingPartnerVoice && !isHeadsetConnected {
                shouldPassGate = false
            } else if normalizedLevel >= gateThreshold {
                // Fast-Attack (immediate), Fast-Release (0.38s tail) Smart Wind Squelch for Live Bike Call mode
                lastVoiceAboveGateTimestamp = now
                shouldPassGate = true
            } else if (now - lastVoiceAboveGateTimestamp) < 0.38 {
                shouldPassGate = true
            }
        }
        
        if (now - lastUIUpdateTimestamp) >= 0.125 {
            lastUIUpdateTimestamp = now
            let displayLevel = shouldPassGate ? normalizedLevel : 0.08
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.currentInputLevel = normalizedLevel
                if self.isVoiceGateOpen != shouldPassGate {
                    self.isVoiceGateOpen = shouldPassGate
                }
                self.updateSpectrumBands(with: displayLevel)
            }
        }
        
        guard shouldPassGate else { return }
        
        let ratio = hardwareSampleRate / Self.sampleRate
        let outSampleCount = Int(Double(frameLength - 1) / ratio)
        guard outSampleCount > 0 else { return }
        
        var resampledFloats = [Float](repeating: 0, count: outSampleCount)
        var int16Packet = [Int16](repeating: 0, count: outSampleCount)
        let boost = AppSettingsManager.shared.incomingVoiceVolumeBoost
        
        for i in 0..<outSampleCount {
            let exactPos = Double(i) * ratio
            let baseIndex = Int(exactPos)
            let frac = Float(exactPos - Double(baseIndex))
            
            let s0 = floatData[baseIndex]
            let s1 = floatData[min(frameLength - 1, baseIndex + 1)]
            let interpolated = s0 + (s1 - s0) * frac
            
            let smoothed = (interpolated * 0.85) + (lastFilteredSample * 0.15)
            lastFilteredSample = smoothed
            
            let gained = smoothed * 1.4 * max(1.0, boost * 0.85)
            let limited = gained / (1.0 + abs(gained) * 0.35)
            let clamped = max(-0.98, min(0.98, limited))
            
            resampledFloats[i] = clamped
            int16Packet[i] = Int16(clamped * 32767.0)
        }
        
        let packetData = int16Packet.withUnsafeBufferPointer { Data(buffer: $0) }
        
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            if self.isPTTFlag && self.recordedNetworkChunks.count < 600 {
                self.recordedNetworkChunks.append(packetData)
                self.recordedPTTFloats.append(contentsOf: resampledFloats)
            }
        }
        
        delegate?.audioIntercom(self, didCaptureAudioChunk: packetData)
    }
    
    // MARK: - Adaptive Jitter-Buffered Partner Voice Playback + Replay Buffer + Speed-Adaptive Volume
    public func playIncomingAudio(data: Data) {
        let frameCount = UInt32(data.count / 2)
        guard frameCount > 0 else { return }
        
        if Thread.isMainThread {
            self.isReceivingPartnerVoice = true
            self.hasLastPartnerMessageToReplay = true
        } else {
            DispatchQueue.main.async {
                self.isReceivingPartnerVoice = true
                self.hasLastPartnerMessageToReplay = true
            }
        }
        
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            
            let now = Date().timeIntervalSince1970
            let isNewStream = (now - self.lastIncomingAudioTimestamp) > 0.6
            self.lastIncomingAudioTimestamp = now
            
            if isNewStream {
                if !self.currentIncomingPartnerFloats.isEmpty {
                    self.lastCompletedPartnerFloats = self.currentIncomingPartnerFloats
                }
                self.currentIncomingPartnerFloats.removeAll(keepingCapacity: true)
                self.isJitterBuffering = true
                self.incomingJitterQueue.removeAll(keepingCapacity: true)
            }
            
            // Always save incoming partner audio into the Replay buffer first, even if hardware output is temporarily interrupted!
            var packetFloats = [Float](repeating: 0, count: Int(frameCount))
            data.withUnsafeBytes { rawPtr in
                guard let int16Base = rawPtr.baseAddress?.assumingMemoryBound(to: Int16.self) else { return }
                let count = Int(frameCount)
                for i in 0..<count {
                    let rawFloat = Float(int16Base[i]) / 32767.0
                    packetFloats[i] = rawFloat
                    if self.currentIncomingPartnerFloats.count < 240_000 {
                        self.currentIncomingPartnerFloats.append(rawFloat)
                    }
                }
            }
            self.lastCompletedPartnerFloats = self.currentIncomingPartnerFloats
            
            DispatchQueue.main.async {
                self.isReceivingPartnerVoice = true
                self.hasLastPartnerMessageToReplay = true
            }
            
            self.ensurePlaybackEngineOnQueue()
            guard let playerNode = self.playerNode,
                  let engine = self.audioEngine,
                  engine.isRunning,
                  let pcmBuffer = AVAudioPCMBuffer(pcmFormat: self.playbackFormat, frameCapacity: frameCount),
                  let floatPtr = pcmBuffer.floatChannelData?[0] else { return }
            
            pcmBuffer.frameLength = frameCount
            let dynamicGain = self.effectivePlaybackGain
            let count = Int(frameCount)
            for i in 0..<count {
                let amplified = packetFloats[i] * dynamicGain
                floatPtr[i] = max(-0.98, min(0.98, amplified))
            }
            
            let ramp = min(12, count / 4)
            if ramp > 1 {
                for r in 0..<ramp {
                    let factor = Float(r) / Float(ramp)
                    floatPtr[r] *= factor
                    floatPtr[count - 1 - r] *= factor
                }
            }
            
            // Always schedule an idle timeout so isReceivingPartnerVoice never gets stuck true on a 1-packet burst
            self.incomingVoiceResetWorkItem?.cancel()
            let resetWork = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                if !self.currentIncomingPartnerFloats.isEmpty {
                    self.lastCompletedPartnerFloats = self.currentIncomingPartnerFloats
                }
                DispatchQueue.main.async {
                    if self.isReceivingPartnerVoice {
                        self.isReceivingPartnerVoice = false
                    }
                    self.hasLastPartnerMessageToReplay = !self.lastCompletedPartnerFloats.isEmpty
                }
                self.restoreBackgroundMusicIfIdleOnQueue()
            }
            self.incomingVoiceResetWorkItem = resetWork
            self.audioQueue.asyncAfter(deadline: .now() + 0.85, execute: resetWork)
            
            if self.isJitterBuffering {
                self.incomingJitterQueue.append(pcmBuffer)
                if self.incomingJitterQueue.count >= 2 {
                    self.jitterFlushWorkItem?.cancel()
                    self.jitterFlushWorkItem = nil
                    self.isJitterBuffering = false
                    for queued in self.incomingJitterQueue {
                        playerNode.scheduleBuffer(queued, at: nil, options: [], completionHandler: nil)
                    }
                    self.incomingJitterQueue.removeAll(keepingCapacity: true)
                    if !playerNode.isPlaying {
                        playerNode.play()
                    }
                } else {
                    // Flush a single buffered packet after 0.18s if no second packet arrives
                    self.jitterFlushWorkItem?.cancel()
                    let flushWork = DispatchWorkItem { [weak self] in
                        guard let self = self, self.isJitterBuffering, !self.incomingJitterQueue.isEmpty else { return }
                        self.isJitterBuffering = false
                        if let pNode = self.playerNode, let eng = self.audioEngine, eng.isRunning {
                            for queued in self.incomingJitterQueue {
                                pNode.scheduleBuffer(queued, at: nil, options: [], completionHandler: nil)
                            }
                            if !pNode.isPlaying {
                                pNode.play()
                            }
                        }
                        self.incomingJitterQueue.removeAll(keepingCapacity: true)
                    }
                    self.jitterFlushWorkItem = flushWork
                    self.audioQueue.asyncAfter(deadline: .now() + 0.18, execute: flushWork)
                }
            } else {
                playerNode.scheduleBuffer(pcmBuffer, at: nil, options: [], completionHandler: nil)
                if !playerNode.isPlaying {
                    playerNode.play()
                }
            }
        }
    }
    
    // MARK: - Contiguous Playback for Solo Audio Test, Virtual Partner Echo & Replay Last Message
    public func playEchoTransmission(chunks: [Data], completion: @escaping () -> Void) {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            guard !chunks.isEmpty else {
                DispatchQueue.main.async { completion() }
                return
            }
            
            var allFloats: [Float] = []
            for chunk in chunks {
                let count = chunk.count / 2
                chunk.withUnsafeBytes { rawPtr in
                    guard let base = rawPtr.baseAddress?.assumingMemoryBound(to: Int16.self) else { return }
                    for i in 0..<count {
                        let f = Float(base[i]) / 32767.0
                        allFloats.append(max(-0.98, min(0.98, f)))
                    }
                }
            }
            self.lastCompletedPartnerFloats = allFloats
            DispatchQueue.main.async {
                self.hasLastPartnerMessageToReplay = true
            }
            self.playContiguousFloatSamples(allFloats, completion: completion)
        }
    }
    
    public func playContiguousFloatSamples(_ samples: [Float], completion: @escaping () -> Void) {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.ensurePlaybackEngineOnQueue()
            guard !samples.isEmpty,
                  let playerNode = self.playerNode,
                  let engine = self.audioEngine,
                  engine.isRunning else {
                DispatchQueue.main.async { completion() }
                return
            }
            
            self.isPlayingBackFlag = true
            DispatchQueue.main.async {
                self.isPlayingBackAudio = true
            }
            
            let frameCount = UInt32(samples.count)
            guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: self.playbackFormat, frameCapacity: frameCount),
                  let floatPtr = pcmBuffer.floatChannelData?[0] else {
                self.isPlayingBackFlag = false
                DispatchQueue.main.async {
                    self.isPlayingBackAudio = false
                    completion()
                }
                return
            }
            
            pcmBuffer.frameLength = frameCount
            let count = samples.count
            let fadeSamples = min(300, count / 6)
            let gain = self.effectivePlaybackGain
            
            for i in 0..<count {
                var val = max(-0.98, min(0.98, samples[i] * gain))
                if i < fadeSamples {
                    val *= Float(i) / Float(fadeSamples)
                } else if i > (count - fadeSamples) {
                    val *= Float(count - i) / Float(fadeSamples)
                }
                floatPtr[i] = val
            }
            
            self.playChirpOnAudioQueue(rising: true)
            playerNode.scheduleBuffer(pcmBuffer, at: nil, options: [], completionHandler: nil)
            if !playerNode.isPlaying {
                playerNode.play()
            }
            
            let durationSeconds = Double(count) / Self.sampleRate
            self.audioQueue.asyncAfter(deadline: .now() + max(0.25, durationSeconds + 0.10)) { [weak self] in
                guard let self = self else { return }
                self.playChirpOnAudioQueue(rising: false)
                self.isPlayingBackFlag = false
                DispatchQueue.main.async {
                    self.isPlayingBackAudio = false
                    completion()
                }
                self.audioQueue.asyncAfter(deadline: .now() + 0.20) {
                    self.restoreBackgroundMusicIfIdleOnQueue()
                }
            }
        }
    }
    
    // MARK: - Pre-Cached Zero-Allocation Chirp Playback
    private func scheduleChirpAsync(rising: Bool) {
        audioQueue.async { [weak self] in
            self?.playChirpOnAudioQueue(rising: rising)
        }
    }
    
    private func playChirpOnAudioQueue(rising: Bool) {
        guard AppSettingsManager.shared.walkieChirpEnabled else { return }
        ensurePlaybackEngineOnQueue()
        guard let playerNode = self.playerNode,
              let engine = self.audioEngine,
              engine.isRunning,
              let chirpBuffer = rising ? cachedRisingChirp : cachedFallingChirp else { return }
        
        playerNode.scheduleBuffer(chirpBuffer, at: nil, options: [], completionHandler: nil)
        if !playerNode.isPlaying {
            playerNode.play()
        }
    }
    
    private static func makeChirpBuffer(format: AVAudioFormat, rising: Bool) -> AVAudioPCMBuffer? {
        let duration = 0.06
        let sampleRate = format.sampleRate
        let frameCount = UInt32(sampleRate * duration)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let ptr = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = frameCount
        
        let startFreq = rising ? 1100.0 : 1500.0
        let endFreq = rising ? 1550.0 : 1050.0
        
        for i in 0..<Int(frameCount) {
            let progress = Double(i) / Double(frameCount)
            let freq = startFreq + (endFreq - startFreq) * progress
            let envelope = sin(progress * .pi)
            let sample = sin(2.0 * .pi * freq * (Double(i) / sampleRate)) * envelope * 0.15
            ptr[i] = Float(sample)
        }
        return buffer
    }
    
    // MARK: - Spectrum Visualizer Helpers
    private func updateSpectrumBands(with level: Float) {
        var newBands: [Float] = []
        for i in 0..<12 {
            let centerWeight = 1.0 - abs(Float(i) - 5.5) / 7.5
            let jitter = Float.random(in: 0.75...1.25)
            let val = min(1.0, max(0.14, level * centerWeight * jitter))
            newBands.append(val)
        }
        self.audioBands = newBands
    }
    
    private func resetVisualizer() {
        self.currentInputLevel = 0.0
        self.audioBands = Array(repeating: 0.14, count: 12)
    }
    
    // MARK: - Safe Route Change, Interruption & Media Reset Monitoring
    private func monitorAudioRouteChanges() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRouteChange),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioInterruption),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMediaServicesReset),
            name: AVAudioSession.mediaServicesWereResetNotification,
            object: nil
        )
    }
    
    @objc private func handleRouteChange(notification: Notification) {
        guard let userInfo = notification.userInfo,
              let reasonValue = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else { return }
        
        updateRouteDescriptionOnMain()
        
        guard reason == .newDeviceAvailable || reason == .oldDeviceUnavailable else {
            return
        }
        
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            let wasMicActive = self.isMicHardwareActive
            if wasMicActive {
                self.audioEngine?.inputNode.removeTap(onBus: 0)
                self.isMicHardwareActive = false
            }
            self.audioEngine?.stop()
            self.audioEngine = nil
            self.playerNode = nil
            self.isPlaybackReady = false
            
            if wasMicActive || (self.isOpenMicFlag && !self.isMuted) || self.isPTTFlag {
                self.startMicCaptureOnQueue()
            } else if self.isCurrentlyPairedWithRealPartner {
                self.ensurePlaybackEngineOnQueue()
            }
        }
    }
    
    @objc private func handleAudioInterruption(notification: Notification) {
        guard let userInfo = notification.userInfo,
              let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
        
        switch type {
        case .began:
            audioQueue.async { [weak self] in
                guard let self = self else { return }
                if self.isMicHardwareActive {
                    self.audioEngine?.inputNode.removeTap(onBus: 0)
                    self.isMicHardwareActive = false
                }
                self.audioEngine?.stop()
                self.audioEngine = nil
                self.playerNode = nil
                self.isPlaybackReady = false
            }
        case .ended:
            audioQueue.async { [weak self] in
                guard let self = self else { return }
                if (self.isOpenMicFlag && !self.isMuted) || self.isPTTFlag {
                    self.startMicCaptureOnQueue()
                } else if self.isCurrentlyPairedWithRealPartner {
                    self.ensurePlaybackEngineOnQueue()
                }
            }
        @unknown default:
            break
        }
    }
    
    @objc private func handleMediaServicesReset(notification: Notification) {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            if self.isMicHardwareActive {
                self.audioEngine?.inputNode.removeTap(onBus: 0)
            }
            self.audioEngine?.stop()
            self.audioEngine = nil
            self.playerNode = nil
            self.isPlaybackReady = false
            self.isMicHardwareActive = false
            
            if (self.isOpenMicFlag && !self.isMuted) || self.isPTTFlag {
                self.startMicCaptureOnQueue()
            } else if self.isCurrentlyPairedWithRealPartner {
                self.ensurePlaybackEngineOnQueue()
            }
        }
    }
    
    private func updateRouteDescriptionOnMain() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        let portName = outputs.first?.portName ?? "Speaker"
        let isBT: Bool
        if let first = outputs.first {
            isBT = first.portType == .bluetoothHFP || first.portType == .bluetoothA2DP || first.portType == .bluetoothLE || first.portType == .headphones
        } else {
            isBT = false
        }
        DispatchQueue.main.async { [weak self] in
            if self?.audioRouteDescription != portName {
                self?.audioRouteDescription = portName
            }
            if self?.isHeadsetConnected != isBT {
                self?.isHeadsetConnected = isBT
            }
        }
    }
}
