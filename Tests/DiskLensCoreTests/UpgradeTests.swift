@testable import DiskLensCore
import XCTest

/// Files exactly as 1.5 wrote them must keep loading. Don't edit the JSON to make a test pass: make new fields optional.
final class UpgradeTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("upgrade-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func write(_ json: String, _ name: String) throws {
        try Data(json.utf8).write(to: dir.appendingPathComponent(name))
    }

    func testHistoryFrom15Loads() throws {
        try write("""
        [{"capacity":1000000000000,"categories":[{"bytes":42000000000,"name":"Developer","pathBytes":{"/Users/sample/Library/Developer":42000000000},
          "paths":["/Users/sample/Library/Developer"]}],"date":"2026-11-12T09:00:00Z","duration":71.5,"free":180000000000,"hidden":3000000000,
          "label":"Before cleanup","measured":640000000000,"system":21000000000,"trash":1200000000},
         {"capacity":1000000000000,"categories":[{"bytes":1,"name":"Other","paths":[]}],"date":"2026-11-13T09:00:00Z","free":190000000000,
          "hidden":0,"measured":630000000000,"system":21000000000}]
        """, "snapshots.json")
        let snapshots = HistoryStore(directory: dir).loadSnapshots()
        XCTAssertEqual(snapshots.map(\.free), [180_000_000_000, 190_000_000_000])
        XCTAssertEqual(snapshots.first?.label, "Before cleanup")
        XCTAssertEqual(snapshots.first?.category(named: "Developer")?.bytes, 42_000_000_000)
    }

    func testCleanupLogFrom15Loads() throws {
        try write("""
        [{"bytes":500000000,"date":"2026-11-12T09:05:00Z","detail":"Moved 3 items to the Trash","id":"0B5C1D3E-7A43-4B0E-9B8C-1D2E3F4A5B6C",
          "outcome":"trashed","title":"App caches"},
         {"bytes":0,"date":"2026-11-12T09:06:00Z","detail":"In use","id":"1B5C1D3E-7A43-4B0E-9B8C-1D2E3F4A5B6C","outcome":"failed","title":"Logs"}]
        """, "cleanup-log.json")
        let log = HistoryStore(directory: dir).loadLog()
        XCTAssertEqual(log.map(\.title), ["Logs", "App caches"])
        XCTAssertEqual(log.last?.outcome, .trashed)
    }

    func testLastFindingsFrom15Load() throws {
        try write("""
        {"date":"2026-11-12T09:00:00Z","profile":["caches"],"findings":[
          {"action":{"trash":{}},"bytes":10,"detail":"d","facts":[{"kind":"good","label":"Undo","value":"From the Trash"}],"id":"caches",
           "items":[{"bytes":10,"lastUsed":"2026-10-01T00:00:00Z","path":"/Users/sample/Library/Caches/x","quickSafe":true,"selectedByDefault":true}],
           "quickClean":true,"quitApps":[],"revealPath":"/Users/sample/Library/Caches","symbol":"folder","tier":"safe","title":"Caches"},
          {"action":{"command":{"args":["cleanup"],"tool":"/usr/local/bin/brew"}},"bytes":5,"detail":"d","facts":[],"id":"brew","items":[],
           "quickClean":false,"quitApps":[],"symbol":"mug","tier":"review","title":"Homebrew"}]}
        """, "last-findings.json")
        let cached = try XCTUnwrap(HistoryStore(directory: dir).loadFindings())
        XCTAssertEqual(cached.findings.map(\.action), [.trash, .command(tool: "/usr/local/bin/brew", args: ["cleanup"])])
        XCTAssertEqual(cached.profile, ["caches"])
    }
}
