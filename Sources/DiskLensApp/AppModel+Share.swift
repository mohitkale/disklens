import AppKit
import DiskLensCore
import Foundation
import Observation
import PDFKit

enum ShareTab: String, CaseIterable, Identifiable {
    case check, edit, capture
    var id: Self { self }
    var title: String {
        switch self {
        case .check: "Before You Share"
        case .edit: "Cover & Mark Up"
        case .capture: "Capture Text"
        }
    }
}

@MainActor
@Observable
final class ShareModel {
    var tab: ShareTab = .check
    // Before you share
    var reports: [ShareReport] = []
    var checking: String?
    var fixing: Set<String> = []
    var fixed: [String: PictureTools.Saved] = [:]
    // Cover & mark up
    var picture: String?
    var image: CGImage?
    var marks: [PictureMark] = []
    var tool: PictureMark.Kind? = .cover
    var note = ""
    var crop: CGRect?
    var backdrop: PictureTools.Backdrop = .none
    var isLooking = false
    var found: String?
    var saved: PictureTools.Saved?
    var isSaving = false
    // Capture text
    var captured: String?
    var isReading = false
    var captureProblem: String?
}

/// Filling in and signing one PDF.
@MainActor
@Observable
final class SignModel {
    var path: String?
    var doc: PDFDocument?
    var page = 0
    var marks: [PageMark] = []
    var strokes: [[CGPoint]] = []
    var text = ""
    var revision = 0
    var result: PDFTools.Output?
}

extension AppModel {
    // MARK: Before you share

    func checkBeforeSharing(_ paths: [String]) async {
        let s = share
        guard s.checking == nil, !DemoData.isEnabled else { return }
        for p in paths where !DiskMeasure.isDirectory(p) {
            s.checking = (p as NSString).lastPathComponent
            let r = await Task.detached { await BeforeYouShare.check(p) }.value
            s.reports.removeAll { $0.path == p }
            s.fixed[p] = nil
            s.reports.insert(r, at: 0)
        }
        s.checking = nil
    }

    func makeSafeCopy(_ r: ShareReport) async {
        guard !DemoData.isEnabled, share.fixing.insert(r.path).inserted else { return }
        let job = JobCenter.shared.start("Safe copy of \(r.name)", "checkmark.shield")
        let out = await Task.detached { await BeforeYouShare.makeSafeCopy(r) }.value
        JobCenter.shared.finish(job, results: [(out.path != nil, out.path, out.message)])
        share.fixed[r.path] = out
        share.fixing.remove(r.path)
        if out.path != nil { addLog(LogEntry(title: "Made a copy of \(r.name) that's safer to share", bytes: 0, outcome: .freed, detail: out.message + " The original is unchanged.")) }
    }

    // MARK: Cover and mark up

    func openPicture(_ path: String) async {
        let s = share
        guard !DemoData.isEnabled else { return }
        s.image = await Task.detached { MediaLibrary.thumbnail(path, maxPixels: 4000) }.value
        s.picture = s.image == nil ? nil : path
        s.marks = []
        s.crop = nil
        s.backdrop = .none
        s.saved = s.image == nil ? .init(path: nil, message: "This file couldn't be opened as a picture.") : nil
        s.found = nil
    }

    func choosePicture() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Choose a picture. DiskLens saves a copy; the original stays as it is."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await openPicture(url.path) }
    }

    func findPrivateParts() async {
        let s = share
        guard let image = s.image, !s.isLooking else { return }
        s.isLooking = true
        let spots = await Task.detached { PictureTools.privateSpots(in: image) }.value
        s.isLooking = false
        let faces = spots.filter { $0.kind == .face }.count
        s.marks += spots.map(PictureMark.init).filter { new in !s.marks.contains { $0.rect == new.rect } }
        s.found = spots.isEmpty ? "No faces, codes or private numbers found. Cover anything else yourself."
            : "Covered \(faces) face\(faces == 1 ? "" : "s") and \(spots.count - faces) piece\(spots.count - faces == 1 ? "" : "s") of private text or codes. Check that nothing was missed."
    }

    func savePicture() async {
        let s = share
        guard let path = s.picture, !s.isSaving, !DemoData.isEnabled else { return }
        s.isSaving = true
        let marks = s.marks, crop = s.crop, backdrop = s.backdrop
        s.saved = await Task.detached { PictureTools.save(path, marks: marks, crop: crop, backdrop: backdrop) }.value
        s.isSaving = false
        if let r = s.saved { JobCenter.shared.finish(JobCenter.shared.start("Save \((path as NSString).lastPathComponent)", "rectangle.dashed"), results: [(r.path != nil, r.path, r.message)]) }
    }

    // MARK: Capture text

    func captureText() {
        let s = share
        s.captureProblem = nil
        guard CaptureSources.hasScreenAccess else {
            s.captureProblem = "macOS needs your permission first: allow Screen Recording for DiskLens, then try again. DiskLens looks only at the part you select."
            recorder.requestScreenAccess()
            return
        }
        AreaSelector.shared.begin(hint: "Drag around the text to copy · Esc to cancel", smallest: 12) { [weak self] result in
            guard let self, let result else { return }
            Task { await self.read(result.display, result.rect) }
        }
    }

    private func read(_ display: CGDirectDisplayID, _ rect: CGRect) async {
        let s = share
        s.isReading = true
        defer { s.isReading = false }
        guard let image = await CaptureSources.preview(of: .area(display, rect), maxWidth: 6000) else {
            s.captureProblem = "Couldn't read that part of the screen. Try again, or check the Screen Recording permission."
            return
        }
        let text = await Task.detached { PictureTools.text(in: image) }.value
        s.captured = text
        if text.isEmpty { s.captureProblem = "No text found there. Select a little more around it, or zoom in first." } else { copyText(text) }
        section = .share
        s.tab = .capture
        NSApp.activate()
    }

    func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: Sign and fill in

    func openForSigning(_ path: String) {
        let s = signing
        guard let doc = PDFDocument(url: URL(fileURLWithPath: path)), !doc.isLocked else {
            s.doc = nil
            s.path = nil
            s.result = .init(path: nil, message: "This PDF couldn't be opened. If it has a password, remove it first with “Password”.")
            return
        }
        s.path = path
        s.doc = doc
        s.page = 0
        s.marks = []
        s.result = nil
    }

    func saveSigned() {
        let s = signing
        guard let doc = s.doc, let path = s.path, !DemoData.isEnabled else { return }
        s.result = PDFTools.sign(doc, marks: s.marks, beside: path)
        // Drawing the pages changes nothing in the original file; start again from it for the next copy.
    }
}
