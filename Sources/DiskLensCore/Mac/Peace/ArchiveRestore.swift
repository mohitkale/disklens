#if os(macOS)
import Foundation

/// What was archived, saved next to the copies so files can go home again later, even from another Mac.
struct ArchiveManifest: Codable {
    struct Entry: Codable {
        /// Name inside the archive folder.
        let name: String
        let original: String
        let bytes: Int64
        /// SHA-256 of every file when it was archived ("" for a single file).
        let sha256: [String: String]
    }

    static let fileName = ".disklens-archive.json"
    var entries: [Entry]

    static func load(_ folder: URL) -> ArchiveManifest? {
        (try? Data(contentsOf: folder.appendingPathComponent(fileName))).flatMap { try? JSONDecoder().decode(ArchiveManifest.self, from: $0) }
    }

    func save(_ folder: URL) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(self).write(to: folder.appendingPathComponent(Self.fileName), options: .atomic)
    }
}

public struct ArchivedItem: Identifiable, Hashable, Sendable {
    public var id: String { path }
    /// Where it is on the archive drive.
    public let path: String
    /// Where it came from (nil for archives made before 1.7).
    public let original: String?
    public let bytes: Int64
    public let archived: Date?

    public init(path: String, original: String?, bytes: Int64, archived: Date?) {
        self.path = path
        self.original = original
        self.bytes = bytes
        self.archived = archived
    }

    public var name: String { (path as NSString).lastPathComponent }
}

public struct RestoreOutcome: Identifiable, Sendable {
    public enum Kind: Sendable { case restored, alreadyHere, failed }
    public var id: String { item.id }
    public let item: ArchivedItem
    public let kind: Kind
    public let destination: String?
    public let message: String
}

extension Archiver {
    /// Everything in "<drive>/DiskLens Archive", newest first.
    public static func archivedItems(on root: URL) -> [ArchivedItem] {
        let fm = FileManager.default
        let base = root.lastPathComponent == "DiskLens Archive" ? root : root.appendingPathComponent("DiskLens Archive")
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let folders = (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return folders.sorted { $0.lastPathComponent > $1.lastPathComponent }.flatMap { folder -> [ArchivedItem] in
            let known = Dictionary((ArchiveManifest.load(folder)?.entries ?? []).map { ($0.name, $0) }, uniquingKeysWith: { _, b in b })
            let children = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            return children.sorted { $0.lastPathComponent < $1.lastPathComponent }.map { url in
                let entry = known[url.lastPathComponent]
                return ArchivedItem(path: url.path, original: entry?.original, bytes: entry?.bytes ?? size(of: url.path),
                                    archived: f.date(from: folder.lastPathComponent))
            }
        }
    }

    /// Where an item may go back to: its old place, if that is inside your home folder.
    public static func homePlace(for item: ArchivedItem, home: String = NSHomeDirectory()) -> String? {
        guard let original = item.original else { return nil }
        let p = (original as NSString).standardizingPath
        // The list is read from a drive, so it doesn't get to choose places such as Keychains or ~/.ssh.
        return Executor.isSafeToTrash(p, home: home) && !Executor.isAppBundle(p, home: home) ? p : nil
    }

    /// Copies an item back and checks every file (SHA-256). Never overwrites: a different file with the same name stays,
    /// and the restored one gets a new name. The copy on the drive isn't touched.
    public static func restore(_ item: ArchivedItem, to folder: URL? = nil, home: String = NSHomeDirectory()) async -> RestoreOutcome {
        func failed(_ m: String) -> RestoreOutcome { RestoreOutcome(item: item, kind: .failed, destination: nil, message: m) }
        let fm = FileManager.default
        guard PathState.of(item.path) == .exists else { return failed("The copy isn't on the drive any more.") }
        guard let wanted = folder?.appendingPathComponent(item.name) ?? homePlace(for: item, home: home).map({ URL(fileURLWithPath: $0) }) else {
            return failed("DiskLens doesn't know where it came from. Choose a folder to restore it to.")
        }

        // Has the copy on the drive changed since it was archived?
        let archiveFolder = URL(fileURLWithPath: item.path).deletingLastPathComponent()
        if let entry = ArchiveManifest.load(archiveFolder)?.entries.last(where: { $0.name == item.name }) {
            let path = item.path
            let damaged = await Task.detached { hashes(path) != entry.sha256 }.value
            if damaged { return failed("The copy on the drive no longer matches what was archived, so nothing was restored. The drive may be failing, or someone changed the copy.") }
        }

        if PathState.of(wanted.path) == .exists {
            let a = item.path, b = wanted.path
            let same = await Task.detached { compare(a, b) == nil && compare(b, a) == nil }.value
            if same { return RestoreOutcome(item: item, kind: .alreadyHere, destination: wanted.path, message: "Already on this Mac, and identical. Nothing to do.") }
        }

        let parent = wanted.deletingLastPathComponent()
        let temp = parent.appendingPathComponent(".disklens-restore-\(UUID().uuidString.prefix(8))")
        defer { try? fm.removeItem(at: temp) }
        do {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            let copy = await Shell.run("/usr/bin/ditto", [item.path, temp.path], timeout: 6 * 3600)
            guard copy.ok else { return failed("Couldn't copy it back (\(copy.err.split(separator: "\n").first ?? "error")). Nothing was changed.") }
            let a = item.path, b = temp.path
            if let problem = await Task.detached(operation: { compare(a, b) }).value { return failed("The restored copy didn't match: \(problem). It was removed; the drive's copy is fine.") }
            let target = MediaConverter.uniqueURL(wanted)
            try fm.moveItem(at: temp, to: target)
            let renamed = target.lastPathComponent != wanted.lastPathComponent
            return RestoreOutcome(item: item, kind: .restored, destination: target.path,
                                  message: renamed ? "Restored as “\(target.lastPathComponent)”, because a different “\(wanted.lastPathComponent)” is already there. Every file was checked."
                                                   : "Restored. Every file was checked.")
        } catch {
            return failed("Couldn't restore it: \(error.localizedDescription)")
        }
    }

    /// SHA-256 of every file in an item, by relative path ("" for a single file).
    static func hashes(_ path: String) -> [String: String] {
        guard DiskMeasure.isDirectory(path) else { return sha256(path).map { ["": $0] } ?? [:] }
        var out: [String: String] = [:]
        for case let rel as String in FileManager.default.enumerator(atPath: path) ?? NSEnumerator() {
            let full = path + "/" + rel
            guard (try? FileManager.default.attributesOfItem(atPath: full))?[.type] as? FileAttributeType == .typeRegular else { continue }
            out[rel] = sha256(full) ?? "unreadable"
        }
        return out
    }
}
#endif
