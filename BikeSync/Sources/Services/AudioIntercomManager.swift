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
    /// Wideband HD Voice Sample Rate (24 kHz)
    public static let sampleRate: Double = 24000.0
    
    @Published public var isOpenMicEnabled: Bool = false
    @Published public var isPushToTalkPressed: Bool = false
    @Published public var isMuted: Bool = false
    @Published public var isHeadsetConnected: Bool = false
    @Published public var audioRouteDescription: String = "iPhone Speaker"
    @Published public var currentInputLevel: Float = 0.0
    @Published public var audioBands: [Float] = Array(repeating: 0.12, count: 12)
    /// Delayed Voice Echo Test (records your phrase and plays it back cleanly after you finish speaking so there is zero speaker feedback howl)
    @Published public var isLoopbackTestEnabled: Bool = false
    @Published public var micPermissionGranted: Bool = false
    @Published public var isVoiceGateOpen: Bool = false
    @Published public var isPlayingBackAudio: Bool = false
    
    public weak var delegate: AudioIntercomDelegate?
    
    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var isEngineRunning = false
    
    // Native Float32 non-interleaved format required by AVAudioEngine's graph mixer
    private let playbackFormat = AVAudioFormat(standardFormatWithSampleRate: AudioIntercomManager.sampleRate, channels: 1)
    
    private var recordedPTTFloats: [Float] = []
    private var recordedNetworkChunks: [Data] = []
    private var visualSimulationTimer: Timer?
    private var lastVoiceAboveGateTimestamp: TimeInterval = 0
    private var suppressMicCaptureUntil: TimeInterval = 0
    
    // Simple state variable for single-pole low-pass warming filter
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
        setupAudioSession()
        monitorAudioRouteChanges()
    }
    
    private func setupAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            // Use .default mode instead of .voiceChat so iOS does not force 8kHz narrowband telephone compression or aggressive AGC distortion
            try session.setCategory(
                .playAndRecord,
                mode: .default,
                options: [.allowBluetoothHFP, .allowBluetoothA2DP, .defaultToSpeaker, .mixWithOthers]
            )
            try session.setPreferredSampleRate(48000.0)
            try session.setPreferredIOBufferDuration(0.01) // Ultra-clean 10ms hardware buffer
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            checkHeadsetConnection()
        } catch {
            logger.error("Audio session config error: \(error.localizedDescription)")
        }
    }
    
    // MARK: - Explicit PTT & Open Mic Actions
    public func toggleOpenMic() {
        hapticRigid.impactOccurred()
        isOpenMicEnabled.toggle()
        if isOpenMicEnabled {
            ensureAudioEngineStarted()
            playWalkieChirp(rising: true)
        } else {
            playWalkieChirp(rising: false)
            isVoiceGateOpen = false
            resetVisualizer()
        }
    }
    
    public func beginPushToTalk() {
        guard !isPushToTalkPressed else { return }
        hapticRigid.impactOccurred(intensity: 1.0)
        ensureAudioEngineStarted()
        
        // Play chirp BEFORE opening mic capture and suppress mic for 110ms so the mic never records the beep!
        suppressMicCaptureUntil = Date().timeIntervalSince1970 + 0.11
        playWalkieChirp(rising: true)
        
        recordedPTTFloats.removeAll(keepingCapacity: true)
        recordedNetworkChunks.removeAll(keepingCapacity: true)
        isPushToTalkPressed = true
        isVoiceGateOpen = true
        startVisualizerHeartbeat()
    }
    
    public func endPushToTalk() {
        guard isPushToTalkPressed else { return }
        hapticSoft.impactOccurred(intensity: 0.8)
        isPushToTalkPressed = false
        
        suppressMicCaptureUntil = Date().timeIntervalSince1970 + 0.11
        playWalkieChirp(rising: false)
        
        if !isOpenMicEnabled {
            isVoiceGateOpen = false
            stopVisualizerHeartbeat()
            resetVisualizer()
        }
        
        let capturedChunks = recordedNetworkChunks
        let capturedFloats = recordedPTTFloats
        recordedNetworkChunks.removeAll()
        recordedPTTFloats.removeAll()
        
        // If user enabled Solo Mic Loopback Test (and not already in Virtual Partner mode which echoes via ViewModel), play back crystal-clear contiguous buffer after 0.35s
        if isLoopbackTestEnabled && !capturedFloats.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.playContiguousFloatSamples(capturedFloats) {}
            }
        }
        
        delegate?.audioIntercomDidFinishPTTTransmission(self, recordedChunks: capturedChunks)
    }
    
    // MARK: - Audio Engine Lifecycle
    public func ensureAudioEngineStarted() {
        AVAudioApplication.requestRecordPermission { [weak self] granted in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.micPermissionGranted = granted
                if granted && !self.isEngineRunning {
                    self.startAudioEngine()
                }
            }
        }
    }
    
    private func startAudioEngine() {
        guard !isEngineRunning, let playbackFormat = self.playbackFormat else { return }
        setupAudioSession()
        
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        self.audioEngine = engine
        self.playerNode = player
        
        engine.attach(player)
        // Connect using native 32-bit Float format so AVAudioEngine never distorts or glitches buffer boundaries
        engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
        
        let inputNode = engine.inputNode
        let hwFormat = inputNode.inputFormat(forBus: 0)
        
        guard hwFormat.sampleRate > 0 && hwFormat.channelCount > 0 else {
            logger.error("Microphone hardware format invalid: \(hwFormat)")
            return
        }
        
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [weak self] buffer, _ in
            guard let self = self else { return }
            self.processMicrophoneBuffer(buffer, hardwareSampleRate: hwFormat.sampleRate)
        }
        
        do {
            try engine.start()
            player.play()
            self.isEngineRunning = true
            logger.info("HD Audio engine started. HW rate: \(hwFormat.sampleRate) -> Transport rate: \(Self.sampleRate)")
        } catch {
            logger.error("Could not start audio engine: \(error.localizedDescription)")
        }
    }
    
    // MARK: - Anti-Aliased Fractional Resampling & Noise-Gated Capture
    private func processMicrophoneBuffer(_ buffer: AVAudioPCMBuffer, hardwareSampleRate: Double) {
        let now = Date().timeIntervalSince1970
        // Do not capture microphone audio while walkie-talkie chirp or echo playback is active
        guard now >= suppressMicCaptureUntil && !isPlayingBackAudio else { return }
        
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 1, let floatData = buffer.floatChannelData?[0] else { return }
        
        // 1. Compute RMS level for voice gate and spectrum visualizer
        var sumSquares: Float = 0.0
        for i in 0..<frameLength {
            let s = floatData[i]
            sumSquares += s * s
        }
        let rms = sqrt(sumSquares / Float(frameLength))
        let normalizedLevel = min(1.0, max(0.03, rms * 7.0))
        
        let gateThreshold = AppSettingsManager.shared.openMicWindGateThreshold
        var shouldPassGate = false
        
        if isPushToTalkPressed {
            shouldPassGate = true
        } else if isOpenMicEnabled {
            if normalizedLevel >= gateThreshold {
                lastVoiceAboveGateTimestamp = now
                shouldPassGate = true
            } else if (now - lastVoiceAboveGateTimestamp) < 0.45 {
                shouldPassGate = true
            }
        }
        
        if self.isActivelyTransmitting {
            DispatchQueue.main.async {
                self.currentInputLevel = normalizedLevel
                self.isVoiceGateOpen = shouldPassGate
                self.updateSpectrumBands(with: shouldPassGate ? normalizedLevel : 0.10)
            }
        }
        
        guard self.isActivelyTransmitting && shouldPassGate else { return }
        
        // 2. High-Quality Anti-Aliased Linear Interpolation Resampling to 24,000 Hz
        let ratio = hardwareSampleRate / Self.sampleRate
        let outSampleCount = Int(Double(frameLength - 1) / ratio)
        guard outSampleCount > 0 else { return }
        
        var resampledFloats = [Float](repeating: 0, count: outSampleCount)
        var int16Packet = [Int16](repeating: 0, count: outSampleCount)
        
        let kernelRadius = max(1, Int(ratio * 0.5))
        
        for i in 0..<outSampleCount {
            let exactPos = Double(i) * ratio
            let baseIndex = Int(exactPos)
            let frac = Float(exactPos - Double(baseIndex))
            
            // Anti-aliasing boxcar pre-average + linear fractional interpolation
            let s0 = floatData[min(frameLength - 1, baseIndex)]
            let s1 = floatData[min(frameLength - 1, baseIndex + 1)]
            var sample = s0 + (s1 - s0) * frac
            
            if kernelRadius >= 2 && (baseIndex + 2) < frameLength {
                sample = (sample * 0.7) + (floatData[baseIndex + 2] * 0.3)
            }
            
            // Gentle single-pole smoothing + soft knee limiter to prevent digital clipping
            let smoothed = (sample * 0.82) + (lastFilteredSample * 0.18)
            lastFilteredSample = smoothed
            
            // Soft tanh-like saturation limiter for crisp vocal presence
            let boosted = smoothed * 1.35
            let limited = boosted / (1.0 + abs(boosted) * 0.35)
            let clamped = max(-0.98, min(0.98, limited))
            
            resampledFloats[i] = clamped
            int16Packet[i] = Int16(clamped * 32767.0)
        }
        
        let data = int16Packet.withUnsafeBufferPointer { Data(buffer: $0) }
        
        if self.isPushToTalkPressed && self.recordedNetworkChunks.count < 600 {
            self.recordedNetworkChunks.append(data)
            self.recordedPTTFloats.append(contentsOf: resampledFloats)
        }
        
        self.delegate?.audioIntercom(self, didCaptureAudioChunk: data)
    }
    
    // MARK: - Crystal-Clear Native Float32 Playback
    public func playIncomingAudio(data: Data) {
        if !isEngineRunning {
            startAudioEngine()
        }
        guard let playbackFormat = self.playbackFormat,
              let playerNode = self.playerNode,
              let engine = self.audioEngine,
              engine.isRunning else { return }
        
        let frameCount = UInt32(data.count / 2)
        guard frameCount > 0,
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: playbackFormat, frameCapacity: frameCount),
              let floatPtr = pcmBuffer.floatChannelData?[0] else { return }
        
        pcmBuffer.frameLength = frameCount
        let boost = AppSettingsManager.shared.incomingVoiceVolumeBoost
        
        data.withUnsafeBytes { rawPtr in
            guard let int16Base = rawPtr.baseAddress?.assumingMemoryBound(to: Int16.self) else { return }
            let count = Int(frameCount)
            for i in 0..<count {
                let normalized = (Float(int16Base[i]) / 32767.0) * boost
                // Smooth soft-clipper so boosted audio never crackles
                floatPtr[i] = max(-0.98, min(0.98, normalized))
            }
            
            // 16-sample micro-ramp at packet edges to eliminate any inter-packet boundary click
            let ramp = min(16, count / 4)
            if ramp > 1 {
                for r in 0..<ramp {
                    let factor = Float(r) / Float(ramp)
                    floatPtr[r] *= factor
                    floatPtr[count - 1 - r] *= factor
                }
            }
        }
        
        playerNode.scheduleBuffer(pcmBuffer, at: nil, options: [], completionHandler: nil)
        if !playerNode.isPlaying {
            playerNode.play()
        }
    }
    
    /// Concatenates all chunks into a single contiguous, click-free Float32 buffer for smooth playback
    public func playEchoTransmission(chunks: [Data], completion: @escaping () -> Void) {
        guard !chunks.isEmpty else {
            completion()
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
        
        playContiguousFloatSamples(allFloats, completion: completion)
    }
    
    private func playContiguousFloatSamples(_ samples: [Float], completion: @escaping () -> Void) {
        if !isEngineRunning {
            startAudioEngine()
        }
        guard !samples.isEmpty,
              let playbackFormat = self.playbackFormat,
              let playerNode = self.playerNode,
              let engine = self.audioEngine,
              engine.isRunning else {
            completion()
            return
        }
        
        isPlayingBackAudio = true
        let frameCount = UInt32(samples.count)
        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: playbackFormat, frameCapacity: frameCount),
              let floatPtr = pcmBuffer.floatChannelData?[0] else {
            isPlayingBackAudio = false
            completion()
            return
        }
        
        pcmBuffer.frameLength = frameCount
        let count = samples.count
        let fadeSamples = min(300, count / 6) // Smooth 12ms fade-in/out envelope
        
        for i in 0..<count {
            var val = samples[i]
            if i < fadeSamples {
                val *= Float(i) / Float(fadeSamples)
            } else if i > (count - fadeSamples) {
                val *= Float(count - i) / Float(fadeSamples)
            }
            floatPtr[i] = val
        }
        
        playWalkieChirp(rising: true)
        playerNode.scheduleBuffer(pcmBuffer, at: nil, options: [], completionHandler: nil)
        if !playerNode.isPlaying {
            playerNode.play()
        }
        
        let durationSeconds = Double(count) / Self.sampleRate
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.3, durationSeconds + 0.12)) { [weak self] in
            self?.playWalkieChirp(rising: false)
            self?.isPlayingBackAudio = false
            completion()
        }
    }
    
    public func playWalkieChirp(rising: Bool) {
        guard AppSettingsManager.shared.walkieChirpEnabled else { return }
        if !isEngineRunning {
            startAudioEngine()
        }
        guard let playbackFormat = self.playbackFormat,
              let playerNode = self.playerNode,
              let engine = self.audioEngine,
              engine.isRunning else { return }
        
        let duration = 0.065
        let frameCount = UInt32(Self.sampleRate * duration)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: playbackFormat, frameCapacity: frameCount),
              let ptr = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = frameCount
        
        let startFreq = rising ? 1100.0 : 1500.0
        let endFreq = rising ? 1550.0 : 1050.0
        
        for i in 0..<Int(frameCount) {
            let progress = Double(i) / Double(frameCount)
            let freq = startFreq + (endFreq - startFreq) * progress
            let envelope = sin(progress * .pi)
            let sample = sin(2.0 * .pi * freq * (Double(i) / Self.sampleRate)) * envelope * 0.16
            ptr[i] = Float(sample)
        }
        
        playerNode.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        if !playerNode.isPlaying {
            playerNode.play()
        }
    }
    
    // MARK: - Spectrum Visualizer Helpers
    private func startVisualizerHeartbeat() {
        visualSimulationTimer?.invalidate()
        visualSimulationTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            guard let self = self, self.isActivelyTransmitting else { return }
            let base = max(0.22, self.currentInputLevel)
            self.updateSpectrumBands(with: base)
        }
    }
    
    private func stopVisualizerHeartbeat() {
        visualSimulationTimer?.invalidate()
        visualSimulationTimer = nil
    }
    
    private func updateSpectrumBands(with level: Float) {
        var newBands: [Float] = []
        for i in 0..<12 {
            let centerWeight = 1.0 - abs(Float(i) - 5.5) / 7.5
            let jitter = Float.random(in: 0.7...1.3)
            let val = min(1.0, max(0.15, level * centerWeight * jitter))
            newBands.append(val)
        }
        self.audioBands = newBands
    }
    
    private func resetVisualizer() {
        self.currentInputLevel = 0.0
        self.audioBands = Array(repeating: 0.12, count: 12)
    }
    
    private func monitorAudioRouteChanges() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRouteChange),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )
    }
    
    @objc private func handleRouteChange(notification: Notification) {
        DispatchQueue.main.async {
            self.checkHeadsetConnection()
            // Re-bind audio engine input tap if user connected or disconnected a Bluetooth headset mid-ride
            if self.isEngineRunning {
                self.restartAudioEngineForRouteChange()
            }
        }
    }
    
    private func restartAudioEngineForRouteChange() {
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        isEngineRunning = false
        startAudioEngine()
    }
    
    private func checkHeadsetConnection() {
        let session = AVAudioSession.sharedInstance()
        // If a Bluetooth headset with microphone is available in inputs, prefer it automatically
        if let availableInputs = session.availableInputs {
            if let btInput = availableInputs.first(where: { $0.portType == .bluetoothHFP || $0.portType == .headsetMic }) {
                try? session.setPreferredInput(btInput)
            }
        }
        
        let outputs = session.currentRoute.outputs
        if let first = outputs.first {
            self.audioRouteDescription = first.portName
            let isBT = first.portType == .bluetoothHFP || first.portType == .bluetoothA2DP || first.portType == .bluetoothLE || first.portType == .headphones
            self.isHeadsetConnected = isBT
        } else {
            self.audioRouteDescription = "Speaker"
            self.isHeadsetConnected = false
        }
    }
}
