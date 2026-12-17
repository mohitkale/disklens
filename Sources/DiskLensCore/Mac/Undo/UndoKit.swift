#if os(macOS)
import Foundation

/// Whether something is at a path. "Can't look" is not the same as "not there".
public enum PathState: Equatable, Sendable {
    case exists, missing, unreadable

    public static func of(_ path: String) -> PathState {
        var s = stat()
        if lstat(path, &s) == 0 { return .exists }
        return errno == ENOENT || errno == ENOTDIR ? .missing : .unreadable
    }
}

extension FileStamp {
    public static func of(_ path: String) -> FileStamp? {
        var s = stat()
        guard lstat(path, &s) == 0 else { return nil }
        return FileStamp(id: UInt64(s.st_ino), size: Int64(s.st_size),
                         modified: Date(timeIntervalSince1970: Double(s.st_mtimespec.tv_sec)))
    }
}

/// The one way DiskLens moves things to the Trash: it remembers where each item came from and where it went.
public enum TrashMover {
    /// Moves one item and returns where it ended up. Tests pass their own, so they never touch the real Trash.
    public typealias Mover = @Sendable (URL) throws -> URL?

    public static let system: Mover = { url in
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }

    public static func move(_ path: String, bytes: Int64, using mover: Mover = system) throws -> MovedItem {
        let to = try mover(URL(fileURLWithPath: path))
        return MovedItem(from: path, to: to?.path, bytes: bytes, stamp: to.flatMap { FileStamp.of($0.path) })
    }
}

/// What would happen to one item if you undo, worked out before anything moves.
public struct UndoCheck: Identifiable, Hashable, Sendable {
    public enum Verdict: Hashable, Sendable {
        /// Goes back exactly where it was.
        case ready
        /// Goes back, and the copy DiskLens left in its place moves to the Trash.
        case readySwapping
        case blocked(Reason)
    }

    public enum Reason: String, Hashable, Sendable {
        case alreadyBack, gone, replacedInTrash, nameTaken, copyChanged, driveMissing, unreadable, unknownPlace

        /// The same reasons for something that was renamed or moved, not trashed.
        public var placedText: String {
            switch self {
            case .gone: "It isn't where DiskLens put it any more. It was moved, renamed or deleted since."
            case .replacedInTrash: "A different file has this name now, so DiskLens left it alone."
            case .unreadable: "Couldn't check. macOS didn't let DiskLens look there."
            case .unknownPlace: "DiskLens didn't record where it went."
            default: text
            }
        }

        public var text: String {
            switch self {
            case .alreadyBack: "Already put back."
            case .gone: "No longer in the Trash. It was emptied, or the item was moved out."
            case .replacedInTrash: "A different item with this name is in the Trash now, so DiskLens left it alone."
            case .nameTaken: "Something else now has this name in the old place. Nothing is overwritten: rename or move that one, then try again."
            case .copyChanged: "The copy in its place has changed since. Putting the original back would hide those changes."
            case .driveMissing: "The drive it was on isn't connected. Connect it, then try again."
            case .unreadable: "Couldn't check. macOS didn't let DiskLens look there: grant Full Disk Access, or use Put Back in the Trash."
            case .unknownPlace: "macOS didn't say where in the Trash it went. Open the Trash and use Put Back."
            }
        }
    }

    public var id: String { item.id.uuidString }
    public let item: MovedItem
    public let verdict: Verdict

    public init(item: MovedItem, verdict: Verdict) {
        self.item = item
        self.verdict = verdict
    }

    public var canRestore: Bool { if case .blocked = verdict { false } else { true } }
    public var text: String {
        switch verdict {
        case .ready: item.placed != true ? "Goes back to where it was."
            : (item.from as NSString).deletingLastPathComponent == (item.to as NSString?)?.deletingLastPathComponent
                ? "Gets its old name back. It's called “\((item.to as NSString?)?.lastPathComponent ?? "")” now." : "Goes back to the folder it was in."
        case .readySwapping: "Goes back to where it was. The cleaned copy there now moves to the Trash."
        case let .blocked(r): item.placed == true ? r.placedText : r.text
        }
    }
}

public struct UndoOutcome: Sendable {
    public let item: MovedItem
    public let restored: Bool
    public let message: String
    /// The copy moved aside to make room, so this step can be traced too.
    public let swapped: MovedItem?
}

public enum Undo {
    public static func check(_ item: MovedItem) -> UndoCheck {
        func blocked(_ r: UndoCheck.Reason) -> UndoCheck { UndoCheck(item: item, verdict: .blocked(r)) }
        if item.restored != nil { return blocked(.alreadyBack) }
        guard let to = item.to else { return blocked(.unknownPlace) }
        for path in [item.from, to] {
            let parts = path.split(separator: "/")
            if parts.first == "Volumes", parts.count > 1, PathState.of("/Volumes/\(parts[1])") == .missing { return blocked(.driveMissing) }
        }
        switch PathState.of(to) {
        case .missing: return blocked(.gone)
        case .unreadable: return blocked(.unreadable)
        case .exists: break
        }
        if let stamp = item.stamp, let now = FileStamp.of(to), now.id != stamp.id { return blocked(.replacedInTrash) }
        switch PathState.of(item.from) {
        case .missing: return UndoCheck(item: item, verdict: .ready)
        case .unreadable: return blocked(.unreadable)
        case .exists:
            // Only the capital letters changed: the old name leads to this very file.
            if item.placed == true, FileStamp.of(item.from)?.id == FileStamp.of(to)?.id { return UndoCheck(item: item, verdict: .ready) }
            guard let copy = item.replacement else { return blocked(.nameTaken) }
            guard let now = FileStamp.of(item.from), now.id == copy.id else { return blocked(.nameTaken) }
            return now.matches(copy) ? UndoCheck(item: item, verdict: .readySwapping) : blocked(.copyChanged)
        }
    }

    /// Puts one item back. Checks again first, and never overwrites anything.
    public static func restore(_ item: MovedItem, using mover: TrashMover.Mover = TrashMover.system) -> UndoOutcome {
        let check = check(item)
        guard check.canRestore, let to = item.to else { return UndoOutcome(item: item, restored: false, message: check.text, swapped: nil) }
        let fm = FileManager.default
        var swapped: MovedItem?
        do {
            if check.verdict == .readySwapping { swapped = try TrashMover.move(item.from, bytes: item.replacement?.size ?? 0, using: mover) }
            let parent = (item.from as NSString).deletingLastPathComponent
            let recreated = !fm.fileExists(atPath: parent)
            if recreated { try fm.createDirectory(atPath: parent, withIntermediateDirectories: true) }
            do {
                // Fails, rather than replacing, if something appeared there in the meantime.
                if item.placed == true {
                    try FileMover.rename(to, item.from)
                    // rmdir only ever removes an empty folder.
                    if item.madeFolder == true { rmdir((to as NSString).deletingLastPathComponent) }
                } else { try fm.moveItem(atPath: to, toPath: item.from) }
            } catch {
                // Put the cleaned copy back so the old place is never left empty.
                if let s = swapped?.to { try? fm.moveItem(atPath: s, toPath: item.from) }
                throw error
            }
            var done = item
            done.restored = Date()
            return UndoOutcome(item: done, restored: true,
                               message: recreated ? "Put back. Its folder was gone, so DiskLens made it again." : "Put back.", swapped: swapped)
        } catch {
            return UndoOutcome(item: item, restored: false, message: "Couldn't put it back: \(error.localizedDescription)", swapped: nil)
        }
    }

    /// Why an entry without recorded moves can't be undone here (nil if it can, or there's nothing to say).
    public static func explanation(for entry: LogEntry) -> String? {
        if let moves = entry.moves, !moves.isEmpty { return nil }
        switch entry.outcome {
        case .failed: return nil
        case .freed:
            return entry.bytes > 0 ? "Can't be undone: the app that owned this data removed it. It's downloaded or rebuilt when needed." : nil
        case .trashed:
            return entry.detail.contains("Recently Deleted")
                ? "Recover these in Photos → Recently Deleted, within 30 days."
                : "Cleaned before DiskLens kept track of places. Open the Trash, select the item and choose File → Put Back."
        }
    }

    /// One line for the top of the undo sheet.
    public static func headline(_ checks: [UndoCheck]) -> String {
        let ok = checks.filter(\.canRestore).count
        if ok == 0 { return checks.count == 1 ? "This item can't be put back" : "None of these items can be put back" }
        if ok == checks.count { return ok == 1 ? "This item can go back where it was" : "All \(ok) items can go back where they were" }
        return "\(ok) of \(checks.count) items can go back where they were"
    }
}
#endif
