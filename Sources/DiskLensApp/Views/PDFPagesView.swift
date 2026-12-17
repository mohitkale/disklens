import AppKit
import DiskLensCore
import PDFKit
import SwiftUI

/// Pages as small pictures: drag to reorder, turn, or leave out.
struct PDFPagesEditor: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionHeader(title: "Pages", subtitle: "Drag to change the order. Click to pick pages to turn, remove or save on their own. With the keyboard: Tab to a page, Space picks it, ⌥← and ⌥→ move it.", symbol: "square.grid.2x2")
                Spacer()
                let picked = model.pickedPages
                Button { model.turnPages(-1) } label: { Image(systemName: "rotate.left") }.buttonStyle(IconButtonStyle()).help("Turn left").accessibilityLabel("Turn left").disabled(picked.isEmpty)
                Button { model.turnPages(1) } label: { Image(systemName: "rotate.right") }.buttonStyle(IconButtonStyle()).help("Turn right").accessibilityLabel("Turn right").disabled(picked.isEmpty)
                Button { model.pageEdits.removeAll { picked.contains($0.id) }; model.pickedPages = [] } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(IconButtonStyle()).help("Leave these pages out of the copy").accessibilityLabel("Leave out").disabled(picked.isEmpty || picked.count == model.pageEdits.count)
                Button("Start Over") { model.loadPages() }.buttonStyle(.textLink)
            }
            if let path = model.pdfFiles.first, let doc = PDFDocument(url: URL(fileURLWithPath: path)) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 12)], spacing: 12) {
                    ForEach(Array(model.pageEdits.enumerated()), id: \.element.id) { i, edit in
                        PageThumb(doc: doc, edit: edit, index: i, picked: model.pickedPages.contains(edit.id))
                            .onTapGesture { if model.pickedPages.remove(edit.id) == nil { model.pickedPages.insert(edit.id) } }
                            .focusable()
                            .onKeyPress(keys: [.space, .leftArrow, .rightArrow]) { press in
                                if press.key == .space { if model.pickedPages.remove(edit.id) == nil { model.pickedPages.insert(edit.id) }; return .handled }
                                guard press.modifiers.contains(.option) else { return .ignored }
                                let to = press.key == .leftArrow ? i - 1 : i + 1
                                if model.pageEdits.indices.contains(to) { model.pageEdits.swapAt(i, to) }
                                return .handled
                            }
                            .accessibilityAction { if model.pickedPages.remove(edit.id) == nil { model.pickedPages.insert(edit.id) } }
                            .draggable(edit.id.uuidString)
                            .dropDestination(for: String.self) { items, _ in
                                guard let id = items.first, let from = model.pageEdits.firstIndex(where: { $0.id.uuidString == id }), model.pageEdits[from].id != edit.id else { return false }
                                let moving = model.pageEdits.remove(at: from)
                                // Dropping on a later page puts it after that page; on an earlier one, before it.
                                let at = model.pageEdits.firstIndex { $0.id == edit.id } ?? model.pageEdits.count
                                model.pageEdits.insert(moving, at: from <= at ? at + 1 : at)
                                return true
                            }
                            .accessibilityAction(named: "Move earlier") { if i > 0 { model.pageEdits.swapAt(i, i - 1) } }
                            .accessibilityAction(named: "Move later") { if i + 1 < model.pageEdits.count { model.pageEdits.swapAt(i, i + 1) } }
                    }
                }
            }
        }
        .premiumCard()
    }
}

private struct PageThumb: View {
    let doc: PDFDocument
    let edit: PageEdit
    let index: Int
    let picked: Bool
    @State private var image: NSImage?

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                if let image { Image(nsImage: image).resizable().scaledToFit().rotationEffect(.degrees(Double(edit.turns) * 90)) } else { Rectangle().fill(.quaternary) }
            }
            .frame(width: 104, height: 130)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(picked ? Theme.brandStart : .secondary.opacity(0.3), lineWidth: picked ? 3 : 1))
            Text(index == edit.page ? "\(index + 1)" : "\(index + 1) (was \(edit.page + 1))").font(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle()).handCursor()
        .accessibilityElement().accessibilityLabel("Page \(edit.page + 1), now \(index + 1)").accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
        .task { if image == nil { image = doc.page(at: edit.page)?.thumbnail(of: NSSize(width: 220, height: 280), for: .mediaBox) } }
    }
}

/// One page with its form fields, text and signatures, where you can drag things into place.
struct PDFSignEditor: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let s = model.signing
        VStack(alignment: .leading, spacing: 12) {
            if let doc = s.doc, let page = doc.page(at: s.page) {
                HStack {
                    Button { s.page -= 1 } label: { Image(systemName: "chevron.left") }.buttonStyle(IconButtonStyle()).disabled(s.page == 0).accessibilityLabel("Previous page")
                    Text("Page \(s.page + 1) of \(doc.pageCount)").monospacedDigit()
                    Button { s.page += 1 } label: { Image(systemName: "chevron.right") }.buttonStyle(IconButtonStyle()).disabled(s.page + 1 >= doc.pageCount).accessibilityLabel("Next page")
                    Spacer()
                    let fields = page.annotations.filter { $0.type == "Widget" }.count
                    Text(fields > 0 ? "\(fields) field\(fields == 1 ? "" : "s") to fill in on this page" : "No form fields on this page. Add text instead.").font(.caption).foregroundStyle(.secondary)
                }
                SignPage(page: page).id(s.page)
            }
        }
        .premiumCard()
    }
}

private struct SignPage: View {
    @Environment(AppModel.self) private var model
    let page: PDFPage
    @State private var image: CGImage?
    @State private var moving: (id: UUID, by: CGSize)?

    var body: some View {
        let s = model.signing
        let b = page.bounds(for: .mediaBox), turned = page.rotation % 180 != 0
        let natural = turned ? CGSize(width: b.height, height: b.width) : b.size
        let scale = 620 / natural.width, size = CGSize(width: 620, height: natural.height * scale)
        ZStack(alignment: .topLeading) {
            if let image { Image(decorative: image, scale: 1).resizable().frame(width: size.width, height: size.height) } else { Rectangle().fill(.white) }
            ForEach(Array(page.annotations.filter { $0.type == "Widget" }.enumerated()), id: \.offset) { _, field in
                let r = field.bounds.applying(page.transform(for: .mediaBox))
                FieldEditor(field: field) { s.revision += 1 }
                    .frame(width: max(12, r.width * scale), height: max(12, r.height * scale))
                    .offset(x: r.minX * scale, y: size.height - r.maxY * scale)
            }
            ForEach(s.marks.filter { $0.page == s.page }) { m in
                let off = moving?.id == m.id ? moving!.by : .zero
                MarkPreview(mark: m, height: m.box.height * size.height)
                    .frame(width: m.box.width * size.width, height: m.box.height * size.height, alignment: .leading)
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.brandStart.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4])))
                    .overlay(alignment: .topTrailing) {
                        Button { s.marks.removeAll { $0.id == m.id } } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).offset(x: 8, y: -8).accessibilityLabel("Remove")
                    }
                    .contentShape(Rectangle())
                    .offset(x: m.box.minX * size.width + off.width, y: m.box.minY * size.height + off.height)
                    .gesture(DragGesture().onChanged { moving = (m.id, $0.translation) }.onEnded { v in
                        moving = nil
                        guard let i = s.marks.firstIndex(where: { $0.id == m.id }) else { return }
                        s.marks[i].box.origin.x = min(1 - m.box.width, max(0, m.box.minX + v.translation.width / size.width))
                        s.marks[i].box.origin.y = min(1 - m.box.height, max(0, m.box.minY + v.translation.height / size.height))
                    })
            }
        }
        .frame(width: size.width, height: size.height)
        .overlay(Rectangle().strokeBorder(.quaternary))
        .frame(maxWidth: .infinity)
        .task { image = PDFTools.render(page, dpi: 150) }
    }
}

private struct MarkPreview: View {
    let mark: PageMark
    let height: CGFloat

    var body: some View {
        switch mark.content {
        case let .text(t): Text(t).font(.system(size: height * 0.75)).foregroundStyle(.black).lineLimit(1).fixedSize()
        case let .signature(strokes): SignatureShape(strokes: strokes).stroke(Color(red: 0.05, green: 0.1, blue: 0.35), style: StrokeStyle(lineWidth: max(1, height * 0.028), lineCap: .round, lineJoin: .round))
        }
    }
}

struct SignatureShape: Shape {
    let strokes: [[CGPoint]]
    func path(in r: CGRect) -> Path {
        Path { p in
            for s in strokes {
                for (i, q) in s.enumerated() {
                    let point = CGPoint(x: r.minX + q.x * r.width, y: r.minY + q.y * r.height)
                    if i == 0 { p.move(to: point); p.addLine(to: point) } else { p.addLine(to: point) }
                }
            }
        }
    }
}

/// A form field you can type in, tick or choose from.
private struct FieldEditor: View {
    let field: PDFAnnotation
    let changed: () -> Void
    @State private var text = ""
    @State private var on = false

    var body: some View {
        Group {
            switch field.widgetFieldType {
            case .text:
                TextField("", text: $text).textFieldStyle(.plain).font(.system(size: 12)).foregroundStyle(.black).padding(.horizontal, 3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.brandStart.opacity(0.12))
                    .onChange(of: text) { field.widgetStringValue = text; changed() }
            case .button where field.widgetControlType == .checkBoxControl || field.widgetControlType == .radioButtonControl:
                Button { on.toggle(); field.buttonWidgetState = on ? .onState : .offState; changed() } label: {
                    Image(systemName: on ? "checkmark" : "square").frame(maxWidth: .infinity, maxHeight: .infinity).foregroundStyle(.black).background(Theme.brandStart.opacity(0.12))
                }.buttonStyle(.plain)
            case .choice:
                Picker("", selection: $text) { ForEach(field.choices ?? [], id: \.self) { Text($0).tag($0) } }.labelsHidden().onChange(of: text) { field.widgetStringValue = text; changed() }
            default: Color.clear
            }
        }
        .accessibilityLabel(field.fieldName ?? "Form field")
        .onAppear { text = field.widgetStringValue ?? ""; on = field.buttonWidgetState == .onState }
    }
}

/// Draw a signature with the mouse or trackpad. It's kept only until DiskLens quits.
struct SignaturePad: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let s = model.signing
        GeometryReader { geo in
            SignatureShape(strokes: s.strokes).stroke(Color(red: 0.05, green: 0.1, blue: 0.35), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                .background(Color.white)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { v in
                        let p = CGPoint(x: min(1, max(0, v.location.x / geo.size.width)), y: min(1, max(0, v.location.y / geo.size.height)))
                        if v.translation == .zero || s.strokes.isEmpty { s.strokes.append([p]) } else { s.strokes[s.strokes.count - 1].append(p) }
                    })
        }
        .frame(height: 124)
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
        .accessibilityLabel("Signature pad")
    }
}
