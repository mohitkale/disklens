import AppKit
import AVFoundation
import DiskLensCore
import SwiftUI

/// Screen Recorder: the screen, the camera or both, with computer sound and a microphone. Saved on this Mac only.
struct RecordView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let model = app.recorder
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                ModePicker(model: model)
                PermissionsCard(model: model)
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 20) {
                        if model.mode.includesScreen { SourceCard(model: model) }
                        AudioCard(model: model)
                        if model.mode.includesCamera { CameraCard(model: model) }
                        OptionsCard(model: model)
                    }
                    .frame(width: 400)
                    VStack(alignment: .leading, spacing: 20) {
                        StageCard(model: model)
                        RecentsCard(model: model)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(28)
            .frame(maxWidth: 1180)
            .frame(maxWidth: .infinity)
        }
        .background(PageBackground())
        .navigationTitle("Screen Recorder")
        .sheet(isPresented: Binding { model.editor.url != nil } set: { if !$0 { model.editor.close() } }) { VideoEditView(m: model.editor) }
        .task { await model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            let hadAccess = model.hasScreenAccess
            model.refreshAccess()
            model.loadDevices()
            if !hadAccess && model.hasScreenAccess { Task { await model.loadSources() } }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            IconTile(symbol: "record.circle", color: Theme.danger, size: 48)
            VStack(alignment: .leading, spacing: 6) {
                Text("Screen Recorder").font(.system(size: 22, weight: .bold, design: .rounded))
                Text("Record your screen, your camera or both, with your Mac's sound and your microphone. Recordings are saved on this Mac and never uploaded. DiskLens's own windows are never in the video.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Mode

private struct ModePicker: View {
    @Bindable var model: RecorderModel

    var body: some View {
        HStack(spacing: 12) {
            tile(.screen, title: "Screen + Audio", detail: "Full screen, a window or tab, or part of the screen", symbol: "display")
            tile(.camera, title: "Camera + Audio", detail: "Just you, from your camera", symbol: "web.camera")
            tile(.screenAndCamera, title: "Screen + Camera + Audio", detail: "Your screen with you in a circle, square or rectangle",
                 symbol: "inset.filled.bottomtrailing.rectangle")
        }
        .disabled(model.isBusy)
    }

    private func tile(_ mode: RecordingMode, title: String, detail: String, symbol: String) -> some View {
        let selected = model.mode == mode
        return Button { model.mode = mode } label: {
            HStack(spacing: 12) {
                IconTile(symbol: symbol, color: selected ? Theme.brandStart : .secondary, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Theme.brandStart : .secondary.opacity(0.5))
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .leading)
            .background(selected ? Theme.brandStart.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(selected ? Theme.brandStart.opacity(0.7) : Color.secondary.opacity(0.2), lineWidth: selected ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .handCursor()
    }
}

// MARK: - Permissions

private struct PermissionsCard: View {
    @Bindable var model: RecorderModel

    var body: some View {
        let needScreen = (model.mode.includesScreen || model.systemAudio) && !model.hasScreenAccess
        let needCamera = model.mode.includesCamera && model.cameraAccess != .authorized
        let needMic = model.useMicrophone && model.micAccess != .authorized
        if !DemoData.isEnabled, needScreen || needCamera || needMic {
            Card {
                SectionHeader(title: "Allow access", subtitle: "macOS asks once for each. DiskLens uses them only while you record.", symbol: "lock.shield")
                if needScreen {
                    row("Screen & System Audio Recording", detail: "Needed for the screen and for your Mac's sound. If it's already on in System Settings, restart DiskLens.",
                        symbol: "display") {
                        HStack {
                            Button("Allow…") { model.requestScreenAccess() }.buttonStyle(GradientButtonStyle())
                            Button("Restart DiskLens") { model.relaunch() }.buttonStyle(SoftButtonStyle()).disabled(!Prefs.isBundled)
                        }
                    }
                }
                if needCamera {
                    row("Camera", detail: model.cameraAccess == .denied ? "Turned off for DiskLens. Turn it on in System Settings." : "Needed to record you.",
                        symbol: "web.camera") {
                        Button(model.cameraAccess == .notDetermined ? "Allow…" : "Open Settings") { Task { await model.requestCamera() } }
                            .buttonStyle(GradientButtonStyle()).disabled(!Prefs.isBundled)
                    }
                }
                if needMic {
                    row("Microphone", detail: model.micAccess == .denied ? "Turned off for DiskLens. Turn it on in System Settings, or switch the microphone off below." : "Needed to record your voice.",
                        symbol: "mic") {
                        Button(model.micAccess == .notDetermined ? "Allow…" : "Open Settings") { Task { await model.requestMicrophone() } }
                            .buttonStyle(GradientButtonStyle()).disabled(!Prefs.isBundled)
                    }
                }
            }
        }
    }

    private func row(_ title: String, detail: String, symbol: String, @ViewBuilder action: () -> some View) -> some View {
        HStack(spacing: 12) {
            IconTile(symbol: symbol, color: Theme.review, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            action()
        }
    }
}

// MARK: - Source

private struct SourceCard: View {
    @Bindable var model: RecorderModel

    var body: some View {
        Card {
            SectionHeader(title: "What to record", symbol: "rectangle.on.rectangle")
            Picker("What to record", selection: $model.sourceKind) {
                ForEach(RecorderModel.SourceKind.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            switch model.sourceKind {
            case .display:
                if model.displays.count > 1 {
                    Picker("Display", selection: $model.displayID) {
                        ForEach(model.displays) { Text($0.name).tag(Optional($0.id)) }
                    }
                } else {
                    Label(model.displays.first?.name ?? "Your screen", systemImage: "display").font(.callout)
                }
            case .window:
                HStack {
                    Picker("Window", selection: $model.windowID) {
                        if model.windows.isEmpty { Text("No windows found").tag(CGWindowID?.none) }
                        ForEach(model.windows) { Text($0.label).lineLimit(1).tag(Optional($0.id)) }
                    }
                    Button { Task { await model.loadSources() } } label: { Image(systemName: "arrow.clockwise").accessibilityLabel("Refresh the list") }
                        .buttonStyle(.borderless).help("Refresh the list of windows")
                }
                Text("For a browser tab, choose its browser window: whichever tab is showing in it is recorded. To record one tab only, drag it into its own window first.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .area:
                HStack {
                    Label(model.area == nil ? "No area selected" : model.targetLabel, systemImage: "rectangle.dashed").font(.callout)
                    Spacer()
                    Button(model.area == nil ? "Select Area…" : "Select Again…") { model.selectArea() }
                        .buttonStyle(SoftButtonStyle())
                }
                Text("Drag a rectangle on any screen. Press Esc to cancel.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(model.isBusy)
    }
}

// MARK: - Audio

private struct AudioCard: View {
    @Bindable var model: RecorderModel

    var body: some View {
        Card {
            SectionHeader(title: "Audio", symbol: "speaker.wave.2")
            Toggle(isOn: $model.systemAudio) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Computer audio")
                    Text("Sound playing on your Mac: videos, calls, apps").font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $model.useMicrophone) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Microphone")
                    Text("Your voice").font(.caption).foregroundStyle(.secondary)
                }
            }
            if model.useMicrophone {
                Picker("Microphone", selection: $model.microphoneID) {
                    if model.microphones.isEmpty { Text("No microphone found").tag(String?.none) }
                    ForEach(model.microphones) { Text($0.name).tag(Optional($0.id)) }
                }
            }
            if model.systemAudio && model.useMicrophone {
                Text("Both are mixed into one sound track, so the video plays the same everywhere.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.systemAudio || model.useMicrophone {
                HStack(spacing: 12) {
                    Button(model.isTesting ? "Listening…" : "Test Sound") { Task { await model.testSound() } }.buttonStyle(SoftButtonStyle()).disabled(model.isTesting)
                        .help("Listens for four seconds. Nothing is recorded.")
                    if model.isTesting {
                        if model.useMicrophone { LevelMeter(db: model.levels.microphone, symbol: "mic.fill") }
                        if model.systemAudio { LevelMeter(db: model.levels.system, symbol: "speaker.wave.2.fill") }
                        Text("Say something").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let r = model.testResult {
                    Label(r.text, systemImage: r.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").font(.caption).foregroundStyle(r.ok ? Theme.safe : Theme.review)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .disabled(model.isBusy)
    }
}

// MARK: - Camera

private struct CameraCard: View {
    @Bindable var model: RecorderModel

    var body: some View {
        Card {
            SectionHeader(title: "Camera", symbol: "web.camera")
            Picker("Camera", selection: $model.cameraID) {
                if model.cameras.isEmpty { Text("No camera found").tag(String?.none) }
                ForEach(model.cameras) { Text($0.name).tag(Optional($0.id)) }
            }
            if model.mode == .screenAndCamera {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Shape").font(.callout.weight(.medium))
                    Picker("Camera shape", selection: Binding(get: { model.overlay.shape }, set: { model.setShape($0) })) {
                        Label("Circle", systemImage: "circle").tag(OverlayShape.circle)
                        Label("Square", systemImage: "square").tag(OverlayShape.square)
                        Label("Rectangle", systemImage: "rectangle").tag(OverlayShape.rectangle)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Size").font(.callout.weight(.medium))
                        Spacer()
                        Text("\(Int((model.overlaySize * 100).rounded()))% of the height").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Slider(value: $model.overlaySize, in: 0.1...0.8).accessibilityLabel("Camera size")
                }
                HStack(spacing: 8) {
                    Text("Place").font(.callout.weight(.medium))
                    Spacer()
                    corner(.topLeft, "arrow.up.left")
                    corner(.topRight, "arrow.up.right")
                    corner(.bottomLeft, "arrow.down.left")
                    corner(.bottomRight, "arrow.down.right")
                }
                Text("Or drag it in the preview, and drag its handle to resize. Rectangles can be any width and height.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Toggle("Mirror the camera (like a video call)", isOn: $model.mirrorCamera)
            if model.mode == .screenAndCamera { Toggle("Show me in a corner while I record", isOn: $model.showMe).help("Only you see it. The video has you where you placed the camera.") }
        }
        .disabled(model.isBusy)
    }

    private func corner(_ c: RecorderModel.Corner, _ symbol: String) -> some View {
        Button { model.move(to: c) } label: { Image(systemName: symbol).frame(width: 22, height: 18) }
            .buttonStyle(SoftButtonStyle())
            .accessibilityLabel("Camera in the \(String(describing: c).replacingOccurrences(of: "L", with: " l").replacingOccurrences(of: "R", with: " r")) corner")
            .help("Move to the \(String(describing: c).replacingOccurrences(of: "L", with: " l").replacingOccurrences(of: "R", with: " r")) corner")
    }
}

// MARK: - Options

private struct OptionsCard: View {
    @Bindable var model: RecorderModel

    var body: some View {
        Card {
            SectionHeader(title: "Options", symbol: "slider.horizontal.3")
            Picker("Frame rate", selection: $model.fps) {
                Text("30 fps (smaller files)").tag(30)
                Text("60 fps (smoother motion)").tag(60)
            }
            if model.mode.includesScreen {
                Toggle("Show the pointer", isOn: $model.showCursor)
                Toggle("Show a ring where I click", isOn: $model.showClicks)
                Toggle(isOn: $model.showKeys) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Show shortcuts I press, like ⌘S")
                        Text("Ordinary typing is never shown, so passwords can't end up in the video.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if model.showKeys, !DemoData.isEnabled, !model.canSeeKeys {
                    HStack {
                        Text("macOS needs the Accessibility permission for this.").font(.caption).foregroundStyle(Theme.review)
                        Button("Allow…") { model.askToSeeKeys() }.buttonStyle(.textLink).font(.caption)
                    }
                }
            }
            Toggle("3-second countdown", isOn: $model.useCountdown)
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Save to")
                    Text(model.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Button("Change…") { model.chooseFolder() }.buttonStyle(SoftButtonStyle())
            }
            Text(model.spaceSentence).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .disabled(model.isBusy)
    }
}

// MARK: - Preview and Record

private struct StageCard: View {
    @Bindable var model: RecorderModel

    var body: some View {
        Card {
            HStack {
                SectionHeader(title: model.mode == .camera ? "Camera" : "Preview",
                              subtitle: model.mode == .screenAndCamera ? "Drag the camera where you want it" : nil, symbol: "eye")
                Spacer()
                if model.mode.includesScreen {
                    Button { Task { await model.refreshPreview() } } label: { Image(systemName: "arrow.clockwise").accessibilityLabel("Refresh the preview") }
                        .buttonStyle(.borderless).help("Refresh the preview").disabled(model.isBusy)
                }
            }
            LayoutCanvas(model: model)
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let saved = model.lastSaved {
                SavedRow(recording: saved, highlight: true, onEdit: { model.editor.open(saved.url) })
            }
            if let note = model.soundNote {
                Label(note, systemImage: "speaker.slash").font(.callout).foregroundStyle(Theme.review).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                recordButton
                VStack(alignment: .leading, spacing: 2) {
                    Text(summary).font(.callout.weight(.medium))
                    if let first = model.blockers.first, !DemoData.isEnabled {
                        Text(first).font(.caption).foregroundStyle(Theme.review)
                    } else {
                        Text("Stop from the floating bar, the menu bar, or ⌘Esc.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
        }
    }

    @ViewBuilder private var recordButton: some View {
        switch model.phase {
        case .idle:
            Button { model.record() } label: { Label("Record", systemImage: "record.circle.fill") }
                .buttonStyle(RecordButtonStyle())
                .disabled(!model.blockers.isEmpty && !DemoData.isEnabled)
                .keyboardShortcut("r", modifiers: [.command, .shift])
        case .countdown:
            Button { model.cancelCountdown() } label: { Label("Cancel", systemImage: "xmark") }.buttonStyle(SoftButtonStyle(large: true))
        case .recording:
            Button { Task { await model.stop() } } label: { Label("Stop", systemImage: "stop.fill") }.buttonStyle(RecordButtonStyle())
            Button(model.isPaused ? "Resume" : "Pause") { model.togglePause() }.buttonStyle(SoftButtonStyle(large: true))
        case .saving:
            ProgressView().controlSize(.small)
        }
    }

    private var summary: String {
        var parts: [String] = []
        switch model.mode {
        case .screen: parts.append(model.targetLabel)
        case .camera: parts.append(model.cameras.first { $0.id == model.cameraID }?.name ?? "Camera")
        case .screenAndCamera: parts.append("\(model.targetLabel) + camera")
        }
        if model.systemAudio { parts.append("computer audio") }
        if model.useMicrophone { parts.append("microphone") }
        if !model.systemAudio && !model.useMicrophone { parts.append("no sound") }
        return parts.joined(separator: " · ")
    }
}

private struct RecordButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 20).padding(.vertical, 11)
            .background(Theme.danger.opacity(isEnabled ? 1 : 0.35), in: Capsule())
            .shadow(color: Theme.danger.opacity(isEnabled ? 0.35 : 0), radius: 8, y: 3)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .contentShape(Capsule())
            .handCursor()
    }
}

/// The video's frame: a still of the screen (or the camera), with the camera overlay you can drag and resize.
private struct LayoutCanvas: View {
    @Bindable var model: RecorderModel
    @State private var moveStart: CameraOverlay?
    @State private var resizeStart: CameraOverlay?

    private var cameraReady: Bool {
        Prefs.isBundled && !DemoData.isEnabled && model.cameraAccess == .authorized && !model.cameras.isEmpty && !model.isBusy
    }

    var body: some View {
        let aspect = model.aspect
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                background(size: size)
                if model.mode == .camera {
                    cameraView.frame(width: size.width, height: size.height)
                } else if model.mode == .screenAndCamera {
                    bubble(in: size, aspect: aspect)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator))
        }
        .aspectRatio(aspect, contentMode: .fit)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func background(size: CGSize) -> some View {
        if model.mode != .camera, let image = model.preview {
            Image(decorative: image, scale: 1).resizable().frame(width: size.width, height: size.height)
        } else {
            ZStack {
                LinearGradient(colors: [Theme.brandStart.opacity(0.35), Theme.brandEnd.opacity(0.25)], startPoint: .topLeading, endPoint: .bottomTrailing)
                if model.mode != .camera {
                    VStack(spacing: 6) {
                        Image(systemName: model.sourceKind.symbol).font(.system(size: 34, weight: .light))
                        Text(model.hasScreenAccess || DemoData.isEnabled ? model.targetLabel : "Allow Screen Recording to see a preview")
                            .font(.callout)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .frame(width: size.width, height: size.height)
        }
    }

    @ViewBuilder private var cameraView: some View {
        if cameraReady {
            CameraPreview(deviceID: model.cameraID, mirrored: model.mirrorCamera)
        } else {
            ZStack {
                Color.black.opacity(0.55)
                Image(systemName: "person.fill").font(.system(size: 44)).foregroundStyle(.white.opacity(0.7))
            }
        }
    }

    private func bubble(in size: CGSize, aspect: CGFloat) -> some View {
        let r = model.overlay.normalized(aspect: aspect).pixelRect(in: size)
        let handleLeft = r.midX > size.width / 2, handleTop = r.midY > size.height / 2
        let shape = AnyShape(model.overlay.shape == .circle ? AnyShape(Circle())
            : AnyShape(RoundedRectangle(cornerRadius: min(r.width, r.height) * 0.07, style: .continuous)))
        return ZStack(alignment: .topLeading) {
            cameraView
                .frame(width: r.width, height: r.height)
                .clipShape(shape)
                .overlay(shape.stroke(.white.opacity(0.9), lineWidth: 2))
                .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                .contentShape(shape)
                .gesture(DragGesture(minimumDistance: 1)
                    .onChanged { g in
                        let start = moveStart ?? model.overlay
                        moveStart = start
                        var o = start
                        o.frame.origin.x += g.translation.width / size.width
                        o.frame.origin.y += g.translation.height / size.height
                        model.overlay = o.normalized(aspect: aspect)
                    }
                    .onEnded { _ in moveStart = nil })
                .onHover { inside in if inside { NSCursor.openHand.push() } else { NSCursor.pop() } }
                .offset(x: r.minX, y: r.minY)

            Circle()
                .fill(.white)
                .overlay(Circle().stroke(Theme.brandStart, lineWidth: 2))
                .frame(width: 14, height: 14)
                .shadow(radius: 2)
                .contentShape(Rectangle().inset(by: -6))
                .gesture(DragGesture(minimumDistance: 1)
                    .onChanged { g in resize(by: g.translation, in: size, aspect: aspect, left: handleLeft, top: handleTop) }
                    .onEnded { _ in resizeStart = nil })
                .help("Drag to resize")
                .offset(x: (handleLeft ? r.minX : r.maxX) - 7, y: (handleTop ? r.minY : r.maxY) - 7)
        }
    }

    /// Resizes from the corner facing the middle, keeping the opposite corner still.
    private func resize(by t: CGSize, in size: CGSize, aspect: CGFloat, left: Bool, top: Bool) {
        let start = resizeStart ?? model.overlay.normalized(aspect: aspect)
        resizeStart = start
        let r = start.pixelRect(in: size)
        let dx = left ? -t.width : t.width, dy = top ? -t.height : t.height
        var w = r.width + dx, h = r.height + dy
        if start.shape.isSquare {
            let side = r.width + max(dx, dy)
            w = side
            h = side
        }
        w = max(24, w)
        h = max(24, h)
        let x = left ? r.maxX - w : r.minX
        let y = top ? r.maxY - h : r.minY
        var o = start
        o.frame = CGRect(x: x / size.width, y: y / size.height, width: w / size.width, height: h / size.height)
        model.overlay = o.normalized(aspect: aspect)
    }
}

// MARK: - Recents

private struct RecentsCard: View {
    @Bindable var model: RecorderModel
    @State private var showAll = false
    @State private var renaming: RecentRecording?
    @State private var newName = ""
    @State private var renameError: String?
    @State private var pendingTrash: [RecentRecording] = []

    private var shown: [RecentRecording] { showAll ? model.recents : Array(model.recents.prefix(8)) }
    private var selected: [RecentRecording] { model.recents.filter { model.selectedRecordings.contains($0.url.path) } }

    var body: some View {
        Card {
            HStack {
                SectionHeader(title: "Recordings", subtitle: model.recents.isEmpty ? nil : summary, symbol: "film")
                Spacer()
                Button("Edit Another Video…") { model.editor.choose() }.buttonStyle(.textLink)
                Button("Open Folder") {
                    try? FileManager.default.createDirectory(at: model.folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(model.folder)
                }
                .buttonStyle(SoftButtonStyle())
            }
            if model.recents.isEmpty {
                Text("Your recordings appear here.").font(.callout).foregroundStyle(.secondary)
            } else {
                selectionBar
                VStack(spacing: 6) {
                    ForEach(shown) { recording in
                        SavedRow(recording: recording, highlight: false, model: model,
                                 onEdit: { model.editor.open(recording.url) }, onRename: { startRename(recording) }, onTrash: { pendingTrash = [recording] })
                    }
                }
                if model.recents.count > 8 {
                    Button(showAll ? "Show fewer" : "Show all \(model.recents.count)") { showAll.toggle() }
                        .buttonStyle(.link)
                }
            }
            if !model.leftovers.isEmpty {
                HStack(alignment: .top) {
                    Text("Saving earlier recordings left \(model.leftovers.count == 1 ? "an extra copy" : "\(model.leftovers.count) extra copies") in this folder, using \(ByteFormat.string(model.leftovers.reduce(0) { $0 + $1.bytes })). New recordings don't do this, and the recordings listed here don't need \(model.leftovers.count == 1 ? "it" : "them").")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Move to Trash…") { pendingTrash = model.leftovers }.buttonStyle(.textLink).font(.caption)
                }
            }
            if let note = model.recentsNote {
                Label(note, systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(model.isBusy)
        .alert("Rename recording", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { commitRename() }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: {
            Text(".mp4 is added for you. The file stays in the same folder.")
        }
        .alert("Couldn't rename", isPresented: Binding(get: { renameError != nil }, set: { if !$0 { renameError = nil } })) {
            Button("OK", role: .cancel) { renameError = nil }
        } message: {
            Text(renameError ?? "")
        }
        .confirmationDialog(trashTitle, isPresented: Binding(get: { !pendingTrash.isEmpty }, set: { if !$0 { pendingTrash = [] } })) {
            Button("Move to Trash", role: .destructive) {
                model.moveToTrash(pendingTrash)
                pendingTrash = []
            }
            Button("Cancel", role: .cancel) { pendingTrash = [] }
        } message: {
            Text(trashMessage)
        }
    }

    private var summary: String {
        let total = model.recents.reduce(Int64(0)) { $0 + $1.bytes }
        return "\(model.recents.count) recording\(model.recents.count == 1 ? "" : "s") · \(ByteFormat.string(total))"
    }

    private var selectionBar: some View {
        let all = model.recents.count == model.selectedRecordings.count && !model.recents.isEmpty
        return HStack(spacing: 10) {
            Toggle(isOn: Binding(get: { all }, set: { on in
                model.selectedRecordings = on ? Set(model.recents.map(\.url.path)) : []
            })) {
                Text(model.selectedRecordings.isEmpty ? "Select all" : "\(selected.count) selected · \(ByteFormat.string(selected.reduce(0) { $0 + $1.bytes }))")
                    .font(.callout)
            }
            .toggleStyle(.checkbox)
            Spacer()
            if !selected.isEmpty {
                Button("Clear") { model.selectedRecordings = [] }.buttonStyle(.link)
                Button { pendingTrash = selected } label: { Label("Move \(selected.count) to Trash", systemImage: "trash") }
                    .buttonStyle(SoftButtonStyle(tint: Theme.danger))
            }
        }
    }

    private var trashTitle: String {
        pendingTrash.count == 1 ? "Move “\(pendingTrash[0].url.lastPathComponent)” to the Trash?" : "Move \(pendingTrash.count) recordings to the Trash?"
    }

    private var trashMessage: String {
        let bytes = ByteFormat.string(pendingTrash.reduce(0) { $0 + $1.bytes })
        return "\(bytes). You can put \(pendingTrash.count == 1 ? "it" : "them") back from the Trash until you empty it."
    }

    private func startRename(_ recording: RecentRecording) {
        newName = recording.url.deletingPathExtension().lastPathComponent
        renaming = recording
    }

    private func commitRename() {
        guard let recording = renaming else { return }
        renaming = nil
        do { try model.rename(recording, to: newName) } catch { renameError = error.localizedDescription }
    }
}

private struct SavedRow: View {
    let recording: RecentRecording
    let highlight: Bool
    var model: RecorderModel? = nil
    var onEdit: (() -> Void)? = nil
    var onRename: (() -> Void)? = nil
    var onTrash: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 10) {
            if let model {
                Toggle("Select \(recording.url.lastPathComponent)", isOn: Binding(get: { model.selectedRecordings.contains(recording.url.path) }, set: { on in
                    if on { model.selectedRecordings.insert(recording.url.path) } else { model.selectedRecordings.remove(recording.url.path) }
                }))
                .toggleStyle(.checkbox).labelsHidden()
            }
            IconTile(symbol: highlight ? "checkmark.circle.fill" : "play.rectangle.fill", color: highlight ? Theme.safe : Theme.brandStart, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(highlight ? "Saved \(recording.url.lastPathComponent)" : recording.url.lastPathComponent).font(.callout.weight(.medium))
                    .lineLimit(1).truncationMode(.middle)
                Text("\(ByteFormat.string(recording.bytes)) · \(recording.date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Play") { NSWorkspace.shared.open(recording.url) }.buttonStyle(SoftButtonStyle())
            if let onEdit { Button("Edit", action: onEdit).buttonStyle(SoftButtonStyle()).help("Trim, make a GIF, shrink, add subtitles or clean up the sound") }
            Button { NSWorkspace.shared.activateFileViewerSelecting([recording.url]) } label: { Image(systemName: "folder").accessibilityLabel("Show \(recording.url.lastPathComponent) in Finder") }
                .buttonStyle(SoftButtonStyle()).help("Show in Finder")
            if let onRename {
                Button(action: onRename) { Image(systemName: "pencil").accessibilityLabel("Rename \(recording.url.lastPathComponent)") }
                    .buttonStyle(SoftButtonStyle()).help("Rename")
            }
            if let onTrash {
                Button(action: onTrash) { Image(systemName: "trash").accessibilityLabel("Move \(recording.url.lastPathComponent) to Trash") }
                    .buttonStyle(SoftButtonStyle(tint: Theme.danger)).help("Move to Trash")
            }
        }
        .padding(highlight ? 10 : 0)
        .background(highlight ? Theme.safe.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contextMenu {
            Button("Play") { NSWorkspace.shared.open(recording.url) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([recording.url]) }
            if let onEdit { Button("Edit…", action: onEdit) }
            if let onRename { Button("Rename…", action: onRename) }
            if let onTrash { Divider(); Button("Move to Trash", role: .destructive, action: onTrash) }
        }
    }
}
