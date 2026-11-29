import Foundation
import AVFoundation
import AVKit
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
    @Published public var isMuted: Bool = false
    @Published public var isHeadsetConnected: Bool = false
    @Published public var audioRouteDescription: String = "Speaker"
    @Published public var currentInputLevel: Float = 0.0
    @Published public var audioBands: [Float] = Array(repeating: 0.14, count: 12)
    /// When enabled (or automatically when holding PTT in Solo Mode), plays back your recorded phrase 0.35s after you release PTT
    @Published public var isLoopbackTestEnabled: Bool = true
    @Published public var micPermissionGranted: Bool = false
    @Published public var isVoiceGateOpen: Bool = false
    @Published public var isPlayingBackAudio: Bool = false
    @Published public var isReceivingPartnerVoice: Bool = false
    
    public weak var delegate: AudioIntercomDelegate?
    
    /// Set by ViewModel so PTT knows whether to auto-play back a local mic test when riding solo
    public var isCurrentlyPairedWithRealPartner: Bool = false
    
    // Dedicated high-priority background queue so AVAudioSession / AVAudioEngine NEVER block the main UI thread
    private let audioQueue = DispatchQueue(label: "com.bikesync.audioEngineQueue", qos: .userInteractive)
    
    // Output-only Playback Engine (NEVER touches .inputNode so iOS Mic Indicator stays OFF when idle!)
    private var playbackEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var isPlaybackReady = false
    
    // On-Demand Microphone Capture Engine (ONLY runs while PTT is held or Open Mic is toggled ON!)
    private var captureEngine: AVAudioEngine?
    private var isMicHardwareActive = false
    
    // Fast lock-free flags read by the real-time audio thread
    private var isCapturingFlag: Bool = false
    private var isPTTFlag: Bool = false
    private var isOpenMicFlag: Bool = false
    private var isPlayingBackFlag: Bool = false
    private var suppressMicCaptureUntil: TimeInterval = 0
    
    private let playbackFormat = AVAudioFormat(standardFormatWithSampleRate: AudioIntercomManager.sampleRate, channels: 1)!
    private var cachedRisingChirp: AVAudioPCMBuffer?
    private var cachedFallingChirp: AVAudioPCMBuffer?
    
    // Pre-allocated recording buffers (accessed on audioQueue)
    private var recordedPTTFloats: [Float] = []
    private var recordedNetworkChunks: [Data] = []
    
    // Adaptive Jitter Buffer for incoming live partner voice
    private var incomingJitterQueue: [AVAudioPCMBuffer] = []
    private var isJitterBuffering: Bool = false
    private var lastIncomingAudioTimestamp: TimeInterval = 0
    
    private var lastVoiceAboveGateTimestamp: TimeInterval = 0
    private var lastUIUpdateTimestamp: TimeInterval = 0
    private var lastFilteredSample: Float = 0.0
    
    private let hapticRigid = UIImpactFeedbackGenerator(style: .rigid)
    private let hapticSoft = UIImpactFeedbackGenerator(style: .light)
    
    public var isActivelyTransmitting: Bool {
        guard !isMuted else { return false }
        return isOpenMicEnabled || isPushToTalkPressed
    }
    
    public override init() {
        super.init()
        hapticRigid.prepare()
        hapticSoft.prepare()
        
        // Pre-synthesize walkie-talkie chirp buffers in memory (takes < 0.2ms, zero runtime cost)
        cachedRisingChirp = Self.makeChirpBuffer(format: playbackFormat, rising: true)
        cachedFallingChirp = Self.makeChirpBuffer(format: playbackFormat, rising: false)
        
        monitorAudioRouteChanges()
        
        // Start in Playback-Only mode so the orange iOS Microphone Warning Icon is OFF at launch!
        audioQueue.async { [weak self] in
            self?.ensurePlaybackEngineOnQueue()
        }
        
        AVAudioApplication.requestRecordPermission { [weak self] granted in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.micPermissionGranted = granted
            }
        }
    }
    
    // MARK: - Playback-Only Engine (Zero Microphone Usage When Idle)
    private func ensurePlaybackEngineOnQueue() {
        if isPlaybackReady, let engine = playbackEngine, engine.isRunning {
            return
        }
        
        let session = AVAudioSession.sharedInstance()
        do {
            if isMicHardwareActive {
                try session.setCategory(
                    .playAndRecord,
                    mode: .default,
                    options: [.allowBluetoothHFP, .allowBluetoothA2DP, .defaultToSpeaker, .mixWithOthers]
                )
            } else {
                // Playback-only category guarantees the orange iOS Mic Warning Icon is OFF when not talking
                try session.setCategory(
                    .playback,
                    mode: .default,
                    options: [.mixWithOthers]
                )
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
            self.playbackEngine = engine
            self.playerNode = player
            self.isPlaybackReady = true
        } catch {
            logger.error("Playback AVAudioEngine start error: \(error.localizedDescription)")
        }
    }
    
    // MARK: - On-Demand Microphone Capture Engine (Active ONLY During PTT or Open Mic)
    private func startMicCaptureOnQueue() {
        guard !isMicHardwareActive else { return }
        
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .default,
                options: [.allowBluetoothHFP, .allowBluetoothA2DP, .defaultToSpeaker, .mixWithOthers]
            )
            try session.setPreferredSampleRate(48000.0)
            try session.setPreferredIOBufferDuration(0.02)
            try session.setActive(true)
        } catch {
            logger.error("AVAudioSession playAndRecord switch error: \(error.localizedDescription)")
        }
        
        // Ensure playback engine stays running after category switch
        if let pbEngine = playbackEngine, !pbEngine.isRunning {
            try? pbEngine.start()
            playerNode?.play()
        } else if !isPlaybackReady {
            isMicHardwareActive = true
            ensurePlaybackEngineOnQueue()
        }
        
        let capEngine = AVAudioEngine()
        let inputNode = capEngine.inputNode
        let hwFormat = inputNode.inputFormat(forBus: 0)
        
        guard hwFormat.sampleRate > 0 && hwFormat.channelCount > 0 else {
            logger.error("Invalid microphone input format")
            return
        }
        
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: hwFormat) { [weak self] buffer, _ in
            guard let self = self, self.isCapturingFlag else { return }
            self.processCapturedBuffer(buffer, hardwareSampleRate: hwFormat.sampleRate)
        }
        
        capEngine.prepare()
        do {
            try capEngine.start()
            self.captureEngine = capEngine
            self.isMicHardwareActive = true
            updateRouteDescriptionOnMain()
            logger.info("On-demand microphone capture started (PTT / Open Mic active).")
        } catch {
            logger.error("Failed to start captureEngine: \(error.localizedDescription)")
        }
    }
    
    private func stopMicCaptureOnQueue() {
        guard isMicHardwareActive else { return }
        isMicHardwareActive = false
        
        if let capEngine = captureEngine {
            capEngine.inputNode.removeTap(onBus: 0)
            capEngine.stop()
        }
        captureEngine = nil
        
        // Switch AVAudioSession back to .playback so iOS immediately turns OFF the orange Mic Warning Indicator!
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playback,
                mode: .default,
                options: [.mixWithOthers]
            )
            try session.setActive(true)
        } catch {
            logger.error("AVAudioSession restore to playback error: \(error.localizedDescription)")
        }
        
        // Ensure playback engine continues smoothly for chirps / incoming partner audio
        if let pbEngine = playbackEngine {
            if !pbEngine.isRunning {
                try? pbEngine.start()
            }
            if let player = playerNode, !player.isPlaying {
                player.play()
            }
        } else {
            isPlaybackReady = false
            ensurePlaybackEngineOnQueue()
        }
        
        updateRouteDescriptionOnMain()
        logger.info("On-demand microphone capture stopped — iOS mic indicator turned OFF.")
    }
    
    // MARK: - Instant Zero-Latency UI Actions
    public func toggleOpenMic() {
        hapticRigid.impactOccurred()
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
            }
        }
    }
    
    public func beginPushToTalk() {
        guard !isPushToTalkPressed else { return }
        hapticRigid.impactOccurred(intensity: 1.0)
        
        // Update UI state immediately (0.0ms latency)
        isPushToTalkPressed = true
        isVoiceGateOpen = true
        
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.recordedPTTFloats.removeAll(keepingCapacity: true)
            self.recordedNetworkChunks.removeAll(keepingCapacity: true)
            self.startMicCaptureOnQueue()
            // Suppress mic for 90ms while rising chirp plays so the mic never records the chirp tone
            self.suppressMicCaptureUntil = Date().timeIntervalSince1970 + 0.09
            self.playChirpOnAudioQueue(rising: true)
            self.isPTTFlag = true
            self.isCapturingFlag = true
        }
    }
    
    public func endPushToTalk() {
        guard isPushToTalkPressed else { return }
        hapticSoft.impactOccurred(intensity: 0.8)
        
        isPushToTalkPressed = false
        if !isOpenMicEnabled {
            isVoiceGateOpen = false
            resetVisualizer()
        }
        
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.isPTTFlag = false
            self.isCapturingFlag = self.isOpenMicFlag
            
            // Immediately release the microphone hardware if Open Mic is not active!
            if !self.isOpenMicFlag {
                self.stopMicCaptureOnQueue()
            }
            
            self.suppressMicCaptureUntil = Date().timeIntervalSince1970 + 0.09
            self.playChirpOnAudioQueue(rising: false)
            
            let capturedChunks = self.recordedNetworkChunks
            let capturedFloats = self.recordedPTTFloats
            self.recordedNetworkChunks.removeAll(keepingCapacity: true)
            self.recordedPTTFloats.removeAll(keepingCapacity: true)
            
            // If riding solo (or if loopback test is enabled while not paired with a real partner), automatically play back the recorded voice test!
            let shouldAutoPlayTest = (!self.isCurrentlyPairedWithRealPartner || self.isLoopbackTestEnabled) && !capturedFloats.isEmpty
            
            if shouldAutoPlayTest && !self.isCurrentlyPairedWithRealPartner {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) { [weak self] in
                    self?.playContiguousFloatSamples(capturedFloats) {}
                }
            }
            
            if !capturedChunks.isEmpty {
                DispatchQueue.main.async {
                    self.delegate?.audioIntercomDidFinishPTTTransmission(self, recordedChunks: capturedChunks)
                }
            }
        }
    }
    
    /// Dedicated 1-Tap Audio System Test (Plays a crystal-clear HD test tone to verify headset/speaker volume without opening the mic)
    public func runQuickSpeakerAndHeadsetTest() {
        hapticRigid.impactOccurred()
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.ensurePlaybackEngineOnQueue()
            self.playChirpOnAudioQueue(rising: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self.scheduleChirpAsync(rising: false)
            }
        }
    }
    
    // MARK: - Real-Time Microphone Buffer Processing
    private func processCapturedBuffer(_ buffer: AVAudioPCMBuffer, hardwareSampleRate: Double) {
        let now = Date().timeIntervalSince1970
        guard now >= suppressMicCaptureUntil && !isPlayingBackFlag else { return }
        
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 1, let floatData = buffer.floatChannelData?[0] else { return }
        
        // Fast RMS calculation (stride by 4 for minimal CPU overhead)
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
        } else if isOpenMicFlag {
            if normalizedLevel >= gateThreshold {
                lastVoiceAboveGateTimestamp = now
                shouldPassGate = true
            } else if (now - lastVoiceAboveGateTimestamp) < 0.45 {
                shouldPassGate = true
            }
        }
        
        // Throttle UI spectrum visualizer updates to 8 Hz (every 125ms)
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
        
        // Resample to 24,000 Hz with linear interpolation & soft limiter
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
            
            // Gentle low-pass smoothing
            let smoothed = (interpolated * 0.85) + (lastFilteredSample * 0.15)
            lastFilteredSample = smoothed
            
            // Clean vocal presence boost with soft-clipping protection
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
    
    // MARK: - Adaptive Jitter-Buffered Partner Voice Playback
    public func playIncomingAudio(data: Data) {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.ensurePlaybackEngineOnQueue()
            guard let playerNode = self.playerNode,
                  let engine = self.playbackEngine,
                  engine.isRunning else { return }
            
            let frameCount = UInt32(data.count / 2)
            guard frameCount > 0,
                  let pcmBuffer = AVAudioPCMBuffer(pcmFormat: self.playbackFormat, frameCapacity: frameCount),
                  let floatPtr = pcmBuffer.floatChannelData?[0] else { return }
            
            pcmBuffer.frameLength = frameCount
            let boost = AppSettingsManager.shared.incomingVoiceVolumeBoost
            
            data.withUnsafeBytes { rawPtr in
                guard let int16Base = rawPtr.baseAddress?.assumingMemoryBound(to: Int16.self) else { return }
                let count = Int(frameCount)
                for i in 0..<count {
                    let normalized = (Float(int16Base[i]) / 32767.0) * boost
                    floatPtr[i] = max(-0.98, min(0.98, normalized))
                }
                
                // 12-sample micro-fade at packet edges to guarantee zero boundary clicks
                let ramp = min(12, count / 4)
                if ramp > 1 {
                    for r in 0..<ramp {
                        let factor = Float(r) / Float(ramp)
                        floatPtr[r] *= factor
                        floatPtr[count - 1 - r] *= factor
                    }
                }
            }
            
            let now = Date().timeIntervalSince1970
            let isNewStream = (now - self.lastIncomingAudioTimestamp) > 0.6
            self.lastIncomingAudioTimestamp = now
            
            if isNewStream {
                self.isJitterBuffering = true
                self.incomingJitterQueue.removeAll(keepingCapacity: true)
                DispatchQueue.main.async {
                    self.isReceivingPartnerVoice = true
                }
            }
            
            if self.isJitterBuffering {
                self.incomingJitterQueue.append(pcmBuffer)
                // Cushion 2 packets (~80ms) before starting playback so wireless jitter never causes dropouts
                if self.incomingJitterQueue.count >= 2 {
                    self.isJitterBuffering = false
                    for queued in self.incomingJitterQueue {
                        playerNode.scheduleBuffer(queued, at: nil, options: [], completionHandler: nil)
                    }
                    self.incomingJitterQueue.removeAll(keepingCapacity: true)
                    if !playerNode.isPlaying {
                        playerNode.play()
                    }
                }
            } else {
                playerNode.scheduleBuffer(pcmBuffer, at: nil, options: []) { [weak self] in
                    guard let self = self else { return }
                    let elapsed = Date().timeIntervalSince1970 - self.lastIncomingAudioTimestamp
                    if elapsed > 0.55 {
                        DispatchQueue.main.async {
                            if self.isReceivingPartnerVoice {
                                self.isReceivingPartnerVoice = false
                            }
                        }
                    }
                }
                if !playerNode.isPlaying {
                    playerNode.play()
                }
            }
        }
    }
    
    // MARK: - Contiguous Playback for Solo Audio Test & Virtual Partner Echo
    public func playEchoTransmission(chunks: [Data], completion: @escaping () -> Void) {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            guard !chunks.isEmpty else {
                DispatchQueue.main.async { completion() }
                return
            }
            
            var allFloats: [Float] = []
            let boost = AppSettingsManager.shared.incomingVoiceVolumeBoost
            
            for chunk in chunks {
                let count = chunk.count / 2
                chunk.withUnsafeBytes { rawPtr in
                    guard let base = rawPtr.baseAddress?.assumingMemoryBound(to: Int16.self) else { return }
                    for i in 0..<count {
                        let f = (Float(base[i]) / 32767.0) * boost
                        allFloats.append(max(-0.98, min(0.98, f)))
                    }
                }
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
                  let engine = self.playbackEngine,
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
            
            for i in 0..<count {
                var val = samples[i]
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
              let engine = self.playbackEngine,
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
    
    // MARK: - Safe Route Change Monitoring (No Feedback Loops!)
    private func monitorAudioRouteChanges() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRouteChange),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )
    }
    
    @objc private func handleRouteChange(notification: Notification) {
        // ONLY react when a physical headset/Bluetooth device is newly connected or disconnected!
        guard let userInfo = notification.userInfo,
              let reasonValue = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else { return }
        
        updateRouteDescriptionOnMain()
        
        guard reason == .newDeviceAvailable || reason == .oldDeviceUnavailable else {
            return
        }
        
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.playbackEngine?.stop()
            self.isPlaybackReady = false
            self.ensurePlaybackEngineOnQueue()
            if self.isMicHardwareActive {
                self.isMicHardwareActive = false
                self.captureEngine?.inputNode.removeTap(onBus: 0)
                self.captureEngine?.stop()
                self.captureEngine = nil
                self.startMicCaptureOnQueue()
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
