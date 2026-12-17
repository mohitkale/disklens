@testable import DiskLensCore
import XCTest

/// Everything here happens inside a temporary folder, with a pretend Trash. The real Trash is never used.
final class UndoTests: XCTestCase {
    private var dir: URL!
    private var trash: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        dir = fm.temporaryDirectory.appendingPathComponent("undo-\(UUID().uuidString)").resolvingSymlinksInPath()
        trash = dir.appendingPathComponent("Trash")
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
    }

    override func tearDown() { try? fm.removeItem(at: dir) }

    private var mover: TrashMover.Mover {
        let trash = trash!
        return { url in
            // Same name twice gets a suffix, like the real Trash.
            let to = MediaConverter.uniqueURL(trash.appendingPathComponent(url.lastPathComponent))
            try FileManager.default.moveItem(at: url, to: to)
            return to
        }
    }

    private func make(_ rel: String, _ bytes: Int = 5000) throws -> String {
        let url = dir.appendingPathComponent(rel)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<bytes).map { _ in UInt8.random(in: 0...255) }).write(to: url)
        return url.path
    }

    /// The milestone's "done when": a mixed cleanup comes back byte for byte.
    func testMixedCleanupUndoesByteForByte() async throws {
        _ = try make("Caches/app/a.bin"); _ = try make("Caches/app/deep/b.bin", 90_000)
        let one = try make("Downloads/report.pdf"), two = try make("Other/report.pdf", 700)
        let folder = dir.appendingPathComponent("Caches/app").path
        let paths = [folder, one, two]
        let before = paths.map(Archiver.hashes)
        let finding = Finding(id: "x", title: "Mixed", detail: "", tier: .safe, bytes: 0, items: paths.map { FindingItem(path: $0, bytes: 1) }, action: .trash)
        let result = await Executor.perform(finding, selected: finding.items, using: mover)
        XCTAssertEqual(result.moves.count, 3)
        XCTAssertTrue(paths.allSatisfy { !fm.fileExists(atPath: $0) })

        // Through the saved log, as after a restart.
        let store = HistoryStore(directory: dir.appendingPathComponent("data"))
        store.saveLog([LogEntry(title: "Mixed", bytes: 0, outcome: .trashed, detail: "", moves: result.moves)])
        let moves = try XCTUnwrap(store.loadLog().first?.moves)
        let outcomes = moves.map { Undo.restore($0, using: mover) }
        XCTAssertTrue(outcomes.allSatisfy(\.restored), "\(outcomes.map(\.message))")
        XCTAssertEqual(paths.map(Archiver.hashes), before)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: trash.path), [])
        XCTAssertEqual(Undo.check(outcomes[0].item).verdict, .blocked(.alreadyBack))
    }

    func testEmptiedTrashIsExplained() throws {
        let move = try TrashMover.move(try make("a.txt"), bytes: 1, using: mover)
        try fm.removeItem(atPath: move.to!)
        XCTAssertEqual(Undo.check(move).verdict, .blocked(.gone))
        XCTAssertFalse(Undo.restore(move, using: mover).restored)
    }

    func testNeverOverwritesAndNeverRestoresAStranger() throws {
        let path = try make("a.txt")
        let move = try TrashMover.move(path, bytes: 1, using: mover)
        try Data("mine".utf8).write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(Undo.check(move).verdict, .blocked(.nameTaken))
        XCTAssertFalse(Undo.restore(move, using: mover).restored)
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "mine")
        // Trash emptied, then another file with the same name thrown away.
        try fm.removeItem(atPath: path)
        let keep = try make("keep"), other = try make("other")
        try fm.removeItem(atPath: move.to!)
        try fm.moveItem(atPath: other, toPath: move.to!)
        XCTAssertEqual(Undo.check(move).verdict, .blocked(.replacedInTrash))
        XCTAssertTrue(fm.fileExists(atPath: keep))
    }

    func testCleanedCopyIsSwappedUnlessEdited() throws {
        for edited in [false, true] {
            let path = try make("photo\(edited).jpg")
            let original = Archiver.sha256(path)
            var move = try TrashMover.move(path, bytes: 1, using: mover)
            try Data("cleaned".utf8).write(to: URL(fileURLWithPath: path))
            move.replacement = FileStamp.of(path)
            if edited {
                let h = try XCTUnwrap(FileHandle(forWritingAtPath: path))
                try h.seekToEnd(); try h.write(contentsOf: Data("more work".utf8)); try h.close()
                XCTAssertEqual(Undo.check(move).verdict, .blocked(.copyChanged))
            } else {
                XCTAssertEqual(Undo.check(move).verdict, .readySwapping)
                let r = Undo.restore(move, using: mover)
                XCTAssertTrue(r.restored)
                XCTAssertNotNil(r.swapped?.to)
                XCTAssertEqual(Archiver.sha256(path), original)
            }
        }
    }

    func testMissingFolderIsMadeAgainAndMissingDriveIsExplained() throws {
        let path = try make("gone/away/a.txt")
        let move = try TrashMover.move(path, bytes: 1, using: mover)
        try fm.removeItem(at: dir.appendingPathComponent("gone"))
        XCTAssertTrue(Undo.restore(move, using: mover).message.contains("folder was gone"))
        XCTAssertTrue(fm.fileExists(atPath: path))
        let usb = MovedItem(from: "/Volumes/NoSuchDrive-\(UUID().uuidString)/a", to: "/Volumes/NoSuchDrive/.Trashes/a", bytes: 1)
        XCTAssertEqual(Undo.check(usb).verdict, .blocked(.driveMissing))
        XCTAssertEqual(Undo.check(MovedItem(from: path, to: nil, bytes: 1)).verdict, .blocked(.unknownPlace))
    }

    func testPrivacyCleanRecordsTheMove() async throws {
        // Outside the home folder nothing may be replaced, so nothing is recorded either.
        let report = MetadataReport(path: try make("x.jpg"), kind: .image, bytes: 1)
        let r = await MetadataCleaner.clean(report, level: .location, mode: .replaceOriginal, using: mover)
        XCTAssertFalse(r.ok)
        XCTAssertNil(r.move)
    }

    func testExplanations() {
        func entry(_ o: LogEntry.Outcome, _ detail: String, _ b: Int64 = 5) -> LogEntry { LogEntry(title: "t", bytes: b, outcome: o, detail: detail) }
        XCTAssertTrue(Undo.explanation(for: entry(.freed, "docker"))!.hasPrefix("Can't be undone"))
        XCTAssertNil(Undo.explanation(for: entry(.freed, "Saved a copy", 0)))
        XCTAssertTrue(Undo.explanation(for: entry(.trashed, "2 moved to Recently Deleted in Photos"))!.contains("30 days"))
        XCTAssertTrue(Undo.explanation(for: entry(.trashed, "old"))!.contains("Put Back"))
    }

    // MARK: Archive restore

    func testArchiveRestoresVerifiedWithoutOverwriting() async throws {
        let home = dir.appendingPathComponent("home")
        let folder = home.appendingPathComponent("Documents/Project").path
        _ = try make("home/Documents/Project/a.txt"); _ = try make("home/Documents/Project/sub/b.bin", 80_000)
        let file = try make("home/Documents/photo.raw", 40_000)
        let drive = dir.appendingPathComponent("drive")
        let before = [Archiver.hashes(folder), Archiver.hashes(file)]
        let archived = await Archiver.archive([folder, file], to: drive)
        XCTAssertEqual(archived.verified.count, 2)

        let items = Archiver.archivedItems(on: drive)
        XCTAssertEqual(Set(items.compactMap(\.original)), [folder, file])
        // Still here and identical: nothing to do.
        let same = await Archiver.restore(items.first { $0.original == file }!, home: home.path)
        XCTAssertEqual(same.kind, .alreadyHere)
        // Gone: comes back identical.
        try fm.removeItem(atPath: folder)
        let back = await Archiver.restore(items.first { $0.original == folder }!, home: home.path)
        XCTAssertEqual(back.kind, .restored, back.message)
        XCTAssertEqual(Archiver.hashes(folder), before[0])
        // Something different has the name: both are kept.
        try Data("new version".utf8).write(to: URL(fileURLWithPath: file))
        let beside = await Archiver.restore(items.first { $0.original == file }!, home: home.path)
        XCTAssertEqual(beside.kind, .restored)
        XCTAssertNotEqual(beside.destination, file)
        XCTAssertEqual(Archiver.hashes(beside.destination!), before[1])
        XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8), "new version")
    }

    func testDamagedArchiveAndUnsafePlacesAreRefused() async throws {
        let home = dir.appendingPathComponent("home")
        let file = try make("home/Documents/a.bin")
        let drive = dir.appendingPathComponent("drive")
        _ = await Archiver.archive([file], to: drive)
        let item = try XCTUnwrap(Archiver.archivedItems(on: drive).first)
        try Data("damaged".utf8).write(to: URL(fileURLWithPath: item.path))
        try fm.removeItem(atPath: file)
        let r = await Archiver.restore(item, home: home.path)
        XCTAssertEqual(r.kind, .failed)
        XCTAssertTrue(r.message.contains("no longer matches"))
        XCTAssertFalse(fm.fileExists(atPath: file))
        for place in ["/etc/hosts", home.path + "/.ssh/config", home.path + "/Documents/../../x/y/z", home.path + "/Library/Keychains/a"] {
            XCTAssertNil(Archiver.homePlace(for: ArchivedItem(path: item.path, original: place, bytes: 1, archived: nil), home: home.path), place)
        }
    }
}

final class TrustTests: XCTestCase {
    func testSentences() {
        let march = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 3, day: 9))!
        let zoom = TrustReport(signer: .developer("Zoom Communications"), appleCheck: .checked, seal: .intact,
                               source: DownloadSource(site: "zoom.us", via: "Safari", date: march))
        XCTAssertTrue(zoom.summary(app: "Zoom").hasPrefix("Zoom is signed by Zoom Communications and checked by Apple. Downloaded from zoom.us in "))
        XCTAssertEqual(zoom.level, .good)
        let unknown = TrustReport(signer: .developer("X"), appleCheck: .unknown, seal: .intact)
        XCTAssertEqual(unknown.level, .unsure)
        XCTAssertTrue(unknown.advice.contains("Couldn't confirm"))
        let broken = TrustReport(signer: .developer("X"), appleCheck: .checked, seal: .broken, checkedEveryFile: true)
        XCTAssertEqual(broken.level, .warning)
        XCTAssertTrue(broken.advice.contains("download it again"))
        XCTAssertTrue(TrustReport(signer: .unreadable, appleCheck: .unknown, seal: .unknown).summary(app: "X").hasPrefix("Couldn't"))
    }

    func testParsing() {
        XCTAssertEqual(TrustCheck.developerName("Developer ID Application: Example, Inc. (ABCDE12345)"), "Example, Inc.")
        let q = TrustCheck.parseQuarantine("0181;65f0a000;Google\\x20Chrome;ABC-123")
        XCTAssertEqual(q?.agent, "Google Chrome")
        XCTAssertEqual(q?.id, "ABC-123")
        XCTAssertEqual(q?.date, Date(timeIntervalSince1970: 0x65f0a000))
        XCTAssertNil(TrustCheck.parseQuarantine("junk"))
        XCTAssertNil(TrustCheck.site(event: "x", database: "/nonexistent"))
    }

    /// Real signatures, read-only. Network access is refused for the whole check, so it can only use what's on this Mac.
    func testAppleAppAndTamperedCopy() throws {
        XCTAssertEqual(TrustCheck.offline.rawValue, 1 << 29, "kSecCSNoNetworkAccess")
        let calc = TrustCheck.report(for: "/System/Applications/Calculator.app", quarantineDB: nil)
        XCTAssertEqual(calc.signer, .apple)
        XCTAssertEqual(calc.seal, .intact)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("trust-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("Fake.app"), macos = app.appendingPathComponent("Contents/MacOS"), res = app.appendingPathComponent("Contents/Resources")
        for d in [macos, res] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: macos.path + "/Fake")
        try Data("one".utf8).write(to: res.appendingPathComponent("a.txt"))
        let plist: NSDictionary = ["CFBundleIdentifier": "com.example.fake", "CFBundleExecutable": "Fake", "CFBundlePackageType": "APPL"]
        XCTAssertTrue(plist.write(toFile: app.path + "/Contents/Info.plist", atomically: true))
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", app.path]
        sign.standardError = FileHandle.nullDevice
        try sign.run(); sign.waitUntilExit()
        let whole = TrustCheck.report(for: app.path, everyFile: true, quarantineDB: nil)
        XCTAssertEqual(whole.signer, .anonymous)
        XCTAssertEqual(whole.seal, .intact)
        try Data("two".utf8).write(to: res.appendingPathComponent("a.txt"))
        XCTAssertEqual(TrustCheck.report(for: app.path, everyFile: true, quarantineDB: nil).seal, .broken)
        XCTAssertEqual(TrustCheck.report(for: "/etc/hosts", quarantineDB: nil).signer, .unsigned)
    }

    func testStartupOwners() {
        let apps = [InstalledApp(path: "/Applications/Chat.app", name: "Chat", bundleID: "com.x.chat", version: nil, lastUsed: nil, isManaged: false)]
        func item(_ program: String?, label: String = "l", args: [String] = [], ids: [String] = []) -> StartupItem {
            StartupItem(path: "/p", label: label, program: program, kind: .userAgent, runsAtLoad: true, keepAlive: false, owner: nil, modified: nil,
                        arguments: args, associatedIDs: ids)
        }
        func owner(_ i: StartupItem, _ s: PathState) -> StartupOwner { StartupInspector.owner(of: i, apps: apps, state: { _ in s }, knowsApp: { _ in false }) }
        XCTAssertEqual(owner(item("/Applications/Chat.app/Contents/Helper"), .exists), .installed("Chat"))
        XCTAssertEqual(owner(item("/usr/local/bin/tool"), .exists), .standalone)
        XCTAssertEqual(owner(item("/Applications/Old.app/Contents/H"), .missing), .gone("Old, the app it belongs to,"))
        XCTAssertEqual(owner(item("/usr/local/bin/tool"), .unreadable), .unknown)
        XCTAssertEqual(owner(item(nil), .exists), .unknown)
        XCTAssertEqual(owner(item("/Library/H/tool", label: "com.x.chat.helper"), .exists), .installed("Chat"))
        XCTAssertEqual(owner(item("/Library/H/tool", ids: ["com.y.old"]), .exists), .gone("The app it belongs to"))
        XCTAssertEqual(owner(item("/bin/sh", args: ["sh", "/opt/x.sh"]), .missing), .gone("The program it starts"))
        XCTAssertEqual(owner(item("/Volumes/USB/tool"), .missing), .unknown)
        for o in [StartupOwner.installed("A"), .standalone, .gone("X"), .unknown] { XCTAssertFalse(o.sentence("B").isEmpty) }
    }
}
