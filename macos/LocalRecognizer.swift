import Darwin
import Foundation

struct RecognitionResult: Decodable {
    struct Word: Decodable {
        let text: String
        let probability: Double
    }

    var text: String?
    var error: String?
    var words: [Word]?
}

/// Sends one request at a time to a warm local recognition process.
final class LocalRecognizer {
    enum Kind { case camera, whisper }

    private let workspace: URL
    private let kind: Kind
    private let writer = DispatchQueue(label: "silent-dictation.inference")
    private var process: Process?
    private var input: Pipe?
    private var output: Pipe?
    private var received = Data()
    private var nextRequest = 0
    private var pending: (id: Int, completion: (RecognitionResult) -> Void)?
    private var timeout: DispatchWorkItem?
    private(set) var ready = false
    var statusChanged: ((String) -> Void)?

    init(workspace: URL, kind: Kind = .camera) {
        self.workspace = workspace
        self.kind = kind
        signal(SIGPIPE, SIG_IGN)
    }

    func start() {
        guard process == nil else { return }
        let state = workspace.appendingPathComponent(".benchmark")
        let inference = state.appendingPathComponent("silent-flow/inference")
        let python = inference.appendingPathComponent(".venv/bin/python")
        let child = Process()
        var env = ["HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1"]
        if kind == .camera {
            guard configureCamera(child, state: state, inference: inference, python: python) else { return }
            child.standardError = FileHandle.nullDevice
        } else {
            let packages = state.appendingPathComponent("whisper-packages")
            let model = state.appendingPathComponent("whisper-model")
            let worker = workspace.appendingPathComponent("whisper_worker.py")
            let files = [python, packages.appendingPathComponent("faster_whisper"),
                         model.appendingPathComponent("model.bin"), worker]
            guard files.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
                statusChanged?("Run bash setup-whisper.sh to install local Whisper.")
                return
            }
            env["PYTHONPATH"] = packages.path
            child.arguments = ["-B", worker.path, model.path]
            let log = state.appendingPathComponent("whisper.log")
            try? Data().write(to: log)
            child.standardError = (try? FileHandle(forWritingTo: log)) ?? FileHandle.nullDevice
        }

        child.executableURL = python
        child.environment = ProcessInfo.processInfo.environment.merging(env) { _, new in new }
        let input = Pipe(), output = Pipe()
        child.standardInput = input
        child.standardOutput = output
        child.terminationHandler = { [weak self] child in
            DispatchQueue.main.async {
                guard let self, self.process === child else { return }
                self.fail(self.kind == .whisper
                          ? "Local Whisper exited. See .benchmark/whisper.log."
                          : "Recognizer exited. Choose Restart Recognizer.")
            }
        }
        output.fileHandleForReading.readabilityHandler = { [weak self, weak child] handle in
            let bytes = handle.availableData
            if bytes.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async {
                guard let self, let child, self.process === child else { return }
                self.receive(bytes)
            }
        }
        do {
            try child.run()
            process = child
            self.input = input
            self.output = output
            statusChanged?(kind == .camera ? "Loading lip reader…" : "Loading local Whisper…")
            armTimeout(after: 60, message: "Recognizer did not start. Choose Restart Recognizer.")
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            statusChanged?("Could not launch the local recognizer.")
        }
    }

    private func configureCamera(_ child: Process, state: URL, inference: URL, python: URL) -> Bool {
        let profile = state.appendingPathComponent("personal-profile")
        let models = state.appendingPathComponent("models")
        let required = ["vsr/model.json", "vsr/model.pth", "lm/model.json", "lm/model.pth"]
        guard FileManager.default.isExecutableFile(atPath: python.path),
              required.allSatisfy({ FileManager.default.fileExists(atPath: models.appendingPathComponent($0).path) }),
              FileManager.default.fileExists(atPath: profile.appendingPathComponent("adapted.pt").path)
        else {
            statusChanged?("Local model or calibration is missing.")
            return false
        }
        child.arguments = [
            "-B", inference.appendingPathComponent("server.py").path,
            "--models", models.path, "--profile", profile.path, "--no-llm"
        ]
        return true
    }

    func decode(_ frames: Data, completion: @escaping (RecognitionResult) -> Void) {
        let size = MouthCropper.side * MouthCropper.side
        // A non-final request skips SilentFlow's clip retention for labeling.
        send(frames, header: ["type": "decode", "frames": frames.count / size,
                              "final": false, "quiet": true, "beam": 10], completion: completion)
    }

    func transcribe(_ samples: Data, rate: Int, includeWords: Bool,
                    completion: @escaping (RecognitionResult) -> Void) {
        send(samples, header: ["samples": samples.count / MemoryLayout<Float>.size, "rate": rate,
                               "include_words": includeWords],
             completion: completion)
    }

    private func send(_ bytes: Data, header: [String: Any], completion: @escaping (RecognitionResult) -> Void) {
        guard ready, pending == nil, let child = process, let handle = input?.fileHandleForWriting else {
            completion(.init(error: "The local recognizer is unavailable."))
            return
        }
        nextRequest += 1
        let id = nextRequest
        pending = (id, completion)
        let message = header.merging(["id": id]) { _, new in new }
        armTimeout(after: 20, message: "Recognizer timed out. Choose Restart Recognizer.")
        writer.async { [weak self] in
            do {
                var payload = try JSONSerialization.data(withJSONObject: message)
                payload.append(0x0A)
                payload.append(bytes)
                try handle.write(contentsOf: payload)
            } catch {
                DispatchQueue.main.async {
                    guard let self, self.process === child, self.pending?.id == id else { return }
                    self.fail("Could not send the recording to the recognizer.")
                }
            }
        }
    }

    private func receive(_ bytes: Data) {
        received.append(bytes)
        while let newline = received.firstIndex(of: 0x0A) {
            let line = Data(received[..<newline])
            received.removeSubrange(...newline)
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let type = object["type"] as? String else { continue }
            switch type {
            case "ready":
                guard kind == .whisper || object["profile"] as? Bool == true else {
                    fail("The recognizer could not load your calibration.")
                    return
                }
                ready = true
                cancelTimeout()
                statusChanged?(kind == .camera ? "Lip reader ready" : "Whisper ready")
            case "result":
                guard let request = pending, object["id"] as? Int == request.id,
                      object["done"] as? Bool == true else { continue }
                pending = nil
                cancelTimeout()
                let result = try? JSONDecoder().decode(RecognitionResult.self, from: line)
                request.completion(result ?? .init(text: object["text"] as? String,
                                                  error: object["error"] as? String))
            default:
                continue
            }
        }
    }

    private func armTimeout(after seconds: TimeInterval, message: String) {
        cancelTimeout()
        let task = DispatchWorkItem { [weak self] in self?.fail(message) }
        timeout = task
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: task)
    }

    private func cancelTimeout() {
        timeout?.cancel()
        timeout = nil
    }

    private func fail(_ message: String) {
        let request = pending
        pending = nil
        stop()
        statusChanged?(message)
        request?.completion(.init(error: message))
    }

    func stop() {
        cancelTimeout()
        ready = false
        output?.fileHandleForReading.readabilityHandler = nil
        if process?.isRunning == true { process?.terminate() }
        process = nil
        input = nil
        output = nil
        received.removeAll()
        let request = pending
        pending = nil
        request?.completion(.init())
    }
}
