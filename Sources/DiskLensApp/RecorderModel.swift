import AppKit
import AVFoundation
import DiskLensCore
import Foundation

struct DeviceChoice: Identifiable, Hashable {
    let id: String
    let name: String
}

struct RecentRecording: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let bytes: Int64
    let date: Date
}

/// Screen Recorder state: what to record, audio, camera layout, and the recording itself.
/// Nothing is recorded until you press Record, and files are only ever saved on this Mac.
@MainActor
@Observable
final class RecorderModel {
    enum SourceKind: String, CaseIterable, Identifiable {
        case display, window, area
        var id: Self { self }
        var title: String {
            switch self {
            case .display: "Full screen"
            case .window: "Window or tab"
            case .area: "Part of the screen"
            }
        }
        var symbol: String {
            switch self {
            case .display: "display"
            case .window: "macwindow"
            case .area: "rectangle.dashed"
            }
        }
    }

    enum Phase: Equatable {
        case idle
        case countdown(Int)
        case recording(since: Date)
        case saving
    }

    var mode: RecordingMode = .screen { didSet { save(); fitOverlay() } }
    var sourceKind: SourceKind = .display { didSet { save(); Task { await refreshPreview() } } }
    var displayID: CGDirectDisplayID? { didSet { Task { await refreshPreview() } } }
    var windowID: CGWindowID? { didSet { Task { await refreshPreview() } } }
    var area: (display: CGDirectDisplayID, rect: CGRect)?
    var systemAudio = true { didSet { save() } }
    var useMicrophone = true { didSet { save() } }
    var microphoneID: String? { didSet { save() } }
    var cameraID: String? { didSet { save() } }
    var overlay = CameraOverlay.standard(aspect: 16.0 / 9) { didSet { if overlay != oldValue { save() } } }
    var mirrorCamera = true { didSet { overlay.mirrored = mirrorCamera; save() } }
    var fps = 30 { didSet { save() } }
    var showCursor = true { didSet { save() } }
    var useCountdown = true { didSet { save() } }
    var showClicks = false { didSet { save() } }
    var showKeys = false { didSet { save() } }
    /// A small picture of you on screen while recording; only you see it.
    var showMe = true { didSet { save() } }
    private(set) var isPaused = false
    private(set) var levels = RecordingLevels()
    /// What was wrong with the sound of the last recording, or why it stopped by itself.
    private(set) var soundNote: String?
    /// The quick sound check before recording.
    private(set) var isTesting = false
    private(set) var testResult: (ok: Bool, text: String)?
    private var monitors: [Any] = []
    private var pausedSince: Date?
    private var pausedFor: TimeInterval = 0
    /// The recording open in the editor.
    let editor = VideoEditModel()
    var folder = RecordingFiles.defaultFolder

    private(set) var displays: [DisplayChoice] = []
    private(set) var windows: [WindowChoice] = []
    private(set) var cameras: [DeviceChoice] = []
    private(set) var microphones: [DeviceChoice] = []
    private(set) var preview: CGImage?
    private(set) var phase: Phase = .idle { didSet { updateTicker() } }
    /// "1:23" while recording, updated once a second (the menu bar can't host a live timer view).
    private(set) var elapsed = "0:00"
    private var ticker: Task<Void, Never>?
    private(set) var recents: [RecentRecording] = []
    private(set) var lastSaved: RecentRecording?
    /// Hidden extra copies that earlier versions left next to recordings.
    private(set) var leftovers: [RecentRecording] = []
    var error: String?

    private(set) var hasScreenAccess = CaptureSources.hasScreenAccess
    private(set) var cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)
    private(set) var micAccess = AVCaptureDevice.authorizationStatus(for: .audio)

    private var engine: ScreenRecorder?
    private var countdownTask: Task<Void, Never>?
    private var loaded = false
    private var restoring = false
    private let defaults = UserDefaults.standard

    init() {
        restore()
        editor.onSaved = { [weak self] in self?.loadRecents() }
        // Debug aid: shows the recording state (panel, menu bar) without capturing anything.
        if ProcessInfo.processInfo.environment["DISKLENS_FAKE_RECORDING"] == "1" {
            phase = .recording(since: Date())
            Task { @MainActor in RecordingPanel.shared.show(model: self) }
        }
    }

    var isBusy: Bool { phase != .idle }

    private func updateTicker() {
        guard case let .recording(since) = phase else {
            ticker?.cancel()
            ticker = nil
            return
        }
        ticker?.cancel()
        elapsed = "0:00"
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.watch()
                let s = max(0, Int((self.pausedSince ?? Date()).timeIntervalSince(since) - self.pausedFor))
                let text = s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
                if self.elapsed != text { self.elapsed = text }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }
    private var ticks = 0

    /// Four times a second: sound levels, and now and then the space left.
    private func watch() {
        guard let engine, isRecording else { return }
        levels = engine.levels
        ticks += 1
        guard ticks % 20 == 0, let free = RecordingSpace.free(at: folder) else { return }
        if RecordingSpace.mustStop(free: free, recorded: engine.bytesWritten, needsCopy: systemAudio && useMicrophone) {
            Task { await stop(because: "The recording stopped because the disk was almost full. Everything up to then is saved.") }
        }
    }

    /// Said in the floating bar while the microphone stays silent.
    var liveWarning: String? {
        guard useMicrophone, !isPaused, ticks > 20, levels.microphonePeak < AudioLevel.silence else { return nil }
        return "No sound from the microphone"
    }

    func togglePause() {
        guard isRecording, let engine else { return }
        if let since = pausedSince {
            pausedFor += Date().timeIntervalSince(since)
            pausedSince = nil
            engine.resume()
        } else {
            pausedSince = Date()
            engine.pause()
        }
        isPaused = pausedSince != nil
    }

    // MARK: Before recording

    var outputSize: CGSize {
        if mode == .camera { return CGSize(width: 1920, height: 1080) }
        let points: CGSize? = switch sourceKind {
        case .display: displays.first { $0.id == displayID }?.size
        case .window: windows.first { $0.id == windowID }?.size
        case .area: area?.rect.size
        }
        let scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        return RecordingSize.fit(points.map { CGSize(width: $0.width * scale, height: $0.height * scale) } ?? CGSize(width: 1920, height: 1080))
    }

    private var perMinute: Int64 { RecordingSpace.bytesPerMinute(size: outputSize, fps: fps, audio: systemAudio || useMicrophone) }
    private var needsCopy: Bool { systemAudio && useMicrophone }
    var freeSpace: Int64? { DemoData.isEnabled ? 104_000_000_000 : RecordingSpace.free(at: folder) }
    var spaceSentence: String { RecordingSpace.sentence(free: freeSpace, perMinute: perMinute, needsCopy: needsCopy) }

    func testSound() async {
        guard !isTesting, !isBusy, !DemoData.isEnabled, systemAudio || useMicrophone else { return }
        isTesting = true
        testResult = nil
        let test = SoundTest()
        do {
            try await test.start(systemAudio: systemAudio, microphoneID: useMicrophone ? microphoneID : nil)
            for _ in 0..<40 { try? await Task.sleep(for: .milliseconds(100)); levels = test.current }
            testResult = levels.testResult(systemAudio: systemAudio, microphone: useMicrophone)
        } catch { testResult = (false, "Couldn't listen: \(error.localizedDescription)") }
        await test.stop()
        levels = RecordingLevels()
        isTesting = false
    }

    /// Shortcuts pressed in other apps can only be seen with the Accessibility permission.
    var canSeeKeys: Bool { AXIsProcessTrusted() }
    func askToSeeKeys() { _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary) }

    private func startMonitors(_ engine: ScreenRecorder) {
        guard mode.includesScreen else { return }
        if showClicks, let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { e in
            if let p = e.cgEvent?.location { engine.click(at: p) }
        }) { monitors.append(m) }
        if showKeys, let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { e in
            if let s = CaptureEffects.shortcut(e.charactersIgnoringModifiers, keyCode: e.keyCode, flags: e.modifierFlags) { engine.press(s) }
        }) { monitors.append(m) }
    }

    private func stopMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        SelfViewPanel.shared.hide()
    }

    var isRecording: Bool { if case .recording = phase { true } else { false } }

    // MARK: Target and aspect

    var target: CaptureTarget? {
        switch sourceKind {
        case .display: displayID.map { .display($0) }
        case .window: windowID.map { .window($0) }
        case .area: area.map { .area($0.display, $0.rect) }
        }
    }

    /// Width ÷ height of the finished video.
    var aspect: CGFloat {
        if mode == .camera { return 16.0 / 9 }
        let size: CGSize? = switch sourceKind {
        case .display: displays.first { $0.id == displayID }?.size
        case .window: windows.first { $0.id == windowID }?.size
        case .area: area?.rect.size
        }
        guard let size, size.width > 0, size.height > 0 else { return 16.0 / 9 }
        return size.width / size.height
    }

    var targetLabel: String {
        switch sourceKind {
        case .display: displays.first { $0.id == displayID }?.name ?? "No display"
        case .window: windows.first { $0.id == windowID }?.label ?? "No window chosen"
        case .area:
            area.map { "\(Int($0.rect.width)) × \(Int($0.rect.height)) area" } ?? "No area chosen"
        }
    }

    private func fitOverlay() { overlay = overlay.normalized(aspect: aspect) }

    // MARK: Loading

    func refresh() async {
        refreshAccess()
        loadDevices()
        loadRecents()
        if DemoData.isEnabled {
            displays = [DisplayChoice(id: 1, name: "Built-in Retina Display", size: CGSize(width: 1512, height: 982))]
            displayID = 1
            cameras = [DeviceChoice(id: "demo-cam", name: "FaceTime HD Camera")]
            microphones = [DeviceChoice(id: "demo-mic", name: "MacBook Pro Microphone")]
            cameraID = "demo-cam"
            microphoneID = "demo-mic"
            return
        }
        await loadSources()
        loaded = true
    }

    func refreshAccess() {
        hasScreenAccess = CaptureSources.hasScreenAccess
        cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)
        micAccess = AVCaptureDevice.authorizationStatus(for: .audio)
    }

    func loadSources() async {
        guard hasScreenAccess, !DemoData.isEnabled else { return }
        do {
            let (d, w) = try await CaptureSources.load()
            displays = d
            windows = w
            if displayID == nil || !d.contains(where: { $0.id == displayID }) { displayID = d.first?.id }
            if let windowID, !w.contains(where: { $0.id == windowID }) { self.windowID = nil }
            if windowID == nil { windowID = w.first?.id }
            fitOverlay()
            await refreshPreview()
        } catch {
            self.error = "Couldn't list screens and windows: \(error.localizedDescription)"
        }
    }

    func loadDevices() {
        guard !DemoData.isEnabled else { return }
        cameras = CaptureSources.cameras.map { DeviceChoice(id: $0.uniqueID, name: $0.localizedName) }
        microphones = CaptureSources.microphones.map { DeviceChoice(id: $0.uniqueID, name: $0.localizedName) }
        if cameraID == nil || !cameras.contains(where: { $0.id == cameraID }) {
            cameraID = AVCaptureDevice.default(for: .video)?.uniqueID ?? cameras.first?.id
        }
        if microphoneID == nil || !microphones.contains(where: { $0.id == microphoneID }) {
            microphoneID = AVCaptureDevice.default(for: .audio)?.uniqueID ?? microphones.first?.id
        }
    }

    func refreshPreview() async {
        guard loaded || !displays.isEmpty, mode.includesScreen, let target, !isBusy else {
            if !mode.includesScreen { preview = nil }
            return
        }
        preview = await CaptureSources.preview(of: target)
    }

    func loadRecents() {
        if DemoData.isEnabled {
            let now = Date()
            recents = [("Product walkthrough", 248_000_000, 0.4), ("Team update", 96_500_000, 26), ("Bug report: export button", 31_200_000, 50),
                       ("Recording 2026-11-28 at 10.14.03", 412_000_000, 120)].map { name, bytes, hours in
                RecentRecording(url: folder.appendingPathComponent(name + ".mp4"), bytes: Int64(bytes), date: now.addingTimeInterval(-hours * 3600))
            }
            return
        }
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        recents = files.filter { $0.pathExtension.lowercased() == "mp4" }.compactMap { url in
            let v = try? url.resourceValues(forKeys: Set(keys))
            return RecentRecording(url: url, bytes: Int64(v?.fileSize ?? 0), date: v?.contentModificationDate ?? .distantPast)
        }
        .sorted { $0.date > $1.date }
        leftovers = isBusy ? [] : files.filter { $0.lastPathComponent.contains(".mp4.sb-") }.compactMap { url in
            let v = try? url.resourceValues(forKeys: Set(keys))
            return RecentRecording(url: url, bytes: Int64(v?.fileSize ?? 0), date: v?.contentModificationDate ?? .distantPast)
        }
        let paths = Set(recents.map(\.url.path))
        selectedRecordings.formIntersection(paths)
        if let saved = lastSaved, !paths.contains(saved.url.path) { lastSaved = nil }
    }

    // MARK: Managing recordings

    /// Tells History what moved to the Trash, so it can be undone.
    var onTrashed: ((LogEntry) -> Void)?
    /// Paths of recordings ticked in the list.
    var selectedRecordings: Set<String> = []
    /// Short confirmation after renaming or moving to the Trash.
    var recentsNote: String?

    /// Renames a recording in its folder. Never replaces another file; the ".mp4" is kept.
    func rename(_ recording: RecentRecording, to raw: String) throws {
        let source = recording.url
        let dest = try RecordingFiles.rename(source, to: raw)
        guard dest != source else { return }
        let wasSelected = selectedRecordings.remove(source.path) != nil
        if lastSaved?.url == source { lastSaved = RecentRecording(url: dest, bytes: recording.bytes, date: recording.date) }
        loadRecents()
        if wasSelected { selectedRecordings.insert(dest.path) }
        recentsNote = "Renamed to “\(dest.lastPathComponent)”."
    }

    /// Moves recordings to the Trash (they can be put back from there until it's emptied).
    func moveToTrash(_ recordings: [RecentRecording]) {
        var moves: [MovedItem] = []
        var failed: [String] = []
        for r in recordings {
            do {
                moves.append(try TrashMover.move(r.url.path, bytes: r.bytes))
            } catch {
                failed.append(r.url.lastPathComponent)
            }
        }
        loadRecents()
        let moved = moves.count, bytes = moves.reduce(0) { $0 + $1.bytes }
        if moved > 0 {
            onTrashed?(LogEntry(title: "Removed \(moved) recording\(moved == 1 ? "" : "s")", bytes: bytes, outcome: .trashed,
                                detail: "\(moved) item(s) moved to the Trash", moves: moves))
        }
        var note = moved == 0 ? "" : "Moved \(moved) recording\(moved == 1 ? "" : "s") (\(ByteFormat.string(bytes))) to the Trash. Undo it in History if you change your mind."
        if !failed.isEmpty { note += (note.isEmpty ? "" : " ") + "Couldn't move: \(failed.prefix(3).joined(separator: ", "))." }
        recentsNote = note
    }

    // MARK: Permissions

    func requestScreenAccess() {
        if !CaptureSources.requestScreenAccess() { openPrivacy("Privacy_ScreenCapture") }
        refreshAccess()
        Task { await loadSources() }
    }

    func requestCamera() async {
        if cameraAccess == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .video) } else { openPrivacy("Privacy_Camera") }
        refreshAccess()
        loadDevices()
    }

    func requestMicrophone() async {
        if micAccess == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .audio) } else { openPrivacy("Privacy_Microphone") }
        refreshAccess()
        loadDevices()
    }

    func openPrivacy(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") { NSWorkspace.shared.open(url) }
    }

    /// macOS often applies a new Screen Recording permission only after the app restarts.
    func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }

    /// What's still missing before Record can start (empty when ready).
    var blockers: [String] {
        var out: [String] = []
        if !Prefs.isBundled, mode.includesCamera || useMicrophone {
            out.append("The camera and microphone need the DiskLens app (not a development build).")
        }
        if (mode.includesScreen || systemAudio) && !hasScreenAccess { out.append("Allow Screen Recording for DiskLens.") }
        if mode.includesScreen && target == nil {
            out.append(sourceKind == .area ? "Select the part of the screen to record." : "Choose what to record.")
        }
        if mode.includesCamera {
            if cameraAccess != .authorized { out.append("Allow the camera for DiskLens.") }
            if cameras.isEmpty { out.append("No camera found.") }
        }
        if useMicrophone && micAccess != .authorized { out.append("Allow the microphone, or turn it off.") }
        if let free = freeSpace, RecordingSpace.minutes(free: free, perMinute: perMinute, needsCopy: needsCopy) < 1 { out.append("There isn't enough room to record here.") }
        return out
    }

    // MARK: Area

    func selectArea() {
        AreaSelector.shared.begin { [weak self] result in
            guard let self, let result else { return }
            self.area = (result.display, result.rect)
            self.sourceKind = .area
            self.fitOverlay()
            Task { await self.refreshPreview() }
        }
    }

    // MARK: Camera layout

    func setShape(_ shape: OverlayShape) { overlay = overlay.reshaped(to: shape, aspect: aspect) }

    enum Corner: CaseIterable { case topLeft, topRight, bottomLeft, bottomRight }

    func move(to corner: Corner) {
        let a = aspect, m: CGFloat = 0.035
        var f = overlay.normalized(aspect: a).frame
        f.origin.x = (corner == .topLeft || corner == .bottomLeft) ? m / a : 1 - f.width - m / a
        f.origin.y = (corner == .topLeft || corner == .topRight) ? m : 1 - f.height - m
        overlay.frame = f
        overlay = overlay.normalized(aspect: a)
    }

    /// Size as a share of the video's height (about 0.1 to 0.8), keeping the overlay's centre.
    var overlaySize: Double {
        get { Double(overlay.frame.height) }
        set {
            let a = aspect
            let f = overlay.frame
            let ratio = f.width / max(0.0001, f.height)
            let h = CGFloat(newValue)
            overlay.frame = CGRect(x: f.midX - h * ratio / 2, y: f.midY - h / 2, width: h * ratio, height: h)
            overlay = overlay.normalized(aspect: a)
        }
    }

    // MARK: Recording

    func record() {
        guard phase == .idle, blockers.isEmpty, !DemoData.isEnabled else { return }
        error = nil
        lastSaved = nil
        soundNote = nil
        testResult = nil
        countdownTask = Task {
            RecordingPanel.shared.show(model: self)
            if useCountdown {
                for n in stride(from: 3, through: 1, by: -1) {
                    phase = .countdown(n)
                    try? await Task.sleep(for: .seconds(1))
                    if Task.isCancelled { phase = .idle; RecordingPanel.shared.hide(); return }
                }
            }
            await begin()
        }
    }

    func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        phase = .idle
        RecordingPanel.shared.hide()
    }

    private func begin() async {
        let settings = ScreenRecorder.Settings(
            mode: mode, target: mode.includesScreen ? target : nil, systemAudio: systemAudio,
            microphoneID: useMicrophone ? microphoneID : nil, cameraID: mode.includesCamera ? cameraID : nil,
            overlay: overlay.normalized(aspect: aspect), mirrorCamera: mirrorCamera, fps: fps, showCursor: showCursor)
        let engine = ScreenRecorder()
        engine.onInterrupted = { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isRecording else { return }
                await self.stop()
            }
        }
        self.engine = engine
        phase = .recording(since: Date()) // shows "Starting…" briefly in the panel
        Self.mainWindows.forEach { $0.miniaturize(nil) }
        do {
            try await engine.start(settings, to: RecordingFiles.newURL(in: folder))
            (pausedSince, pausedFor, isPaused, ticks) = (nil, 0, false, 0)
            phase = .recording(since: Date())
            startMonitors(engine)
            if mode == .screenAndCamera, showMe, let session = engine.captureSession { SelfViewPanel.shared.show(session, mirrored: mirrorCamera) }
        } catch {
            self.engine = nil
            phase = .idle
            RecordingPanel.shared.hide()
            restoreWindows()
            self.error = error.localizedDescription
        }
    }

    func stop(because reason: String? = nil) async {
        guard isRecording, let engine else { return }
        phase = .saving
        stopMonitors()
        isPaused = false
        soundNote = reason ?? engine.levels.warning(systemAudio: systemAudio, microphone: useMicrophone)
        do {
            let url = try await engine.stop()
            loadRecents()
            JobCenter.shared.finish(JobCenter.shared.start("Screen recording", "record.circle"), "Saved \(url.lastPathComponent)", outputs: [url.path])
            lastSaved = recents.first { $0.url == url } ?? RecentRecording(url: url, bytes: 0, date: Date())
        } catch {
            self.error = error.localizedDescription
        }
        self.engine = nil
        phase = .idle
        RecordingPanel.shared.hide()
        restoreWindows()
    }

    private static var mainWindows: [NSWindow] {
        NSApp.windows.filter { $0.identifier?.rawValue.hasPrefix("main") == true && ($0.isVisible || $0.isMiniaturized) }
    }

    private func restoreWindows() {
        NSApp.activate()
        Self.mainWindows.forEach { $0.deminiaturize(nil); $0.makeKeyAndOrderFront(nil) }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Save Here"
        panel.directoryURL = folder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder = url
        save()
        loadRecents()
    }

    // MARK: Saved choices

    private func save() {
        guard !restoring, !DemoData.isEnabled else { return }
        let d = defaults
        d.set(mode.rawValue, forKey: "rec.mode")
        d.set(sourceKind.rawValue, forKey: "rec.source")
        d.set(systemAudio, forKey: "rec.systemAudio")
        d.set(useMicrophone, forKey: "rec.mic")
        d.set(microphoneID, forKey: "rec.micID")
        d.set(cameraID, forKey: "rec.cameraID")
        d.set(try? JSONEncoder().encode(overlay), forKey: "rec.overlay")
        d.set(mirrorCamera, forKey: "rec.mirror")
        d.set(fps, forKey: "rec.fps")
        d.set(showCursor, forKey: "rec.cursor")
        d.set(useCountdown, forKey: "rec.countdown")
        d.set(folder.path, forKey: "rec.folder")
        d.set(showClicks, forKey: "rec.clicks")
        d.set(showKeys, forKey: "rec.keys")
        d.set(showMe, forKey: "rec.showMe")
    }

    private func restore() {
        restoring = true
        defer { restoring = false }
        let d = defaults
        guard !DemoData.isEnabled, d.object(forKey: "rec.mode") != nil else { return }
        mode = RecordingMode(rawValue: d.string(forKey: "rec.mode") ?? "") ?? .screen
        let source = SourceKind(rawValue: d.string(forKey: "rec.source") ?? "") ?? .display
        sourceKind = source == .area ? .display : source // an area is picked again each time
        systemAudio = d.bool(forKey: "rec.systemAudio")
        useMicrophone = d.bool(forKey: "rec.mic")
        microphoneID = d.string(forKey: "rec.micID")
        cameraID = d.string(forKey: "rec.cameraID")
        if let data = d.data(forKey: "rec.overlay"), let o = try? JSONDecoder().decode(CameraOverlay.self, from: data) { overlay = o }
        mirrorCamera = d.bool(forKey: "rec.mirror")
        fps = [30, 60].contains(d.integer(forKey: "rec.fps")) ? d.integer(forKey: "rec.fps") : 30
        showCursor = d.bool(forKey: "rec.cursor")
        useCountdown = d.bool(forKey: "rec.countdown")
        showClicks = d.bool(forKey: "rec.clicks")
        showKeys = d.bool(forKey: "rec.keys")
        showMe = d.object(forKey: "rec.showMe") as? Bool ?? true
        if let path = d.string(forKey: "rec.folder") { folder = URL(fileURLWithPath: path) }
    }
}
