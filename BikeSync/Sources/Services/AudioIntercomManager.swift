import Foundation
import AVFoundation
import OSLog

private let logger = Logger(subsystem: "com.bikesync.app", category: "AudioIntercomManager")

public protocol AudioIntercomDelegate: AnyObject {
    func audioIntercom(_ intercom: AudioIntercomManager, didCaptureAudioChunk data: Data)
    func audioIntercom(_ intercom: AudioIntercomManager, audioLevelDidChange level: Float)
}

public final class AudioIntercomManager: NSObject, ObservableObject {
    @Published public var isOpenMicEnabled: Bool = false
    @Published public var isPushToTalkPressed: Bool = false
    @Published public var isMuted: Bool = false
    @Published public var isHeadsetConnected: Bool = false
    @Published public var currentInputLevel: Float = 0.0
    
    public weak var delegate: AudioIntercomDelegate?
    
    private let audioEngine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    
    // Low-bandwidth voice standard: 16 kHz Mono PCM
    private let voiceFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false)!
    
    public var shouldTransmitAudio: Bool {
        guard !isMuted else { return false }
        return isOpenMicEnabled || isPushToTalkPressed
    }
    
    public override init() {
        super.init()
        setupAudioSession()
        setupAudioEngine()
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
            try session.setPreferredIOBufferDuration(0.02) // 20ms low-latency buffer
            try session.setActive(true)
            checkHeadsetConnection()
        } catch {
            logger.error("Audio session config failed: \(error.localizedDescription)")
        }
    }
    
    private func setupAudioEngine() {
        let inputNode = audioEngine.inputNode
        let inputFormat = inputNode.inputFormat(forBus: 0)
        
        // Attach player node for receiving partner's voice
        audioEngine.attach(playerNode)
        audioEngine.connect(playerNode, to: audioEngine.mainMixerNode, format: voiceFormat)
        
        // Format converter for mic input -> 16kHz mono PCM
        let converter = AVAudioConverter(from: inputFormat, to: voiceFormat)!
        
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, time in
            guard let self = self else { return }
            
            // Calculate audio input meter for UI visualizer
            self.calculateAudioLevel(buffer: buffer)
            
            guard self.shouldTransmitAudio else { return }
            
            // Convert to 16kHz mono
            let outputBuffer = AVAudioPCMBuffer(pcmFormat: self.voiceFormat, frameCapacity: 1024)!
            var error: NSError?
            converter.convert(to: outputBuffer, error: &error) { inNumPackets, outStatus in
                outStatus.pointee = .haveData
                return buffer
            }
            
            if let channelData = outputBuffer.int16ChannelData {
                let byteCount = Int(outputBuffer.frameLength) * 2 // 16-bit = 2 bytes
                let data = Data(bytes: channelData[0], count: byteCount)
                self.delegate?.audioIntercom(self, didCaptureAudioChunk: data)
            }
        }
        
        do {
            try audioEngine.start()
            playerNode.play()
            logger.info("Audio engine running.")
        } catch {
            logger.error("Failed to start audio engine: \(error.localizedDescription)")
        }
    }
    
    /// Plays an incoming audio chunk from partner through Bluetooth headset or speaker
    public func playIncomingAudio(data: Data) {
        let frameCount = UInt32(data.count / 2) // 16-bit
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
