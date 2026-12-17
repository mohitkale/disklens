import AppKit
import DiskLensCore
import ServiceManagement
import SwiftUI
import UserNotifications

/// Settings keys, shared by the Settings window, the menu bar extra and the low-space monitor.
enum Prefs {
    static let showMenuBar = "showMenuBar"
    static let lowSpaceAlerts = "lowSpaceAlerts"
    static let lowSpaceGB = "lowSpaceGB"
    static let lastLowSpaceAlert = "lastLowSpaceAlert"
    static let servicesLevel = "servicesLevel"
    static let weeklyDigest = "weeklyDigest"
    static let lastDigest = "lastDigest"
    static let lastDigestFree = "lastDigestFree"
    static let backupReminder = "backupReminder"
    static let lastBackupReminder = "lastBackupReminder"
    static let quickScanEvery = "quickScanEvery"
    static let lastQuickScan = "lastQuickScan"
    static let launcherKey = "launcherKey"

    /// Notifications and login items need a real app bundle (not `swift run`).
    static var isBundled: Bool { Bundle.main.bundleURL.pathExtension == "app" }
}

// MARK: - Finder ▸ Services ▸ Make Private Copy (DiskLens)

/// Right-click files in Finder → Services → "Make Private Copy (DiskLens)": saves "name (clean).ext" next to each,
/// without location (and, by default, camera, serial numbers and names). The originals are never changed.
final class ServiceProvider: NSObject {
    static let shared = ServiceProvider()

    @objc func makePrivateCopy(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = (pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else {
            error.pointee = "Select photos, videos, PDFs or Office files in Finder first." as NSString
            return
        }
        let level: MetadataCleaner.Level = UserDefaults.standard.string(forKey: Prefs.servicesLevel) == MetadataCleaner.Level.location.rawValue
            ? .location : .identifying
        Task { @MainActor in
            var made: [URL] = []
            var problems: [String] = []
            for url in urls {
                guard let report = await MetadataInspector.inspect(url.path) else {
                    problems.append("\(url.lastPathComponent): not a photo, video, PDF or Office file")
                    continue
                }
                let result = await MetadataCleaner.clean(report, level: level, mode: .saveCopy)
                if let out = result.output, result.ok { made.append(URL(fileURLWithPath: out)) } else { problems.append("\(url.lastPathComponent): \(result.message)") }
            }
            if !made.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(made) }
            if !problems.isEmpty {
                let alert = NSAlert()
                alert.messageText = made.isEmpty ? "No private copies were made" : "Some files were skipped"
                alert.informativeText = problems.prefix(8).joined(separator: "\n")
                alert.runModal()
            }
        }
    }
}

extension ServiceProvider {
    private func files(_ pboard: NSPasteboard) -> [URL] { (pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? [] }

    @MainActor private func say(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    /// Services → "Make Smaller Copy (DiskLens)": checked copies next to the originals.
    @objc func makeSmaller(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = files(pboard)
        Task { @MainActor in
            let job = JobCenter.shared.start("Make smaller: \(Tool.describe(urls.map(\.path)))", "arrow.down.right.and.arrow.up.left")
            var results: [(ok: Bool, output: String?, message: String)] = []
            for (i, u) in urls.enumerated() {
                let r = await QuickActions.smaller(u)
                results.append((r.url != nil, r.url?.path, r.message))
                JobCenter.shared.update(job, Double(i + 1) / Double(urls.count))
            }
            JobCenter.shared.finish(job, results: results)
            let made = results.compactMap(\.output)
            if !made.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(made.map { URL(fileURLWithPath: $0) }) }
            let bad = zip(urls, results).filter { !$0.1.ok }.map { "\($0.0.lastPathComponent): \($0.1.message)" }
            if !bad.isEmpty { say(made.isEmpty ? "No smaller copies were made" : "Some files were left as they are", bad.prefix(8).joined(separator: "\n")) }
        }
    }

    /// Services → "Convert (DiskLens)" opens Convert & Resize with the files; "DiskLens Tools" shows everything that suits them.
    @objc func convertFiles(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let paths = files(pboard).map(\.path)
        Task { @MainActor in LauncherPanel.shared.model.files = paths; LauncherPanel.shared.run(.convert) }
    }

    @objc func showTools(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let paths = files(pboard).map(\.path)
        Task { @MainActor in LauncherPanel.shared.show(files: paths) }
    }

    @objc func copyPictureText(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = files(pboard)
        Task { @MainActor in
            let text = await Task.detached { urls.compactMap { MediaLibrary.thumbnail($0.path, maxPixels: 6000) }.map(PictureTools.text).filter { !$0.isEmpty }.joined(separator: "\n\n") }.value
            guard !text.isEmpty else { say("No text was found", "Nothing was copied. The text may be too small or blurred to read."); return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            say("Text copied", String(text.prefix(300)) + (text.count > 300 ? "…" : ""))
        }
    }
}

// MARK: - Low-space monitor

@MainActor
extension AppModel {
    /// Keeps the menu bar's free-space figure fresh and posts a local notification when space runs low
    /// (at most once a day). Reads one number from the file system; never scans.
    func startMonitoring() {
        guard !DemoData.isEnabled, !isMonitoring else { return }
        isMonitoring = true
        Task { await refreshHealth() }
        Task { [weak self] in
            var minutes = 0
            while !Task.isCancelled {
                guard let self else { return }
                let free = DiskMeasure.freeBytes()
                self.liveFree = free
                self.checkLowSpace(free)
                await self.sendDigestIfDue()
                // Hourly, and not in the first minute, so opening DiskLens stays light.
                if minutes % 60 == 2 {
                    await self.recordHealthIfDue()
                    await self.sendBackupReminderIfDue()
                    await self.quickScanIfDue()
                }
                // Watched folders are measured hourly (du can take a while on big folders).
                minutes += 1
                if minutes % 60 == 1 && !self.watchedFolders.isEmpty { await self.checkWatchedFolders() }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func checkLowSpace(_ free: Int64) {
        let d = UserDefaults.standard
        guard Prefs.isBundled, d.bool(forKey: Prefs.lowSpaceAlerts) else { return }
        let gb = d.integer(forKey: Prefs.lowSpaceGB) == 0 ? 20 : d.integer(forKey: Prefs.lowSpaceGB)
        guard free < Int64(gb) * 1_000_000_000 else { return }
        let last = d.double(forKey: Prefs.lastLowSpaceAlert)
        guard Date().timeIntervalSince1970 - last > 86_400 else { return }
        d.set(Date().timeIntervalSince1970, forKey: Prefs.lastLowSpaceAlert)
        let content = UNMutableNotificationContent()
        content.title = "Only \(ByteFormat.string(free)) free on \(volumeName)"
        content.body = "Open DiskLens to see what's using the space. Quick Clean shows what it would remove before anything happens."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "low-space", content: content, trigger: nil))
    }
}

// MARK: - Settings

struct SettingsView: View {
    @AppStorage(Prefs.showMenuBar) private var showMenuBar = true
    @AppStorage(Prefs.lowSpaceAlerts) private var lowSpaceAlerts = false
    @AppStorage(Prefs.lowSpaceGB) private var lowSpaceGB = 20
    @AppStorage(Prefs.servicesLevel) private var servicesLevel = MetadataCleaner.Level.identifying.rawValue
    @AppStorage(Prefs.weeklyDigest) private var weeklyDigest = false
    @AppStorage(Prefs.backupReminder) private var backupReminder = false
    @AppStorage(Prefs.quickScanEvery) private var quickScanEvery = Reminders.ScanEvery.off.rawValue
    @AppStorage(Prefs.launcherKey) private var launcherKey = HotKey.Choice.controlOptionD.rawValue
    @State private var launcherTaken = false
    @State private var openAtLogin = Prefs.isBundled && SMAppService.mainApp.status == .enabled
    @State private var loginMessage: String?
    @State private var notificationsDenied = false

    var body: some View {
        Form {
            Section("Menu bar") {
                Toggle("Show free space in the menu bar", isOn: $showMenuBar)
                    .help("A small drive icon with how much space is free, plus Quick Clean and Scan Now")
                Toggle("Open DiskLens when you log in", isOn: $openAtLogin)
                    .disabled(!Prefs.isBundled)
                    .onChange(of: openAtLogin) { _, on in setOpenAtLogin(on) }
                    .help("Starts DiskLens quietly at login so the menu bar figure and low-space alerts work")
                if let loginMessage { Text(loginMessage).font(.caption).foregroundStyle(.secondary) }
            }
            Section("Launcher") {
                Picker("Find a tool from anywhere", selection: $launcherKey) { ForEach(HotKey.Choice.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) } }
                    .onChange(of: launcherKey) { _, v in launcherTaken = !HotKey.shared.set(HotKey.Choice(rawValue: v) ?? .off) }
                if launcherTaken { Text("Another app already uses this shortcut. Choose a different one.").font(.caption).foregroundStyle(Theme.review) }
                Text("Press it in any app, type a word like “shrink” or “blur”, and press Return. DiskLens has to be open, in a window or in the menu bar. Inside DiskLens it's ⌘L.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("Notifications") {
                Toggle("Notify me when free space is low", isOn: $lowSpaceAlerts)
                    .disabled(!Prefs.isBundled)
                    .onChange(of: lowSpaceAlerts) { _, on in if on { requestNotifications() } }
                Picker("When free space drops below", selection: $lowSpaceGB) {
                    ForEach([10, 20, 30, 50, 100], id: \.self) { Text("\($0) GB").tag($0) }
                }
                .disabled(!lowSpaceAlerts)
                Text("Checked once a minute while DiskLens is open (in the menu bar or a window), and at most one notification a day. Nothing is ever cleaned automatically.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Weekly summary notification", isOn: $weeklyDigest)
                    .disabled(!Prefs.isBundled)
                    .onChange(of: weeklyDigest) { _, on in if on { requestNotifications() } }
                    .help("Once a week: free space, how it changed, and what's safe to clean from your last scan. Nothing is cleaned automatically.")
                Toggle("Remind me when my last backup is over a week old", isOn: $backupReminder)
                    .disabled(!Prefs.isBundled)
                    .onChange(of: backupReminder) { _, on in if on { requestNotifications() } }
                    .help("Looks at when Time Machine last finished. Reminds you every three days until it catches up.")
                Picker("Quick Scan by itself", selection: $quickScanEvery) {
                    Text("Never").tag(Reminders.ScanEvery.off.rawValue)
                    Text("Every day").tag(Reminders.ScanEvery.daily.rawValue)
                    Text("Every week").tag(Reminders.ScanEvery.weekly.rawValue)
                }
                .disabled(!Prefs.isBundled)
                .onChange(of: quickScanEvery) { _, v in if v != Reminders.ScanEvery.off.rawValue { requestNotifications() } }
                .help("While DiskLens is open. It only tells you what's safe to clean; it never cleans by itself.")
                Text("Watched folders (Health) also notify you here when one grows past the size you set.")
                    .font(.caption).foregroundStyle(.secondary)
                if notificationsDenied {
                    Text("Notifications are turned off for DiskLens in System Settings → Notifications.").font(.caption).foregroundStyle(Theme.review)
                }
            }
            Section("Finder services") {
                Picker("“Make Private Copy” removes", selection: $servicesLevel) {
                    Text("Location only").tag(MetadataCleaner.Level.location.rawValue)
                    Text("Location, camera, serial numbers and names").tag(MetadataCleaner.Level.identifying.rawValue)
                }
                Text("In Finder, select photos, videos, PDFs or Office files, right-click and choose Services → Make Private Copy (DiskLens). A clean copy is saved next to each; the original is not changed. Make Smaller Copy, Convert, Copy Text from Picture and DiskLens Tools are in the same menu. If they don't appear, enable them in System Settings → Keyboard → Keyboard Shortcuts → Services.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("Privacy") {
                Label("DiskLens never connects to the internet and has no accounts, analytics or AI services. Everything is read and changed on this Mac, and nothing is removed without your confirmation.",
                      systemImage: "lock.shield").font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginMessage = SMAppService.mainApp.status == .requiresApproval ? "Approve DiskLens in System Settings → General → Login Items." : nil
        } catch {
            loginMessage = "Couldn't change this: \(error.localizedDescription). Move DiskLens to Applications and try again."
            openAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private func requestNotifications() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            Task { @MainActor in
                notificationsDenied = !granted
                if !granted { lowSpaceAlerts = false; weeklyDigest = false; backupReminder = false; quickScanEvery = Reminders.ScanEvery.off.rawValue }
            }
        }
    }
}

// MARK: - Menu bar extra

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let free = model.liveFree ?? model.latest?.free ?? DiskMeasure.freeBytes()
        let capacity = model.latest?.capacity
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(ByteFormat.string(free)) free").font(.headline).monospacedDigit()
                    Text(capacity.map { "of \(ByteFormat.string($0)) on \(model.volumeName)" } ?? model.volumeName)
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            if let capacity, capacity > 0 {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary)
                        Capsule().fill(Theme.brand).frame(width: geo.size.width * CGFloat(1 - Double(free) / Double(capacity)))
                    }
                }
                .frame(height: 6)
            }
            if let last = model.lastFullScan {
                Text("Last full scan \(last.date.friendly) · \(ByteFormat.string(model.reclaimable(.safe))) safe to clean")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let grew = model.growthSinceLastScan.first {
                Text("Grew most since the last scan: \(grew.name) +\(ByteFormat.string(grew.bytes))").font(.caption).foregroundStyle(.secondary)
            }
            if model.recorder.isRecording {
                Button { model.recorder.togglePause() } label: { Label(model.recorder.isPaused ? "Resume Recording" : "Pause Recording", systemImage: model.recorder.isPaused ? "play.fill" : "pause.fill") }
                Button { Task { await model.recorder.stop() } } label: { Label("Stop Recording", systemImage: "stop.fill") }
                    .buttonStyle(SoftButtonStyle(tint: Theme.danger))
            }
            Toggle(isOn: Binding { model.awake.isOn } set: { $0 ? model.awake.start(minutes: model.awake.minutes) : model.awake.stop() }) {
                VStack(alignment: .leading, spacing: 0) { Text("Keep Awake"); if model.awake.isOn { Text(model.awake.label).font(.caption).foregroundStyle(.secondary) } }
            }
            .toggleStyle(.switch).controlSize(.small)
            HStack {
                Button("Find a Tool…") { LauncherPanel.shared.show() }.buttonStyle(.textLink)
                Spacer()
                Button("Capture Text") { model.captureText() }.buttonStyle(.textLink)
            }
            .font(.callout)
            Divider()
            HStack {
                Button { show(); Task { await model.quickClean() } } label: { Label("Quick Clean…", systemImage: "bolt.fill") }
                    .buttonStyle(SoftButtonStyle(tint: Theme.brandEnd)).disabled(model.isBusy)
                    .help("Quick Scan, then review what it would clean. Nothing happens until you confirm.")
                Button { show(); Task { await model.scan() } } label: { Label("Scan Now", systemImage: "magnifyingglass") }
                    .buttonStyle(GradientButtonStyle()).disabled(model.isBusy)
            }
            Divider()
            HStack {
                Button("Open DiskLens") { show() }.buttonStyle(.textLink)
                Spacer()
                Button("Settings…") { NSApp.activate(); openSettings() }.buttonStyle(.textLink)
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.textLink)
            }
            .font(.callout)
        }
        .padding(14)
        .frame(width: 300)
    }

    private func show() {
        NSApp.activate()
        if !NSApp.windows.contains(where: { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible }) { openWindow(id: "main") }
    }
}

struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let free = model.liveFree ?? model.latest?.free ?? 0
        HStack(spacing: 3) {
            if model.recorder.isRecording {
                Image(systemName: "record.circle.fill")
                Text(model.recorder.elapsed).monospacedDigit()
            } else {
                Image(systemName: "internaldrive")
                Text(ByteFormat.string(free)).monospacedDigit()
            }
        }
    }
}
