import AppKit
import ApplicationServices
import AVFoundation
import SwiftUI

enum DictationMode: String, CaseIterable {
    case camera
    case whisper
    case combined

    var usesCamera: Bool { self != .whisper }
    var usesMicrophone: Bool { self != .camera }

    var title: String {
        switch self {
        case .camera: return "Lips"
        case .whisper: return "Whisper"
        case .combined: return "Whisper + lips"
        }
    }
}

@main
struct SilentDictationApp: App {
    @NSApplicationDelegateAdaptor(DictationDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("Silent Dictation", systemImage: "captions.bubble") {
            DictationMenu(model: delegate.model)
        }
    }
}

final class DictationDelegate: NSObject, NSApplicationDelegate {
    let model = DictationModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.shutdown()
    }
}

struct DictationMenu: View {
    @ObservedObject var model: DictationModel

    var body: some View {
        if model.mode.usesCamera { Text(model.status) }
        if model.mode.usesMicrophone { Text(model.whisperStatus) }
        Text("\(model.mode.title) · \(model.configuredShortcut.title)")
        if !model.shortcutAvailable { Text("Dictation shortcut unavailable") }
        Menu("Settings") {
            Picker("Mode", selection: Binding(get: { model.mode }, set: model.setMode)) {
                ForEach(DictationMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.inline)
            Divider()
            Button("Change Shortcut…") {
                DispatchQueue.main.async { model.recordShortcut() }
            }
        }
        .disabled(model.busy)
        Divider()
        if model.permissions.camera {
            Text("Camera Access Allowed")
        } else {
            Button("Allow Camera Access", action: model.requestCamera)
        }
        if model.permissions.microphone {
            Text("Microphone Access Allowed")
        } else {
            Button("Allow Whisper Access", action: model.requestWhisper)
        }
        if model.permissions.accessibility {
            Text("Text Insertion Allowed")
        } else {
            Button("Allow Text Insertion", action: model.requestAccessibility)
        }
        Button("Copy Last Transcript", action: model.copyLast)
            .disabled(model.lastTranscript.isEmpty)
        Button("Restart Recognizer", action: model.restartRecognizer)
            .disabled(model.busy)
        Divider()
        Button("Quit Silent Dictation") { NSApplication.shared.terminate(nil) }
    }
}

struct DictationPermissions: Equatable {
    let camera = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    let microphone = WhisperCapture.hasPermission
    let accessibility = AXIsProcessTrusted()
}

final class DictationModel: ObservableObject {
    private static let modeKey = "dictationMode"
    private static let shortcutKey = "dictationShortcut"

    @Published private(set) var status = "Loading local recognizer…"
    @Published private(set) var whisperStatus = "Loading local Whisper…"
    @Published private(set) var lastTranscript = ""
    @Published private(set) var busy = false
    @Published private(set) var permissions = DictationPermissions()
    @Published private(set) var mode: DictationMode
    @Published private(set) var configuredShortcut: DictationShortcut
    @Published private(set) var shortcutAvailable = false
    private let defaults: UserDefaults
    private let camera = CameraCapture()
    private let whisper = WhisperCapture()
    private let cue = DictationCue()
    private let recognizer: LocalRecognizer
    private let whisperRecognizer: LocalRecognizer
    private var shortcut: HoldShortcut?
    private var permissionTimer: Timer?
    private var held = false
    private var editingShortcut = false
    private var capture: (id: UUID, mode: DictationMode, target: DictationTarget?, finishing: Bool)?
    private var captureLimit: DispatchWorkItem?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        mode = defaults.string(forKey: Self.modeKey).flatMap(DictationMode.init(rawValue:)) ?? .camera
        configuredShortcut = defaults.data(forKey: Self.shortcutKey).flatMap {
            try? JSONDecoder().decode(DictationShortcut.self, from: $0)
        } ?? .standard
        let bundle = Bundle.main
        let workspace = (bundle.object(forInfoDictionaryKey: "SilentDictationWorkspace") as? String)
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Silent Dictation", isDirectory: true)
        recognizer = LocalRecognizer(workspace: workspace)
        whisperRecognizer = LocalRecognizer(workspace: workspace, kind: .whisper)
    }

    func start() {
        refreshPermissions()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            self?.refreshPermissions()
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        permissionTimer = timer

        recognizer.statusChanged = { [weak self] status in self?.status = status }
        whisperRecognizer.statusChanged = { [weak self] status in self?.whisperStatus = status }
        recognizer.start()
        whisperRecognizer.start()
        let shortcut = HoldShortcut { [weak self] pressed in
            self?.shortcutChanged(pressed: pressed)
        }
        self.shortcut = shortcut
        shortcutAvailable = shortcut.register(configuredShortcut)
        if !shortcutAvailable {
            cue.flash("Choose a different shortcut in Settings.")
        }
    }

    func setMode(_ mode: DictationMode) {
        guard !busy else { return }
        self.mode = mode
        defaults.set(mode.rawValue, forKey: Self.modeKey)
    }

    func recordShortcut() {
        guard !busy, !editingShortcut, let shortcut else { return }
        editingShortcut = true
        defer { editingShortcut = false }
        guard let selection = DictationShortcut.record(current: configuredShortcut),
              let data = try? JSONEncoder().encode(selection) else { return }
        guard shortcut.register(selection) else {
            cue.flash("\(selection.title) is unavailable. Choose a different shortcut.")
            return
        }
        held = false
        configuredShortcut = selection
        shortcutAvailable = true
        defaults.set(data, forKey: Self.shortcutKey)
    }

    func shutdown() {
        permissionTimer?.invalidate()
        captureLimit?.cancel()
        if let capture, capture.mode.usesCamera { camera.stop(id: capture.id) { _ in } }
        capture = nil
        whisper.cancel()
        recognizer.stop()
        whisperRecognizer.stop()
        shortcut = nil
    }

    private func refreshPermissions() {
        let current = DictationPermissions()
        if permissions != current { permissions = current }
    }

    func requestCamera() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] allowed in
                DispatchQueue.main.async {
                    self?.refreshPermissions()
                    self?.cue.flash(allowed ? "Camera access allowed." : "Camera access was denied.")
                }
            }
        case .authorized:
            refreshPermissions()
            cue.flash("Camera access allowed.")
        default:
            cue.flash("Allow Silent Dictation in System Settings → Privacy & Security → Camera.")
        }
    }

    func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        if AXIsProcessTrustedWithOptions([key: true] as CFDictionary) {
            refreshPermissions()
            cue.flash("Text insertion allowed.")
        }
    }

    func requestWhisper() {
        WhisperCapture.requestPermission { [weak self] message in
            self?.refreshPermissions()
            self?.cue.flash(message)
        }
    }

    func copyLast() {
        guard !lastTranscript.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lastTranscript, forType: .string)
        cue.flash("Copied transcript.")
    }

    func restartRecognizer() {
        guard !busy else { return }
        recognizer.stop()
        recognizer.start()
        whisperRecognizer.stop()
        whisperRecognizer.start()
    }

    private func shortcutChanged(pressed: Bool) {
        if pressed {
            guard !held, !editingShortcut else { return }
            held = true
            if !busy { press(mode) }
        } else {
            held = false
            finishCapture()
        }
    }

    private func press(_ mode: DictationMode) {
        if mode.usesCamera {
            guard recognizer.ready else {
                cue.flash(status)
                return
            }
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
                cue.flash("Choose Allow Camera Access in the menu.")
                return
            }
        }
        if mode.usesMicrophone {
            guard whisperRecognizer.ready else {
                cue.flash(whisperStatus)
                return
            }
            guard WhisperCapture.hasPermission else {
                cue.flash("Choose Allow Whisper Access in the menu.")
                return
            }
        }

        let id = UUID()
        capture = (id, mode, DictationTarget.focused(), false)
        busy = true
        if mode.usesMicrophone {
            cue.show(mode == .combined ? "Starting camera and microphone. Face the screen." : "Starting microphone…")
            if let error = whisper.start() {
                if mode == .whisper {
                    complete(id: id, error: error)
                    return
                }
                cue.show("Microphone unavailable. Starting camera…")
            } else if mode == .whisper {
                cue.show("Microphone ready. Whisper your phrase.")
            }
        }
        if mode.usesCamera {
            if mode == .camera { cue.show("Starting camera. Face the screen.") }
            camera.start(id: id) { [weak self] in
                guard let self, self.capture?.id == id, self.capture?.finishing == false else { return }
                self.cue.show(self.whisper.isRecording
                              ? "Camera and microphone ready. Whisper your phrase."
                              : "Camera ready. Mouth your phrase.")
            } failed: { [weak self] message in
                guard let self, self.capture?.id == id, self.capture?.finishing == false else { return }
                if self.whisper.isRecording {
                    self.cue.show("Camera unavailable. Whisper your phrase.")
                } else {
                    self.complete(id: id, error: message)
                }
            }
        }

        let limit = DispatchWorkItem { [weak self] in
            guard let self, let active = self.capture, active.id == id else { return }
            self.whisper.cancel()
            if active.mode.usesCamera {
                // Keep the session busy until the camera queue has stopped the hardware.
                self.capture?.finishing = true
                self.camera.stop(id: id) { [weak self] _ in
                    self?.complete(id: id, error: "Hold limit reached. Try a shorter phrase.")
                }
            } else {
                self.complete(id: id, error: "Hold limit reached. Try a shorter phrase.")
            }
        }
        captureLimit = limit
        DispatchQueue.main.asyncAfter(deadline: .now() + camera.maximumDuration + 2, execute: limit)
    }

    private func finishCapture() {
        guard let capture, !capture.finishing else { return }
        self.capture?.finishing = true
        captureLimit?.cancel()
        let finish: (RecognitionResult) -> Void = { [weak self] result in
            self?.complete(id: capture.id, text: result.text, error: result.error)
        }

        switch capture.mode {
        case .camera:
            cue.show("Reading your lips…")
            readLips(id: capture.id, completion: finish)
        case .whisper:
            cue.show("Transcribing your whisper…")
            transcribe(includeWords: false, completion: finish)
        case .combined:
            cue.show("Transcribing with camera and microphone…")
            let results = DispatchGroup()
            var audio = RecognitionResult()
            var visual = RecognitionResult()
            results.enter()
            readLips(id: capture.id) {
                visual = $0
                results.leave()
            }
            results.enter()
            transcribe(includeWords: true) {
                audio = $0
                results.leave()
            }
            results.notify(queue: .main) {
                finish(DictationFusion.combine(audio: audio, visual: visual))
            }
        }
    }

    private func transcribe(includeWords: Bool, completion: @escaping (RecognitionResult) -> Void) {
        guard let audio = whisper.stop() else {
            completion(.init(error: "No microphone recording. Try the phrase again."))
            return
        }
        whisperRecognizer.transcribe(audio.samples, rate: audio.rate, includeWords: includeWords, completion: completion)
    }

    private func readLips(id: UUID, completion: @escaping (RecognitionResult) -> Void) {
        camera.stop(id: id) { [weak self] crops in
            guard let self, self.capture?.id == id else {
                completion(.init())
                return
            }
            guard let crops else {
                completion(.init(error: "No usable mouth movement. Wait for the cue and try again."))
                return
            }
            self.recognizer.decode(crops, completion: completion)
        }
    }

    private func complete(id: UUID, text: String? = nil, error: String? = nil) {
        guard let capture, capture.id == id else { return }
        self.capture = nil
        captureLimit?.cancel()
        busy = false
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            cue.flash(error ?? "No transcript. Try the phrase again.")
            return
        }
        lastTranscript = text
        if capture.target?.insert(text) == true {
            cue.hide()
        } else {
            cue.flash("Transcript ready. Choose Copy Last Transcript in the menu.")
        }
    }
}

/// A session cue that stays visible without taking focus from the destination.
private final class DictationCue {
    private let panel: NSPanel
    private let label: NSTextField
    private var dismiss: DispatchWorkItem?

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 50),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        let surface = NSVisualEffectView()
        surface.material = .hudWindow
        surface.blendingMode = .behindWindow
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 12
        surface.layer?.masksToBounds = true
        panel.contentView = surface
        label = NSTextField(wrappingLabelWithString: "")
        label.alignment = .center
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -12),
            label.centerYAnchor.constraint(equalTo: surface.centerYAnchor)
        ])
    }

    func show(_ message: String) {
        dismiss?.cancel()
        label.stringValue = message
        let cursor = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }) ?? NSScreen.main {
            let bounds = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: bounds.midX - panel.frame.width / 2, y: bounds.minY + 36))
        }
        panel.orderFrontRegardless()
    }

    func flash(_ message: String) {
        show(message)
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        dismiss = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    func hide() {
        dismiss?.cancel()
        dismiss = nil
        panel.orderOut(nil)
    }
}
