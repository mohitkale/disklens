import AppKit
import DiskLensCore
import Observation
import SwiftUI

/// What's running, what finished, and what was saved, since DiskLens was opened.
@MainActor
@Observable
final class JobCenter {
    static let shared = JobCenter()

    struct Job: Identifiable {
        enum State: Equatable { case running, done, failed }
        let id = UUID()
        let title: String
        let symbol: String
        let started = Date()
        var finished: Date?
        var progress: Double?
        var state: State = .running
        var message = ""
        var outputs: [String] = []
    }

    private(set) var jobs: [Job] = []
    var running: Int { jobs.filter { $0.state == .running }.count }

    func start(_ title: String, _ symbol: String) -> UUID {
        let j = Job(title: title, symbol: symbol)
        jobs.insert(j, at: 0)
        if jobs.count > 60 { jobs.removeAll { $0.state != .running && $0.id == jobs.last?.id } }
        return j.id
    }
    func update(_ id: UUID, _ p: Double) { if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].progress = p } }
    func finish(_ id: UUID, ok: Bool = true, _ message: String = "", outputs: [String] = []) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        (jobs[i].state, jobs[i].message, jobs[i].outputs, jobs[i].finished) = (ok ? .done : .failed, message, outputs, Date())
    }
    func clear() { jobs.removeAll { $0.state != .running } }

    /// "2 of 3 saved"
    func finish(_ id: UUID, results: [(ok: Bool, output: String?, message: String)]) {
        let ok = results.filter(\.ok).count, n = results.count
        finish(id, ok: ok > 0, n == 1 ? (results[0].message.isEmpty ? (ok == 1 ? "Saved" : "Couldn't be done") : results[0].message) : ok == n ? "All \(n) done" : "\(ok) of \(n) done. The others say why on their page.", outputs: results.compactMap(\.output))
    }

    func fillDemo() {
        let movies = NSHomeDirectory() + "/Movies/"
        jobs = []
        let b = start("Compress PDF", "arrow.down.right.and.arrow.up.left"); finish(b, "3 files, 64 MB smaller", outputs: [NSHomeDirectory() + "/Documents/Report (compressed).pdf"])
        let c = start("Convert & Resize", "arrow.triangle.2.circlepath"); finish(c, ok: false, "Only in iCloud: download it in Photos first")
        let a = start("Write subtitles for Product walkthrough.mp4", "captions.bubble"); update(a, 0.62)
        _ = movies
    }
}

struct JobsButton: View {
    @State private var open = false
    private let center = JobCenter.shared

    var body: some View {
        Button { open.toggle() } label: {
            if center.running > 0 { ProgressView().controlSize(.small) } else { Image(systemName: "list.bullet.circle") }
        }
        .accessibilityLabel(center.running > 0 ? "Jobs, \(center.running) running" : "Jobs").help("What's running, what finished and what was saved")
        .keyboardShortcut("j")
        .popover(isPresented: $open, arrowEdge: .bottom) { JobsList() }
    }
}

struct JobsList: View {
    private let center = JobCenter.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Jobs").font(.headline)
                Spacer()
                if center.jobs.contains(where: { $0.state != .running }) { Button("Clear Finished") { center.clear() }.buttonStyle(.textLink) }
            }
            if center.jobs.isEmpty { Text("Nothing yet. Anything you convert, shrink, record or save shows up here until you quit DiskLens.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(center.jobs) { j in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: j.state == .done ? "checkmark.circle.fill" : j.state == .failed ? "exclamationmark.triangle.fill" : j.symbol)
                                .foregroundStyle(j.state == .done ? Theme.safe : j.state == .failed ? Theme.review : Theme.brandStart).frame(width: 18).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(j.title).font(.callout.weight(.medium))
                                if j.state == .running {
                                    if let p = j.progress { ProgressView(value: min(1, max(0, p))).accessibilityLabel("Progress") } else { Text("Running since \(j.started.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(.secondary) }
                                } else {
                                    Text("\(j.message)\(j.message.isEmpty ? "" : " · ")\((j.finished ?? j.started).formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Spacer(minLength: 0)
                            let there = j.outputs.filter { FileManager.default.fileExists(atPath: $0) || DemoData.isEnabled }
                            if !there.isEmpty {
                                Button("Show") { NSWorkspace.shared.activateFileViewerSelecting(there.map { URL(fileURLWithPath: $0) }) }.buttonStyle(.textLink).font(.callout).accessibilityLabel("Show files from \(j.title)")
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .frame(maxHeight: 360)
        }
        .padding(16)
        .frame(width: 400)
    }
}
