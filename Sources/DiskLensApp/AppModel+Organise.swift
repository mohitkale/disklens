import AppKit
import DiskLensCore
import Foundation
import Observation

enum OrganiseTab: String, CaseIterable, Identifiable {
    case find, rename, smart, tidy, sources, screenshots
    var id: Self { self }
    var title: String {
        switch self {
        case .find: "Find"
        case .rename: "Rename"
        case .smart: "Smart Names"
        case .tidy: "Tidy Folders"
        case .sources: "Downloaded From"
        case .screenshots: "Screenshots"
        }
    }
}

@MainActor
@Observable
final class OrganiseModel {
    var tab: OrganiseTab = .find
    // Find
    var search = ""
    var query: FileQuery?
    var found: FileQuery.Found?
    var isSearching = false
    // Rename
    var files: [String] = []
    var rule = RenameRule()
    var plan: [PlannedMove] = []
    // Smart names
    var smartFiles: [String] = []
    var suggestions: [NameSuggestion] = []
    var smartProgress: (done: Int, total: Int)?
    var accepted: Set<String> = []
    var edited: [String: String] = [:]
    var includeAmount = false
    // Tidy
    var folder = NSHomeDirectory() + "/Downloads"
    var by: Organiser.By = .kind
    var tidyPlan: [PlannedMove]?
    // Sources and screenshots
    var sources: [Organiser.SourceGroup]?
    var screenshots: [FindingItem]?
    var isLooking = false
    /// What just happened, shown with an Undo button.
    var done: (message: String, entry: LogEntry?)?
}

extension AppModel {
    func runSearch() async {
        let o = organise
        guard !o.isSearching else { return }
        let q = FileQuery.parse(o.search)
        o.query = q
        if DemoData.isEnabled { o.found = DemoData.found; return }
        guard !q.isEmpty else { o.found = nil; return }
        o.isSearching = true
        o.found = await q.run()
        o.isSearching = false
    }

    func chooseFiles(_ message: String, types: [String] = []) -> [String] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = message
        return panel.runModal() == .OK ? panel.urls.map(\.path) : []
    }

    // MARK: Rename

    func addRename(_ paths: [String]) {
        organise.done = nil
        for p in paths where !organise.files.contains(p) && !DiskMeasure.isDirectory(p) { organise.files.append(p) }
        previewRename()
    }

    func previewRename() {
        if DemoData.isEnabled { organise.plan = DemoData.renamePlan(organise.rule); return }
        organise.plan = Renamer.plan(organise.files, rule: organise.rule)
    }

    func applyRename() async {
        let n = await carryOut(organise.plan, verb: "Renamed")
        guard n > 0 else { return }
        organise.files = []
        organise.plan = []
        organise.rule = RenameRule()
    }

    /// Asks, moves, and logs it so it can be undone. Returns how many moved.
    private func carryOut(_ plan: [PlannedMove], verb: String) async -> Int {
        let ready = plan.filter(\.isReady)
        guard !ready.isEmpty, !DemoData.isEnabled else { return 0 }
        let alert = NSAlert()
        let files = "\(ready.count) file\(ready.count == 1 ? "" : "s")"
        alert.messageText = verb == "Renamed" ? "Rename \(files)?" : "Move \(files) into folders?"
        alert.informativeText = "Nothing is overwritten or deleted. You can undo this from History."
        alert.addButton(withTitle: verb == "Renamed" ? "Rename" : "Move")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return 0 }
        let r = await Task.detached { FileMover.apply(ready) }.value
        var entry: LogEntry?
        if !r.moves.isEmpty {
            let e = LogEntry(title: "\(verb) \(r.moves.count) file\(r.moves.count == 1 ? "" : "s")", bytes: 0, outcome: .freed,
                             detail: (r.moves.first.map { "\($0.name) → \((($0.to ?? "") as NSString).lastPathComponent)" } ?? "") + (r.moves.count > 1 ? " and \(r.moves.count - 1) more" : ""), moves: r.moves)
            addLog(e)
            entry = e
        }
        let failed = r.failures.isEmpty ? "" : " \(r.failures.count) couldn't be moved: \(r.failures[0].message)"
        organise.done = ("\(verb) \(r.moves.count) file\(r.moves.count == 1 ? "" : "s").\(failed)", entry)
        return r.moves.count
    }

    // MARK: Smart names

    func addSmart(_ paths: [String]) async {
        let o = organise
        guard o.smartProgress == nil, !DemoData.isEnabled else { return }
        o.done = nil
        let new = paths.filter { p in !o.suggestions.contains { $0.path == p } && !DiskMeasure.isDirectory(p) }
        guard !new.isEmpty else { return }
        o.smartProgress = (0, new.count)
        for (i, p) in new.enumerated() {
            let s = await Task.detached { SmartNames.suggest(p) }.value
            o.suggestions.append(s)
            if s.skip == nil { o.accepted.insert(p) }
            o.smartProgress = (i + 1, new.count)
        }
        o.smartProgress = nil
    }

    var smartPlan: [PlannedMove] {
        let o = organise
        let plan = o.suggestions.filter { o.accepted.contains($0.path) }.compactMap { s in
            (o.edited[s.path] ?? s.stem(withAmount: o.includeAmount)).map { Renamer.propose(s.path, stem: $0.trimmingCharacters(in: .whitespaces), ext: (s.path as NSString).pathExtension) }
        }
        // Sample files don't exist, so there's nothing on disk to compare with.
        return DemoData.isEnabled ? plan : Renamer.check(plan)
    }

    func applySmart() async {
        let plan = smartPlan
        guard await carryOut(plan, verb: "Renamed") > 0 else { return }
        let gone = Set(plan.filter { !FileManager.default.fileExists(atPath: $0.from) }.map(\.from))
        organise.suggestions.removeAll { gone.contains($0.path) }
        organise.accepted.subtract(gone)
    }

    // MARK: Tidy

    func previewTidy() async {
        let o = organise
        if DemoData.isEnabled { o.tidyPlan = DemoData.tidyPlan(o.by); return }
        o.isLooking = true
        let folder = o.folder, by = o.by
        o.tidyPlan = await Task.detached { Organiser.plan(folder, by: by) }.value
        o.isLooking = false
    }

    func chooseTidyFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose a folder to tidy. Only the loose files in it are sorted; folders stay as they are."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        organise.folder = url.path
        Task { await previewTidy() }
    }

    func applyTidy() async {
        guard await carryOut(organise.tidyPlan ?? [], verb: "Organised") > 0 else { return }
        await previewTidy()
    }

    // MARK: Sources and screenshots

    func loadSources() async {
        guard !DemoData.isEnabled else { return }
        organise.isLooking = true
        let home = NSHomeDirectory()
        organise.sources = await Task.detached { Organiser.bySource([home + "/Downloads", home + "/Desktop"]) }.value
        organise.isLooking = false
    }

    func loadScreenshots() async {
        guard !DemoData.isEnabled else { return }
        organise.isLooking = true
        let folders = ["Desktop", "Documents", "Downloads", "Pictures"].map { NSHomeDirectory() + "/" + $0 }
        organise.screenshots = await Task.detached { Organiser.screenshots(in: folders) }.value
        organise.isLooking = false
    }

    func pruneScreenshots() {
        guard let entry = plan?.entries.first(where: { $0.finding.id == "screenshots-picked" }), case let .done(result) = entry.status else { return }
        let gone = Set(result.trashed)
        organise.screenshots?.removeAll { gone.contains($0.path) }
        completed["screenshots-picked"] = nil
    }

    /// Opens the usual review sheet; files go to the Trash only after you confirm there.
    func reviewFiles(_ items: [FindingItem], title: String, detail: String, id: String) {
        guard !items.isEmpty else { return }
        let f = Finding(id: id, title: title, detail: detail, tier: .review, bytes: items.reduce(0) { $0 + $1.bytes }, items: items, action: .trash, symbol: "photo.on.rectangle",
                        risk: "These are your own files. Look through the list first; until you empty the Trash, you can undo this from History.")
        selections[id] = Set(items.map(\.path))
        review([f])
    }
}
