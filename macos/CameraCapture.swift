import AVFoundation
import Foundation

final class CameraCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let maximumDuration: TimeInterval = 15
    private let queue = DispatchQueue(label: "silent-dictation.camera", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let tracker = FaceTracker()
    private let cropper = MouthCropper()
    private var configured = false
    private var activeID: UUID?
    private var frames: [(timestamp: Double, crop: Data)] = []
    private let blank = Data(count: MouthCropper.side * MouthCropper.side)
    private var hasFace = false
    private var hasLipMotion = false
    private var openings: [(time: Double, value: Double)] = []
    private var ready: (() -> Void)?

    func start(id: UUID, ready: @escaping () -> Void, failed: @escaping (String) -> Void) {
        queue.async {
            guard self.configured || self.configure() else {
                DispatchQueue.main.async { failed("No camera is available.") }
                return
            }
            self.activeID = id
            self.ready = ready
            self.hasFace = false
            self.cropper.reset()
            self.session.startRunning()
            if !self.session.isRunning {
                self.reset()
                DispatchQueue.main.async { failed("Could not start the camera.") }
            }
        }
    }

    func stop(id: UUID, completion: @escaping (Data?) -> Void) {
        queue.async {
            guard id == self.activeID else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            self.activeID = nil
            self.session.stopRunning()
            let data = self.hasLipMotion ? self.resample() : nil
            self.reset()
            DispatchQueue.main.async { completion(data) }
        }
    }

    private func configure() -> Bool {
        let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
            ?? AVCaptureDevice.default(for: .video)
        guard let camera, let input = try? AVCaptureDeviceInput(device: camera) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        output.alwaysDiscardsLateVideoFrames = true
        guard session.canAddInput(input), session.canAddOutput(output) else { return false }
        session.addInput(input)
        session.addOutput(output)
        output.setSampleBufferDelegate(self, queue: queue)
        configured = true
        return true
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard activeID != nil, let buffer = sample.imageBuffer else { return }
        let timestamp = sample.presentationTimeStamp.seconds
        guard timestamp.isFinite else { return }
        if let first = frames.first, timestamp - first.timestamp > maximumDuration { return }
        if let last = frames.last, timestamp <= last.timestamp { return }

        if let face = tracker.detect(buffer), let crop = mouthCrop(buffer, face: face) {
            frames.append((timestamp, crop))
            if !hasLipMotion {
                openings.append((timestamp, face.openness))
                openings.removeAll { $0.time < timestamp - 0.45 }
                let values = openings.map(\.value)
                // SilentFlow's default motion window and mouth-opening threshold.
                hasLipMotion = (values.max() ?? 0) - (values.min() ?? 0) > 0.06
            }
            if !hasFace {
                hasFace = true
                if let ready { DispatchQueue.main.async(execute: ready) }
                ready = nil
            }
        } else if hasFace {
            cropper.reset()
            openings.removeAll()
            frames.append((timestamp, blank))
        }
    }

    private func mouthCrop(_ buffer: CVPixelBuffer, face: FaceSample) -> Data? {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let plane = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        return Data(cropper.crop(
            luma: plane.assumingMemoryBound(to: UInt8.self),
            width: CVPixelBufferGetWidthOfPlane(buffer, 0),
            height: CVPixelBufferGetHeightOfPlane(buffer, 0),
            bytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0),
            points: face.points
        ))
    }

    private func resample() -> Data? {
        guard let first = frames.first?.timestamp, let last = frames.last?.timestamp else { return nil }
        let count = Int((last - first) * 25) + 1
        guard count >= 10 else { return nil }
        var crops = Data(capacity: count * blank.count)
        var nearest = 0
        for index in 0..<count {
            let timestamp = first + Double(index) / 25
            while nearest + 1 < frames.count,
                  abs(frames[nearest + 1].timestamp - timestamp) < abs(frames[nearest].timestamp - timestamp) {
                nearest += 1
            }
            crops.append(frames[nearest].crop)
        }
        return crops
    }

    private func reset() {
        activeID = nil
        ready = nil
        frames.removeAll()
        hasFace = false
        hasLipMotion = false
        openings.removeAll()
        cropper.reset()
    }
}
