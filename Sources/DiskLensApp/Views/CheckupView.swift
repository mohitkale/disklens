import Charts
import DiskLensCore
import SwiftUI

extension CheckItem.Status {
    var tint: Color {
        switch self {
        case .needsYou: Theme.danger
        case .worthDoing: Theme.review
        case .unknown: .secondary
        case .good: Theme.safe
        }
    }
    var symbol: String {
        switch self {
        case .needsYou: "exclamationmark.circle.fill"
        case .worthDoing: "arrow.up.forward.circle.fill"
        case .unknown: "questionmark.circle"
        case .good: "checkmark.circle.fill"
        }
    }
}

/// "Is my Mac OK?": the answer first, then each check in plain words.
struct CheckupCard: View {
    @Environment(AppModel.self) private var model
    @State private var showGood = false

    var body: some View {
        let report = model.checkup
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                IconTile(symbol: report == nil ? "stethoscope" : report!.items.first?.status == .needsYou ? "exclamationmark.circle.fill" : "checkmark.seal.fill",
                         color: report == nil ? Theme.brandStart : report!.items.first?.status == .needsYou ? Theme.danger : Theme.safe, size: 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text(report?.headline ?? "Is my Mac OK?").font(.system(size: 22, weight: .bold, design: .rounded))
                        .accessibilityAddTraits(.isHeader)
                    Text(report?.subline ?? "Checks storage, drive, battery, backups, updates, FileVault, firewall, startup items and leftovers. It only looks; nothing is changed.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let p = model.checkupProgress { ScanProgress(message: p) }
                }
                Spacer()
                if report != nil {
                    Button { model.saveCheckupPDF() } label: { Label("Save as PDF…", systemImage: "square.and.arrow.down") }
                        .buttonStyle(SoftButtonStyle()).help("Save this checkup to share or keep. It has no serial numbers or names.")
                }
                Button { Task { await model.runCheckup() } } label: { Label(report == nil ? "Check My Mac" : "Check Again", systemImage: "stethoscope") }
                    .buttonStyle(GradientButtonStyle()).disabled(model.checkupProgress != nil)
                    .help("Takes about half a minute. Read-only.")
            }
            if let report {
                let open = report.items.filter { $0.status != .good }, good = report.items.filter { $0.status == .good }
                if !open.isEmpty {
                    Divider()
                    ForEach(open) { row($0); if $0.id != open.last?.id { Divider() } }
                }
                if !good.isEmpty {
                    Divider()
                    DisclosureGroup(isExpanded: $showGood) {
                        VStack(alignment: .leading, spacing: 12) { ForEach(good) { row($0); if $0.id != good.last?.id { Divider() } } }.padding(.top, 10)
                    } label: {
                        Text("Fine: \(good.map(\.title).joined(separator: ", "))").font(.callout.weight(.medium))
                    }
                }
            }
        }
        .premiumCard()
    }

    private func row(_ item: CheckItem) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: item.status.symbol).foregroundStyle(item.status.tint).font(.title3).frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(item.title).font(.headline)
                    Text(item.status.label).font(.caption.weight(.medium)).foregroundStyle(item.status.tint)
                }
                Text("\(item.what) \(item.matters)").font(.callout).fixedSize(horizontal: false, vertical: true)
                Text(item.action).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(item.basis).font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 12)
            if item.status != .good, let label = AppModel.actionLabel(item.kind) {
                Button(label) { model.perform(item.kind) }.buttonStyle(SoftButtonStyle()).accessibilityLabel("\(label) for \(item.title)")
            }
        }
    }
}

/// Battery, wear and free space, month by month.
struct HealthHistoryCard: View {
    @Environment(AppModel.self) private var model
    enum Measure: String, CaseIterable, Identifiable {
        case battery = "Battery", wear = "Drive wear", written = "Data written", free = "Free space"
        var id: Self { self }
    }
    @State private var measure: Measure = .battery

    private func value(_ r: HealthReading) -> Double? {
        switch measure {
        case .battery: r.batteryPercent.map(Double.init)
        case .wear: r.driveWearPercent.map(Double.init)
        case .written: r.bytesWritten.map { Double($0) / 1e12 }
        case .free: Double(r.free) / 1e9
        }
    }
    private var unit: String { switch measure { case .battery, .wear: "%"; case .written: " TB"; case .free: " GB" } }

    var body: some View {
        let hasBattery = model.healthReadings.contains { $0.batteryPercent != nil }
        let choices = Measure.allCases.filter { $0 != .battery || hasBattery }
        let months = HealthTrend.byMonth(model.healthReadings).suffix(12).filter { value($0) != nil }
        Card {
            SectionHeader(title: "Health over time", subtitle: "One reading a day while DiskLens is open, kept on this Mac.", symbol: "chart.xyaxis.line")
            VStack(alignment: .leading, spacing: 4) {
                if let b = HealthTrend.batterySentence(model.healthReadings) { Label(b, systemImage: "battery.75percent").font(.callout) }
                Label(HealthTrend.driveSentence(model.healthReadings), systemImage: "internaldrive").font(.callout)
            }
            .fixedSize(horizontal: false, vertical: true)
            if months.count >= 2 {
                Picker("Show", selection: $measure) { ForEach(choices) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 440)
                Chart(months, id: \.date) { r in
                    BarMark(x: .value("Month", r.date, unit: .month), y: .value(measure.rawValue, value(r) ?? 0), width: .ratio(0.5))
                        .foregroundStyle(Theme.brandStart.gradient).cornerRadius(4)
                        .annotation(position: .top) {
                            Text(String(format: measure == .written ? "%.1f" : "%.0f", value(r) ?? 0) + unit).font(.caption2).foregroundStyle(.secondary)
                        }
                }
                .chartXAxis { AxisMarks(values: .stride(by: .month)) { _ in AxisValueLabel(format: .dateTime.month(.abbreviated), centered: true) } }
                .chartYScale(domain: 0...((measure == .battery ? 100 : (months.compactMap(value).max() ?? 1)) * 1.15))
                .chartYAxis(.hidden)
                .frame(height: 170)
            } else {
                Text("The month-by-month chart appears once there are readings from two months.").font(.callout).foregroundStyle(.secondary)
            }
        }
        .onAppear { if !hasBattery { measure = .wear } }
    }
}

/// What's using the processor and memory right now, in words.
struct LoadCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let load = model.load
        Card {
            HStack(alignment: .top) {
                SectionHeader(title: load?.headline ?? "What's slowing my Mac", subtitle: "Processor use over the last minute, with each app's helpers added up.", symbol: "speedometer")
                Spacer()
                Button { Task { await model.refreshLoad() } } label: { Label("Look Again", systemImage: "arrow.clockwise") }.buttonStyle(SoftButtonStyle())
            }
            if let load {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(load.details, id: \.self) { Text($0).font(.callout).fixedSize(horizontal: false, vertical: true) }
                }
                let top = Array(load.apps.filter { $0.cores >= 0.05 || $0.memory > 500_000_000 }.prefix(6))
                if !top.isEmpty {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                        GridRow {
                            Text("App")
                            Text("Processor").gridColumnAlignment(.trailing)
                            Text("Memory").gridColumnAlignment(.trailing)
                            Text("")
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        ForEach(top) { app in
                            GridRow {
                                HStack(spacing: 8) {
                                    if let p = app.path { Image(nsImage: NSWorkspace.shared.icon(forFile: p)).resizable().frame(width: 18, height: 18).accessibilityHidden(true) } else {
                                        Image(systemName: "gearshape").frame(width: 18).foregroundStyle(.secondary).accessibilityHidden(true)
                                    }
                                    Text(app.name).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Text(String(format: "%.1f cores", app.cores)).monospacedDigit()
                                Text(ByteFormat.string(app.memory)).monospacedDigit()
                                if model.canQuit(app) {
                                    Button("Quit…") { model.quit(app) }.buttonStyle(.textLink).accessibilityLabel("Quit \(app.name)").help("Asks you first. The app can offer to save open work.")
                                } else { Text("") }
                            }
                            .font(.callout)
                        }
                    }
                }
                Text("Memory counts each helper separately, so shared parts can be counted twice. Compare apps with it rather than adding it up.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Couldn't read what's running.").font(.callout).foregroundStyle(.secondary)
            }
        }
        .task { await model.refreshLoad() }
    }
}
