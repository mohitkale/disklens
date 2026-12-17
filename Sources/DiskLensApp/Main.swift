import AppKit
import DiskLensCore
import SwiftUI

@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains("--scan") {
            Task {
                if CommandLine.arguments.contains("--apps") { await Headless.apps() }
                else if CommandLine.arguments.contains("--checkup") { await Headless.checkup() }
                else if CommandLine.arguments.contains("--organise") { await Headless.organise() }
                else if CommandLine.arguments.contains("--sensitive") { await Headless.sensitive() }
                else if CommandLine.arguments.contains("--privacy") { await Headless.privacy() }
                else if CommandLine.arguments.contains("--duplicates") { await Headless.duplicates() }
                else if CommandLine.arguments.contains("--quick") { await Headless.quick() } else {
                    await Headless.scan(json: CommandLine.arguments.contains("--json"))
                }
                exit(0)
            }
            dispatchMain()
        } else {
            DiskLensApp.main()
        }
    }
}

/// `DiskLens --scan [--json]`: runs a full read-only scan and prints it. Never cleans or saves anything.
enum Headless {
    static func scan(json: Bool) async {
        let started = Date()
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let result = await Scanner.scan(codeRoots: RuleContext.defaultCodeRoots, runningBundleIDs: running) { message in
            if !json { FileHandle.standardError.write(Data("… \(message)\n".utf8)) }
        }
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            struct Output: Encodable { let snapshot: Snapshot; let findings: [Finding] }
            if let data = try? encoder.encode(Output(snapshot: result.snapshot, findings: result.findings)) {
                print(String(decoding: data, as: UTF8.self))
            }
            return
        }
        let s = result.snapshot
        print("Capacity \(ByteFormat.string(s.capacity)) · free \(ByteFormat.string(s.free)) · system \(ByteFormat.string(s.system)) · hidden \(ByteFormat.string(s.hidden)) · Full Disk Access: \(result.hasFullDiskAccess)")
        for c in s.categories { print(String(format: "  %-22@ %@", c.name as NSString, ByteFormat.string(c.bytes) as NSString)) }
        print("\nFindings:")
        for f in result.findings {
            let selected = Set(f.items.filter(\.selectedByDefault).map(\.path))
            print("[\(f.tier.label)] \(f.title) — \(ByteFormat.string(f.bytes(selected: selected)))\(f.action.commandLine.map { "  (\($0))" } ?? "")")
            if let kept = f.kept { print("    kept: \(kept)") }
            for fact in f.facts { print("    · \(fact.label): \(fact.value)") }
            for item in f.items.prefix(6) { printItem(item) }
            if f.items.count > 8 { print("    … \(f.items.count - 8) more") }
        }
        print(String(format: "\nScan took %.0fs", Date().timeIntervalSince(started)))
    }

    static func printItem(_ item: FindingItem) {
        let used = item.lastUsed.map { " · \($0.formatted(.relative(presentation: .named)))" } ?? ""
        print("    \(item.selectedByDefault ? "☑" : "☐") \(ByteFormat.string(item.bytes))  \(item.name) [\(item.usedBy ?? "-")\(used)]\(item.note.map { " — \($0)" } ?? "")")
    }

    static func quick() async {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let r = await Scanner.quickScan(runningBundleIDs: running) { _ in }
        let total = r.findings.reduce(0) { $0 + $1.bytes }
        print(String(format: "Quick scan: %@ in %d findings, %.0fs", ByteFormat.string(total), r.findings.count, r.duration))
        for f in r.findings {
            print("• \(f.title) — \(ByteFormat.string(f.bytes))\(f.action.commandLine.map { "  (\($0))" } ?? "")")
            for item in f.items.prefix(4) { printItem(item) }
        }
        for a in r.advice { print("ℹ︎ \(a.title) — \(ByteFormat.string(a.bytes))") }
    }

    /// Counts only: never prints file names, people or coordinates.
    static func privacy() async {
        let started = Date()
        let reports = await PrivacyScanner.scan(folders: PrivacyScanner.defaultFolders) { _, _ in }
        let located = reports.filter(\.revealsLocation)
        let spots = Hotspots.find(reports)
        print("Privacy scan: \(reports.count) files reveal something, \(located.count) reveal location, "
              + "\(reports.filter { $0.device != nil }.count) device, \(reports.filter { !$0.serials.isEmpty }.count) serial numbers, "
              + "\(reports.filter { !$0.people.isEmpty }.count) names. Hotspots: \(spots.count) (busiest: \(spots.first.map { "\($0.files.count) files on \($0.days) days" } ?? "none")).")
        for kind in [MetadataReport.Kind.image, .video, .pdf, .office] {
            print("  \(kind.rawValue): \(reports.filter { $0.kind == kind }.count)")
        }
        print(String(format: "Took %.0fs", Date().timeIntervalSince(started)))
    }

    static func duplicates() async {
        let started = Date()
        let groups = await DuplicateFinder.scan(roots: DuplicateFinder.defaultRoots) { _ in }
        let reclaim = groups.reduce(0) { $0 + $1.reclaimable }
        let clones = groups.reduce(0) { $0 + $1.clonePaths.count }
        print("Duplicates: \(groups.count) groups, \(groups.reduce(0) { $0 + $1.files.count }) files, \(ByteFormat.string(reclaim)) reclaimable, \(clones) APFS clones (free nothing).")
        print(String(format: "Took %.0fs", Date().timeIntervalSince(started)))
    }

    /// Counts only.
    static func organise() async {
        var t = Date()
        func took() -> String { defer { t = Date() }; return String(format: "%.1fs", Date().timeIntervalSince(t)) }
        for q in ["pdfs", "big videos", "pdfs from this year", "screenshots from last month", "pdfs about invoice"] {
            let parsed = FileQuery.parse(q), r = await parsed.run(limit: 100_000)
            print("“\(q)” (\(parsed.understood.joined(separator: ", "))): \(r.files.count) files, \(r.fromText) by their text. \(took())")
        }
        let downloads = NSHomeDirectory() + "/Downloads"
        print("Sorting Downloads would move \(Organiser.plan(downloads, by: .kind).filter(\.isReady).count) files by kind, \(Organiser.plan(downloads, by: .source).filter(\.isReady).count) by source. \(took())")
        let shots = Organiser.screenshots(in: [NSHomeDirectory() + "/Desktop", downloads])
        print("Screenshots: \(shots.count), \(shots.filter { Organiser.isOld($0) }.count) old. \(took())")
        let pdfs = Organiser.looseFiles(in: downloads).filter { $0.lowercased().hasSuffix(".pdf") }.prefix(40).map { SmartNames.suggest($0) }
        print("Smart names: \(pdfs.filter { $0.skip == nil }.count) suggested, \(pdfs.filter { $0.skip != nil }.count) skipped of \(pdfs.count). \(took())")
    }

    static func checkup() async {
        let t = Date()
        let report = CheckupReport(await CheckupFacts.read())
        print("\(report.headline). \(report.subline) " + String(format: "%.0fs", Date().timeIntervalSince(t)))
        for i in report.items { print("[\(i.status.label)] \(i.title): \(i.what) \(i.matters) \(i.action) (\(i.basis))") }
        if let load = await LoadReport.read() { print(load.headline); load.details.forEach { print("  " + $0) } }
    }

    static func apps() async {
        var t = Date()
        let apps = AppIndex.installedApps()
        let prints = await AppUninstaller.footprints(apps: apps) { _, _ in }
        let withLeftovers = prints.filter { !$0.leftovers.isEmpty }
        print("Apps: \(apps.count) installed, \(prints.count) removable, \(withLeftovers.count) keep data in Library "
              + "(\(ByteFormat.string(prints.reduce(0) { $0 + $1.leftoverBytes })) total); largest app+data: \(ByteFormat.string(prints.first?.totalBytes ?? 0)). "
              + String(format: "%.0fs", Date().timeIntervalSince(t)))
        t = Date()
        let trust = apps.map { TrustCheck.report(for: $0.path) }
        let named = trust.filter { if case .developer = $0.signer { true } else { false } }
        print("Trust: \(trust.filter { $0.signer == .apple || $0.signer == .appStore }.count) Apple or App Store, \(named.count) named developers "
              + "(\(named.filter { $0.appleCheck == .checked }.count) confirmed checked by Apple), \(trust.filter { $0.signer == .anonymous }.count) maker unknown, "
              + "\(trust.filter { $0.signer == .unsigned || $0.signer == .unreadable }.count) unsigned or unreadable, \(trust.filter { $0.seal == .broken }.count) changed after signing, "
              + "\(trust.filter { $0.source?.site != nil }.count) with a known website. " + String(format: "%.0fs", Date().timeIntervalSince(t)))
        t = Date()
        let orphans = await AppUninstaller.orphanedLeftovers(apps: apps)
        print("Leftovers of removed apps: \(orphans.count) folders, \(ByteFormat.string(orphans.reduce(0) { $0 + $1.bytes })). " + String(format: "%.0fs", Date().timeIntervalSince(t)))
        let startup = StartupInspector.items()
        let ext = StartupInspector.browserExtensions()
        let owners = startup.map { StartupInspector.owner(of: $0, apps: apps) }
        print("Startup owners: \(owners.filter { if case .installed = $0 { true } else { false } }.count) matched to an app, "
              + "\(owners.filter { if case .gone = $0 { true } else { false } }.count) with their app gone, \(owners.filter { $0 == .unknown }.count) couldn't check")
        print("Startup items: \(startup.count) (\(startup.filter { $0.kind == .userAgent }.count) yours); browser extensions: \(ext.count), "
              + "\(ext.filter(StartupInspector.readsAllSites).count) can read every website")
    }

    static func sensitive() async {
        let t = Date()
        let shots = SensitiveScanner.screenshots(in: PrivacyScanner.defaultFolders)
        let found = await SensitiveScanner.scan(shots) { _, _ in }
        var counts: [String: Int] = [:]
        for f in found { for k in f.kinds { counts[k.rawValue, default: 0] += 1 } }
        print("Screenshots: \(shots.count) checked, \(found.count) contain something sensitive: \(counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")). "
              + String(format: "%.0fs", Date().timeIntervalSince(t)))
    }
}
