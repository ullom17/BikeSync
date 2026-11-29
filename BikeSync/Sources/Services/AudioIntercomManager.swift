import Foundation
import AVFoundation
import OSLog

private let logger = Logger(subsystem: "com.bikesync.app", category: "AudioIntercomManager")

public protocol AudioIntercomDelegate: AnyObject {
    func audioIntercom(_ intercom: AudioIntercomManager, didCaptureAudioChunk data: Data)
    func audioIntercom(_ intercom: AudioIntercomManager, audioLevelDidChange level: Float)
}

public final class AudioIntercomManager: NSObject, ObservableObject {
    @Published public var isOpenMicEnabled: Bool = false {
        didSet {
            if isOpenMicEnabled { ensureAudioEngineStarted() }
        }
    }
    @Published public var isPushToTalkPressed: Bool = false {
        didSet {
            if isPushToTalkPressed { ensureAudioEngineStarted() }
        }
    }
    @Published public var isMuted: Bool = false
    @Published public var isHeadsetConnected: Bool = false
    @Published public var currentInputLevel: Float = 0.0
    
    public weak var delegate: AudioIntercomDelegate?
    
    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var isEngineRunning = false
    
    // Low-bandwidth voice standard: 16 kHz Mono PCM
    private let voiceFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false)
    
    public var shouldTransmitAudio: Bool {
        guard !isMuted else { return false }
        return isOpenMicEnabled || isPushToTalkPressed
    }
    
    public override init() {
        super.init()
        setupAudioSession()
        monitorAudioRouteChanges()
    }
    
    private func setupAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .voiceChat,
                options: [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker]
            )
            try session.setPreferredSampleRate(16000)
            try session.setPreferredIOBufferDuration(0.02)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            checkHeadsetConnection()
        } catch {
            logger.error("Audio session config failed: \(error.localizedDescription)")
        }
    }
    
    public func ensureAudioEngineStarted() {
        guard !isEngineRunning else { return }
        
        // Request microphone permission first
        AVAudioApplication.requestRecordPermission { [weak self] granted in
            guard granted, let self = self else { return }
            DispatchQueue.main.async {
                self.startAudioEngine()
            }
        }
    }
    
    private func startAudioEngine() {
        guard !isEngineRunning else { return }
        guard let voiceFormat = self.voiceFormat else { return }
        
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        
        self.audioEngine = engine
        self.playerNode = player
        
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: voiceFormat)
        
        let inputNode = engine.inputNode
        let inputFormat = inputNode.inputFormat(forBus: 0)
        
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            logger.error("Invalid input format from microphone hardware.")
            return
        }
        
        guard let converter = AVAudioConverter(from: inputFormat, to: voiceFormat) else {
            logger.error("Could not create audio converter from \(inputFormat) to \(voiceFormat)")
            return
        }
        
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, time in
            guard let self = self else { return }
            
            self.calculateAudioLevel(buffer: buffer)
            guard self.shouldTransmitAudio else { return }
            
            guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: voiceFormat, frameCapacity: 1024) else { return }
            var error: NSError?
            converter.convert(to: outputBuffer, error: &error) { inNumPackets, outStatus in
                outStatus.pointee = .haveData
                return buffer
            }
            
            if let channelData = outputBuffer.int16ChannelData {
                let byteCount = Int(outputBuffer.frameLength) * 2
                let data = Data(bytes: channelData[0], count: byteCount)
                self.delegate?.audioIntercom(self, didCaptureAudioChunk: data)
            }
        }
        
        do {
            try engine.start()
            player.play()
            self.isEngineRunning = true
            logger.info("Audio engine running safely.")
        } catch {
            logger.error("Failed to start audio engine: \(error.localizedDescription)")
        }
    }
    
    /// Plays an incoming audio chunk from partner through Bluetooth headset or speaker
    public func playIncomingAudio(data: Data) {
        ensureAudioEngineStarted()
        guard let voiceFormat = self.voiceFormat, let playerNode = self.playerNode else { return }
        
        let frameCount = UInt32(data.count / 2)
        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: voiceFormat, frameCapacity: frameCount) else { return }
        pcmBuffer.frameLength = frameCount
        
        data.withUnsafeBytes { rawBufferPointer in
            if let address = rawBufferPointer.baseAddress {
                memcpy(pcmBuffer.int16ChannelData![0], address, data.count)
            }
        }
        
        playerNode.scheduleBuffer(pcmBuffer, at: nil, options: [], completionHandler: nil)
        if !playerNode.isPlaying {
            playerNode.play()
        }
    }
    
    private func calculateAudioLevel(buffer: AVAudioPCMBuffer) {
        guard let channelData = buffer.floatChannelData?[0] else { return }
        let channelDataArray = Array(UnsafeBufferPointer(start: channelData, count: Int(buffer.frameLength)))
        var sum: Float = 0
        for sample in channelDataArray {
            sum += sample * sample
        }
        let rms = sqrt(sum / Float(buffer.frameLength))
        let level = max(0.0, min(1.0, rms * 5.0))
        DispatchQueue.main.async {
            self.currentInputLevel = level
            self.delegate?.audioIntercom(self, audioLevelDidChange: level)
        }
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
        }
    }
    
    private func checkHeadsetConnection() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        let hasBluetooth = outputs.contains { output in
            output.portType == .bluetoothHFP || output.portType == .bluetoothA2DP || output.portType == .headphones
        }
        self.isHeadsetConnected = hasBluetooth
    }
}
