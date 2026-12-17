#if os(macOS)
import Foundation

public enum FileGroup: String, CaseIterable, Sendable {
    case pictures = "Pictures", videos = "Videos", audio = "Audio", pdfs = "PDFs", documents = "Documents", spreadsheets = "Spreadsheets",
         presentations = "Presentations", archives = "Archives", installers = "Installers", code = "Code", other = "Other"

    static let byExtension: [String: FileGroup] = {
        let lists: [FileGroup: String] = [
            .pictures: "jpg jpeg png heic heif gif tif tiff webp bmp raw cr2 cr3 nef arw dng svg psd", .videos: "mp4 mov m4v avi mkv webm mpg mpeg 3gp",
            .audio: "mp3 m4a wav aif aiff flac aac ogg", .pdfs: "pdf", .documents: "doc docx txt rtf rtfd pages odt md epub",
            .spreadsheets: "xls xlsx csv numbers ods tsv", .presentations: "ppt pptx key odp", .archives: "zip rar 7z tar gz tgz bz2 xz",
            .installers: "dmg pkg iso apk xip", .code: "swift js ts py rb java kt c h cpp m go rs html css json xml yml yaml sh sql ipynb",
        ]
        return Dictionary(uniqueKeysWithValues: lists.flatMap { g, s in s.split(separator: " ").map { (String($0), g) } })
    }()

    public static func of(_ path: String) -> FileGroup { byExtension[(path as NSString).pathExtension.lowercased()] ?? .other }
    var extensions: [String] { Self.byExtension.filter { $0.value == self }.map(\.key).sorted() }
}

public enum Organiser {
    public enum By: String, CaseIterable, Sendable { case kind, source }

    static let unfinished: Set<String> = ["crdownload", "download", "part", "partial", "opdownload", "tmp"]

    /// Loose files directly in a folder. Folders, apps, hidden files, aliases and unfinished downloads are left alone.
    public static func looseFiles(in folder: String) -> [String] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey]
        let list = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        return list.filter { url in
            guard let v = try? url.resourceValues(forKeys: keys) else { return false }
            return v.isRegularFile == true && v.isSymbolicLink != true && v.isAliasFile != true && !unfinished.contains(url.pathExtension.lowercased())
        }.map { folder + "/" + $0.lastPathComponent }.sorted()
    }

    /// Where each loose file would go. Files DiskLens can't place stay where they are.
    public static func plan(_ folder: String, by: By, source: (String) -> DownloadSource? = { TrustCheck.downloadSource(for: $0, quarantineDB: TrustCheck.defaultQuarantineDB) }) -> [PlannedMove] {
        let moves = looseFiles(in: folder).compactMap { path -> PlannedMove? in
            let sub: String?
            switch by {
            case .kind: sub = FileGroup.of(path) == .other ? nil : FileGroup.of(path).rawValue
            case .source: sub = source(path).flatMap(place)
            }
            return sub.map { PlannedMove(from: path, to: "\(folder)/\($0)/\((path as NSString).lastPathComponent)") }
        }
        return Renamer.check(moves)
    }

    /// A folder name for a source: "github.com", or "Saved by Mail" when only the app is known.
    static func place(_ s: DownloadSource) -> String? {
        (s.site ?? s.via.map { "Saved by " + $0 })?.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    }

    // MARK: Downloaded from

    public struct SourceGroup: Identifiable, Hashable, Sendable {
        public var id: String { name }
        public let name: String
        /// nil when macOS didn't keep where they came from.
        public let isKnown: Bool
        public let files: [FindingItem]
        public var bytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

        public init(name: String, isKnown: Bool, files: [FindingItem]) {
            self.name = name
            self.isKnown = isKnown
            self.files = files
        }
    }

    public static func bySource(_ folders: [String], source: (String) -> DownloadSource? = { TrustCheck.downloadSource(for: $0, quarantineDB: TrustCheck.defaultQuarantineDB) }) -> [SourceGroup] {
        var groups: [String: (known: Bool, files: [FindingItem])] = [:]
        for path in folders.flatMap(looseFiles) {
            let s = source(path)
            let name = s?.site ?? s?.via.map { "Saved by \($0)" }
            groups[name ?? "Not recorded", default: (name != nil, [])].files.append(item(path, note: s?.sentence ?? "macOS didn't keep where this came from."))
        }
        return groups.map { SourceGroup(name: $0.key, isKnown: $0.value.known, files: $0.value.files.sorted { $0.bytes > $1.bytes }) }
            .sorted { ($0.isKnown ? 1 : 0, $0.bytes) > ($1.isKnown ? 1 : 0, $1.bytes) }
    }

    static func item(_ path: String, note: String) -> FindingItem {
        let a = try? FileManager.default.attributesOfItem(atPath: path)
        return FindingItem(path: path, bytes: (a?[.size] as? NSNumber)?.int64Value ?? 0, note: note, lastUsed: a?[.creationDate] as? Date, usedBy: nil, quickSafe: false)
    }

    // MARK: Screenshots

    /// Every screenshot, newest first. `isOld` marks the ones worth a look.
    public static func screenshots(in folders: [String]) -> [FindingItem] {
        SensitiveScanner.screenshots(in: folders).map { item($0, note: "") }.sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }
    }

    public static func isOld(_ i: FindingItem, now: Date = Date()) -> Bool { i.lastUsed.map { now.timeIntervalSince($0) > 90 * 86_400 } ?? false }

    public static func screenshotSentence(_ items: [FindingItem], now: Date = Date()) -> String {
        if items.isEmpty { return "No screenshots found in Desktop, Documents, Downloads or Pictures." }
        let old = items.filter { isOld($0, now: now) }
        let total = "You have \(items.count) screenshot\(items.count == 1 ? "" : "s"), \(ByteFormat.string(items.reduce(0) { $0 + $1.bytes })) in all."
        return old.isEmpty ? total + " None is older than 3 months." : total + " \(old.count) \(old.count == 1 ? "is" : "are") older than 3 months. Most people no longer need those, but have a look first."
    }
}
#endif
