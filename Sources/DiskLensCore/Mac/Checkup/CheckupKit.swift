#if os(macOS)
import Foundation

// MARK: - Battery

public struct BatteryInfo: Hashable, Sendable {
    public enum Condition: Hashable, Sendable { case normal, service, unknown }

    /// How much it holds compared with new, in percent.
    public let capacityPercent: Int?
    public let cycles: Int?
    /// macOS's own verdict.
    public let condition: Condition

    public init(capacityPercent: Int?, cycles: Int?, condition: Condition) {
        self.capacityPercent = capacityPercent
        self.cycles = cycles
        self.condition = condition
    }

    /// What a healthy battery still holds after this many charges. Apple designs Mac laptop batteries to keep 80% at 1,000 cycles.
    public static func expectedPercent(cycles: Int) -> Int { max(50, 100 - Int((Double(cycles) / 1000 * 20).rounded())) }

    /// Reads the battery. `present` is false on Macs without one, nil when it couldn't be read.
    public static func read() async -> (present: Bool?, info: BatteryInfo?) {
        let r = await Shell.run("/usr/sbin/ioreg", ["-rn", "AppleSmartBattery", "-a"], timeout: 15)
        guard r.ok else { return (nil, nil) }
        guard let data = r.out.data(using: .utf8), !data.isEmpty,
              let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]], let b = list.first else { return (false, nil) }
        if b["BatteryInstalled"] as? Bool == false { return (false, nil) }
        let profile = await Shell.run("/usr/sbin/system_profiler", ["SPPowerDataType", "-json"], timeout: 30)
        return (true, parse(registry: b, profile: profile.out))
    }

    static func parse(registry b: [String: Any], profile: String) -> BatteryInfo {
        func number(_ k: String) -> Int? { (b[k] as? NSNumber)?.intValue ?? ((b["BatteryData"] as? [String: Any])?[k] as? NSNumber)?.intValue }
        var condition = Condition.unknown
        var percent: Int?
        if let json = (try? JSONSerialization.jsonObject(with: Data(profile.utf8))) as? [String: Any],
           let health = (json["SPPowerDataType"] as? [[String: Any]])?.compactMap({ $0["sppower_battery_health_info"] as? [String: Any] }).first {
            if let h = health["sppower_battery_health"] as? String { condition = h == "Good" || h == "Normal" ? .normal : .service }
            percent = (health["sppower_battery_health_maximum_capacity"] as? String).flatMap { Int($0.filter(\.isNumber)) }
        }
        if percent == nil, let design = number("DesignCapacity"), design > 500 {
            // MaxCapacity is a plain percentage on Apple silicon and mAh on Intel, so prefer the raw figures.
            let now = number("AppleRawMaxCapacity") ?? number("NominalChargeCapacity") ?? number("MaxCapacity").flatMap { $0 > 500 ? $0 : nil }
            percent = now.map { min(100, Int((Double($0) / Double(design) * 100).rounded())) }
        }
        return BatteryInfo(capacityPercent: percent, cycles: number("CycleCount"), condition: condition)
    }
}

// MARK: - What the checkup looks at

public struct BackupInfo: Hashable, Sendable {
    public enum Setup: Hashable, Sendable { case off, on, unknown }
    public let setup: Setup
    public let last: Date?

    public init(setup: Setup, last: Date?) {
        self.setup = setup
        self.last = last
    }

    public static func read() async -> BackupInfo {
        let r = await Shell.run("/usr/bin/tmutil", ["destinationinfo", "-X"], timeout: 20)
        let destinations = (try? PropertyListSerialization.propertyList(from: Data(r.out.utf8), format: nil) as? [String: Any])
        // With nothing set up, tmutil prints an empty list. Anything unreadable stays "couldn't check".
        let setup: Setup = destinations == nil ? .unknown : ((destinations?["Destinations"] as? [Any])?.isEmpty == false ? .on : .off)
        let prefs = NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.TimeMachine.plist") as? [String: Any]
        return BackupInfo(setup: setup, last: prefs.flatMap(lastBackup))
    }

    static func lastBackup(_ prefs: [String: Any]) -> Date? {
        (prefs["Destinations"] as? [[String: Any]] ?? []).flatMap { $0["SnapshotDates"] as? [Date] ?? [] }.max()
    }
}

public struct UpdateInfo: Hashable, Sendable {
    /// Names of updates macOS already found, e.g. "macOS 26.7.4".
    public let waiting: [String]
    public let lastCheck: Date?

    public init(waiting: [String], lastCheck: Date?) {
        self.waiting = waiting
        self.lastCheck = lastCheck
    }

    /// What macOS itself last found. DiskLens doesn't go online to look.
    public static func read(path: String = "/Library/Preferences/com.apple.SoftwareUpdate.plist") -> UpdateInfo? {
        guard let d = NSDictionary(contentsOfFile: path) as? [String: Any] else { return nil }
        let names = (d["RecommendedUpdates"] as? [[String: Any]] ?? []).compactMap { $0["Display Name"] as? String }
        return UpdateInfo(waiting: names, lastCheck: (d["LastSuccessfulDate"] as? Date) ?? (d["LastFullSuccessfulDate"] as? Date))
    }
}

/// Everything the checkup knows. nil means it couldn't be read.
public struct CheckupFacts: Sendable {
    public var date = Date()
    public var free: Int64?
    public var capacity: Int64?
    public var safeToClean: Int64?
    public var daysUntilFull: Int?
    public var drive: DiskHealth?
    public var hasBattery: Bool?
    public var battery: BatteryInfo?
    public var backup: BackupInfo?
    public var updates: UpdateInfo?
    public var fileVaultOn: Bool?
    public var firewallOn: Bool?
    public var startupGone: Int?
    public var leftoverBytes: Int64?

    public init() {}

    static func fileVault(_ text: String) -> Bool? {
        text.contains("FileVault is On") ? true : text.contains("FileVault is Off") ? false : nil
    }

    static func firewall(_ text: String) -> Bool? {
        let t = text.lowercased()
        return t.contains("disabled") ? false : t.contains("enabled") || t.contains("block all") || t.contains("blocking all") ? true : nil
    }

    /// Reads everything that doesn't need a full scan. Read-only, no admin rights, nothing online.
    public static func read(progress: @escaping @Sendable (String) -> Void = { _ in }) async -> CheckupFacts {
        var f = CheckupFacts()
        progress("Storage and drive")
        f.free = DiskMeasure.freeBytes()
        f.capacity = (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey]))?.volumeTotalCapacity.map(Int64.init)
        f.drive = await DiskHealth.read()
        progress("Battery")
        let b = await BatteryInfo.read()
        f.hasBattery = b.present
        f.battery = b.info
        progress("Backups and updates")
        f.backup = await BackupInfo.read()
        f.updates = UpdateInfo.read()
        progress("Security settings")
        f.fileVaultOn = fileVault(await Shell.run("/usr/bin/fdesetup", ["status"], timeout: 15).out)
        f.firewallOn = firewall(await Shell.run("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"], timeout: 15).out)
        progress("Apps and startup items")
        let apps = AppIndex.installedApps()
        f.startupGone = StartupInspector.items().filter { if case .gone = StartupInspector.owner(of: $0, apps: apps) { true } else { false } }.count
        f.leftoverBytes = await AppUninstaller.orphanedLeftovers(apps: apps).reduce(0) { $0 + $1.bytes }
        return f
    }
}

// MARK: - The report

public struct CheckItem: Identifiable, Hashable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case storage, drive, battery, backup, updates, fileVault, firewall, startup, leftovers
    }
    public enum Status: Int, Comparable, Sendable {
        /// Most important first.
        case needsYou, worthDoing, unknown, good
        public static func < (a: Status, b: Status) -> Bool { a.rawValue < b.rawValue }
        public var label: String {
            switch self {
            case .needsYou: "Needs you"
            case .worthDoing: "Worth doing"
            case .unknown: "Couldn't check"
            case .good: "Fine"
            }
        }
    }

    public var id: Kind { kind }
    public let kind: Kind
    public let status: Status
    /// What is it?
    public let what: String
    /// Does it matter?
    public let matters: String
    /// What can I do?
    public let action: String
    /// How sure are we?
    public let basis: String

    public var title: String {
        switch kind {
        case .storage: "Storage"
        case .drive: "Drive"
        case .battery: "Battery"
        case .backup: "Backups"
        case .updates: "macOS updates"
        case .fileVault: "FileVault"
        case .firewall: "Firewall"
        case .startup: "Startup items"
        case .leftovers: "Leftovers"
        }
    }
}

public struct CheckupReport: Sendable {
    public let date: Date
    public let items: [CheckItem]

    public init(_ f: CheckupFacts) {
        date = f.date
        let all = [Checkup.storage(f), Checkup.drive(f), Checkup.battery(f), Checkup.backup(f), Checkup.updates(f),
                   Checkup.fileVault(f), Checkup.firewall(f), Checkup.startup(f), Checkup.leftovers(f)].compactMap { $0 }
        // Stable: within a status, the order above is the order of importance.
        items = all.enumerated().sorted { ($0.element.status, $0.offset) < ($1.element.status, $1.offset) }.map(\.element)
    }

    public func count(_ s: CheckItem.Status) -> Int { items.filter { $0.status == s }.count }

    public var headline: String {
        let n = count(.needsYou)
        if n > 0 { return n == 1 ? "1 thing needs you" : "\(n) things need you" }
        // Only say "fine" outright when nothing important went unread.
        return count(.unknown) > 2 ? "No problems found, but some checks couldn't be read" : "Your Mac is fine"
    }

    public var subline: String {
        var parts: [String] = []
        let worth = count(.worthDoing), unknown = count(.unknown), good = count(.good)
        if good > 0 { parts.append("\(good) check\(good == 1 ? " is" : "s are") fine") }
        if worth > 0 { parts.append("\(worth) \(worth == 1 ? "is" : "are") worth doing when you have time") }
        if unknown > 0 { parts.append("\(unknown) couldn't be checked") }
        return parts.isEmpty ? "" : parts.joined(separator: ", ") + "."
    }
}

/// One function per check. Each writes its good, bad and "couldn't check" sentences.
public enum Checkup {
    static func when(_ d: Date) -> String {
        let time = d.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDateInToday(d) ? "today at \(time)" : "on \(day(d)) at \(time)"
    }
    static func day(_ d: Date) -> String { d.formatted(.dateTime.day().month(.wide)) }
    static func days(_ a: Date, _ b: Date) -> Int { max(0, Int(b.timeIntervalSince(a) / 86_400)) }

    static func unknown(_ kind: CheckItem.Kind, _ what: String, _ action: String) -> CheckItem {
        CheckItem(kind: kind, status: .unknown, what: what, matters: "This isn't a warning. DiskLens just can't tell you either way.", action: action,
                  basis: "Not available on this Mac right now.")
    }

    static func storage(_ f: CheckupFacts) -> CheckItem {
        guard let free = f.free, let cap = f.capacity, cap > 0 else {
            return unknown(.storage, "Couldn't read how much space is free.", "Look in System Settings → General → Storage.")
        }
        let share = Double(free) / Double(cap)
        let clean = f.safeToClean.flatMap { $0 > 500_000_000 ? "\(ByteFormat.string($0)) can be cleaned safely: see Clean Up." : nil }
        let what = "\(ByteFormat.string(free)) of \(ByteFormat.string(cap)) is free."
        let basis = "Read from the drive \(when(f.date))."
        if free < 10_000_000_000 || share < 0.05 {
            return CheckItem(kind: .storage, status: .needsYou, what: what, matters: "That's very little. macOS needs room to work, and updates may fail to install.",
                             action: clean ?? "Run a full scan to see what's using the space.", basis: basis)
        }
        if let d = f.daysUntilFull, d < 60 {
            return CheckItem(kind: .storage, status: .worthDoing, what: what, matters: "At the pace of your recent scans it fills up in about \(d) days.",
                             action: clean ?? "Run a full scan to see what's growing.", basis: basis)
        }
        if share < 0.1 {
            return CheckItem(kind: .storage, status: .worthDoing, what: what, matters: "That's getting tight. Macs run best with at least a tenth of the drive free.",
                             action: clean ?? "Run a full scan to see what's using the space.", basis: basis)
        }
        return CheckItem(kind: .storage, status: .good, what: what, matters: "That's plenty.", action: clean ?? "Nothing to do.", basis: basis)
    }

    static func drive(_ f: CheckupFacts) -> CheckItem {
        let d0 = f.drive
        // External and some older drives answer "Not Supported", which says nothing about their health.
        let smart = d0?.smartStatus?.lowercased() ?? ""
        guard let d = d0, d.percentUsed != nil || smart.contains("verified") || smart.contains("fail") else {
            return unknown(.drive, "The drive doesn't share a health report.", "Keep a backup, as with any drive.")
        }
        let basis = "Read from the drive's own health report \(when(f.date))."
        let worn = d.percentUsed.map { "Your drive has used \($0)% of the writing it was built for." }
        switch d.verdict {
        case .good:
            return CheckItem(kind: .drive, status: .good, what: worn ?? "macOS says your drive is healthy.", matters: "It reports no problems.", action: "Nothing to do.", basis: basis)
        case .watch:
            return CheckItem(kind: .drive, status: .worthDoing, what: worn ?? "Your drive reports some wear.",
                             matters: d.notes.last(where: { $0.contains("error") }) ?? "It still works, but it's past the point where trouble gets more likely.",
                             action: "Make sure your backup is recent, and check again in a month.", basis: basis)
        case .replace:
            return CheckItem(kind: .drive, status: .needsYou, what: "Your drive says it's failing.", matters: "It could stop working without more warning, and take your files with it.",
                             action: "Back up now, then have the drive replaced.", basis: basis)
        }
    }

    static func battery(_ f: CheckupFacts) -> CheckItem? {
        if f.hasBattery == false { return nil }
        guard let b = f.battery, b.capacityPercent != nil || b.condition != .unknown else {
            return unknown(.battery, "Couldn't read the battery.", "Look in System Settings → Battery → Battery Health.")
        }
        let what = b.capacityPercent.map { "Your battery holds \($0)% of what it did when new." } ?? "macOS doesn't say how much your battery holds."
        let basis = "Read from the battery itself, \(when(f.date))."
        let after = b.cycles.map { " after \($0.formatted()) charge cycles" } ?? ""
        if b.condition == .service {
            return CheckItem(kind: .battery, status: .needsYou, what: what, matters: "macOS recommends a service. It still works\(after), but it runs out sooner and the Mac may slow down or switch off early.",
                             action: "Have it replaced when it suits you. Until then, keep the charger handy.", basis: basis)
        }
        if let p = b.capacityPercent, p < 80 {
            return CheckItem(kind: .battery, status: .worthDoing, what: what, matters: "Below 80%, most people notice it runs out sooner.", action: "Consider a replacement if it bothers you. There's no rush.", basis: basis)
        }
        if let p = b.capacityPercent, let c = b.cycles, p < BatteryInfo.expectedPercent(cycles: c) - 8 {
            return CheckItem(kind: .battery, status: .good, what: what, matters: "That's a little low\(after), but macOS says it's normal.", action: "Nothing yet. Below 80%, consider a replacement.", basis: basis)
        }
        return CheckItem(kind: .battery, status: .good, what: what, matters: "That's normal\(after).", action: "Nothing yet. Below 80%, consider a replacement.", basis: basis)
    }

    static func backup(_ f: CheckupFacts) -> CheckItem {
        let unreadable = unknown(.backup, "Couldn't see when Time Machine last finished.", "Look in System Settings → General → Time Machine. Full Disk Access lets DiskLens check for you.")
        guard let b = f.backup else { return unreadable }
        switch b.setup {
        case .off:
            return CheckItem(kind: .backup, status: .needsYou, what: "Time Machine isn't set up.", matters: "If the drive failed today, anything that's only on this Mac would be gone. If you back up another way, you're covered.",
                             action: "Connect an external drive and turn on Time Machine in System Settings → General.", basis: "Read from macOS \(when(f.date)). DiskLens can't see other backup apps.")
        case .on, .unknown:
            guard let last = b.last else {
                if b.setup == .unknown { return unreadable }
                return unknown(.backup, "Time Machine is set up, but DiskLens couldn't see when it last finished.",
                               "Look in System Settings → General → Time Machine. Full Disk Access lets DiskLens check for you.")
            }
            let n = days(last, f.date)
            let what = n == 0 ? "Your last backup finished today." : "Your last backup was \(n) day\(n == 1 ? "" : "s") ago."
            let basis = "Read from Time Machine \(when(f.date))."
            if n > 7 {
                return CheckItem(kind: .backup, status: .needsYou, what: what, matters: "If the drive failed today, you would lose everything since \(day(last)).",
                                 action: "Connect your backup drive and let it finish.", basis: basis)
            }
            return CheckItem(kind: .backup, status: .good, what: what, matters: "You could get nearly everything back if the drive failed.", action: "Nothing to do.", basis: basis)
        }
    }

    static func updates(_ f: CheckupFacts) -> CheckItem {
        guard let u = f.updates, let checked = u.lastCheck else {
            return unknown(.updates, "Couldn't see whether an update is waiting.", "Look in System Settings → General → Software Update.")
        }
        let n = days(checked, f.date)
        let basis = "From macOS's own check on \(day(checked)). DiskLens doesn't go online to look."
        if let first = u.waiting.first {
            let more = u.waiting.count > 1 ? " and \(u.waiting.count - 1) more" : ""
            return CheckItem(kind: .updates, status: .worthDoing, what: "\(first)\(more) \(u.waiting.count > 1 ? "are" : "is") ready to install.",
                             matters: "Updates often fix security problems, so it's best not to leave them for weeks.", action: "Install it in System Settings → General → Software Update.", basis: basis)
        }
        if n > 21 {
            return CheckItem(kind: .updates, status: .worthDoing, what: "macOS hasn't looked for updates in \(n) days.", matters: "You could be missing security fixes.",
                             action: "Open System Settings → General → Software Update and let it check.", basis: basis)
        }
        return CheckItem(kind: .updates, status: .good, what: "No macOS updates are waiting.", matters: "You have the latest fixes macOS knows about.", action: "Nothing to do.", basis: basis)
    }

    static func fileVault(_ f: CheckupFacts) -> CheckItem {
        guard let on = f.fileVaultOn else { return unknown(.fileVault, "Couldn't read whether FileVault is on.", "Look in System Settings → Privacy & Security → FileVault.") }
        let basis = "Read from macOS \(when(f.date))."
        return on ? CheckItem(kind: .fileVault, status: .good, what: "FileVault is on, so your drive is encrypted.", matters: "If the Mac is lost or stolen, nobody can read your files without your password.",
                              action: "Nothing to do. Keep your recovery key somewhere safe.", basis: basis)
            : CheckItem(kind: .fileVault, status: .worthDoing, what: "FileVault is off.", matters: "If the Mac is lost or stolen, someone could read your files without your password.",
                        action: "Turn it on in System Settings → Privacy & Security. Keep the recovery key safe: without it or your password, your files can't be opened.", basis: basis)
    }

    static func firewall(_ f: CheckupFacts) -> CheckItem {
        guard let on = f.firewallOn else { return unknown(.firewall, "Couldn't read whether the firewall is on.", "Look in System Settings → Network → Firewall.") }
        let basis = "Read from macOS \(when(f.date))."
        return on ? CheckItem(kind: .firewall, status: .good, what: "The firewall is on.", matters: "Other devices on the network can't connect to your apps unless you allow it.", action: "Nothing to do.", basis: basis)
            : CheckItem(kind: .firewall, status: .worthDoing, what: "The firewall is off.", matters: "At home that's usually fine, because your router protects you. On public Wi-Fi it's better to have it on.",
                        action: "Turn it on in System Settings → Network → Firewall if you use Wi-Fi in cafés, hotels or airports.", basis: basis)
    }

    static func startup(_ f: CheckupFacts) -> CheckItem {
        guard let n = f.startupGone else { return unknown(.startup, "Couldn't read what starts with your Mac.", "Look in System Settings → General → Login Items.") }
        let basis = "Each item was matched with its app \(when(f.date))."
        return n == 0 ? CheckItem(kind: .startup, status: .good, what: "Everything that starts with your Mac still has its app.", matters: "Nothing is left over from removed apps.", action: "Nothing to do.", basis: basis)
            : CheckItem(kind: .startup, status: .worthDoing, what: "\(n) startup item\(n == 1 ? " has" : "s have") lost \(n == 1 ? "its" : "their") app.", matters: "\(n == 1 ? "It does" : "They do") nothing useful and won't harm your Mac.",
                        action: "See Apps → Startup Items to tidy up.", basis: basis)
    }

    static func leftovers(_ f: CheckupFacts) -> CheckItem {
        guard let b = f.leftoverBytes else { return unknown(.leftovers, "Couldn't look for data left by removed apps.", "Try Apps → Check Apps.") }
        let basis = "Folders named after apps that aren't installed, \(when(f.date))."
        return b < 1_000_000_000 ? CheckItem(kind: .leftovers, status: .good, what: b < 1_000_000 ? "Removed apps left nothing behind." : "Removed apps left \(ByteFormat.string(b)) behind.", matters: b < 1_000_000 ? "There's nothing to tidy." : "That's too little to matter.", action: "Nothing to do.", basis: basis)
            : CheckItem(kind: .leftovers, status: .worthDoing, what: "Removed apps left \(ByteFormat.string(b)) behind.", matters: "It only takes up space.", action: "See Apps → Leftovers to review it.", basis: basis)
    }
}

// MARK: - Health over time

/// One reading a day: enough to see how the battery, drive and free space change over months.
public struct HealthReading: Codable, Hashable, Sendable {
    public let date: Date
    public let batteryPercent: Int?
    public let batteryCycles: Int?
    public let driveWearPercent: Int?
    public let bytesWritten: Int64?
    public let free: Int64

    public init(date: Date, batteryPercent: Int?, batteryCycles: Int?, driveWearPercent: Int?, bytesWritten: Int64?, free: Int64) {
        self.date = date
        self.batteryPercent = batteryPercent
        self.batteryCycles = batteryCycles
        self.driveWearPercent = driveWearPercent
        self.bytesWritten = bytesWritten
        self.free = free
    }
}

public enum HealthTrend {
    /// Keeps the latest reading of each day.
    public static func adding(_ r: HealthReading, to list: [HealthReading], calendar: Calendar = .current) -> [HealthReading] {
        (list.filter { !calendar.isDate($0.date, inSameDayAs: r.date) } + [r]).sorted { $0.date < $1.date }
    }

    /// The last reading of each month.
    public static func byMonth(_ list: [HealthReading], calendar: Calendar = .current) -> [HealthReading] {
        Dictionary(grouping: list) { calendar.dateComponents([.year, .month], from: $0.date) }.values
            .compactMap { $0.max { $0.date < $1.date } }.sorted { $0.date < $1.date }
    }

    /// Bytes written per 30 days, once there are two weeks to go by.
    public static func writtenPerMonth(_ list: [HealthReading]) -> Int64? {
        let known = list.filter { $0.bytesWritten != nil }.suffix(180)
        guard let a = known.first, let b = known.last, b.date.timeIntervalSince(a.date) >= 13.5 * 86_400,
              let x = a.bytesWritten, let y = b.bytesWritten, y >= x else { return nil }
        return Int64(Double(y - x) / b.date.timeIntervalSince(a.date) * 30 * 86_400)
    }

    /// Years of rated writing left at this pace. nil when the drive hasn't worn enough to tell.
    public static func yearsLeft(written: Int64, wearPercent: Int, perMonth: Int64) -> Double? {
        guard wearPercent >= 1, perMonth > 0 else { return nil }
        // Wear is a whole number, so assume the worse end: 1% may be anything up to 2%.
        let rated = Double(written) / (Double(wearPercent + 1) / 100)
        return max(0, rated - Double(written)) / Double(perMonth) / 12
    }

    static func size(_ b: Int64) -> String { b >= 1_000_000_000_000 ? String(format: "%.1f TB", Double(b) / 1e12) : ByteFormat.string(b) }

    public static func driveSentence(_ list: [HealthReading]) -> String {
        guard let last = list.last, let written = last.bytesWritten else { return "This drive doesn't say how much has been written to it, so there's no trend to show." }
        guard let pace = writtenPerMonth(list) else {
            return "DiskLens needs about two weeks of readings to see your pace. It takes one a day while it's open."
        }
        let start = "You write about \(size(pace)) a month."
        guard let wear = last.driveWearPercent else { return start }
        guard wear >= 1, let years = yearsLeft(written: written, wearPercent: wear, perMonth: pace) else { return start + " The drive shows no wear yet." }
        if years > 10 { return start + " At that pace your drive should last well over 10 years." }
        if years >= 2 { return start + " At that pace it reaches its rated life in about \(Int(years)) years. Drives often last longer." }
        return start + " At that pace it reaches its rated life within \(years < 1 ? "a year" : "2 years"). Drives often last longer, but keep your backups current."
    }

    public static func batterySentence(_ list: [HealthReading]) -> String? {
        let known = list.filter { $0.batteryPercent != nil }
        guard let a = known.first, let b = known.last, let x = a.batteryPercent, let y = b.batteryPercent else { return nil }
        let months = b.date.timeIntervalSince(a.date) / (30 * 86_400)
        guard months >= 1 else { return "Your battery holds \(y)% of what it did when new. A trend shows up after a month." }
        // Readings wobble by a point or two with temperature and charge.
        if abs(x - y) <= 2 { return "Your battery has held steady at about \(y)% since \(a.date.formatted(.dateTime.month(.wide).year()))." }
        return y < x ? "Your battery went from \(x)% to \(y)% since \(a.date.formatted(.dateTime.month(.wide).year())). Batteries wear with every charge, so some drop is normal."
            : "Your battery reads \(y)%, up from \(x)%. Readings move a little with temperature and charge."
    }
}

// MARK: - What's slowing my Mac

public struct AppLoad: Identifiable, Hashable, Sendable {
    public var id: String { path ?? name }
    public let name: String
    /// The app bundle, or nil for macOS's own work and command-line tools.
    public let path: String?
    /// Processor cores in use: 1.5 means one and a half.
    public let cores: Double
    public let memory: Int64
    /// What a system process is doing, when it's one people often wonder about.
    public let explanation: String?

    public init(name: String, path: String?, cores: Double, memory: Int64, explanation: String? = nil) {
        self.name = name
        self.path = path
        self.cores = cores
        self.memory = memory
        self.explanation = explanation
    }
}

public struct LoadReport: Sendable {
    public enum Pressure: Int, Sendable { case normal = 1, high = 2, critical = 4 }
    public let apps: [AppLoad]
    public let cores: Int
    public let memory: Int64
    public let pressure: Pressure?
    public let hot: Bool

    public init(apps: [AppLoad], cores: Int, memory: Int64, pressure: Pressure?, hot: Bool) {
        self.apps = apps
        self.cores = cores
        self.memory = memory
        self.pressure = pressure
        self.hot = hot
    }

    /// Worth mentioning: more than half a core over the last minute.
    public var busiest: AppLoad? { apps.max { $0.cores < $1.cores }.flatMap { $0.cores >= 0.5 ? $0 : nil } }
    public var hungriest: AppLoad? { apps.filter { $0.path != nil }.max { $0.memory < $1.memory } }

    public static func coresText(_ c: Double) -> String {
        c < 0.95 ? "\(Int((c * 100).rounded()))% of one processor core" : c < 1.05 ? "one processor core" : String(format: "%.1f processor cores", c)
    }

    public var headline: String {
        let total = apps.reduce(0) { $0 + $1.cores }
        if pressure == .critical || pressure == .high { return "Your Mac is short of memory right now" }
        if total > Double(cores) * 0.7, let b = busiest { return "\(b.name) is working your Mac hard right now" }
        if hot { return "Your Mac is hot, so macOS has slowed it down to cool off" }
        if let b = busiest, b.cores >= 1 { return "\(b.name) is busy, but your Mac has plenty of power left" }
        return "Nothing is slowing your Mac right now"
    }

    public var details: [String] {
        var out: [String] = []
        if let b = busiest { out.append("\(b.name) is using about \(Self.coresText(b.cores)), out of \(cores).\(b.explanation.map { " " + $0 } ?? "")") }
        switch pressure {
        case .normal: if let h = hungriest { out.append("\(h.name) uses the most memory, about \(ByteFormat.string(h.memory)). Your Mac has enough, so that's fine.") }
        case .high, .critical:
            if let h = hungriest { out.append("\(h.name) uses the most memory, about \(ByteFormat.string(h.memory)) of \(ByteFormat.string(memory)). Closing windows or tabs you don't need, or quitting it, helps most.") }
        case nil: out.append("Couldn't read whether memory is short.")
        }
        return out
    }

    // MARK: Reading

    static let explanations: [String: String] = [
        "kernel_task": "This is macOS itself. When the Mac is warm, it holds the processor back on purpose to cool it.",
        "WindowServer": "It draws everything on your screen. Many windows or extra displays keep it busy.",
        "mds": "Spotlight is updating its search index. It finishes by itself.", "mds_stores": "Spotlight is updating its search index. It finishes by itself.",
        "mdworker_shared": "Spotlight is updating its search index. It finishes by itself.", "backupd": "Time Machine is backing up. It finishes by itself.",
        "photoanalysisd": "Photos is looking through your library, usually while you're not using the Mac.", "photolibraryd": "Photos is tidying its library. It finishes by itself.",
        "cloudd": "iCloud is syncing. It finishes by itself.", "bird": "iCloud Drive is syncing. It finishes by itself.",
        "softwareupdated": "macOS is checking for or preparing an update.", "XprotectService": "macOS is checking an app for malware. It finishes by itself.",
        "syspolicyd": "macOS is checking an app you opened. It finishes by itself.", "coreaudiod": "It plays and records sound for your apps.",
        "fileproviderd": "A cloud drive is syncing files. It finishes by itself.",
    ]

    /// Adds up each app with its helpers. `ps` prints: pid, %cpu over the last minute, memory in KB, full path.
    static func parse(_ ps: String, excluding me: Int32 = -1) -> [AppLoad] {
        var totals: [String: (name: String, path: String?, cpu: Double, kb: Int64, why: String?)] = [:]
        for line in ps.split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard f.count == 4, let pid = Int32(f[0]), pid != me, let cpu = Double(f[1].replacingOccurrences(of: ",", with: ".")), let kb = Int64(f[2]) else { continue }
            let program = f[3].trimmingCharacters(in: .whitespaces)
            var name = (program as NSString).lastPathComponent, path: String?
            // Helpers live inside the app's bundle, so the outermost .app is the app you know.
            if let r = program.range(of: ".app/") {
                let bundle = String(program[..<r.lowerBound]) + ".app"
                name = ((bundle as NSString).lastPathComponent as NSString).deletingPathExtension
                path = bundle.hasPrefix("/System/Library/") || bundle.hasPrefix("/usr/") ? nil : bundle
            }
            let key = path ?? name
            var t = totals[key] ?? (name, path, 0, 0, explanations[name])
            t.cpu += cpu
            t.kb += kb
            totals[key] = t
        }
        return totals.values.map { AppLoad(name: $0.name, path: $0.path, cores: $0.cpu / 100, memory: $0.kb * 1024, explanation: $0.why) }
            .sorted { ($0.cores, $0.memory) > ($1.cores, $1.memory) }
    }

    public static func read() async -> LoadReport? {
        let r = await Shell.run("/bin/ps", ["-Axo", "pid=,pcpu=,rss=,comm="], timeout: 10, captureStderr: false)
        guard r.ok else { return nil }
        var level: Int32 = 0, size = MemoryLayout<Int32>.size
        let ok = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0
        let info = ProcessInfo.processInfo
        return LoadReport(apps: parse(r.out, excluding: getpid()), cores: info.processorCount, memory: Int64(info.physicalMemory),
                          pressure: ok ? Pressure(rawValue: Int(level)) : nil, hot: info.thermalState == .serious || info.thermalState == .critical)
    }
}

// MARK: - Reminders (pure helpers; the app schedules them)

public enum Reminders {
    /// Once when a backup is over a week old, then every three days while it stays that way.
    public static func backupMessage(_ b: BackupInfo, lastReminder: Date?, now: Date = Date()) -> (title: String, body: String)? {
        guard b.setup != .off, let last = b.last, now.timeIntervalSince(last) > 7 * 86_400 else { return nil }
        if let r = lastReminder, now.timeIntervalSince(r) < 3 * 86_400 { return nil }
        let n = Int(now.timeIntervalSince(last) / 86_400)
        return ("Your last backup was \(n) days ago", "If the drive failed today, you would lose everything since \(Checkup.day(last)). Connect your backup drive to catch up.")
    }

    public enum ScanEvery: String, CaseIterable, Sendable {
        case off, daily, weekly
        public var seconds: TimeInterval? { switch self { case .off: nil; case .daily: 86_400; case .weekly: 7 * 86_400 } }
    }

    public static func scanIsDue(_ every: ScanEvery, last: Date?, now: Date = Date()) -> Bool {
        guard let s = every.seconds else { return false }
        return last.map { now.timeIntervalSince($0) >= s } ?? true
    }
}
#endif
