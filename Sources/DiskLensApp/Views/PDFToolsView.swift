import AppKit
import DiskLensCore
import SwiftUI

/// Compress, merge, split, make searchable and redact PDFs. Nothing is uploaded; new files are saved next to the originals.
struct PDFToolsView: View {
    @Environment(AppModel.self) private var model
    @State private var dropping = false

    private static let targets: [Int64] = [1_000_000, 2_000_000, 5_000_000, 10_000_000, 20_000_000]

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("PDF Tools").font(.system(size: 26, weight: .bold, design: .rounded)).accessibilityAddTraits(.isHeader)
                    Text("Everything happens on this Mac: your PDFs are never uploaded. New files are saved next to the originals.")
                        .foregroundStyle(.secondary)
                }
                FlowLayout(spacing: 8) {
                    ForEach(PDFTool.allCases) { tool in
                        Button { choose(tool) } label: { Label(tool.title, systemImage: tool.symbol) }
                            .buttonStyle(model.pdfTool == tool ? AnyButtonStyle(GradientButtonStyle()) : AnyButtonStyle(SoftButtonStyle(tint: .secondary)))
                            .accessibilityAddTraits(model.pdfTool == tool ? .isSelected : [])
                    }
                }
                HStack(alignment: .top, spacing: 18) {
                    files
                    options.frame(width: 420)
                }
                if !model.pdfFiles.isEmpty, model.pdfTool == .pages { PDFPagesEditor() }
                if model.pdfTool == .sign, model.signing.doc != nil { PDFSignEditor() }
            }
            .padding(28)
            .frame(maxWidth: 1180)
            .frame(maxWidth: .infinity)
        }
        .background(PageBackground())
        .navigationTitle("PDF Tools")
    }

    private func choose(_ tool: PDFTool) {
        model.pdfTool = tool
        model.pdfResults = [:]
        if tool != .pictures { model.pdfFiles.removeAll { !$0.lowercased().hasSuffix(".pdf") } }
        if tool.isSingle, model.pdfFiles.count > 1 { model.pdfFiles = Array(model.pdfFiles.prefix(1)) }
        if tool == .redact, let f = model.pdfFiles.first { model.redactSuggestions = PDFTools.suggestedTerms(f) }
        model.prepareSinglePDF()
    }

    private var files: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: model.pdfTool == .merge ? "PDFs, in order" : model.pdfTool.isSingle ? "PDF" : model.pdfTool == .pictures ? "Pictures or PDFs" : "PDFs",
                          subtitle: model.pdfFiles.isEmpty ? model.pdfTool == .pictures ? "Pictures become one PDF. Each PDF becomes a folder of pictures." : "Drop PDFs here or choose them." : model.pdfTool == .merge ? "Drag, or use the arrows, to change the order." : nil,
                          symbol: "doc.richtext")
            if model.pdfFiles.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "arrow.down.doc").font(.system(size: 34)).foregroundStyle(.secondary)
                    Text("Drop PDFs").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 180)
                .background(RoundedRectangle(cornerRadius: 12).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6])).foregroundStyle(.tertiary))
            }
            ForEach(Array(model.pdfFiles.enumerated()), id: \.element) { index, path in
                PDFFileRow(path: path, index: index)
            }
            HStack {
                Button { model.choosePDFs() } label: { Label(model.pdfTool.isSingle ? "Choose PDF…" : model.pdfTool == .pictures ? "Add Files…" : "Add PDFs…", systemImage: "plus") }
                    .buttonStyle(SoftButtonStyle())
                if !model.pdfFiles.isEmpty {
                    Button("Clear") { model.pdfFiles = []; model.pdfResults = [:]; model.redactSuggestions = []; model.pageEdits = []; model.signing.doc = nil; model.signing.path = nil }
                        .buttonStyle(SoftButtonStyle(tint: .secondary))
                }
            }
        }
        .frame(maxWidth: .infinity)
        .premiumCard()
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.brandStart, lineWidth: dropping ? 2 : 0))
        .dropDestination(for: URL.self) { urls, _ in
            if model.pdfTool.isSingle { model.pdfFiles = [] }
            model.addPDFs(model.pdfTool.isSingle ? Array(urls.map(\.path).prefix(1)) : urls.map(\.path))
            return true
        } isTargeted: { dropping = $0 }
    }

    @ViewBuilder private var options: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: model.pdfTool.title, symbol: model.pdfTool.symbol)
            switch model.pdfTool {
            case .pages:
                note("Saves a copy with the pages in the order below. Pages you leave out stay in the original.")
                HStack {
                    Button("Save Only the Picked Pages") { model.savePages(onlyPicked: true) }.buttonStyle(SoftButtonStyle()).disabled(model.pickedPages.isEmpty)
                    Spacer()
                    Button("Save a Copy") { model.savePages(onlyPicked: false) }.buttonStyle(GradientButtonStyle()).disabled(model.pageEdits.isEmpty)
                }
            case .sign:
                signOptions
            case .pictures:
                Toggle("Fit each picture on a sheet of paper", isOn: $model.picturesFitPaper)
                Picker("Pages saved as", selection: $model.picturesAsPNG) { Text("JPEG (smaller)").tag(false); Text("PNG (exact)").tag(true) }
                note("Location and camera details of your pictures are left out of the PDF.")
            case .stamp:
                Picker("Page numbers", selection: $model.stampNumbers) {
                    Text("None").tag(PDFTools.NumberPlace?.none)
                    Text("Bottom left").tag(PDFTools.NumberPlace?.some(.left))
                    Text("Bottom centre").tag(PDFTools.NumberPlace?.some(.centre))
                    Text("Bottom right").tag(PDFTools.NumberPlace?.some(.right))
                }
                if model.stampNumbers != nil {
                    Stepper("Start at \(model.stampStart)", value: $model.stampStart, in: 0...9_999)
                    Toggle("Show the total, like 1 / 12", isOn: $model.stampTotal)
                }
                TextField("Watermark, e.g. DRAFT (optional)", text: $model.stampWatermark).textFieldStyle(.roundedBorder)
                note("Drawn into the page, so it can't be clicked away. Text, links and the table of contents keep working.")
            case .password:
                Picker("What to do", selection: $model.passwordRemoves) { Text("Add a password").tag(false); Text("Remove one you know").tag(true) }.pickerStyle(.segmented).labelsHidden()
                SecureField("Password", text: $model.pdfPassword).textFieldStyle(.roundedBorder)
                if !model.passwordRemoves {
                    SecureField("Same password again", text: $model.pdfPasswordAgain).textFieldStyle(.roundedBorder)
                    if !model.pdfPasswordAgain.isEmpty, model.pdfPassword != model.pdfPasswordAgain { Text("The two passwords are different.").font(.caption).foregroundStyle(Theme.review) }
                }
                note(model.passwordRemoves ? "Saves a copy that opens without it. The original keeps its password." : "Saves an encrypted copy. The original stays without a password, so delete it if it shouldn't be read. DiskLens doesn't keep the password and can't recover it.")
            case .compress:
                Picker("How small", selection: $model.pdfLevel) {
                    ForEach(PDFTools.Level.allCases) { Text($0.label).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().handCursor()
                Text(model.pdfLevel.detail).font(.caption).foregroundStyle(.secondary)
                Picker("Size limit", selection: $model.pdfTarget) {
                    Text("No limit").tag(Int64?.none)
                    ForEach(Self.targets, id: \.self) { Text("Under \(ByteFormat.string($0))").tag(Int64?.some($0)) }
                }.handCursor().help("Tries each level, from best quality down, until the PDF fits")
                note("Text, links and pages are kept. Scanned PDFs are re-encoded and their text recognised, so they stay searchable. Mostly-text PDFs are already compact: DiskLens says so instead of making them worse.")
            case .merge:
                note("Combines the PDFs in this order into “Merged.pdf”, next to the first one.")
            case .split:
                TextField("Pages, e.g. 1-3, 5, 8-10 (empty: one file per page)", text: $model.pdfSplitRanges)
                    .textFieldStyle(.roundedBorder)
                note("Each range becomes its own PDF, saved next to the original.")
            case .searchable:
                note("Recognises the text in scanned pages so you can search, select and copy it. Pages that already have text stay exactly as they are.")
            case .redact:
                Text("Words or numbers to remove, one per line or separated by commas").font(.callout)
                TextEditor(text: $model.redactTerms)
                    .font(.callout).frame(height: 90)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                if !model.redactSuggestions.isEmpty {
                    Text("Found in this PDF:").font(.caption).foregroundStyle(.secondary)
                    FlowLayout(spacing: 6) {
                        ForEach(model.redactSuggestions, id: \.self) { term in
                            Button { addTerm(term) } label: { Label(term, systemImage: "plus").font(.caption) }
                                .buttonStyle(SoftButtonStyle(tint: .secondary)).help("Add to the words to remove")
                        }
                    }
                }
                note("Each page with a match becomes an image of the page with black boxes painted in, so the text underneath is really gone, not just covered. The rest of the page stays searchable. Author and title are cleared, and the result is searched again to check.")
            }
            if model.pdfTool != .pages, model.pdfTool != .sign { Divider() }
            if let p = model.pdfProgress {
                ProgressView(value: Double(p.done), total: Double(max(p.total, 1)))
                Text("Working on \(min(p.done + 1, p.total)) of \(p.total)…").font(.caption).foregroundStyle(.secondary)
            }
            if model.pdfTool != .pages, model.pdfTool != .sign {
            HStack {
                Spacer()
                Button { Task { await model.runPDFTool() } } label: { Label(actionTitle, systemImage: model.pdfTool.symbol) }
                    .buttonStyle(GradientButtonStyle(large: true))
                    .disabled(model.pdfFiles.isEmpty || model.pdfProgress != nil || DemoData.isEnabled
                              || (model.pdfTool == .merge && model.pdfFiles.count < 2)
                              || (model.pdfTool == .password && (model.pdfPassword.isEmpty || !model.passwordRemoves && model.pdfPassword != model.pdfPasswordAgain))
                              || (model.pdfTool == .stamp && model.stampNumbers == nil && model.stampWatermark.trimmingCharacters(in: .whitespaces).isEmpty)
                              || (model.pdfTool == .redact && model.redactTermList.isEmpty))
                    .help("Saves new files next to the originals. The originals aren't changed.")
            }
            }
        }
        .premiumCard()
    }

    @ViewBuilder private var signOptions: some View {
        let s = model.signing
        @Bindable var b = model.signing
        Text("Draw your signature").font(.callout)
        SignaturePad()
        HStack {
            Button("Clear") { s.strokes = [] }.buttonStyle(.textLink).disabled(s.strokes.isEmpty)
            Spacer()
            Button { place(.signature(s.strokes), width: 0.34, height: 0.34 / 3) } label: { Label("Put on Page", systemImage: "signature") }.buttonStyle(SoftButtonStyle()).disabled(s.strokes.isEmpty || s.doc == nil)
        }
        HStack {
            TextField("Text, such as a date or your name", text: $b.text).textFieldStyle(.roundedBorder)
            Button("Put on Page") { place(.text(s.text), width: min(0.9, 0.013 * Double(s.text.count) + 0.04), height: 0.024) }.buttonStyle(SoftButtonStyle()).disabled(s.text.isEmpty || s.doc == nil)
        }
        note("Drag what you add into place, and type straight into form fields. Your signature is kept only until DiskLens quits. This is a drawn signature, not a certified digital one.")
        if let r = s.result {
            HStack {
                Label(r.message, systemImage: r.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").font(.callout).foregroundStyle(r.ok ? Theme.safe : Theme.review)
                if let p = r.path { Button("Show") { model.revealInParent(p) }.buttonStyle(.textLink) }
            }
        }
        HStack {
            Spacer()
            Button("Save a Copy") { model.saveSigned() }.buttonStyle(GradientButtonStyle(large: true)).disabled(s.doc == nil || s.marks.isEmpty && s.revision == 0)
        }
    }

    private func place(_ content: PageMark.Content, width: Double, height: Double) {
        let s = model.signing
        guard let page = s.doc?.page(at: s.page) else { return }
        let b = page.bounds(for: .mediaBox), w = page.rotation % 180 == 0 ? b.width : b.height, h = page.rotation % 180 == 0 ? b.height : b.width
        var tall = height
        // A signature keeps the shape it was drawn in.
        if case .signature = content { tall = height * w / h }
        s.marks.append(PageMark(page: s.page, box: CGRect(x: 0.33, y: 0.6, width: width, height: tall), content: content))
    }

    private var actionTitle: String {
        switch model.pdfTool {
        case .pages, .sign: "Save a Copy"
        case .pictures: "Convert"
        case .stamp: "Save a Copy"
        case .password: model.passwordRemoves ? "Remove Password" : "Add Password"
        case .compress: "Compress \(model.pdfFiles.count)"
        case .merge: "Merge \(model.pdfFiles.count)"
        case .split: "Split"
        case .searchable: "Make Searchable"
        case .redact: "Redact"
        }
    }

    private func note(_ s: String) -> some View {
        Text(s).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func addTerm(_ term: String) {
        let existing = model.redactTermList
        guard !existing.contains(where: { $0.caseInsensitiveCompare(term) == .orderedSame }) else { return }
        model.redactTerms = (existing + [term]).joined(separator: "\n")
    }
}

private struct PDFFileRow: View {
    @Environment(AppModel.self) private var model
    let path: String
    let index: Int
    @State private var targeted = false

    var body: some View {
        let result = model.pdfResults[path]
        let info = PDFTools.info(path)
        HStack(spacing: 10) {
            if model.pdfTool == .merge { Text("\(index + 1)").font(.caption.weight(.bold)).foregroundStyle(.secondary).frame(width: 16) }
            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text((path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                if let result {
                    Text(result.message + (result.method.isEmpty ? "" : " · \(result.method)"))
                        .font(.caption).foregroundStyle(result.ok ? Theme.safe : .secondary).lineLimit(2)
                } else if let info {
                    Text("\(info.pages) page\(info.pages == 1 ? "" : "s") · \(ByteFormat.string(info.bytes))" + (info.textCharacters < 40 * info.pages ? " · scanned or pictures" : ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let out = result?.outputs, !out.isEmpty {
                Button("Show") { NSWorkspace.shared.activateFileViewerSelecting(out.map { URL(fileURLWithPath: $0) }) }
                    .buttonStyle(.textLink).font(.caption).help("Show the new file\(out.count == 1 ? "" : "s") in Finder")
            }
            if model.pdfTool == .merge, let i = model.pdfFiles.firstIndex(of: path) {
                Button { model.pdfFiles.swapAt(i, i - 1) } label: { Image(systemName: "chevron.up").accessibilityLabel("Move \((path as NSString).lastPathComponent) up") }
                    .buttonStyle(IconButtonStyle()).help("Earlier in the merged PDF").disabled(i == 0)
                Button { model.pdfFiles.swapAt(i, i + 1) } label: { Image(systemName: "chevron.down").accessibilityLabel("Move \((path as NSString).lastPathComponent) down") }
                    .buttonStyle(IconButtonStyle()).help("Later in the merged PDF").disabled(i + 1 == model.pdfFiles.count)
            }
            Button { model.pdfFiles.removeAll { $0 == path }; model.pdfResults[path] = nil } label: { Image(systemName: "xmark").accessibilityLabel("Remove \((path as NSString).lastPathComponent) from the list") }
                .buttonStyle(IconButtonStyle()).help("Remove from the list")
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 8).fill(targeted ? Theme.brandStart.opacity(0.1) : .clear))
        .help(path)
        .draggable(path)
        .dropDestination(for: String.self) { items, _ in
            guard let moving = items.first, moving != path, let from = model.pdfFiles.firstIndex(of: moving) else { return false }
            model.pdfFiles.remove(at: from)
            model.pdfFiles.insert(moving, at: model.pdfFiles.firstIndex(of: path) ?? model.pdfFiles.count)
            return true
        } isTargeted: { targeted = $0 }
    }
}
