import DiskLensCore
import SwiftUI

/// What goes back, what can't and why. Nothing moves until "Put Back".
struct UndoSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let job = model.undoJob {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 14) {
                    IconTile(symbol: "arrow.uturn.backward", color: Theme.brandStart, size: 44)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title(job)).font(.title2.weight(.bold))
                        Text("“\(job.entry.title)”, \(job.entry.date.friendly). Files go back to the folders they came from, and nothing is overwritten.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if job.phase == .checking {
                    ScanProgress(message: job.entry.isPlacement ? "Looking at the files" : "Looking in the Trash")
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(job.checks) { check in
                                row(check, outcome: job.outcomes.first { $0.item.id == check.item.id })
                                if check.id != job.checks.last?.id { Divider() }
                            }
                        }
                    }
                    .frame(maxHeight: 340)
                }
                HStack {
                    if job.phase == .running { ScanProgress(message: "Putting back \(job.outcomes.count + 1) of \(job.ready.count)") }
                    if job.phase == .finished, !job.entry.isPlacement { Text("Scan again to refresh sizes.").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    if !job.entry.isPlacement { Button("Open Trash") { model.openTrash() }.buttonStyle(SoftButtonStyle(tint: .secondary)) }
                    Button(job.phase == .finished ? "Done" : "Cancel") { model.undoJob = nil }
                        .buttonStyle(SoftButtonStyle()).keyboardShortcut(.cancelAction).disabled(job.phase == .running)
                    if job.phase == .review, !job.ready.isEmpty {
                        Button("Put Back \(job.ready.count) Item\(job.ready.count == 1 ? "" : "s")") { Task { await model.runUndo() } }
                            .buttonStyle(GradientButtonStyle()).keyboardShortcut(.defaultAction)
                    }
                }
            }
            .padding(24)
            .frame(width: 640)
        }
    }

    private func title(_ job: UndoJob) -> String {
        switch job.phase {
        case .checking: "Checking what can go back"
        case .review: Undo.headline(job.checks)
        case .running: "Putting files back"
        case .finished: job.restored == job.ready.count ? "\(job.restored) item\(job.restored == 1 ? " is" : "s are") back" : "\(job.restored) of \(job.ready.count) items are back"
        }
    }

    private func row(_ check: UndoCheck, outcome: UndoOutcome?) -> some View {
        let ok = outcome?.restored ?? check.canRestore
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: outcome != nil && ok ? "checkmark.circle.fill" : ok ? "arrow.uturn.backward.circle" : "minus.circle")
                .foregroundStyle(ok ? Theme.safe : Theme.review).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(check.item.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text((check.item.from as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(check.item.from)
                Text(outcome?.message ?? check.text).font(.caption).foregroundStyle(ok ? .secondary : Theme.review)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Text(ByteFormat.string(check.item.bytes)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
    }
}
