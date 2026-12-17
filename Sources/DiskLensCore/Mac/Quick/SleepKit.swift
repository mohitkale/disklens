#if os(macOS)
import AppKit
import Foundation
import IOKit.pwr_mgt

/// Something that keeps this Mac, or its screen, from going to sleep by itself.
public struct SleepBlocker: Identifiable, Hashable, Sendable {
    public var id: String { "\(app)\(reason)\(screen)" }
    public let app: String
    /// In plain words.
    public let reason: String
    public let since: Date?
    /// True when it also keeps the screen on.
    public let screen: Bool

    public init(app: String, reason: String, since: Date?, screen: Bool) {
        self.app = app
        self.reason = reason
        self.since = since
        self.screen = screen
    }
}

public enum SleepKit {
    /// What macOS reports as keeping the Mac awake right now, or nil when it can't be read.
    public static func blockers(name: (Int32) -> String? = { pid in NSRunningApplication(processIdentifier: pid)?.localizedName }) -> [SleepBlocker]? {
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess, let d = raw?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return nil }
        return parse(Dictionary(uniqueKeysWithValues: d.map { ($0.key.int32Value, $0.value) }), name: name)
    }

    static func parse(_ all: [Int32: [[String: Any]]], name: (Int32) -> String?, me: Int32 = ProcessInfo.processInfo.processIdentifier) -> [SleepBlocker] {
        let system: Set = ["PreventUserIdleSystemSleep", "PreventSystemSleep", "NoIdleSleepAssertion"], screen: Set = ["PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion"]
        var out: [SleepBlocker] = []
        for (pid, list) in all {
            for a in list {
                let type = a["AssertType"] as? String ?? "", level = (a["AssertLevel"] as? NSNumber)?.intValue ?? 255
                guard level != 0, system.contains(type) || screen.contains(type) else { continue }
                let process = a["Process Name"] as? String ?? "", detail = a["AssertName"] as? String ?? ""
                // macOS itself, while the screen is on or someone is using the Mac: normal, not a cause.
                if process == "powerd" || process == "WindowServer" { continue }
                let behalf = (a["AssertionOnBehalfOfPID"] as? NSNumber)?.int32Value
                let owner = behalf.flatMap(name) ?? name(pid)
                let (app, why): (String, String) = switch process {
                case "coreaudiod": (owner ?? "An app", detail.contains("mic") || detail.lowercased().contains("input") ? "is using the microphone" : "is playing sound, or keeps the sound on")
                case "backupd", "backupd-helper": ("Time Machine", "is making a backup")
                case "caffeinate": ("A command in Terminal", "asked to keep the Mac awake")
                case "sharingd": ("Sharing", "is sending or receiving something")
                case "softwareupdated", "mobileassetd": ("Software Update", "is downloading or installing")
                case "nsurlsessiond": ("A download", "is running in the background")
                case "bluetoothd": ("A Bluetooth device", "is connected and in use")
                case "screensharingd": ("Screen Sharing", "is in use")
                case "useractivityd", "rapportd": ("Another Apple device", "is connected to this Mac")
                default: (pid == me ? "DiskLens" : owner ?? process, pid == me ? "is keeping the Mac awake because you asked it to" : screen.contains(type) ? "is keeping the screen on" : "is busy and doesn't want to be interrupted")
                }
                out.append(SleepBlocker(app: app, reason: why, since: a["AssertStartWhen"] as? Date, screen: screen.contains(type)))
            }
        }
        // One line per app and reason; the earliest start and the stronger effect win.
        let groups: [String: [SleepBlocker]] = Dictionary(grouping: out) { $0.app + $0.reason }
        let merged: [SleepBlocker] = groups.values.map { (g: [SleepBlocker]) -> SleepBlocker in
            SleepBlocker(app: g[0].app, reason: g[0].reason, since: g.compactMap(\.since).min(), screen: g.contains(where: \.screen))
        }
        return merged.sorted { $0.app.localizedStandardCompare($1.app) == .orderedAscending }
    }

    public static func sentence(_ b: [SleepBlocker]?) -> String {
        guard let b else { return "Couldn't check: macOS didn't say what's keeping this Mac awake." }
        if b.isEmpty { return "Nothing is stopping your Mac from sleeping. It will sleep by itself when you stop using it, as set in System Settings." }
        let names = Array(NSOrderedSet(array: b.map(\.app))) as! [String]
        let screen = b.contains(where: \.screen)
        let one = names.count == 1, verb = one ? "is" : "are", them = one ? "it" : "them", they = one ? "it's" : "they're"
        return "\(ShareReport.list(names)) \(verb) keeping your Mac awake\(screen ? ", with the screen on" : ""). Quit \(them), or stop what \(they) doing, if you want it to sleep."
    }
}

/// Keeps the Mac awake until a time you choose. macOS ends it by itself if DiskLens quits.
public final class KeepAwake {
    private var assertion: IOPMAssertionID?
    public private(set) var until: Date?
    public var isOn: Bool { assertion != nil }

    public init() {}

    /// `seconds` nil means until turned off.
    @discardableResult
    public func start(seconds: TimeInterval?, screen: Bool = true) -> Bool {
        stop()
        var id: IOPMAssertionID = 0
        let type = screen ? kIOPMAssertPreventUserIdleDisplaySleep : kIOPMAssertPreventUserIdleSystemSleep
        // The time limit is given to macOS too, so it ends on time even if the app is stuck.
        let ok = IOPMAssertionCreateWithDescription(type as CFString, "DiskLens Keep Awake" as CFString, nil, nil, nil, seconds ?? 0, kIOPMAssertionTimeoutActionRelease as CFString, &id)
        guard ok == kIOReturnSuccess else { return false }
        assertion = id
        until = seconds.map { Date().addingTimeInterval($0) }
        return true
    }

    public func stop() {
        if let assertion { IOPMAssertionRelease(assertion) }
        assertion = nil
        until = nil
    }

    deinit { stop() }
}
#endif
