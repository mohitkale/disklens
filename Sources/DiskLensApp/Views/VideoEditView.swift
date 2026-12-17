import AVKit
import DiskLensCore
import SwiftUI

private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer?
    func makeNSView(context: Context) -> AVPlayerView { let v = AVPlayerView(); v.controlsStyle = .inline; v.player = player; return v }
    func updateNSView(_ v: AVPlayerView, context: Context) { if v.player !== player { v.player = player } }
}

struct VideoEditView: View {
    @Bindable var m: VideoEditModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.url?.lastPathComponent ?? "").font(.title3.bold()).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
                    if let i = m.info { Text(verbatim: "\(time(i.seconds)) · \(Int(i.size.width)) × \(Int(i.size.height)) · \(ByteFormat.string(i.bytes))").font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(m.working != nil)
            }
            Group {
                if DemoData.isEnabled { LinearGradient(colors: [Theme.brandStart.opacity(0.4), Theme.brandEnd.opacity(0.3)], startPoint: .topLeading, endPoint: .bottomTrailing) } else { PlayerView(player: m.player) }
            }
            .frame(height: 290).clipShape(RoundedRectangle(cornerRadius: 10))
            Picker("Tool", selection: $m.tab) { ForEach(VideoEditModel.Tab.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden()
            VStack(alignment: .leading, spacing: 12) {
                switch m.tab {
                case .trim: range; note("Saves the part between the two marks. The original stays as it is."); action("Save Trimmed Copy", "scissors", off: span < 0.1, m.trim)
                case .size: size
                case .subtitles: subtitles
                case .sound:
                    note("Turns down steady noise such as a fan, hum or hiss, and evens out quiet and loud parts. Made for voices: music can sound thinner. The picture isn't changed.")
                    if m.info?.hasSound == false { Text("This video has no sound.").foregroundStyle(Theme.review) }
                    action("Save a Cleaned Copy", "waveform", off: m.info?.hasSound == false, m.cleanSound)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 190, alignment: .topLeading)
            .disabled(m.working != nil || m.info == nil)
            footer
        }
        .padding(22)
        .frame(width: 680)
        .interactiveDismissDisabled(m.working != nil)
    }

    private var span: Double { abs(m.end - m.start) }
    private func time(_ s: Double) -> String {
        let tenths = Int((s * 10).rounded(.down)), m = tenths / 600, rest = Double(tenths % 600) / 10
        return m >= 60 ? String(format: "%d:%02d:%04.1f", m / 60, m % 60, rest) : String(format: "%d:%04.1f", m, rest)
    }
    private func note(_ t: String) -> some View { Text(t).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    private func action(_ t: String, _ symbol: String, off: Bool = false, _ go: @escaping () -> Void) -> some View {
        HStack { Spacer(); Button(action: go) { Label(t, systemImage: symbol) }.buttonStyle(GradientButtonStyle()).disabled(off) }
    }

    private var range: some View {
        VStack(spacing: 8) {
            mark("Start", $m.start)
            mark("End", $m.end)
            Text("Keeps \(time(span))").font(.callout).monospacedDigit()
        }
    }

    private func mark(_ title: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(title).frame(width: 40, alignment: .leading)
            Slider(value: value, in: 0...max(0.1, m.info?.seconds ?? 0.1)) { editing in if editing { m.player?.pause() } }
                .accessibilityLabel(title).accessibilityValue(time(value.wrappedValue))
                .onChange(of: value.wrappedValue) { m.player?.seek(to: CMTime(seconds: value.wrappedValue, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: CMTime(value: 1, timescale: 10)) }
            Text(time(value.wrappedValue)).monospacedDigit().frame(width: 70, alignment: .trailing)
            Button("Use Current") { if let t = m.player?.currentTime().seconds { value.wrappedValue = t } }.buttonStyle(.textLink).font(.caption)
        }
    }

    @ViewBuilder private var size: some View {
        Picker("Fit into", selection: $m.limit) {
            Text("10 MB (many chat apps)").tag(Int64(10_000_000))
            Text("20 MB (most email)").tag(Int64(20_000_000))
            Text("25 MB").tag(Int64(25_000_000))
            Text("50 MB").tag(Int64(50_000_000))
            Text("100 MB").tag(Int64(100_000_000))
            Text("500 MB").tag(Int64(500_000_000))
        }
        .fixedSize()
        note("The result is measured, not guessed: it's never larger than this. Long videos get a smaller picture.")
        action("Save a Smaller Copy", "arrow.down.right.and.arrow.up.left", off: (m.info?.bytes ?? 0) <= m.limit, m.shrink)
        if let i = m.info, i.bytes <= m.limit { note("It's already \(ByteFormat.string(i.bytes)), so it fits.") }
        Divider()
        note("A GIF has no sound and uses the part marked under Trim (\(time(min(30, span)))\(span > 30 ? ", the first 30 seconds of it" : "")).")
        action("Save as GIF", "photo.stack", off: span < 0.1, m.gif)
    }

    @ViewBuilder private var subtitles: some View {
        if m.captions.isEmpty {
            if m.languages.isEmpty, !DemoData.isEnabled {
                Text("No language is ready for use without the internet. Add one in System Settings → Keyboard → Dictation, wait for it to download, then open this again.").foregroundStyle(Theme.review)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Picker("Spoken language", selection: $m.language) { ForEach(m.languages, id: \.identifier) { l in Text(Locale.current.localizedString(forIdentifier: l.identifier) ?? l.identifier).tag(l.identifier) } }.fixedSize()
                note("Uses the speech recognition built into macOS, on this Mac only. Only languages that work without the internet are listed; add more in System Settings → Keyboard → Dictation.")
                action("Write Subtitles", "captions.bubble", off: m.language.isEmpty || m.info?.hasSound == false, m.transcribe)
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach($m.captions) { $c in
                        HStack {
                            Button(time(c.start)) { m.player?.seek(to: CMTime(seconds: c.start, preferredTimescale: 600)) }.buttonStyle(.textLink).font(.caption).monospacedDigit().frame(width: 56, alignment: .leading)
                            TextField("", text: $c.text).textFieldStyle(.roundedBorder).accessibilityLabel("Subtitle at \(time(c.start))")
                        }
                    }
                }
            }
            .frame(height: 170)
            HStack {
                Button("Start Over") { m.captions = [] }.buttonStyle(.textLink)
                Spacer()
                Button("Save Text and .srt") { m.saveSubtitleFiles() }.buttonStyle(SoftButtonStyle()).help("The .srt file is for video sites and players")
                Button { m.burnSubtitles() } label: { Label("Save Video with Subtitles", systemImage: "captions.bubble") }.buttonStyle(GradientButtonStyle())
            }
        }
    }

    @ViewBuilder private var footer: some View {
        if let w = m.working {
            HStack { ProgressView(value: m.progress) { Text(w).font(.callout) }; Button("Stop") { m.cancel() }.buttonStyle(SoftButtonStyle()) }
        } else if let r = m.message {
            HStack {
                Label(r.text, systemImage: r.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(r.ok ? Theme.safe : Theme.review).font(.callout).fixedSize(horizontal: false, vertical: true)
                if let f = r.file { Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([f]) }.buttonStyle(.textLink) }
            }
        }
    }
}
