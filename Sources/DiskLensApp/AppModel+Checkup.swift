import AppKit
import DiskLensCore
import Foundation
import UserNotifications

extension AppModel {
    var checkup: CheckupReport? { checkupFacts.map(CheckupReport.init) }

    /// Looks at everything, changes nothing.
    func runCheckup() async {
        guard checkupProgress == nil, !DemoData.isEnabled else { return }
        checkupProgress = "Starting"
        var facts = await CheckupFacts.read { step in
            Task { @MainActor [weak self] in if self?.checkupProgress != nil { self?.checkupProgress = step } }
        }
        // Only quote a scan that's recent enough to still be true.
        if !findings.isEmpty, !findingsAreStale { facts.safeToClean = reclaimable(.safe) }
        facts.daysUntilFull = daysUntilFull
        diskHealth = facts.drive
        checkupFacts = facts
        checkupProgress = nil
        recordHealth(battery: facts.battery, drive: facts.drive)
    }

    func perform(_ kind: CheckItem.Kind) {
        switch kind {
        case .storage: section = .cleanup
        case .drive: break
        case .battery: openSettings("com.apple.Battery-Settings.extension")
        case .backup: openSettings("com.apple.Time-Machine-Settings.extension")
        case .updates: openSettings("com.apple.Software-Update-Settings.extension")
        case .fileVault: openSettings("com.apple.settings.PrivacySecurity.extension?FileVault")
        case .firewall: openSettings("com.apple.Network-Settings.extension?Firewall")
        case .startup: appsTab = .startup; section = .apps
        case .leftovers: appsTab = .leftovers; section = .apps
        }
    }

    static func actionLabel(_ kind: CheckItem.Kind) -> String? {
        switch kind {
        case .storage: "See Clean Up"
        case .drive: nil
        case .startup: "See Startup Items"
        case .leftovers: "See Leftovers"
        default: "Open Settings"
        }
    }

    private func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(url) }
    }

    func saveCheckupPDF() {
        guard let report = checkup else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "Mac checkup \(report.date.formatted(.iso8601.year().month().day())).pdf"
        panel.message = "The report has no serial numbers. This Mac's name is left out unless you add it."
        let box = NSButton(checkboxWithTitle: "Include this Mac's name", target: nil, action: nil)
        box.state = .off
        box.frame.origin = NSPoint(x: 20, y: 10)
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 38))
        holder.addSubview(box)
        panel.accessoryView = holder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if CheckupPDF.write(report, macName: box.state == .on ? Host.current().localizedName : nil, to: url) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            let alert = NSAlert()
            alert.messageText = "Couldn't save the report"
            alert.informativeText = "Check that you can save files in that folder, or choose another one."
            alert.runModal()
        }
    }

    // MARK: Health over time

    func recordHealth(battery: BatteryInfo?, drive: DiskHealth?) {
        guard !DemoData.isEnabled else { return }
        let r = HealthReading(date: Date(), batteryPercent: battery?.capacityPercent, batteryCycles: battery?.cycles,
                              driveWearPercent: drive?.percentUsed, bytesWritten: drive?.bytesWritten, free: DiskMeasure.freeBytes())
        healthReadings = HealthTrend.adding(r, to: healthReadings)
        saveHealthReadings()
    }

    /// One reading a day while DiskLens is open.
    func recordHealthIfDue() async {
        if let last = healthReadings.last?.date, Calendar.current.isDateInToday(last) { return }
        let battery = await BatteryInfo.read().info
        recordHealth(battery: battery, drive: await DiskHealth.read())
    }

    // MARK: What's slowing my Mac

    func refreshLoad() async {
        guard !DemoData.isEnabled else { return }
        load = await LoadReport.read()
    }

    /// Asks first, then asks the app to quit the normal way, so it can offer to save open work.
    func quit(_ app: AppLoad) {
        guard let path = app.path, !DemoData.isEnabled else { return }
        let running = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == path }
        guard !running.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = "Quit \(app.name)?"
        alert.informativeText = "\(app.name) closes the normal way and can ask you to save open work first. DiskLens never forces an app to quit."
        alert.addButton(withTitle: "Quit \(app.name)")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        running.forEach { $0.terminate() }
        Task {
            try? await Task.sleep(for: .seconds(3))
            await refreshLoad()
        }
    }

    func canQuit(_ app: AppLoad) -> Bool {
        guard let path = app.path else { return false }
        if DemoData.isEnabled { return true }
        return path != Bundle.main.bundlePath && path != "/System/Library/CoreServices/Finder.app"
            && NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.path == path && $0.activationPolicy == .regular }
    }

    // MARK: Reminders and scheduled Quick Scans

    func sendBackupReminderIfDue() async {
        let d = UserDefaults.standard
        guard Prefs.isBundled, d.bool(forKey: Prefs.backupReminder) else { return }
        let last = d.object(forKey: Prefs.lastBackupReminder) as? Date
        guard let m = Reminders.backupMessage(await BackupInfo.read(), lastReminder: last) else { return }
        d.set(Date(), forKey: Prefs.lastBackupReminder)
        await notify("backup-reminder", m.title, m.body)
    }

    /// Looks for caches and leftovers. It only tells you; nothing is cleaned.
    func quickScanIfDue() async {
        let d = UserDefaults.standard
        let every = Reminders.ScanEvery(rawValue: d.string(forKey: Prefs.quickScanEvery) ?? "") ?? .off
        guard Prefs.isBundled, plan == nil, !isBusy, Reminders.scanIsDue(every, last: d.object(forKey: Prefs.lastQuickScan) as? Date) else { return }
        d.set(Date(), forKey: Prefs.lastQuickScan)
        let bytes = await quickScanOnly()
        guard bytes > 500_000_000 else { return }
        await notify("quick-scan", "\(ByteFormat.string(bytes)) is safe to clean", "Found by your \(every.rawValue) Quick Scan. Nothing was cleaned: open DiskLens and choose Quick Clean to review it.")
    }

    func notify(_ id: String, _ title: String, _ body: String) async {
        guard Prefs.isBundled else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}
