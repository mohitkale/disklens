import DiskLensCore
import Foundation

/// Putting one cleanup back. Checked first, shown in full, and nothing moves until you confirm.
struct UndoJob {
    enum Phase { case checking, review, running, finished }
    let entry: LogEntry
    var phase: Phase = .checking
    var checks: [UndoCheck] = []
    var outcomes: [UndoOutcome] = []

    var ready: [UndoCheck] { checks.filter(\.canRestore) }
    var restored: Int { outcomes.filter(\.restored).count }
}

extension AppModel {
    func startUndo(_ entry: LogEntry) {
        guard let moves = entry.moves else { return }
        undoJob = UndoJob(entry: entry)
        if DemoData.isEnabled {
            undoJob?.checks = DemoData.undoChecks
            undoJob?.phase = .review
            return
        }
        Task {
            let checks = await Task.detached { moves.map(Undo.check) }.value
            guard undoJob?.entry.id == entry.id else { return }
            undoJob?.checks = checks
            undoJob?.phase = .review
        }
    }

    func runUndo() async {
        guard let job = undoJob, job.phase == .review, !job.ready.isEmpty, !DemoData.isEnabled else { return }
        undoJob?.phase = .running
        var entry = job.entry
        var swapped: [MovedItem] = []
        for check in job.ready {
            let outcome = await Task.detached { Undo.restore(check.item) }.value
            undoJob?.outcomes.append(outcome)
            if let s = outcome.swapped { swapped.append(s) }
            if outcome.restored, let i = entry.moves?.firstIndex(where: { $0.id == outcome.item.id }) {
                entry.moves?[i] = outcome.item
                // Saved after each item, so History is right even if DiskLens quits halfway.
                updateLog(entry)
            }
        }
        if !swapped.isEmpty {
            addLog(LogEntry(title: "Cleaned copies replaced by their originals", bytes: 0, outcome: .trashed,
                            detail: "\(swapped.count) item(s) moved to the Trash while undoing “\(entry.title)”", moves: swapped))
        }
        undoJob?.phase = .finished
    }
}
