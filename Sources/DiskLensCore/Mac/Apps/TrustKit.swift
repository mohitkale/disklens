#if os(macOS)
import AppKit
import Foundation
import Security
import SQLite3

/// Who made an app, whether Apple checked it, and where it came from. Read on this Mac, never online.
public struct TrustReport: Hashable, Sendable {
    public enum Signer: Hashable, Sendable {
        case apple
        case appStore
        /// A developer Apple knows by name.
        case developer(String)
        /// Signed, but by nobody Apple can name (common for open-source and self-built apps).
        case anonymous
        case unsigned
        case unreadable
    }

    /// Apple's malware check (notarization).
    public enum AppleCheck: Hashable, Sendable { case checked, notNeeded, unknown, notDone }
    /// Whether the app still matches its signature.
    public enum Seal: Hashable, Sendable { case intact, broken, unknown }
    public enum Level: Int, Comparable, Sendable {
        case good, unsure, warning
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    public let signer: Signer
    public let appleCheck: AppleCheck
    public let seal: Seal
    /// True when every file was compared with the signature, not just the main program.
    public let checkedEveryFile: Bool
    public let source: DownloadSource?

    public init(signer: Signer, appleCheck: AppleCheck, seal: Seal, checkedEveryFile: Bool = false, source: DownloadSource? = nil) {
        self.signer = signer
        self.appleCheck = appleCheck
        self.seal = seal
        self.checkedEveryFile = checkedEveryFile
        self.source = source
    }

    public var level: Level {
        if seal == .broken { return .warning }
        switch signer {
        case .apple, .appStore: return .good
        case .developer: return appleCheck == .checked ? .good : .unsure
        case .anonymous, .unsigned, .unreadable: return .unsure
        }
    }

    /// A few words for the list.
    public var short: String {
        if seal == .broken { return "Changed after signing" }
        switch signer {
        case .apple: return "Made by Apple"
        case .appStore: return "From the App Store"
        case let .developer(n): return appleCheck == .checked ? "\(n) · checked by Apple" : n
        case .anonymous: return "Maker unknown"
        case .unsigned: return "Not signed"
        case .unreadable: return "Couldn't check"
        }
    }

    /// What it is, in plain words.
    public func summary(app: String) -> String {
        var out: String
        switch signer {
        case .apple: out = "\(app) is made by Apple."
        case .appStore: out = "\(app) came from the App Store, so Apple reviewed it."
        case let .developer(n):
            switch appleCheck {
            case .checked: out = "\(app) is signed by \(n) and checked by Apple."
            case .unknown, .notNeeded, .notDone: out = "\(app) is signed by \(n)."
            }
        case .anonymous: out = "\(app) doesn't say who made it. That's common for open-source apps and ones built on this Mac."
        case .unsigned: out = "\(app) isn't signed, so nobody can confirm who made it or whether it was changed."
        case .unreadable: out = "Couldn't read who signed \(app)."
        }
        if let s = source?.sentence { out += " " + s }
        return out
    }

    /// Does it matter, and what can I do?
    public var advice: String {
        if seal == .broken {
            return "Its files no longer match the signature: something changed them after it was signed. Some apps do this when updating. To be safe, download it again from the maker's own site."
        }
        switch signer {
        case .apple, .appStore: return "Nothing to do."
        case .developer where appleCheck == .checked: return "Nothing to do."
        case .developer:
            return "Couldn't confirm Apple's malware check without going online, which DiskLens doesn't do. That's common and isn't a warning: macOS made its own check when you first opened it."
        case .anonymous, .unsigned: return "Keep it if you know where you got it. If you don't remember installing it, uninstall it."
        case .unreadable: return "Try again after updating or reinstalling the app."
        }
    }

    /// How sure are we?
    public var basis: String {
        switch seal {
        case .unknown: "Couldn't compare its files with the signature."
        case .broken: "Read from the app's own signature on this Mac."
        case .intact: checkedEveryFile ? "Every file matches the signature. Checked on this Mac, not online."
            : "The main program matches its signature. Other files weren't compared: use Check Every File for that."
        }
    }
}

public struct DownloadSource: Hashable, Sendable {
    /// The website, e.g. "zoom.us".
    public let site: String?
    /// The app that downloaded it, e.g. "Safari".
    public let via: String?
    public let date: Date?

    public init(site: String?, via: String?, date: Date?) {
        self.site = site
        self.via = via
        self.date = date
    }

    public var sentence: String? {
        let when = date.map { " in " + $0.formatted(.dateTime.month(.wide).year()) } ?? ""
        if let site { return "Downloaded from \(site)\(when)." }
        if let via { return "Downloaded with \(via)\(when)." }
        return date == nil ? nil : "Downloaded\(when)."
    }
}

public enum TrustCheck {
    /// Signature checks with the network switched off: macOS then skips online notarization and revocation lookups.
    static let offline = SecCSFlags(rawValue: SecCSFlags.RawValue(1 << 29))   // kSecCSNoNetworkAccess
    static let mainProgramOnly = SecCSFlags(rawValue: SecCSFlags.RawValue(1 << 2))   // kSecCSDoNotValidateResources

    public static func report(for path: String, everyFile: Bool = false, quarantineDB: String? = defaultQuarantineDB) -> TrustReport {
        let source = downloadSource(for: path, quarantineDB: quarantineDB)
        func unreadable() -> TrustReport { TrustReport(signer: .unreadable, appleCheck: .unknown, seal: .unknown, source: source) }

        var made: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &made) == errSecSuccess, let code = made else { return unreadable() }
        var copied: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &copied) == errSecSuccess,
              let info = copied as? [String: Any] else { return unreadable() }
        guard info[kSecCodeInfoIdentifier as String] != nil else {
            return TrustReport(signer: .unsigned, appleCheck: .notDone, seal: .unknown, source: source)
        }

        let flags = everyFile ? offline : offline.union(mainProgramOnly)
        let valid = SecStaticCodeCheckValidity(code, flags, nil)
        let seal: TrustReport.Seal
        switch valid {
        case errSecSuccess: seal = .intact
        case errSecCSSignatureFailed, errSecCSBadResource, errSecCSResourcesInvalid, errSecCSInfoPlistFailed, errSecCSBadMainExecutable,
             errSecCSSignatureInvalid, errSecCSResourcesNotSealed: seal = .broken
        default: seal = .unknown
        }

        func satisfies(_ text: String) -> Bool {
            var req: SecRequirement?
            guard SecRequirementCreateWithString(text as CFString, [], &req) == errSecSuccess, let req else { return false }
            return SecStaticCodeCheckValidity(code, offline.union(mainProgramOnly), req) == errSecSuccess
        }

        let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
        let leaf = certs.first.flatMap { SecCertificateCopySubjectSummary($0) as String? }
        let signer: TrustReport.Signer
        if certs.isEmpty { signer = .anonymous }
        else if satisfies("anchor apple") { signer = .apple }
        else if satisfies("anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] exists") { signer = .appStore }
        else if satisfies("anchor apple generic"), let name = leaf.map(developerName) { signer = .developer(name) }
        else { signer = .anonymous }

        let appleCheck: TrustReport.AppleCheck
        switch signer {
        case .apple, .appStore: appleCheck = .notNeeded
        case .developer: appleCheck = satisfies("notarized") ? .checked : .unknown
        default: appleCheck = .notDone
        }
        return TrustReport(signer: signer, appleCheck: appleCheck, seal: seal, checkedEveryFile: everyFile, source: source)
    }

    /// "Developer ID Application: Zoom Video Communications, Inc. (BJ4HAAB9B3)" → "Zoom Video Communications, Inc."
    static func developerName(_ certificate: String) -> String {
        var s = certificate
        if let colon = s.range(of: ": ") { s = String(s[colon.upperBound...]) }
        if let team = s.range(of: #" \([A-Z0-9]{10}\)$"#, options: .regularExpression) { s.removeSubrange(team) }
        return s
    }

    // MARK: Where it was downloaded from

    public static let defaultQuarantineDB = NSHomeDirectory() + "/Library/Preferences/com.apple.LaunchServices.QuarantineEventsV2"

    public static func downloadSource(for path: String, quarantineDB: String?) -> DownloadSource? {
        let direct = AppIndex.downloadSource(path)
        guard let mark = quarantineMark(path) else { return direct.map { DownloadSource(site: $0, via: nil, date: nil) } }
        let site = direct ?? mark.id.flatMap { id in quarantineDB.flatMap { Self.site(event: id, database: $0) } }
        return DownloadSource(site: site, via: mark.agent, date: mark.date)
    }

    /// The note macOS attaches to downloads: "flags;hex time;app;event id".
    static func quarantineMark(_ path: String) -> (date: Date?, agent: String?, id: String?)? {
        var buffer = [UInt8](repeating: 0, count: 1024)
        let n = getxattr(path, "com.apple.quarantine", &buffer, buffer.count, 0, 0)
        guard n > 0 else { return nil }
        return parseQuarantine(String(decoding: buffer.prefix(n), as: UTF8.self))
    }

    static func parseQuarantine(_ text: String) -> (date: Date?, agent: String?, id: String?)? {
        let parts = text.trimmingCharacters(in: .controlCharacters).components(separatedBy: ";")
        guard parts.count >= 2 else { return nil }
        let seconds = UInt64(parts[1], radix: 16).flatMap { $0 > 0 ? Double($0) : nil }
        func field(_ i: Int) -> String? { parts.count > i && !parts[i].isEmpty ? parts[i].replacingOccurrences(of: "\\x20", with: " ") : nil }
        return (seconds.map { Date(timeIntervalSince1970: $0) }, field(2), field(3))
    }

    /// Looks up one download in macOS's own list. Only the website's name is kept.
    static func site(event: String, database: String) -> String? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(database, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { _ = sqlite3_close(db); return nil }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        let sql = "SELECT LSQuarantineOriginURLString, LSQuarantineDataURLString FROM LSQuarantineEvent WHERE LSQuarantineEventIdentifier = ?"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, event, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        for column in [Int32(0), 1] {
            if let raw = sqlite3_column_text(statement, column), let host = URL(string: String(cString: raw))?.host {
                return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            }
        }
        return nil
    }
}

// MARK: - Startup items: which app is this from, and is that app still here?

public enum StartupOwner: Hashable, Sendable {
    /// Belongs to an app that's installed.
    case installed(String)
    /// Its program exists but isn't part of an app DiskLens can name.
    case standalone
    /// What it starts is gone, so it does nothing useful.
    case gone(String)
    case unknown

    public func sentence(_ name: String) -> String {
        switch self {
        case let .installed(app): app.caseInsensitiveCompare(name) == .orderedSame ? "Part of \(app), which is installed." : "Belongs to \(app), which is installed."
        case .standalone: "Runs its own program, which isn't part of an app in Applications. Often a command-line tool or a helper."
        case let .gone(what): "\(what) is gone, but this still tries to start with your Mac. It does nothing useful now."
        case .unknown: "Couldn't check whether its program is still here."
        }
    }
}

extension StartupInspector {
    static let interpreters: Set<String> = ["sh", "bash", "zsh", "env", "python", "python3", "perl", "ruby", "node", "osascript", "open"]

    public static func owner(of item: StartupItem, apps: [InstalledApp], state: (String) -> PathState = PathState.of,
                             knowsApp: (String) -> Bool = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }) -> StartupOwner {
        // A script run by a shell: the script matters, not the shell.
        var program = item.program
        if let p = program, interpreters.contains((p as NSString).lastPathComponent) {
            program = item.arguments.dropFirst().first { $0.hasPrefix("/") }
            if program == nil { return .unknown }
        }
        guard let program, program.hasPrefix("/") else { return .unknown }
        if program.hasPrefix("/Volumes/") {
            let drive = "/Volumes/" + (program.split(separator: "/").dropFirst().first.map(String.init) ?? "")
            if state(drive) != .exists { return .unknown }
        }
        switch state(program) {
        case .unreadable: return .unknown
        case .missing:
            if let r = program.range(of: ".app/") {
                let app = String(program[..<r.lowerBound]) + ".app"
                let name = ((app as NSString).lastPathComponent as NSString).deletingPathExtension
                return state(app) == .missing ? .gone("\(name), the app it belongs to,") : .gone("The helper it starts inside \(name)")
            }
            return .gone("The program it starts")
        case .exists: break
        }
        if let app = apps.first(where: { program.hasPrefix($0.path + "/") }) { return .installed(app.name) }
        if let id = item.associatedIDs.first(where: { id in apps.contains { $0.bundleID == id } }), let app = apps.first(where: { $0.bundleID == id }) {
            return .installed(app.name)
        }
        // "com.docker.vmnetd" belongs to "com.docker.docker" only if the maker part and an installed app agree.
        let label = item.label.lowercased()
        if let app = apps.first(where: { $0.bundleID.map { label == $0.lowercased() || label.hasPrefix($0.lowercased() + ".") } ?? false }) {
            return .installed(app.name)
        }
        if let owner = item.owner { return .installed(owner) }
        // Its helper was left behind, but the app it names isn't anywhere on this Mac.
        if !item.associatedIDs.isEmpty, !item.associatedIDs.contains(where: knowsApp) { return .gone("The app it belongs to") }
        return .standalone
    }
}
#endif
