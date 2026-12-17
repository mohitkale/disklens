#if os(macOS)
@testable import DiskLensCore
import PDFKit
import XCTest

final class CheckupTests: XCTestCase {
    private let gb: Int64 = 1_000_000_000
    private let now = Date()

    private func healthy() -> CheckupFacts {
        var f = CheckupFacts()
        f.date = now
        f.free = 200 * gb; f.capacity = 500 * gb
        f.drive = drive(3)
        f.hasBattery = true
        f.battery = BatteryInfo(capacityPercent: 88, cycles: 640, condition: .normal)
        f.backup = BackupInfo(setup: .on, last: now.addingTimeInterval(-3600))
        f.updates = UpdateInfo(waiting: [], lastCheck: now.addingTimeInterval(-3600))
        f.fileVaultOn = true; f.firewallOn = true; f.startupGone = 0; f.leftoverBytes = 0
        return f
    }

    private func drive(_ used: Int?, smart: String? = "Verified", errors: Int = 0) -> DiskHealth {
        DiskHealth(smartStatus: smart, model: "SSD SERIAL123", percentUsed: used, availableSpare: used == nil ? nil : 100, spareThreshold: 10, temperatureC: 30, powerOnHours: 1,
                   bytesWritten: 1, bytesRead: 1, unsafeShutdowns: 0, mediaErrors: errors, criticalWarning: 0)
    }

    private func item(_ kind: CheckItem.Kind, _ change: (inout CheckupFacts) -> Void) -> CheckItem? {
        var f = healthy()
        change(&f)
        return CheckupReport(f).items.first { $0.kind == kind }
    }

    func testHealthyMacIsFineAndEveryItemAnswersTheFourQuestions() {
        let r = CheckupReport(healthy())
        XCTAssertEqual(r.headline, "Your Mac is fine")
        XCTAssertEqual(Set(r.items.map(\.kind)), Set(CheckItem.Kind.allCases))
        XCTAssertTrue(r.items.allSatisfy { $0.status == .good }, "\(r.items.filter { $0.status != .good })")
        for report in [r, CheckupReport(CheckupFacts())] {
            for i in report.items { for s in [i.what, i.matters, i.action, i.basis] { XCTAssertTrue(s.count > 5 && s.hasSuffix("."), "\(i.kind): \(s)") } }
        }
    }

    func testNothingReadableIsNeverCalledFine() {
        let r = CheckupReport(CheckupFacts())
        XCTAssertTrue(r.items.allSatisfy { $0.status == .unknown }, "\(r.items.filter { $0.status != .unknown })")
        XCTAssertFalse(r.headline.contains("fine"))
        XCTAssertEqual(r.subline, "9 couldn't be checked.")
    }

    func testEachCheckInItsBadState() {
        XCTAssertEqual(item(.storage) { $0.free = 8 * self.gb }?.status, .needsYou)
        XCTAssertEqual(item(.storage) { $0.free = 45 * self.gb }?.status, .worthDoing)
        XCTAssertEqual(item(.storage) { $0.daysUntilFull = 20 }?.status, .worthDoing)
        XCTAssertEqual(item(.storage) { $0.safeToClean = 9 * self.gb; $0.free = 8 * self.gb }?.action, "9.0 GB can be cleaned safely: see Clean Up.")
        XCTAssertEqual(item(.drive) { $0.drive = self.drive(95) }?.status, .worthDoing)
        XCTAssertEqual(item(.drive) { $0.drive = self.drive(5, errors: 2) }?.status, .worthDoing)
        XCTAssertEqual(item(.drive) { $0.drive = self.drive(5, smart: "Failing") }?.status, .needsYou)
        XCTAssertEqual(item(.battery) { $0.battery = BatteryInfo(capacityPercent: 67, cycles: 1540, condition: .service) }?.status, .needsYou)
        XCTAssertEqual(item(.battery) { $0.battery = BatteryInfo(capacityPercent: 74, cycles: 900, condition: .normal) }?.status, .worthDoing)
        XCTAssertEqual(item(.backup) { $0.backup = BackupInfo(setup: .off, last: nil) }?.status, .needsYou)
        XCTAssertEqual(item(.updates) { $0.updates = UpdateInfo(waiting: ["macOS 26.7.4"], lastCheck: self.now) }?.what, "macOS 26.7.4 is ready to install.")
        XCTAssertEqual(item(.updates) { $0.updates = UpdateInfo(waiting: [], lastCheck: self.now.addingTimeInterval(-40 * 86_400)) }?.status, .worthDoing)
        XCTAssertEqual(item(.fileVault) { $0.fileVaultOn = false }?.status, .worthDoing)
        XCTAssertEqual(item(.firewall) { $0.firewallOn = false }?.status, .worthDoing)
        XCTAssertEqual(item(.startup) { $0.startupGone = 2 }?.what, "2 startup items have lost their app.")
        XCTAssertEqual(item(.leftovers) { $0.leftoverBytes = 6 * self.gb }?.status, .worthDoing)
    }

    func testUnsureStatesStayUnsure() {
        XCTAssertEqual(item(.drive) { $0.drive = self.drive(nil, smart: "Not Supported") }?.status, .unknown)
        XCTAssertEqual(item(.drive) { $0.drive = self.drive(nil) }?.status, .good, "macOS's own check is enough")
        XCTAssertEqual(item(.backup) { $0.backup = BackupInfo(setup: .on, last: nil) }?.status, .unknown)
        XCTAssertEqual(item(.backup) { $0.backup = BackupInfo(setup: .unknown, last: nil) }?.status, .unknown)
        XCTAssertNil(item(.battery) { $0.hasBattery = false; $0.battery = nil }, "a Mac without a battery has nothing to check")
    }

    func testMostImportantFirstAndHeadlineCounts() {
        var f = healthy()
        f.firewallOn = nil
        f.leftoverBytes = 6 * gb
        f.backup = BackupInfo(setup: .on, last: now.addingTimeInterval(-23 * 86_400))
        f.battery = BatteryInfo(capacityPercent: 60, cycles: 1200, condition: .service)
        let r = CheckupReport(f)
        XCTAssertEqual(r.headline, "2 things need you")
        XCTAssertEqual(r.items.prefix(4).map(\.kind), [.battery, .backup, .leftovers, .firewall])
        let backup = r.items.first { $0.kind == .backup }!
        XCTAssertEqual(backup.what, "Your last backup was 23 days ago.")
        XCTAssertTrue(backup.matters.hasPrefix("If the drive failed today, you would lose everything since "))
    }

    func testReadsBatteryOnIntelAndAppleSilicon() {
        let intel = BatteryInfo.parse(registry: ["AppleRawMaxCapacity": 5928, "DesignCapacity": 8790, "CycleCount": 1540, "MaxCapacity": 5928],
                                      profile: #"{"SPPowerDataType":[{"sppower_battery_health_info":{"sppower_battery_cycle_count":1540,"sppower_battery_health":"Check Battery"}}]}"#)
        XCTAssertEqual(intel, BatteryInfo(capacityPercent: 67, cycles: 1540, condition: .service))
        let silicon = BatteryInfo.parse(registry: ["MaxCapacity": 100, "CycleCount": 210, "BatteryData": ["DesignCapacity": 6000]],
                                        profile: #"{"SPPowerDataType":[{"sppower_battery_health_info":{"sppower_battery_health":"Good","sppower_battery_health_maximum_capacity":"91%"}}]}"#)
        XCTAssertEqual(silicon, BatteryInfo(capacityPercent: 91, cycles: 210, condition: .normal))
        XCTAssertNil(BatteryInfo.parse(registry: ["MaxCapacity": 100, "DesignCapacity": 6000], profile: "").capacityPercent, "a bare 100 is a percentage, not mAh")
    }

    func testSettingsText() {
        XCTAssertEqual(CheckupFacts.fileVault("FileVault is On."), true)
        XCTAssertEqual(CheckupFacts.fileVault("FileVault is Off."), false)
        XCTAssertNil(CheckupFacts.fileVault("Error"))
        XCTAssertEqual(CheckupFacts.firewall("Firewall is disabled. (State = 0)"), false)
        XCTAssertEqual(CheckupFacts.firewall("Firewall is enabled. (State = 1)"), true)
        XCTAssertNil(CheckupFacts.firewall(""))
        XCTAssertEqual(BackupInfo.lastBackup(["Destinations": [["SnapshotDates": [Date(timeIntervalSince1970: 5), Date(timeIntervalSince1970: 9)]]]]), Date(timeIntervalSince1970: 9))
    }

    func testHealthHistory() {
        func r(_ daysAgo: Double, battery: Int? = nil, wear: Int? = 6, tb: Double) -> HealthReading {
            HealthReading(date: now.addingTimeInterval(-daysAgo * 86_400), batteryPercent: battery, batteryCycles: nil, driveWearPercent: wear, bytesWritten: Int64(tb * 1e12), free: 1)
        }
        XCTAssertTrue(HealthTrend.driveSentence([r(3, tb: 60), r(0, tb: 60.1)]).contains("about two weeks"))
        let steady = HealthTrend.driveSentence([r(60, tb: 57.6), r(0, tb: 60)])
        XCTAssertEqual(steady, "You write about 1.2 TB a month. At that pace your drive should last well over 10 years.")
        XCTAssertTrue(HealthTrend.driveSentence([r(60, wear: 95, tb: 100), r(0, wear: 95, tb: 110)]).contains("within a year"))
        XCTAssertTrue(HealthTrend.driveSentence([r(60, wear: 0, tb: 1), r(0, wear: 0, tb: 2)]).contains("no wear yet"))
        XCTAssertTrue(HealthTrend.driveSentence([HealthReading(date: now, batteryPercent: nil, batteryCycles: nil, driveWearPercent: nil, bytesWritten: nil, free: 1)]).contains("doesn't say"))
        XCTAssertNil(HealthTrend.batterySentence([r(0, tb: 1)]))
        XCTAssertTrue(HealthTrend.batterySentence([r(90, battery: 91, tb: 1), r(0, battery: 86, tb: 1)])!.hasPrefix("Your battery went from 91% to 86%"))
        XCTAssertTrue(HealthTrend.batterySentence([r(90, battery: 91, tb: 1), r(0, battery: 90, tb: 1)])!.contains("held steady"))
        // One reading a day, and the last of each month.
        let day = Calendar.current.startOfDay(for: now).addingTimeInterval(3600)
        let one = HealthReading(date: day, batteryPercent: 90, batteryCycles: 1, driveWearPercent: 1, bytesWritten: 1, free: 1)
        let two = HealthReading(date: day.addingTimeInterval(60), batteryPercent: 89, batteryCycles: 1, driveWearPercent: 1, bytesWritten: 1, free: 1)
        XCTAssertEqual(HealthTrend.adding(two, to: [one]), [two])
        XCTAssertEqual(HealthTrend.byMonth([one, two]), [two])
    }

    func testWhatsSlowingMyMac() {
        let ps = """
          10 120.0 2000000 /Applications/Big App.app/Contents/MacOS/Big App
          11  60,0 1000000 /Applications/Big App.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper
          12  10.0  500000 /System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer
          13   1.0  100000 /System/Library/CoreServices/Spotlight.app/Contents/MacOS/Spotlight
          99  90.0  100000 /Applications/DiskLens.app/Contents/MacOS/DiskLens
        """
        let apps = LoadReport.parse(ps, excluding: 99)
        XCTAssertEqual(apps.map(\.name), ["Big App", "WindowServer", "Spotlight"])
        XCTAssertEqual(apps[0].cores, 1.8, accuracy: 0.001)
        XCTAssertEqual(apps[0].memory, 3_000_000 * 1024)
        XCTAssertNotNil(apps[1].explanation)
        XCTAssertNil(apps[2].path, "macOS's own apps can't be quit from here")
        func report(_ a: [AppLoad], cores: Int = 8, pressure: LoadReport.Pressure? = .normal, hot: Bool = false) -> LoadReport {
            LoadReport(apps: a, cores: cores, memory: 16 * gb, pressure: pressure, hot: hot)
        }
        XCTAssertEqual(report(apps).headline, "Big App is busy, but your Mac has plenty of power left")
        XCTAssertEqual(report(apps, cores: 2).headline, "Big App is working your Mac hard right now")
        XCTAssertEqual(report(apps, pressure: .critical).headline, "Your Mac is short of memory right now")
        XCTAssertEqual(report([], hot: true).headline, "Your Mac is hot, so macOS has slowed it down to cool off")
        XCTAssertEqual(report([]).headline, "Nothing is slowing your Mac right now")
        XCTAssertTrue(report(apps, pressure: nil).details.contains("Couldn't read whether memory is short."))
    }

    func testReminders() {
        let old = BackupInfo(setup: .on, last: now.addingTimeInterval(-23 * 86_400))
        XCTAssertEqual(Reminders.backupMessage(old, lastReminder: nil, now: now)?.title, "Your last backup was 23 days ago")
        XCTAssertNil(Reminders.backupMessage(old, lastReminder: now.addingTimeInterval(-86_400), now: now))
        XCTAssertNotNil(Reminders.backupMessage(old, lastReminder: now.addingTimeInterval(-4 * 86_400), now: now))
        XCTAssertNil(Reminders.backupMessage(BackupInfo(setup: .on, last: now.addingTimeInterval(-5 * 86_400)), lastReminder: nil, now: now))
        XCTAssertNil(Reminders.backupMessage(BackupInfo(setup: .unknown, last: nil), lastReminder: nil, now: now), "no nagging when it can't be read")
        XCTAssertFalse(Reminders.scanIsDue(.off, last: nil, now: now))
        XCTAssertTrue(Reminders.scanIsDue(.daily, last: nil, now: now))
        XCTAssertFalse(Reminders.scanIsDue(.weekly, last: now.addingTimeInterval(-2 * 86_400), now: now))
    }

    func testPDFHasTheAnswersButNoNamesOrSerials() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("checkup-\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let report = CheckupReport(healthy())
        XCTAssertTrue(CheckupPDF.write(report, to: url))
        let doc = try XCTUnwrap(PDFDocument(url: url))
        let text = try XCTUnwrap(doc.string).replacingOccurrences(of: "\n", with: " ")
        XCTAssertTrue(text.contains("Your Mac is fine"))
        for i in report.items { XCTAssertTrue(text.contains(i.title), i.title) }
        for secret in ["SERIAL123", NSUserName(), NSFullUserName(), Host.current().localizedName ?? "-none-"] { XCTAssertFalse(text.contains(secret), "leaks \(secret)") }
        XCTAssertNil((doc.documentAttributes ?? [:])[PDFDocumentAttribute.authorAttribute])
        XCTAssertTrue(CheckupPDF.write(report, macName: "My Test Mac", to: url))
        XCTAssertTrue(PDFDocument(url: url)?.string?.contains("My Test Mac") == true)
    }
}
#endif
