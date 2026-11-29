import Foundation
import AVFoundation
import UIKit
import OSLog

private let logger = Logger(subsystem: "com.bikesync.app", category: "AudioIntercomManager")

public protocol AudioIntercomDelegate: AnyObject {
    func audioIntercom(_ intercom: AudioIntercomManager, didCaptureAudioChunk data: Data)
    func audioIntercomDidFinishPTTTransmission(_ intercom: AudioIntercomManager, recordedChunks: [Data])
}

public final class AudioIntercomManager: NSObject, ObservableObject {
    @Published public var isOpenMicEnabled: Bool = false
    @Published public var isPushToTalkPressed: Bool = false
    @Published public var isMuted: Bool = false
    @Published public var isHeadsetConnected: Bool = false
    @Published public var audioRouteDescription: String = "iPhone Speaker"
    @Published public var currentInputLevel: Float = 0.0
    @Published public var audioBands: [Float] = Array(repeating: 0.12, count: 12)
    @Published public var isLoopbackTestEnabled: Bool = false
    @Published public var micPermissionGranted: Bool = false
    @Published public var statusBannerText: String = "HOLD TO TALK"
    
    public weak var delegate: AudioIntercomDelegate?
    
    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var isEngineRunning = false
    private var recordedPTTChunks: [Data] = []
    private var visualSimulationTimer: Timer?
    
    // Standardized 16kHz 16-bit mono PCM format for network transport and playback
    private let transportFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)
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
            try session.setCategory(
                .playAndRecord,
                mode: .voiceChat,
                options: [.allowBluetoothHFP, .allowBluetoothA2DP, .defaultToSpeaker, .mixWithOthers]
            )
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
            resetVisualizer()
        }
    }
    
    public func beginPushToTalk() {
        guard !isPushToTalkPressed else { return }
        hapticRigid.impactOccurred(intensity: 1.0)
        isPushToTalkPressed = true
        recordedPTTChunks.removeAll()
        ensureAudioEngineStarted()
        playWalkieChirp(rising: true)
        startVisualizerHeartbeat()
    }
    
    public func endPushToTalk() {
        guard isPushToTalkPressed else { return }
        hapticSoft.impactOccurred(intensity: 0.8)
        isPushToTalkPressed = false
        playWalkieChirp(rising: false)
        
        if !isOpenMicEnabled {
            stopVisualizerHeartbeat()
            resetVisualizer()
        }
        
        let captured = recordedPTTChunks
        recordedPTTChunks.removeAll()
        delegate?.audioIntercomDidFinishPTTTransmission(self, recordedChunks: captured)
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
        guard !isEngineRunning, let transportFormat = self.transportFormat else { return }
        setupAudioSession()
        
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        self.audioEngine = engine
        self.playerNode = player
        
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: transportFormat)
        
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
            logger.info("Audio engine started at hardware sample rate: \(hwFormat.sampleRate)")
        } catch {
            logger.error("Could not start audio engine: \(error.localizedDescription)")
        }
    }
    
    /// Hardware-agnostic audio processing: extracts RMS level, updates 12-band spectrum, and downsamples to 16kHz Int16 PCM
    private func processMicrophoneBuffer(_ buffer: AVAudioPCMBuffer, hardwareSampleRate: Double) {
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0, let floatData = buffer.floatChannelData?[0] else { return }
        
        // 1. Compute RMS level for real-time voice waveform
        var sumSquares: Float = 0.0
        for i in 0..<frameLength {
            let s = floatData[i]
            sumSquares += s * s
        }
        let rms = sqrt(sumSquares / Float(frameLength))
        let normalizedLevel = min(1.0, max(0.05, rms * 7.5))
        
        if self.isActivelyTransmitting {
            DispatchQueue.main.async {
                self.currentInputLevel = normalizedLevel
                self.updateSpectrumBands(with: normalizedLevel)
            }
        }
        
        guard self.isActivelyTransmitting else { return }
        
        // 2. Downsample directly to 16kHz Int16 PCM safely
        let ratio = max(1.0, hardwareSampleRate / 16000.0)
        let outSampleCount = Int(Double(frameLength) / ratio)
        guard outSampleCount > 0 else { return }
        
        var int16Samples = [Int16](repeating: 0, count: outSampleCount)
        for i in 0..<outSampleCount {
            let srcIndex = min(frameLength - 1, Int(Double(i) * ratio))
            let clamped = max(-1.0, min(1.0, floatData[srcIndex]))
            int16Samples[i] = Int16(clamped * 32767.0)
        }
        
        let data = int16Samples.withUnsafeBufferPointer { Data(buffer: $0) }
        
        if self.isPushToTalkPressed && self.recordedPTTChunks.count < 400 {
            self.recordedPTTChunks.append(data)
        }
        
        if self.isLoopbackTestEnabled {
            self.playIncomingAudio(data: data)
        }
        
        self.delegate?.audioIntercom(self, didCaptureAudioChunk: data)
    }
    
    // MARK: - Playback & Walkie-Talkie Chirp Synthesis
    public func playIncomingAudio(data: Data) {
        if !isEngineRunning {
            startAudioEngine()
        }
        guard let transportFormat = self.transportFormat,
              let playerNode = self.playerNode,
              let engine = self.audioEngine,
              engine.isRunning else { return }
        
        let frameCount = UInt32(data.count / 2)
        guard frameCount > 0,
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: transportFormat, frameCapacity: frameCount),
              let channelPtr = pcmBuffer.int16ChannelData?[0] else { return }
        
        pcmBuffer.frameLength = frameCount
        data.withUnsafeBytes { rawPtr in
            if let base = rawPtr.baseAddress {
                memcpy(channelPtr, base, Int(frameCount) * 2)
            }
        }
        
        playerNode.scheduleBuffer(pcmBuffer, at: nil, options: [], completionHandler: nil)
        if !playerNode.isPlaying {
            playerNode.play()
        }
    }
    
    /// Plays back a series of recorded audio chunks (used for Virtual Partner walkie-talkie echo test)
    public func playEchoTransmission(chunks: [Data], completion: @escaping () -> Void) {
        guard !chunks.isEmpty else {
            completion()
            return
        }
        playWalkieChirp(rising: true)
        for chunk in chunks {
            playIncomingAudio(data: chunk)
        }
        let durationSeconds = Double(chunks.reduce(0) { $0 + $1.count }) / (16000.0 * 2.0)
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.5, durationSeconds)) { [weak self] in
            self?.playWalkieChirp(rising: false)
            completion()
        }
    }
    
    /// Synthesizes a clean tactical walkie-talkie chirp tone in memory
    public func playWalkieChirp(rising: Bool) {
        if !isEngineRunning {
            startAudioEngine()
        }
        guard let transportFormat = self.transportFormat,
              let playerNode = self.playerNode,
              let engine = self.audioEngine,
              engine.isRunning else { return }
        
        let sampleRate = 16000.0
        let duration = 0.075 // 75ms tactical chirp
        let frameCount = UInt32(sampleRate * duration)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: transportFormat, frameCapacity: frameCount),
              let ptr = buffer.int16ChannelData?[0] else { return }
        buffer.frameLength = frameCount
        
        let startFreq = rising ? 1150.0 : 1550.0
        let endFreq = rising ? 1650.0 : 1050.0
        
        for i in 0..<Int(frameCount) {
            let progress = Double(i) / Double(frameCount)
            let freq = startFreq + (endFreq - startFreq) * progress
            let envelope = sin(progress * .pi) // Smooth fade in/out to avoid pop
            let sample = sin(2.0 * .pi * freq * (Double(i) / sampleRate)) * envelope * 0.25
            ptr[i] = Int16(sample * 32767.0)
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
    
    // MARK: - Audio Route Monitoring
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
        }
    }
    
    private func checkHeadsetConnection() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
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
