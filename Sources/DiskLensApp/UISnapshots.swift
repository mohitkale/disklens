import AppKit
import DiskLensCore
import SwiftUI

/// Debug aid: with DISKLENS_SNAPSHOT_DIR set, renders each section of the app's own
/// window to a PNG after the first scan (no Screen Recording permission needed).
@MainActor
enum UISnapshots {
    static var directory: String? { ProcessInfo.processInfo.environment["DISKLENS_SNAPSHOT_DIR"] }

    static func windowImagePublic(_ id: CGWindowID) -> CGImage? { windowImage(id) }

    static func capture(_ model: AppModel) async {
        if ScrollDiagnostics.enabled { await ScrollDiagnostics.run(model); return }
        guard let directory else { return }
        // The window can appear a moment after launch; wait for it rather than silently giving up.
        var found: NSWindow?
        for _ in 0..<40 {
            found = NSApp.windows.first { $0.isVisible && $0.contentView != nil }
            if found != nil { break }
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard let window = found else {
            FileHandle.standardError.write(Data("snapshot failed: no visible window\n".utf8))
            NSApp.terminate(nil)
            return
        }
        window.setContentSize(DemoData.isEnabled ? NSSize(width: 1360, height: 900) : NSSize(width: 1320, height: 1400))
        func shot(_ name: String, _ target: NSWindow = window) {
            guard let image = windowImage(CGWindowID(target.windowNumber)) else { return }
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: "\(directory)/\(name).png"))
        }
        // First run: capture the welcome screen, then do the recommended full scan.
        if model.needsFirstScan {
            try? await Task.sleep(for: .seconds(2))
            shot("welcome")
            if DemoData.isEnabled { NSApp.terminate(nil); return }
            await model.scan()
        }
        for section in AppSection.allCases {
            model.section = section
            try? await Task.sleep(for: .seconds(2))
            shot(section.rawValue)
        }

        // A finding opened from an insight shows its dependency details.
        model.showCleanup(.safe)
        model.toggleSelectAllInFilter()
        try? await Task.sleep(for: .seconds(2))
        shot("cleanup-selected")

        // Review sheets run only read-only safety checks; nothing is cleaned here.
        model.reviewSelected()
        for _ in 0..<120 where model.plan?.stillChecking ?? false { try? await Task.sleep(for: .milliseconds(500)) }
        try? await Task.sleep(for: .seconds(1))
        if let sheet = window.attachedSheet { shot("review-sheet", sheet) }
        model.dismissPlan()
        model.selectTiers(nil)
        try? await Task.sleep(for: .seconds(1))

        if DemoData.isEnabled {
            model.section = .media
            model.mediaTool = .collage
            await model.refreshCollagePreview()
            try? await Task.sleep(for: .seconds(2))
            shot("media-collage")
            model.mediaTool = .convert
            try? await Task.sleep(for: .seconds(2))
            shot("media-convert")
            model.mediaTool = .enhance
            await model.refreshEnhancePreview()
            try? await Task.sleep(for: .seconds(2))
            shot("media-enhance")
            model.mediaTool = .cutout
            await model.refreshCutoutPreview()
            try? await Task.sleep(for: .seconds(2))
            shot("media-cutout")
            model.section = .pdf
            try? await Task.sleep(for: .seconds(2))
            shot("pdf")
            model.section = .health
            try? await Task.sleep(for: .seconds(2))
            shot("health")
            if let scroll = largestScrollView(in: window.contentView) {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: 900))
                scroll.reflectScrolledClipView(scroll.contentView)
                try? await Task.sleep(for: .seconds(1))
                shot("health-load")
            }
            if let scroll = largestScrollView(in: window.contentView), let doc = scroll.documentView {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: doc.isFlipped ? max(0, doc.frame.height - scroll.contentView.bounds.height) : 0))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            try? await Task.sleep(for: .seconds(1))
            shot("health-archive")
            // The launcher, with a word and then with files; the jobs list; and the page enlarged.
            let launcher = LauncherPanel.shared
            launcher.show()
            launcher.model.query = "pdf"
            try? await Task.sleep(for: .seconds(1))
            if let p = launcher.panel { shot("launcher", p) }
            launcher.show(files: [NSHomeDirectory() + "/Desktop/Passport.jpg"])
            try? await Task.sleep(for: .seconds(1))
            if let p = launcher.panel { shot("launcher-files", p) }
            launcher.hide()
            JobCenter.shared.fillDemo()
            let jobs = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 400, height: 260), styleMask: [.titled], backing: .buffered, defer: false)
            jobs.isReleasedWhenClosed = false
            jobs.contentView = NSHostingView(rootView: JobsList())
            jobs.orderFront(nil)
            try? await Task.sleep(for: .seconds(1))
            shot("jobs", jobs)
            jobs.close()
            let zoom = UserDefaults.standard.double(forKey: Zoom.key)
            for (name, s) in [("zoom-pdf", AppSection.pdf), ("zoom-health", .health)] {
                UserDefaults.standard.set(1.3, forKey: Zoom.key)
                model.section = s
                try? await Task.sleep(for: .seconds(2))
                shot(name)
            }
            UserDefaults.standard.set(zoom, forKey: Zoom.key)
            if let entry = model.log.first(where: { $0.moves != nil }) {
                model.section = .history
                model.startUndo(entry)
                try? await Task.sleep(for: .seconds(1.5))
                if let sheet = window.attachedSheet { shot("undo-sheet", sheet) }
                model.undoJob = nil
                try? await Task.sleep(for: .seconds(1))
            }
            model.section = .share
            for tab in ShareTab.allCases where tab != .check {
                model.share.tab = tab
                try? await Task.sleep(for: .seconds(1.5))
                shot("share-" + tab.rawValue)
            }
            model.share.tab = .check
            model.section = .pdf
            let files = model.pdfFiles
            if let pdf = DemoData.samplePDF() {
                for tool in [PDFTool.pages, .sign, .stamp, .password] {
                    model.pdfTool = tool
                    model.pdfFiles = [pdf]
                    model.prepareSinglePDF()
                    if tool == .sign {
                        model.signing.strokes = [[CGPoint(x: 0.1, y: 0.7), CGPoint(x: 0.25, y: 0.2), CGPoint(x: 0.35, y: 0.8), CGPoint(x: 0.5, y: 0.3), CGPoint(x: 0.6, y: 0.7), CGPoint(x: 0.9, y: 0.5)]]
                        model.signing.marks = [PageMark(page: 0, box: CGRect(x: 0.1, y: 0.3, width: 0.34, height: 0.08), content: .signature(model.signing.strokes))]
                    }
                    try? await Task.sleep(for: .seconds(1.5))
                    shot("pdf-" + tool.rawValue)
                }
                model.pdfTool = .compress
                model.pdfFiles = files
            }
            model.section = .organise
            for tab in OrganiseTab.allCases where tab != .find {
                model.organise.tab = tab
                try? await Task.sleep(for: .seconds(1.5))
                shot("organise-" + tab.rawValue)
            }
            model.organise.tab = .find
            model.section = .record
            model.recorder.mode = .screenAndCamera
            try? await Task.sleep(for: .seconds(2))
            shot("record-camera")
            model.recorder.mode = .screen
            model.recorder.editor.open(model.recorder.folder.appendingPathComponent("Product walkthrough.mp4"))
            for tab in VideoEditModel.Tab.allCases {
                model.recorder.editor.tab = tab
                try? await Task.sleep(for: .seconds(1.5))
                if let sheet = window.attachedSheet { shot("video-" + tab.rawValue, sheet) }
            }
            model.recorder.editor.close()
            try? await Task.sleep(for: .seconds(1))
            model.recorder.selectedRecordings = Set(model.recorder.recents.prefix(2).map(\.url.path))
            if let scroll = largestScrollView(in: window.contentView), let doc = scroll.documentView {
                let y = doc.isFlipped ? max(0, doc.frame.height - scroll.contentView.bounds.height) : 0
                scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            try? await Task.sleep(for: .seconds(1.5))
            shot("record-list")
            model.recorder.selectedRecordings = []
            model.section = .apps
            for tab in [AppsTab.leftovers, .startup, .extensions] {
                model.appsTab = tab
                try? await Task.sleep(for: .seconds(1.5))
                shot("apps-" + tab.rawValue)
            }
            model.appsTab = .uninstall
            model.section = .duplicates
            model.duplicatesTab = .similar
            try? await Task.sleep(for: .seconds(2))
            shot("duplicates-similar")
            model.duplicatesTab = .identical
            model.mediaTool = .events
            model.section = .privacy
            model.startPrivacyClean()
            try? await Task.sleep(for: .seconds(2))
            if let sheet = window.attachedSheet { shot("privacy-sheet", sheet) }
            model.privacyJob = nil
            try? await Task.sleep(for: .seconds(1))
        }

        await model.quickClean()
        try? await Task.sleep(for: .seconds(1))
        if let sheet = window.attachedSheet { shot("quick-clean-sheet", sheet) }
        model.dismissPlan()
        model.section = .overview
        FileHandle.standardError.write(Data("snapshots written to \(directory)\n".utf8))
        // Not terminate(): that is refused while a sheet is still closing.
        if DemoData.isEnabled { exit(0) }
    }

    /// The page's main scroll view (the biggest one), for scrolling a snapshot to the bottom.
    private static func largestScrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        var found: [NSScrollView] = []
        func walk(_ v: NSView) {
            if let s = v as? NSScrollView { found.append(s) }
            v.subviews.forEach(walk)
        }
        walk(view)
        return found.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    /// CGWindowListCreateImage is hidden from the macOS 15+ SDK but still works for an app's own windows.
    private static func windowImage(_ id: CGWindowID) -> CGImage? {
        typealias Fn = @convention(c) (CGRect, UInt32, CGWindowID, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let fn = unsafeBitCast(symbol, to: Fn.self)
        // .optionIncludingWindow = 1 << 3, .boundsIgnoreFraming = 1 << 0, .bestResolution = 1 << 3
        return fn(.null, 1 << 3, id, (1 << 0) | (1 << 3))?.takeRetainedValue()
    }
}
