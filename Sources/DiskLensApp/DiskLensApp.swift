import AppKit
import DiskLensCore
import SwiftUI

struct DiskLensApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()
    @AppStorage(Zoom.key) private var zoom = 1.0
    @AppStorage(Prefs.showMenuBar) private var showMenuBar = true

    init() {
        // Lets the app come to the front when launched straight from the binary (swift run).
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.servicesProvider = ServiceProvider.shared
        NSUpdateDynamicServices()
    }

    var body: some Scene {
        WindowGroup("DiskLens", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 1040, minHeight: 680)
                .task {
                    // Never scans on its own: first launch shows the welcome (recommending a full scan),
                    // later launches show saved results with a nudge when they're old.
                    model.startMonitoring()
                    await UISnapshots.capture(model)
                }
        }
        .windowToolbarStyle(.unified)
        // Opened files go to the launcher, not to a second window.
        .handlesExternalEvents(matching: [])
        .commands {
            CommandGroup(after: .newItem) {
                Button("Find a Tool…") { LauncherPanel.shared.show() }
                    .keyboardShortcut("l")
                Button("Scan Now") { Task { await model.scan() } }
                    .keyboardShortcut("r")
                    .disabled(model.isBusy)
                Button("Quick Clean…") { Task { await model.quickClean() } }
                    .keyboardShortcut("k")
                    .disabled(model.isBusy)
                Button("Capture Text from Screen") { model.captureText() }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
            }
            CommandGroup(before: .toolbar) {
                Button("Bigger") { zoom = Zoom.next(zoom, 1) }.keyboardShortcut("+").disabled(zoom >= Zoom.steps.last!)
                Button("Smaller") { zoom = Zoom.next(zoom, -1) }.keyboardShortcut("-").disabled(zoom <= 1)
                Button("Actual Size") { zoom = 1 }.keyboardShortcut("0")
                Divider()
            }
            CommandMenu("Go") {
                ForEach(Array(AppSection.allCases.enumerated()), id: \.element) { i, s in
                    if i < 9 { Button(s.title) { model.section = s }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)"))) } else { Button(s.title) { model.section = s } }
                }
            }
        }

        Settings {
            SettingsView()
        }

        // Demo runs (screenshots) hide it and must never write that back into the user's real settings.
        MenuBarExtra(isInserted: Binding(get: { showMenuBar && !DemoData.isEnabled }, set: { if !DemoData.isEnabled { showMenuBar = $0 } })) {
            MenuBarContent().environment(model)
        } label: {
            MenuBarLabel().environment(model)
        }
        .menuBarExtraStyle(.window)
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var dropping = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            VStack(spacing: 0) {
                brand
                List(AppSection.allCases, selection: Binding(get: { model.section }, set: { if let s = $0 { model.section = s } })) { section in
                    Label(section.title, systemImage: section.symbol)
                        .badge(badge(for: section))
                        .tag(section)
                        .help(sectionHelp(section))
                        .handCursor()
                }
                .listStyle(.sidebar)
                driveFooter
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 230)
        } detail: {
            Zoomed { switch model.section {
            case .overview: OverviewView()
            case .cleanup: CleanupView()
            case .shrink: ShrinkView()
            case .pdf: PDFToolsView()
            case .share: ShareView()
            case .organise: OrganiseView()
            case .health: HealthView()
            case .duplicates: DuplicatesView()
            case .apps: AppsView()
            case .privacy: PrivacyView()
            case .media: MediaView()
            case .record: RecordView()
            case .explore: ExploreView()
            case .history: HistoryView()
            } }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) { JobsButton() }
            ToolbarItem(placement: .primaryAction) { ScanControls() }
        }
        .sheet(isPresented: Binding(get: { model.plan != nil }, set: { if !$0 { model.dismissPlan() } })) {
            CleanupSheet().environment(model).interactiveDismissDisabled(model.plan?.phase == .running)
        }
        .sheet(isPresented: Binding(get: { model.undoJob != nil }, set: { if !$0 { model.undoJob = nil } })) {
            UndoSheet().environment(model).interactiveDismissDisabled(model.undoJob?.phase == .running)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshAccess()
        }
        // Pages with their own drop area take files themselves; anywhere else, DiskLens shows what it can do with them.
        .dropDestination(for: URL.self) { urls, _ in model.offerTools(for: urls); return true } isTargeted: { dropping = $0 }
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.brandStart, lineWidth: dropping ? 3 : 0).allowsHitTesting(false))
        .onAppear { model.setUpLauncher { openWindow(id: "main") } }
    }

    private func sectionHelp(_ section: AppSection) -> String {
        switch section {
        case .overview: "Drive usage, insights and categories"
        case .cleanup: "Everything that can be cleaned, with what depends on it. Safe total shown on the right."
        case .shrink: "Make big videos, PDFs and photos smaller, and see which files would save the most"
        case .share: "See what a file gives away before you send it, cover faces and text, and copy text off the screen"
        case .organise: "Find files by what you remember, rename many at once, sort Downloads, and see where files came from"
        case .health: "Is my Mac OK? A full checkup, what's slowing it down, your drive's health, what \"System Data\" really is, archiving to an external drive, and watched folders"
        case .pdf: "Compress, merge, split, make searchable and redact PDFs, on this Mac"
        case .duplicates: "Find identical files and similar or blurry photos, and keep the best one"
        case .apps: "Uninstall apps with everything they leave behind, find leftovers of removed apps, and see what starts with your Mac"
        case .privacy: "See what your photos, videos and documents reveal (location, device, names) and remove it"
        case .media: "Turn events into videos, make collages, convert and resize photos and videos"
        case .record: "Record your screen, a window or part of it, your camera, or both, with computer audio and your microphone"
        case .explore: "Browse and search folders by size"
        case .history: "Free space over time, before/after comparisons and the cleanup log"
        }
    }

    private func badge(for section: AppSection) -> Text? {
        guard section == .cleanup, !model.findings.isEmpty else { return nil }
        return Text(ByteFormat.string(model.reclaimable(.safe)))
    }

    private var brand: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 0) {
                Text("DiskLens").font(.headline)
                Text("Local · private · safe").font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 10)
    }

    @ViewBuilder private var driveFooter: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let s = model.latest {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(model.volumeName).font(.caption.weight(.semibold))
                        Spacer()
                        Text("\(ByteFormat.string(s.free)) free").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.quaternary)
                            Capsule().fill(Theme.brand).frame(width: geo.size.width * s.usedFraction)
                        }
                    }
                    .frame(height: 6)
                }
                .help("\(ByteFormat.string(s.used)) used, \(ByteFormat.string(s.free)) free of \(ByteFormat.string(s.capacity))")
            }
            if !model.hasFullDiskAccess {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Limited access", systemImage: "lock.fill").font(.caption.weight(.semibold)).foregroundStyle(Theme.review)
                    Text("Grant Full Disk Access to measure the Trash, iPhone backups and Mail.")
                        .font(.caption2).foregroundStyle(.secondary)
                        // Not fixedSize: measured at minimum width it became very tall and forced the
                        // whole window's layout taller than the window, so short windows couldn't scroll to the end.
                        .lineLimit(4)
                    Button("Open Settings") { model.openFullDiskAccessSettings() }
                        .buttonStyle(SoftButtonStyle(tint: Theme.review))
                        .help("Opens System Settings → Privacy & Security → Full Disk Access. Turn on DiskLens there, then come back.")
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.review.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }
}
