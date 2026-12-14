import AVFoundation
import Foundation

/// One microphone capture with no audio files. Only the tap writes to the buffer.
final class WhisperCapture {
    private var engine: AVAudioEngine?
    private var buffer: MicrophoneBuffer?
    private var rate = 0

    var isRecording: Bool { engine != nil }

    static var hasPermission: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    static func requestPermission(completion: @escaping (String) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { allowed in
            DispatchQueue.main.async {
                completion(allowed
                           ? "Microphone access allowed."
                           : "Allow microphone access in System Settings → Privacy & Security.")
            }
        }
    }

    func start() -> String? {
        guard Self.hasPermission else { return "Choose Allow Whisper Access in the menu." }
        let engine = AVAudioEngine()
        let mic = engine.inputNode
        let format = mic.outputFormat(forBus: 0)
        guard format.channelCount > 0, (8000...192000).contains(format.sampleRate),
              format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else {
            return "The default microphone did not provide a usable audio format."
        }

        rate = Int(format.sampleRate.rounded())
        let buffer = MicrophoneBuffer(maximumBytes: rate * 18 * MemoryLayout<Float>.size)
        mic.installTap(onBus: 0, bufferSize: 1024, format: format) { samples, _ in
            guard let channel = samples.floatChannelData?[0] else { return }
            buffer.append(channel, frames: Int(samples.frameLength))
        }
        do {
            try engine.start()
            self.engine = engine
            self.buffer = buffer
            return nil
        } catch {
            mic.removeTap(onBus: 0)
            return "Could not start the microphone: \(error.localizedDescription)"
        }
    }

    func stop() -> (samples: Data, rate: Int)? {
        guard let engine, let buffer else { return nil }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        self.engine = nil
        self.buffer = nil
        return (buffer.take(), rate)
    }

    func cancel() {
        _ = stop()
    }
}

private final class MicrophoneBuffer {
    private let lock = NSLock()
    private let maximumBytes: Int
    private var samples = Data()

    init(maximumBytes: Int) {
        self.maximumBytes = maximumBytes
        samples.reserveCapacity(maximumBytes)
    }

    func append(_ channel: UnsafePointer<Float>, frames: Int) {
        lock.withLock {
            let size = min(frames * MemoryLayout<Float>.size, maximumBytes - samples.count)
            guard size > 0 else { return }
            samples.append(contentsOf: UnsafeRawBufferPointer(start: channel, count: size))
        }
    }

    func take() -> Data {
        lock.withLock {
            let audio = samples
            samples = Data()
            return audio
        }
    }
}
