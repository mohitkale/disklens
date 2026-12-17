import AppKit
import AVFoundation
import DiskLensCore
import SwiftUI

// MARK: - Select part of the screen

/// Dims every screen; drag a rectangle on one of them. Esc cancels. DiskLens's own windows are never recorded,
/// so this overlay never appears in a recording.
@MainActor
final class AreaSelector {
    static let shared = AreaSelector()
    private var windows: [NSWindow] = []
    private var completion: (((display: CGDirectDisplayID, rect: CGRect)?) -> Void)?

    func begin(hint: String = "Drag to select the part of the screen to record · Esc to cancel", smallest: CGFloat = 40, _ done: @escaping ((display: CGDirectDisplayID, rect: CGRect)?) -> Void) {
        finish(nil)
        completion = done
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let window = KeyableWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.level = .screenSaver
            window.isOpaque = false
            window.backgroundColor = .clear
            window.ignoresMouseEvents = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let view = AreaSelectionView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.hint = hint
            view.smallest = smallest
            view.onDone = { [weak self] rect in
                self?.finish(rect.map { (CGDirectDisplayID(number.uint32Value), $0) })
            }
            window.contentView = view
            window.setFrame(screen.frame, display: true)
            window.orderFrontRegardless()
            windows.append(window)
        }
        NSApp.activate()
        windows.first(where: { $0.screen == NSScreen.main })?.makeKey()
        NSCursor.crosshair.push()
    }

    private func finish(_ result: (display: CGDirectDisplayID, rect: CGRect)?) {
        guard !windows.isEmpty else { return }
        NSCursor.pop()
        windows.forEach { $0.orderOut(nil) }
        windows = []
        let done = completion
        completion = nil
        done?(result)
    }
}

private final class KeyableWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

private final class AreaSelectionView: NSView {
    var onDone: ((CGRect?) -> Void)?
    var hint = ""
    var smallest: CGFloat = 40
    private var start: CGPoint?
    private var current: CGRect?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func viewDidMoveToWindow() { window?.makeFirstResponder(self) }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onDone?(nil) } // Esc
    }

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        current = nil
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let p = convert(event.locationInWindow, from: nil)
        current = CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let r = current, r.width >= smallest, r.height >= smallest else {
            current = nil
            needsDisplay = true
            return
        }
        // Screen capture wants the display's top-left origin.
        onDone?(CGRect(x: r.minX.rounded(), y: (bounds.height - r.maxY).rounded(), width: r.width.rounded(), height: r.height.rounded()))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill()
        let hint = current == nil ? self.hint
            : "\(Int(current!.width)) × \(Int(current!.height))"
        if let r = current {
            NSColor.clear.setFill()
            r.fill(using: .copy)
            let border = NSBezierPath(rect: r.insetBy(dx: -1, dy: -1))
            border.lineWidth = 2
            NSColor.systemRed.setStroke()
            border.stroke()
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.white]
        let text = NSAttributedString(string: hint, attributes: attrs)
        let size = text.size()
        let anchor = current.map { CGPoint(x: $0.midX - size.width / 2, y: max(12, $0.minY - size.height - 14)) }
            ?? CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY)
        let pill = CGRect(x: anchor.x - 12, y: anchor.y - 6, width: size.width + 24, height: size.height + 12)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        text.draw(at: anchor)
    }
}

// MARK: - Floating controls while recording

/// A small always-on-top panel with the countdown, elapsed time and Stop. Not part of the recording.
@MainActor
final class RecordingPanel {
    static let shared = RecordingPanel()
    private var panel: NSPanel?

    func show(model: RecorderModel) {
        if panel == nil {
            let p = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 360, height: 52),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
            p.level = .floating
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.isMovableByWindowBackground = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            p.hidesOnDeactivate = false
            p.contentView = NSHostingView(rootView: RecordingPanelView(model: model))
            panel = p
        }
        if let screen = NSScreen.main, let panel {
            let f = screen.visibleFrame
            panel.setFrameOrigin(CGPoint(x: f.midX - panel.frame.width / 2, y: f.maxY - panel.frame.height - 12))
        }
        panel?.orderFrontRegardless()
    }

    func hide() { panel?.orderOut(nil) }
}

private struct RecordingPanelView: View {
    let model: RecorderModel

    var body: some View {
        HStack(spacing: 12) {
            switch model.phase {
            case let .countdown(n):
                Text("\(n)").font(.system(size: 24, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(.white)
                    .frame(width: 30)
                Text("Recording starts…").foregroundStyle(.white.opacity(0.85))
                Spacer()
                Button("Cancel") { model.cancelCountdown() }.buttonStyle(PanelButton(tint: .white.opacity(0.2)))
            case .recording:
                Circle().fill(model.isPaused ? .yellow : .red).frame(width: 10, height: 10)
                    .shadow(color: .red.opacity(model.isPaused ? 0 : 0.8), radius: 4)
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.elapsed).font(.system(.title3, design: .rounded).weight(.semibold)).monospacedDigit().foregroundStyle(.white)
                    if model.isPaused { Text("Paused").font(.caption2).foregroundStyle(.white.opacity(0.8)) }
                    else if let w = model.liveWarning { Text(w).font(.caption2).foregroundStyle(.yellow) }
                }
                if model.useMicrophone { LevelMeter(db: model.levels.microphone, symbol: "mic.fill", tint: .white) }
                if model.systemAudio { LevelMeter(db: model.levels.system, symbol: "speaker.wave.2.fill", tint: .white) }
                Spacer(minLength: 0)
                Button { model.togglePause() } label: { Label(model.isPaused ? "Resume" : "Pause", systemImage: model.isPaused ? "play.fill" : "pause.fill").labelStyle(.iconOnly) }
                    .buttonStyle(PanelButton(tint: .white.opacity(0.2))).help(model.isPaused ? "Resume" : "Pause")
                Button { Task { await model.stop() } } label: { Label("Stop", systemImage: "stop.fill") }
                    .buttonStyle(PanelButton(tint: .red))
                    .keyboardShortcut(.escape, modifiers: [.command])
            case .saving:
                ProgressView().controlSize(.small).tint(.white)
                Text("Saving…").foregroundStyle(.white)
                Spacer()
            case .idle:
                EmptyView()
            }
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .frame(width: 360, height: 52)
        .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.15)))
    }
}

private struct PanelButton: ButtonStyle {
    let tint: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(tint.opacity(configuration.isPressed ? 0.7 : 1), in: Capsule())
            .contentShape(Capsule())
    }
}

/// A small bar that moves with the sound.
struct LevelMeter: View {
    let db: Float
    let symbol: String
    var tint: Color = .primary

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.caption2).foregroundStyle(tint.opacity(0.8))
            Capsule().fill(tint.opacity(0.2)).frame(width: 34, height: 5)
                .overlay(alignment: .leading) { Capsule().fill(db > -3 ? Theme.danger : Theme.safe).frame(width: 34 * AudioLevel.meter(db), height: 5) }
        }
        .accessibilityElement().accessibilityLabel(symbol.hasPrefix("mic") ? "Microphone level" : "Computer sound level").accessibilityValue("\(Int(AudioLevel.meter(db) * 100)) percent")
    }
}

/// You, live, in a corner while recording the screen. DiskLens's windows are never in the video, so you aren't recorded twice.
@MainActor
final class SelfViewPanel {
    static let shared = SelfViewPanel()
    private var panel: NSPanel?

    func show(_ session: AVCaptureSession, mirrored: Bool) {
        hide()
        let side: CGFloat = 160
        let p = NSPanel(contentRect: CGRect(x: 0, y: 0, width: side, height: side), styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let view = NSView(frame: CGRect(x: 0, y: 0, width: side, height: side))
        view.wantsLayer = true
        view.toolTip = "Only you see this. Drag it anywhere; the camera in the video stays where you placed it."
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.frame = view.bounds
        layer.videoGravity = .resizeAspectFill
        layer.cornerRadius = side / 2
        layer.masksToBounds = true
        layer.borderWidth = 2
        layer.borderColor = NSColor.white.withAlphaComponent(0.8).cgColor
        if let c = layer.connection, c.isVideoMirroringSupported { c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = mirrored }
        view.layer?.addSublayer(layer)
        p.contentView = view
        if let f = NSScreen.main?.visibleFrame { p.setFrameOrigin(CGPoint(x: f.maxX - side - 20, y: f.minY + 20)) }
        p.orderFrontRegardless()
        panel = p
    }

    func hide() { panel?.orderOut(nil); panel = nil }
}

// MARK: - Live camera preview

/// The camera, live, for positioning. Runs only while it's on screen; the camera light turns off when it goes.
struct CameraPreview: NSViewRepresentable {
    let deviceID: String?
    let mirrored: Bool

    func makeNSView(context: Context) -> CameraPreviewView {
        let view = CameraPreviewView()
        view.configure(deviceID: deviceID, mirrored: mirrored)
        return view
    }

    func updateNSView(_ view: CameraPreviewView, context: Context) {
        view.configure(deviceID: deviceID, mirrored: mirrored)
    }

    static func dismantleNSView(_ view: CameraPreviewView, coordinator: ()) { view.stop() }
}

final class CameraPreviewView: NSView {
    private let session = AVCaptureSession()
    private let previewLayer = AVCaptureVideoPreviewLayer()
    private var currentID: String?
    private var mirrored = true
    private static let queue = DispatchQueue(label: "disklens.camera-preview")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        previewLayer.session = session
        previewLayer.videoGravity = .resizeAspectFill
        layer?.addSublayer(previewLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = bounds
        CATransaction.commit()
    }

    func configure(deviceID: String?, mirrored: Bool) {
        self.mirrored = mirrored
        applyMirror()
        guard deviceID != currentID || !session.isRunning else { return }
        currentID = deviceID
        let session = session
        Self.queue.async { [weak self] in
            session.beginConfiguration()
            session.inputs.forEach { session.removeInput($0) }
            if let device = deviceID.flatMap({ AVCaptureDevice(uniqueID: $0) }) ?? AVCaptureDevice.default(for: .video),
               let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) {
                session.addInput(input)
            }
            session.commitConfiguration()
            if !session.isRunning { session.startRunning() }
            DispatchQueue.main.async { self?.applyMirror() }
        }
    }

    private func applyMirror() {
        guard let connection = previewLayer.connection, connection.isVideoMirroringSupported else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = mirrored
    }

    func stop() {
        let session = session
        Self.queue.async { session.stopRunning() }
    }
}
