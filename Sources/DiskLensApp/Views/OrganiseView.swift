import AppKit
import DiskLensCore
import SwiftUI

/// Find, rename and sort files. Everything is previewed first and can be undone from History.
struct OrganiseView: View {
    @Environment(AppModel.self) private var model
    @State private var dropping = false

    var body: some View {
        @Bindable var o = model.organise
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 16) {
                    IconTile(symbol: "folder.badge.gearshape", color: Theme.brandStart, size: 48)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Find & Organise").font(.system(size: 22, weight: .bold, design: .rounded)).accessibilityAddTraits(.isHeader)
                        Text("Find files by what you remember, give them clear names and sort them into folders. You see every change first, nothing is overwritten, and History can undo it.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .premiumCard()
                Picker("Tool", selection: $o.tab) { ForEach(OrganiseTab.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 760)
                if let done = o.done { doneBanner(done.message, done.entry) }
                switch o.tab {
                case .find: FindCard()
                case .rename: RenameCard()
                case .smart: SmartCard()
                case .tidy: TidyCard()
                case .sources: SourcesCard()
                case .screenshots: ScreenshotsCard()
                }
            }
            .padding(28)
            .frame(maxWidth: 1180)
            .frame(maxWidth: .infinity)
        }
        .background(PageBackground())
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.brandStart, lineWidth: dropping ? 3 : 0).padding(8))
        .dropDestination(for: URL.self) { urls, _ in
            let paths = urls.map(\.path)
            if o.tab == .smart { Task { await model.addSmart(paths) } } else { o.tab = .rename; model.addRename(paths) }
            return true
        } isTargeted: { dropping = $0 }
        .navigationTitle("Find & Organise")
    }

    private func doneBanner(_ message: String, _ entry: LogEntry?) -> some View {
        HStack {
            Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(Theme.safe).font(.callout.weight(.medium))
            Spacer()
            if let entry { Button("Undo…") { model.startUndo(entry); model.organise.done = nil }.buttonStyle(SoftButtonStyle()) }
            Button { model.organise.done = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("Dismiss")
        }
        .premiumCard(padding: 14)
    }
}

private func shortFolder(_ path: String) -> String { (path as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~") }

private struct FileRow<Trailing: View>: View {
    let item: FindingItem
    var note: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.path)).resizable().frame(width: 26, height: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(note ?? shortFolder(item.path)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .help(item.path)
            Spacer()
            if let d = item.lastUsed { Text(d.formatted(.dateTime.day().month(.abbreviated).year())).font(.caption).foregroundStyle(.secondary) }
            Text(ByteFormat.string(item.bytes)).font(.callout).monospacedDigit().frame(width: 70, alignment: .trailing)
            trailing
        }
        .padding(.vertical, 5)
    }
}

// MARK: - Find

private struct FindCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var o = model.organise
        Card {
            SectionHeader(title: "Find by what you remember", subtitle: "Kind, date, size, where it came from, or a word in it. For example: “big videos from last month” or “pdfs from example.com about budget”.", symbol: "magnifyingglass")
            HStack {
                TextField("What do you remember?", text: $o.search).textFieldStyle(.roundedBorder).controlSize(.large).onSubmit { Task { await model.runSearch() } }
                Button("Find") { Task { await model.runSearch() } }.buttonStyle(GradientButtonStyle()).disabled(o.search.isEmpty || o.isSearching)
            }
            if let q = o.query {
                if q.isEmpty { Text("Add something to look for, such as a kind of file, a date or a word.").font(.callout).foregroundStyle(.secondary) } else {
                    Text("Looking for files: \(q.understood.joined(separator: " · "))").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if o.isSearching { ScanProgress(message: "Looking through your home folder") } else if let r = o.found {
                Divider()
                Text(r.files.isEmpty ? "Nothing matched. Try fewer details, or a different word." : r.hitLimit ? "The \(r.files.count) newest matches" : "\(r.files.count) match\(r.files.count == 1 ? "" : "es")").font(.headline)
                LazyVStack(spacing: 0) { ForEach(r.files) { f in FileRow(item: f) { PathActions(path: f.path) } } }
                if o.query?.words.isEmpty == false {
                    Text(r.searchedText ? "Names, dates, sizes and sources were checked directly. Text inside files comes from Spotlight, which may not have read all of them."
                                        : "Couldn't search the text inside files, because Spotlight didn't answer. Only names were checked.").font(.caption).foregroundStyle(.secondary)
                }
                Text("Code libraries, hidden folders and the Library folder aren't searched.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Rename

private struct RenameCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var o = model.organise
        Card {
            HStack(alignment: .top) {
                SectionHeader(title: "Rename many files at once", subtitle: "Drop files here or choose them. The file type at the end of the name always stays.", symbol: "character.cursor.ibeam")
                Spacer()
                if !o.files.isEmpty { Button("Clear") { o.files = []; o.plan = [] }.buttonStyle(.textLink) }
                Button { model.addRename(model.chooseFiles("Choose files to rename.")) } label: { Label("Choose Files…", systemImage: "plus") }.buttonStyle(SoftButtonStyle())
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text("Find")
                    TextField("text in the name", text: $o.rule.find)
                    Text("Replace with")
                    TextField("leave empty to remove", text: $o.rule.replace)
                }
                GridRow {
                    Text("Add before")
                    TextField("", text: $o.rule.prefix).accessibilityLabel("Add before the name")
                    Text("Add after")
                    TextField("", text: $o.rule.suffix).accessibilityLabel("Add after the name")
                }
                GridRow {
                    Text("Number")
                    Picker("Number", selection: $o.rule.numbering) {
                        Text("No").tag(RenameRule.Numbering.off)
                        Text("Before the name").tag(RenameRule.Numbering.before)
                        Text("After the name").tag(RenameRule.Numbering.after)
                        Text("New name and number").tag(RenameRule.Numbering.only)
                    }.labelsHidden()
                    if o.rule.numbering == .only {
                        Text("New name")
                        TextField("Holiday", text: $o.rule.baseName)
                    } else {
                        Text("Letters")
                        Picker("Letters", selection: $o.rule.letters) {
                            Text("Keep").tag(RenameRule.Letters.keep)
                            Text("lowercase").tag(RenameRule.Letters.lower)
                            Text("UPPERCASE").tag(RenameRule.Letters.upper)
                        }.labelsHidden()
                    }
                }
                GridRow {
                    Text("Date")
                    Picker("Date", selection: $o.rule.date) {
                        Text("No").tag(RenameRule.DateStyle.off)
                        Text("Before the name").tag(RenameRule.DateStyle.before)
                        Text("After the name").tag(RenameRule.DateStyle.after)
                    }.labelsHidden().help("When a photo was taken, or when the file was made")
                    if o.rule.numbering != .off {
                        Text("Start at")
                        Stepper("\(o.rule.start)", value: $o.rule.start, in: 0...99_999)
                    }
                }
            }
            .textFieldStyle(.roundedBorder)
            .onChange(of: o.rule) { model.previewRename() }
            if !o.plan.isEmpty {
                Divider()
                PlanList(plan: o.plan) { m in m.newName }
                PlanFooter(plan: o.plan, verb: "Rename") { Task { await model.applyRename() } }
            }
        }
    }
}

/// Old name, new name, and anything in the way.
private struct PlanList: View {
    let plan: [PlannedMove]
    let label: (PlannedMove) -> String

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(plan.prefix(200)) { m in
                HStack(spacing: 10) {
                    Text(m.oldName).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(.secondary)
                    Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary).accessibilityLabel("becomes")
                    if let p = m.problem { Label(p.text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.review).frame(maxWidth: .infinity, alignment: .leading) } else {
                        Text(m.isChange ? label(m) : "No change").lineLimit(1).truncationMode(.middle).fontWeight(m.isChange ? .medium : .regular)
                            .foregroundStyle(m.isChange ? .primary : .secondary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .font(.callout).padding(.vertical, 4).help(m.from)
                .accessibilityElement(children: .combine)
            }
            if plan.count > 200 { Text("and \(plan.count - 200) more").font(.caption).foregroundStyle(.secondary).padding(.top, 4) }
        }
    }
}

private struct PlanFooter: View {
    let plan: [PlannedMove]
    let verb: String
    let action: () -> Void

    var body: some View {
        let ready = plan.filter(\.isReady).count, stuck = plan.filter { $0.problem != nil }.count
        HStack {
            Text(stuck == 0 ? "Nothing is overwritten. You can undo this from History." : "\(stuck) file\(stuck == 1 ? "" : "s") will be left as \(stuck == 1 ? "it is" : "they are").").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("\(verb) \(ready) File\(ready == 1 ? "" : "s")…", action: action).buttonStyle(GradientButtonStyle()).disabled(ready == 0)
        }
    }
}

// MARK: - Smart names

private struct SmartCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var o = model.organise
        Card {
            HStack(alignment: .top) {
                SectionHeader(title: "Names from what's inside", subtitle: "Reads the text in PDFs, scans and screenshots on this Mac, then suggests a name from the type, sender and date. It uses fixed rules, not AI, and skips a file when it isn't sure.", symbol: "text.viewfinder")
                Spacer()
                Button { let p = model.chooseFiles("Choose PDFs, scans or screenshots."); Task { await model.addSmart(p) } } label: { Label("Choose Files…", systemImage: "plus") }
                    .buttonStyle(SoftButtonStyle()).disabled(o.smartProgress != nil)
            }
            if let p = o.smartProgress { ScanProgress(message: "Reading \(min(p.done + 1, p.total)) of \(p.total)") }
            if !o.suggestions.isEmpty {
                let plan = model.smartPlan
                Toggle("Include the amount in the name", isOn: $o.includeAmount).font(.callout)
                ForEach(o.suggestions) { s in
                    Divider()
                    HStack(alignment: .top, spacing: 12) {
                        Toggle("Rename", isOn: Binding { o.accepted.contains(s.path) } set: { on in if on { o.accepted.insert(s.path) } else { o.accepted.remove(s.path) } })
                            .labelsHidden().disabled(s.skip != nil).accessibilityLabel("Rename \((s.path as NSString).lastPathComponent)")
                        VStack(alignment: .leading, spacing: 4) {
                            Text((s.path as NSString).lastPathComponent).font(.callout.weight(.medium)).help(s.path)
                            Text(s.sentence).font(.callout).foregroundStyle(.secondary)
                            if s.skip == nil {
                                HStack {
                                    TextField("New name", text: Binding { o.edited[s.path] ?? s.stem(withAmount: o.includeAmount) ?? "" } set: { o.edited[s.path] = $0 })
                                        .textFieldStyle(.roundedBorder).frame(maxWidth: 420)
                                    Text("." + (s.path as NSString).pathExtension).foregroundStyle(.secondary)
                                }
                                if let problem = plan.first(where: { $0.from == s.path })?.problem { Label(problem.text, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Theme.review) }
                            }
                            if !s.clues.isEmpty { Text("Based on: " + s.clues.map { "\($0.what.lowercased()) “\($0.words)”" }.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                        }
                        Spacer(minLength: 0)
                        PathActions(path: s.path)
                    }
                }
                Divider()
                PlanFooter(plan: plan, verb: "Rename") { Task { await model.applySmart() } }
            }
        }
    }
}

// MARK: - Tidy

private struct TidyCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var o = model.organise
        let home = NSHomeDirectory()
        Card {
            SectionHeader(title: "Sort loose files into folders", subtitle: "Folders, apps and unfinished downloads stay where they are.", symbol: "tray.2")
            HStack(spacing: 12) {
                Picker("Folder", selection: $o.folder) {
                    Text("Downloads").tag(home + "/Downloads")
                    Text("Desktop").tag(home + "/Desktop")
                    if ![home + "/Downloads", home + "/Desktop"].contains(o.folder) { Text((o.folder as NSString).lastPathComponent).tag(o.folder) }
                }.fixedSize()
                Button("Other…") { model.chooseTidyFolder() }.buttonStyle(.textLink)
                Picker("Sort by", selection: $o.by) {
                    Text("Kind").tag(Organiser.By.kind)
                    Text("Where it came from").tag(Organiser.By.source)
                }.fixedSize()
                Spacer()
                Button("Preview") { Task { await model.previewTidy() } }.buttonStyle(SoftButtonStyle()).disabled(o.isLooking)
            }
            .onChange(of: o.folder) { o.tidyPlan = nil }
            .onChange(of: o.by) { o.tidyPlan = nil }
            if o.isLooking { ScanProgress(message: "Looking at the files") }
            if let plan = o.tidyPlan {
                if plan.isEmpty { Text("There's nothing to sort here. Loose files DiskLens can't place are left alone.").font(.callout).foregroundStyle(.secondary) } else {
                    Divider()
                    PlanList(plan: plan) { (($0.to as NSString).deletingLastPathComponent as NSString).lastPathComponent + " / " + $0.newName }
                    PlanFooter(plan: plan, verb: "Move") { Task { await model.applyTidy() } }
                }
            }
        }
    }
}

// MARK: - Sources

private struct SourcesCard: View {
    @Environment(AppModel.self) private var model
    @State private var open: Set<String> = []

    var body: some View {
        let o = model.organise
        Card {
            HStack(alignment: .top) {
                SectionHeader(title: "Where your files came from", subtitle: "Files in Downloads and on the Desktop, grouped by the website or app that saved them. Read from notes macOS keeps with each file.", symbol: "arrow.down.circle")
                Spacer()
                Button(o.sources == nil ? "Look" : "Look Again") { Task { await model.loadSources() } }.buttonStyle(SoftButtonStyle()).disabled(o.isLooking)
            }
            if o.isLooking { ScanProgress(message: "Reading where files came from") }
            if let groups = o.sources {
                if groups.isEmpty { Text("There are no loose files in Downloads or on the Desktop.").foregroundStyle(.secondary) }
                ForEach(groups) { g in
                    Divider()
                    DisclosureGroup(isExpanded: Binding { open.contains(g.id) } set: { on in if on { open.insert(g.id) } else { open.remove(g.id) } }) {
                        LazyVStack(spacing: 0) { ForEach(g.files) { f in FileRow(item: f, note: f.note) { PathActions(path: f.path) } } }.padding(.leading, 6)
                    } label: {
                        HStack {
                            Text(g.name).font(.headline).foregroundStyle(g.isKnown ? .primary : .secondary)
                            Text("\(g.files.count) file\(g.files.count == 1 ? "" : "s")").font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            Text(ByteFormat.string(g.bytes)).monospacedDigit().font(.callout.weight(.semibold))
                        }
                    }
                }
            }
        }
        .task { if o.sources == nil { await model.loadSources() } }
    }
}

// MARK: - Screenshots

private struct ScreenshotsCard: View {
    @Environment(AppModel.self) private var model
    @State private var selected: Set<String> = []

    var body: some View {
        let o = model.organise
        Card {
            HStack(alignment: .top) {
                SectionHeader(title: "Every screenshot in one place", subtitle: o.screenshots.map { Organiser.screenshotSentence($0) } ?? "From Desktop, Documents, Downloads and Pictures.", symbol: "camera.viewfinder")
                Spacer()
                Button("Look Again") { Task { await model.loadScreenshots() } }.buttonStyle(SoftButtonStyle()).disabled(o.isLooking)
            }
            if o.isLooking { ScanProgress(message: "Looking for screenshots") }
            if let shots = o.screenshots, !shots.isEmpty {
                let old = shots.filter { Organiser.isOld($0) }, chosen = shots.filter { selected.contains($0.path) }
                HStack(spacing: 14) {
                    if !old.isEmpty { Button("Select the \(old.count) old ones") { selected = Set(old.map(\.path)) }.buttonStyle(.textLink) }
                    if !selected.isEmpty { Button("Clear selection") { selected = [] }.buttonStyle(.textLink) }
                    Spacer()
                    Button("Review \(chosen.count) for the Trash…") {
                        model.reviewFiles(chosen, title: "Screenshots you picked (\(chosen.count))", detail: "Chosen by you in Find & Organise.", id: "screenshots-picked")
                    }
                    .buttonStyle(GradientButtonStyle()).disabled(chosen.isEmpty)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 14)], spacing: 14) {
                    ForEach(shots.prefix(600)) { s in ShotCell(item: s, on: selected.contains(s.path)) { if !selected.insert(s.path).inserted { selected.remove(s.path) } } }
                }
                if shots.count > 600 { Text("Showing the 600 newest.").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .task { if o.screenshots == nil { await model.loadScreenshots() } }
        .onChange(of: o.screenshots) { selected.formIntersection(Set((o.screenshots ?? []).map(\.path))) }
    }
}

private struct ShotCell: View {
    let item: FindingItem
    let on: Bool
    let toggle: () -> Void
    @State private var image: CGImage?

    var body: some View {
        Button(action: toggle) {
            VStack(alignment: .leading, spacing: 5) {
                ZStack(alignment: .topTrailing) {
                    Rectangle().fill(.quaternary.opacity(0.5)).frame(height: 108)
                        .overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } else { Image(systemName: "photo").foregroundStyle(.tertiary) } }
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(on ? Theme.brandStart : .white).shadow(radius: 2).padding(6)
                }
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(on ? Theme.brandStart : .clear, lineWidth: 2))
                Text(item.name).font(.caption).lineLimit(1).truncationMode(.middle)
                Text("\(item.lastUsed?.formatted(.dateTime.day().month(.abbreviated).year()) ?? "No date") · \(ByteFormat.string(item.bytes))").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain).handCursor().help(item.path)
        .accessibilityLabel(item.name).accessibilityAddTraits(on ? [.isSelected] : [])
        .task(id: item.path) { let p = item.path; image = await Task.detached { MediaLibrary.thumbnail(p, maxPixels: 360) }.value }
    }
}
