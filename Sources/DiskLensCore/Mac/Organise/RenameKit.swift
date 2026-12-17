#if os(macOS)
import Foundation
import ImageIO

/// How to build new names. Every part is optional; the extension always stays.
public struct RenameRule: Hashable, Sendable {
    public enum Numbering: String, CaseIterable, Sendable { case off, before, after, only }
    public enum DateStyle: String, CaseIterable, Sendable { case off, before, after }
    public enum Letters: String, CaseIterable, Sendable { case keep, lower, upper }

    public var find = ""
    public var replace = ""
    public var prefix = ""
    public var suffix = ""
    public var numbering = Numbering.off
    /// Used when numbering replaces the whole name: "Holiday 001".
    public var baseName = ""
    public var start = 1
    public var digits = 3
    public var date = DateStyle.off
    public var letters = Letters.keep

    public init() {}
    public var isEmpty: Bool { self == RenameRule() }

    /// The new name without its extension.
    public func stem(_ old: String, index: Int, date when: Date?) -> String {
        var s = old
        if !find.isEmpty { s = s.replacingOccurrences(of: find, with: replace, options: .caseInsensitive) }
        switch letters {
        case .keep: break
        case .lower: s = s.lowercased()
        case .upper: s = s.uppercased()
        }
        let number = String(format: "%0\(max(1, min(digits, 8)))d", start + index)
        switch numbering {
        case .off: break
        case .before: s = number + " " + s
        case .after: s += " " + number
        case .only: s = baseName.isEmpty ? number : baseName + " " + number
        }
        s = prefix + s + suffix
        if date != .off, let when {
            let d = Self.day(when)
            s = date == .before ? d + " " + s : s + " " + d
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    public static func day(_ d: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents(in: .current, from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

/// One file and where it would go. Used by renaming and organising alike.
public struct PlannedMove: Identifiable, Hashable, Sendable {
    public enum Problem: String, Hashable, Sendable {
        case empty, badCharacter, tooLong, hidden, sameAsOther, taken, missing
        public var text: String {
            switch self {
            case .empty: "The new name would be empty."
            case .badCharacter: "A name can't contain / or :"
            case .tooLong: "The new name is too long for macOS."
            case .hidden: "A name that starts with a dot would hide the file."
            case .sameAsOther: "Two files would get this name."
            case .taken: "Another file here already has this name."
            case .missing: "This file isn't there any more."
            }
        }
    }
    public var id: String { from }
    public let from: String
    public let to: String
    public var problem: Problem?

    public init(from: String, to: String, problem: Problem? = nil) {
        self.from = from
        self.to = to
        self.problem = problem
    }

    public var oldName: String { (from as NSString).lastPathComponent }
    public var newName: String { (to as NSString).lastPathComponent }
    public var isChange: Bool { from != to }
    public var isReady: Bool { isChange && problem == nil }
}

public enum Renamer {
    /// The date a photo was taken, or else when the file was made.
    public static func date(of path: String) -> Date? {
        if let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let text = (props[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy:MM:dd HH:mm:ss"
            if let d = f.date(from: text) { return d }
        }
        return (try? FileManager.default.attributesOfItem(atPath: path))?[.creationDate] as? Date
    }

    public static func plan(_ paths: [String], rule: RenameRule) -> [PlannedMove] {
        check(paths.enumerated().map { i, path in
            let name = (path as NSString).lastPathComponent as NSString
            let ext = name.pathExtension
            let stem = rule.stem(name.deletingPathExtension, index: i, date: rule.date == .off ? nil : date(of: path))
            return propose(path, stem: stem, ext: ext)
        })
    }

    /// A move to a new name in the same folder, with the name itself checked.
    public static func propose(_ path: String, stem: String, ext: String) -> PlannedMove {
        let new = ext.isEmpty ? stem : stem + "." + ext
        let problem: PlannedMove.Problem? = stem.isEmpty ? .empty : new.contains("/") || new.contains(":") ? .badCharacter
            : stem.hasPrefix(".") ? .hidden : new.utf8.count > 255 ? .tooLong : nil
        return PlannedMove(from: path, to: problem == nil ? (path as NSString).deletingLastPathComponent + "/" + new : path, problem: problem)
    }

    /// Finds clashes inside the batch and with what's already on disk.
    public static func check(_ moves: [PlannedMove]) -> [PlannedMove] {
        // Most Mac drives treat "A.jpg" and "a.jpg" as the same name.
        let counts = Dictionary(grouping: moves) { $0.to.lowercased() }.mapValues(\.count)
        return moves.map { m in
            guard m.problem == nil else { return m }
            var out = m
            if PathState.of(m.from) != .exists { out.problem = .missing }
            else if m.isChange, counts[m.to.lowercased()] ?? 0 > 1 { out.problem = .sameAsOther }
            else if m.isChange, let there = FileStamp.of(m.to), there.id != FileStamp.of(m.from)?.id { out.problem = .taken }
            return out
        }
    }
}

// MARK: - Carrying it out

public struct MoveOutcome: Sendable {
    public let moves: [MovedItem]
    public let failures: [(path: String, message: String)]
}

public enum FileMover {
    /// Renames or moves files on the same drive. Never replaces anything, even if it appears at the last moment.
    public static func apply(_ plan: [PlannedMove]) -> MoveOutcome {
        var done: [MovedItem] = [], failed: [(String, String)] = []
        let fm = FileManager.default
        var made: Set<String> = []
        for m in plan where m.isReady {
            let folder = (m.to as NSString).deletingLastPathComponent
            let makes = !fm.fileExists(atPath: folder)
            do {
                if makes { try fm.createDirectory(atPath: folder, withIntermediateDirectories: false) }
                try rename(m.from, m.to)
                if makes { made.insert(folder) }
                let stamp = FileStamp.of(m.to)
                done.append(MovedItem(from: m.from, to: m.to, bytes: stamp?.size ?? 0, stamp: stamp, placed: true, madeFolder: made.contains(folder) ? true : nil))
            } catch {
                if makes { rmdir(folder) }
                failed.append((m.from, error.localizedDescription))
            }
        }
        return MoveOutcome(moves: done, failures: failed)
    }

    /// An exclusive rename: fails if the new name exists, except when only capital letters change.
    static func rename(_ from: String, _ to: String) throws {
        let caseOnly = from != to && FileStamp.of(from)?.id == FileStamp.of(to)?.id && from.lowercased() == to.lowercased()
        let r = caseOnly ? Darwin.rename(from, to) : renamex_np(from, to, UInt32(RENAME_EXCL))
        guard r != 0 else { return }
        if errno == ENOTSUP, PathState.of(to) == .missing { return try FileManager.default.moveItem(atPath: from, toPath: to) }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: errno == EEXIST ? PlannedMove.Problem.taken.text : String(cString: strerror(errno))])
    }
}
#endif
