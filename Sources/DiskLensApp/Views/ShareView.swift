import AppKit
import DiskLensCore
import SwiftUI

/// What a file gives away, covering it up, marking up pictures, and copying text off the screen.
struct ShareView: View {
    @Environment(AppModel.self) private var model
    @State private var dropping = false

    var body: some View {
        @Bindable var s = model.share
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 16) {
                    IconTile(symbol: "checkmark.shield", color: Theme.brandStart, size: 48)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Share Safely").font(.system(size: 22, weight: .bold, design: .rounded)).accessibilityAddTraits(.isHeader)
                        Text("See what a file gives away, cover it for good, and save a copy you're happy to send. Everything is read on this Mac and the original never changes.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .premiumCard()
                Picker("Tool", selection: $s.tab) { ForEach(ShareTab.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 480)
                switch s.tab {
                case .check: CheckCard()
                case .edit: EditCard()
                case .capture: CaptureCard()
                }
            }
            .padding(28)
            .frame(maxWidth: 1180)
            .frame(maxWidth: .infinity)
        }
        .background(PageBackground())
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.brandStart, lineWidth: dropping ? 3 : 0).padding(8))
        .dropDestination(for: URL.self) { urls, _ in
            if s.tab == .edit, let u = urls.first { Task { await model.openPicture(u.path) } } else { s.tab = .check; Task { await model.checkBeforeSharing(urls.map(\.path)) } }
            return true
        } isTargeted: { dropping = $0 }
        .navigationTitle("Share Safely")
    }
}

// MARK: - Before you share

private struct CheckCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let s = model.share
        Card {
            HStack(alignment: .top) {
                SectionHeader(title: "What would this file tell people?", subtitle: "Drop photos, videos, PDFs or Office files here. DiskLens looks for faces, codes, private numbers, places, devices and names.", symbol: "eye")
                Spacer()
                Button { let p = model.chooseFiles("Choose files to check. Nothing is changed."); Task { await model.checkBeforeSharing(p) } } label: { Label("Choose Files…", systemImage: "plus") }
                    .buttonStyle(s.reports.isEmpty ? AnyButtonStyle(GradientButtonStyle()) : AnyButtonStyle(SoftButtonStyle())).disabled(s.checking != nil)
            }
            if let c = s.checking { ScanProgress(message: "Looking at \(c)") }
            ForEach(s.reports) { r in
                Divider()
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: r.problem != nil ? "questionmark.circle" : r.isClean ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.title2).foregroundStyle(r.problem != nil ? .secondary : r.isClean ? Theme.safe : Theme.review).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(r.name).font(.headline).lineLimit(1).truncationMode(.middle).help(r.path)
                        Text(r.sentence).font(.callout).fixedSize(horizontal: false, vertical: true)
                        if !r.terms.isEmpty { Text("In its text: \(r.terms.prefix(6).joined(separator: ", "))\(r.terms.count > 6 ? " and \(r.terms.count - 6) more" : "")").font(.caption).foregroundStyle(.secondary) }
                        if let f = s.fixed[r.path] {
                            Label(f.message, systemImage: f.path == nil ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").font(.callout).foregroundStyle(f.path == nil ? Theme.review : Theme.safe)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 6) {
                        if let out = s.fixed[r.path]?.path { Button("Show Copy") { model.revealInParent(out) }.buttonStyle(SoftButtonStyle()) }
                        else if !r.isClean, r.problem == nil {
                            Button(s.fixing.contains(r.path) ? "Saving…" : "Save a Safe Copy") { Task { await model.makeSafeCopy(r) } }.buttonStyle(GradientButtonStyle()).disabled(s.fixing.contains(r.path))
                                .help("Covers what was found and removes hidden details, in a copy next to the original")
                        }
                        if r.metadata?.kind == .image { Button("Cover It Myself") { s.tab = .edit; Task { await model.openPicture(r.path) } }.buttonStyle(.textLink).font(.callout) }
                    }
                }
            }
        }
    }
}

struct AnyButtonStyle: ButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: ButtonStyle>(_ style: S) { make = { AnyView(style.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

// MARK: - Cover & mark up

private struct EditCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var s = model.share
        Card {
            HStack(alignment: .top) {
                SectionHeader(title: s.picture.map { ($0 as NSString).lastPathComponent } ?? "Cover up and mark up a picture",
                              subtitle: "Covered parts are replaced in the copy, not hidden, and the copy is read again to check.", symbol: "rectangle.dashed")
                Spacer()
                Button { model.choosePicture() } label: { Label("Choose Picture…", systemImage: "photo") }.buttonStyle(SoftButtonStyle())
            }
            if let image = s.image {
                HStack(spacing: 10) {
                    Button { Task { await model.findPrivateParts() } } label: { Label("Find Faces & Private Text", systemImage: "wand.and.rays") }.buttonStyle(GradientButtonStyle()).disabled(s.isLooking)
                    Picker("Draw", selection: $s.tool) {
                        Label("Black out", systemImage: "rectangle.fill").tag(PictureMark.Kind?.some(.cover))
                        Label("Blur", systemImage: "square.grid.3x3.fill").tag(PictureMark.Kind?.some(.blur))
                        Label("Arrow", systemImage: "arrow.up.right").tag(PictureMark.Kind?.some(.arrow))
                        Label("Box", systemImage: "rectangle").tag(PictureMark.Kind?.some(.box))
                        Label("Note", systemImage: "textformat").tag(PictureMark.Kind?.some(.text))
                        Label("Crop", systemImage: "crop").tag(PictureMark.Kind?.none)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    if s.tool == .text { TextField("Note to add, then click", text: $s.note).textFieldStyle(.roundedBorder).frame(maxWidth: 200) }
                    Spacer()
                    Button { if s.tool == nil, s.crop != nil { s.crop = nil } else { _ = s.marks.popLast() } } label: { Label("Undo Last", systemImage: "arrow.uturn.backward") }
                        .buttonStyle(SoftButtonStyle(tint: .secondary)).disabled(s.marks.isEmpty && s.crop == nil).keyboardShortcut("z")
                }
                if s.isLooking { ScanProgress(message: "Looking for faces, codes and private numbers") }
                if let f = s.found { Text(f).font(.callout).foregroundStyle(.secondary) }
                PictureCanvas(image: image).frame(maxWidth: .infinity).frame(height: 460)
                HStack {
                    Picker("Background", selection: $s.backdrop) {
                        Text("None").tag(PictureTools.Backdrop.none)
                        Text("Light").tag(PictureTools.Backdrop.light)
                        Text("Dark").tag(PictureTools.Backdrop.dark)
                        Text("Blue").tag(PictureTools.Backdrop.blue)
                        Text("Sunset").tag(PictureTools.Backdrop.sunset)
                    }.fixedSize().help("Adds space and colour around the picture")
                    Spacer()
                    Text("Location and camera details are left out of the copy.").font(.caption).foregroundStyle(.secondary)
                    Button(s.isSaving ? "Saving…" : "Save a Copy") { Task { await model.savePicture() } }.buttonStyle(GradientButtonStyle())
                        .disabled(s.isSaving || (s.marks.isEmpty && s.crop == nil && s.backdrop == .none))
                }
            } else {
                Text("Drop a picture here to black out text, blur faces, add arrows and notes, or crop it.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 160)
                    .background(RoundedRectangle(cornerRadius: 12).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6])).foregroundStyle(.tertiary))
            }
            if let saved = s.saved {
                HStack {
                    Label(saved.message, systemImage: saved.path == nil ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundStyle(saved.path == nil ? Theme.review : Theme.safe).font(.callout)
                    if let p = saved.path { Button("Show Copy") { model.revealInParent(p) }.buttonStyle(.textLink) }
                }
            }
        }
    }
}

/// The picture with its marks, exactly as it will be saved. Drag to draw.
private struct PictureCanvas: View {
    @Environment(AppModel.self) private var model
    let image: CGImage
    @State private var shown: CGImage?
    @State private var start: CGPoint?
    @State private var now: CGPoint?

    var body: some View {
        let s = model.share
        GeometryReader { geo in
            let scale = min(geo.size.width / CGFloat(image.width), geo.size.height / CGFloat(image.height))
            let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            ZStack(alignment: .topLeading) {
                Image(decorative: shown ?? image, scale: 1).resizable().interpolation(.high).frame(width: size.width, height: size.height)
                if let c = s.crop {
                    Path { p in p.addRect(CGRect(origin: .zero, size: size)); p.addRect(CGRect(x: c.minX * size.width, y: c.minY * size.height, width: c.width * size.width, height: c.height * size.height)) }
                        .fill(.black.opacity(0.5), style: FillStyle(eoFill: true))
                }
                if let a = start, let b = now {
                    if s.tool == .arrow { Path { $0.move(to: a); $0.addLine(to: b) }.stroke(Theme.danger, lineWidth: 3) } else {
                        Rectangle().strokeBorder(s.tool == .box ? Theme.danger : Theme.brandStart, lineWidth: 2).background(s.tool == .cover ? Color.black.opacity(0.5) : .clear)
                            .frame(width: abs(a.x - b.x), height: abs(a.y - b.y)).offset(x: min(a.x, b.x), y: min(a.y, b.y))
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in start = v.startLocation; now = v.location }
                .onEnded { v in
                    func unit(_ p: CGPoint) -> CGPoint { CGPoint(x: min(1, max(0, p.x / size.width)), y: min(1, max(0, p.y / size.height))) }
                    let a = unit(v.startLocation), b = unit(v.location), big = hypot(v.translation.width, v.translation.height) > 6
                    start = nil
                    now = nil
                    s.saved = nil
                    if let tool = s.tool {
                        if tool == .text { if !s.note.isEmpty { s.marks.append(PictureMark(kind: .text, from: a, to: a, text: s.note)) } } else if big { s.marks.append(PictureMark(kind: tool, from: a, to: b)) }
                    } else if big { s.crop = PictureMark(kind: .box, from: a, to: b).rect }
                })
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.quaternary))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement().accessibilityLabel("Picture with \(s.marks.count) marks")
        }
        .task(id: s.marks) { let m = s.marks; shown = m.isEmpty ? nil : await Task.detached { PictureTools.render(image, marks: m) }.value }
    }
}

// MARK: - Capture text

private struct CaptureCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var s = model.share
        Card {
            HStack(alignment: .top) {
                SectionHeader(title: "Copy text from anywhere on your screen", subtitle: "From a video, a picture or a window that won't let you select. Drag around the words and they're copied, ready to paste.", symbol: "text.viewfinder")
                Spacer()
                Button { model.captureText() } label: { Label("Select on Screen", systemImage: "viewfinder") }.buttonStyle(GradientButtonStyle()).disabled(s.isReading)
                    .help("Also in the File menu and the menu bar: Capture Text")
            }
            if s.isReading { ScanProgress(message: "Reading the text") }
            if let p = s.captureProblem { Label(p, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if let t = s.captured, !t.isEmpty {
                TextEditor(text: Binding { s.captured ?? "" } set: { s.captured = $0 }).font(.body).frame(minHeight: 180).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary)).accessibilityLabel("Captured text")
                HStack {
                    Text("Copied. Check names and numbers: text recognition can mix up similar letters.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Copy Again") { model.copyText(s.captured ?? "") }.buttonStyle(SoftButtonStyle())
                }
            }
        }
    }
}
