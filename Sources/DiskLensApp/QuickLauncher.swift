import AppKit
import Carbon.HIToolbox
import DiskLensCore
import Observation
import SwiftUI

// MARK: - A shortcut that works in every app

/// Uses the system's own shortcut registration: DiskLens learns only that this one combination was pressed, so no permission is needed.
@MainActor
final class HotKey {
    static let shared = HotKey()
    enum Choice: String, CaseIterable {
        case off, controlOptionD, controlOptionSpace, optionSpace
        var title: String {
            switch self { case .off: "Off"; case .controlOptionD: "⌃⌥D"; case .controlOptionSpace: "⌃⌥Space"; case .optionSpace: "⌥Space" }
        }
        fileprivate var code: (key: Int, mods: Int)? {
            switch self {
            case .off: nil
            case .controlOptionD: (kVK_ANSI_D, controlKey | optionKey)
            case .controlOptionSpace: (kVK_Space, controlKey | optionKey)
            case .optionSpace: (kVK_Space, optionKey)
            }
        }
    }

    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var pressed: (() -> Void)?

    /// False when another app already uses it.
    @discardableResult
    func set(_ choice: Choice) -> Bool {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        guard let code = choice.code else { return true }
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                MainActor.assumeIsolated { HotKey.shared.pressed?() }
                return noErr
            }, 1, &spec, nil, &handler)
        }
        return RegisterEventHotKey(UInt32(code.key), UInt32(code.mods), EventHotKeyID(signature: 0x444C_4E53, id: 1), GetApplicationEventTarget(), 0, &ref) == noErr
    }
}

// MARK: - The launcher

@MainActor
@Observable
final class LauncherModel {
    var query = "" { didSet { picked = 0 } }
    var files: [String] = [] { didSet { picked = 0 } }
    var picked = 0
    var results: [Tool] { Tool.matching(query, files: files) }
}

@MainActor
final class LauncherPanel: NSObject, NSWindowDelegate {
    static let shared = LauncherPanel()
    private(set) var panel: NSPanel?
    let model = LauncherModel()
    weak var app: AppModel?
    var openMain: (() -> Void)?

    private final class KeyPanel: NSPanel { override var canBecomeKey: Bool { true } }

    func toggle() { if panel?.isVisible == true { hide() } else { show() } }

    func show(files: [String] = []) {
        guard let app else { return }
        model.query = ""
        model.files = files
        if panel == nil {
            let p = KeyPanel(contentRect: CGRect(x: 0, y: 0, width: 560, height: 430), styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView], backing: .buffered, defer: false)
            p.titleVisibility = .hidden
            p.titlebarAppearsTransparent = true
            for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { p.standardWindowButton(b)?.isHidden = true }
            p.title = "DiskLens Launcher"
            p.level = .floating
            p.isMovableByWindowBackground = true
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.delegate = self
            panel = p
        }
        let host = NSHostingView(rootView: LauncherView(m: model).environment(app))
        host.sizingOptions = []
        panel?.contentView = host
        panel?.setContentSize(NSSize(width: 560, height: 430))
        if let f = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame, let panel {
            panel.setFrameOrigin(CGPoint(x: f.midX - panel.frame.width / 2, y: f.midY - panel.frame.height / 2 + f.height * 0.1))
        }
        panel?.makeKeyAndOrderFront(nil)
    }

    func hide() { panel?.orderOut(nil) }
    nonisolated func windowDidResignKey(_ n: Notification) { MainActor.assumeIsolated { hide() } }

    func run(_ tool: Tool) {
        let files = model.files
        hide()
        guard let app else { return }
        // Capturing text needs whatever is on screen to stay in front.
        if tool != .captureText { NSApp.activate(); openMain?() }
        app.launch(tool, files: files)
    }
}

struct LauncherView: View {
    @Bindable var m: LauncherModel
    @Environment(AppModel.self) private var model
    @FocusState private var typing: Bool

    var body: some View {
        let results = m.results
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(m.files.isEmpty ? "What do you want to do? Try “shrink” or “blur”" : "What do you want to do with \(Tool.describe(m.files))?", text: $m.query)
                    .textFieldStyle(.plain).font(.title3).focused($typing)
                    .onSubmit { if results.indices.contains(m.picked) { LauncherPanel.shared.run(results[m.picked]) } }
                    .onKeyPress(.downArrow) { m.picked = min(results.count - 1, m.picked + 1); say(results); return .handled }
                    .onKeyPress(.upArrow) { m.picked = max(0, m.picked - 1); say(results); return .handled }
                    .onKeyPress(.escape) { LauncherPanel.shared.hide(); return .handled }
                    .accessibilityLabel("Find a tool")
            }
            .padding(16)
            if !m.files.isEmpty {
                HStack { Image(systemName: "paperclip").accessibilityHidden(true); Text(Tool.describe(m.files)).lineLimit(1).truncationMode(.middle); Spacer(); Button("Without files") { m.files = [] }.buttonStyle(.textLink) }
                    .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.bottom, 8)
            }
            Divider()
            if results.isEmpty {
                Text(m.files.isEmpty ? "No tool matches “\(m.query)”." : "No tool takes \(m.files.count == 1 ? "this file" : "all of these together")\(m.query.isEmpty ? "" : " for “\(m.query)”"). Try \(m.files.count == 1 ? "another word" : "fewer files or one kind at a time").")
                    .foregroundStyle(.secondary).padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(results.enumerated()), id: \.element) { i, t in
                                Button { LauncherPanel.shared.run(t) } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: t.symbol).frame(width: 22).foregroundStyle(i == m.picked ? Theme.brandStart : .secondary).accessibilityHidden(true)
                                        Text(t.title)
                                        Spacer()
                                        if i == m.picked { Text("↩").foregroundStyle(.secondary).accessibilityHidden(true) }
                                    }
                                    .padding(.horizontal, 12).padding(.vertical, 7)
                                    .background(i == m.picked ? Theme.brandStart.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).id(t).accessibilityAddTraits(i == m.picked ? .isSelected : [])
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: m.picked) { if results.indices.contains(m.picked) { scroll.scrollTo(results[m.picked]) } }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .ignoresSafeArea()
        .onAppear { typing = true }
        .dropDestination(for: URL.self) { urls, _ in m.files = urls.map(\.path); return true }
    }

    /// The list isn't focused while you type, so VoiceOver is told what's picked.
    private func say(_ results: [Tool]) {
        guard results.indices.contains(m.picked) else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: results[m.picked].title, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

// MARK: - Starting a tool

extension AppModel {
    /// Goes to the tool, gives it the files, and does the first harmless step. Nothing is saved or changed until you say so there.
    func launch(_ tool: Tool, files: [String] = []) {
        func pdf(_ t: PDFTool) {
            section = .pdf
            if !files.isEmpty { pdfFiles = [] }
            pdfTool = t
            pdfResults = [:]
            addPDFs(files)
            if t != .pictures { pdfFiles.removeAll { !$0.lowercased().hasSuffix(".pdf") } }
            if t.isSingle { pdfFiles = Array(pdfFiles.prefix(1)) }
            if t == .redact, let f = pdfFiles.first { redactSuggestions = PDFTools.suggestedTerms(f) }
            prepareSinglePDF()
        }
        func video(_ t: VideoEditModel.Tab) {
            section = .record
            if let f = files.first { recorder.editor.open(URL(fileURLWithPath: f)) } else { recorder.editor.choose() }
            recorder.editor.tab = t
        }
        func media(_ t: MediaTool) { section = .media; mediaTool = t }
        func organise(_ t: OrganiseTab) { section = .organise; self.organise.tab = t }
        func apps(_ t: AppsTab) {
            section = .apps
            appsTab = t
            if let f = files.first { appSearch = ((f as NSString).lastPathComponent as NSString).deletingPathExtension }
            if appFootprints.isEmpty { Task { await scanApps() } }
        }
        switch tool {
        case .shareCheck: section = .share; share.tab = .check; Task { await checkBeforeSharing(files) }
        case .cover: section = .share; share.tab = .edit; if let f = files.first { Task { await openPicture(f) } }
        case .captureText: captureText()
        case .pdfPages: pdf(.pages)
        case .pdfSign: pdf(.sign)
        case .pdfCompress: pdf(.compress)
        case .pdfMerge: pdf(.merge)
        case .pdfSplit: pdf(.split)
        case .pdfPictures: pdf(.pictures)
        case .pdfStamp: pdf(.stamp)
        case .pdfPassword: pdf(.password)
        case .pdfSearchable: pdf(.searchable)
        case .pdfRedact: pdf(.redact)
        case .shrink: section = .shrink; addShrinkFiles(files)
        case .convert: media(.convert); addConvert(paths: files)
        case .trim: video(.trim)
        case .gif: video(.size)
        case .subtitles: video(.subtitles)
        case .cleanSound: video(.sound)
        case .record: section = .record
        case .enhance:
            media(.enhance)
            Task {
                for f in files where !enhanceItems.contains(where: { $0.filePath == f }) { if let i = await MediaLibrary.item(at: f), i.kind == .photo { enhanceItems.append(i) } }
                enhancePreviewID = enhanceItems.first { $0.filePath == files.first }?.id ?? enhanceItems.first?.id
                await refreshEnhancePreview()
            }
        case .cutout:
            media(.cutout)
            Task {
                for f in files where !cutoutItems.contains(where: { $0.filePath == f }) { if let i = await MediaLibrary.item(at: f), i.kind == .photo { cutoutItems.append(i) } }
                cutoutPreviewID = cutoutItems.first { $0.filePath == files.first }?.id ?? cutoutItems.first?.id
                await refreshCutoutPreview()
            }
        case .collage: media(.collage); Task { await addCollage(paths: files) }
        case .events: media(.events)
        case .find: organise(.find)
        case .rename: organise(.rename); if !files.isEmpty { addRename(files) }
        case .smartNames: organise(.smart); Task { await addSmart(files) }
        case .tidy: organise(.tidy); if let f = files.first { self.organise.folder = f; self.organise.tidyPlan = nil }; Task { await previewTidy() }
        case .downloadedFrom: organise(.sources)
        case .screenshots: organise(.screenshots)
        case .duplicates: section = .duplicates; duplicatesTab = .identical
        case .similar: section = .duplicates; duplicatesTab = .similar
        case .uninstall, .trust: apps(.uninstall)
        case .leftovers: apps(.leftovers)
        case .startup: apps(.startup)
        case .checkup: section = .health; Task { await runCheckup() }
        case .slow, .watch: section = .health
        case .awake: section = .health; awake.look()
        case .keepAwake: section = .health; if !awake.isOn { awake.start(minutes: awake.minutes) }
        case .archive: section = .health; if !files.isEmpty { addArchive(files) }
        case .quickClean: Task { await quickClean() }
        case .scan: section = .overview; Task { await scan() }
        case .privacy: section = .privacy
        case .explore: section = .explore
        case .history: section = .history
        }
    }

    func setUpLauncher(open: @escaping () -> Void) {
        let panel = LauncherPanel.shared
        panel.app = self
        panel.openMain = { if !NSApp.windows.contains(where: { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible }) { open() } }
        HotKey.shared.pressed = { panel.toggle() }
        guard !DemoData.isEnabled else { return }
        AppDelegate.ready { [weak self] in self?.offerTools(for: $0) }
        HotKey.shared.set(HotKey.Choice(rawValue: UserDefaults.standard.string(forKey: Prefs.launcherKey) ?? "") ?? .controlOptionD)
    }

    /// Files dropped on the app, from anywhere: the tools that suit them.
    func offerTools(for urls: [URL]) {
        let paths = urls.filter(\.isFileURL).map(\.path)
        guard !paths.isEmpty else { return }
        LauncherPanel.shared.show(files: paths)
    }
}

/// Files dropped on the Dock icon or opened with DiskLens.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor private static var handler: (([URL]) -> Void)?
    @MainActor private static var waiting: [URL] = []
    @MainActor private static var settled = false

    /// A file that starts DiskLens arrives while the app is still opening its window, and anything shown then
    /// disappears again. Those files wait a moment.
    @MainActor static func ready(_ h: @escaping ([URL]) -> Void) {
        guard handler == nil else { return }
        handler = h
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            settled = true
            if !waiting.isEmpty { h(waiting); waiting = [] }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { if Self.settled, let h = Self.handler { h(urls) } else { Self.waiting += urls } }
    }
}

// MARK: - Keep Awake

@MainActor
@Observable
final class AwakeModel {
    private let keeper = KeepAwake()
    private var timer: Task<Void, Never>?
    private(set) var isOn = false
    private(set) var until: Date?
    private(set) var blockers: [SleepBlocker]?
    private(set) var looked = false
    /// 0 means until turned off.
    var minutes = 60
    var screen = true

    var label: String { !isOn ? "Off" : until.map { "On until \($0.formatted(date: .omitted, time: .shortened))" } ?? "On until you turn it off" }

    func start(minutes m: Int) {
        guard !DemoData.isEnabled else { return }
        isOn = keeper.start(seconds: m == 0 ? nil : Double(m) * 60, screen: screen)
        until = keeper.until
        timer?.cancel()
        if m > 0 { timer = Task { try? await Task.sleep(for: .seconds(m * 60)); if !Task.isCancelled { stop() } } }
        look()
    }

    func stop() {
        timer?.cancel()
        keeper.stop()
        (isOn, until) = (false, nil)
        look()
    }

    func look() {
        blockers = DemoData.isEnabled ? [SleepBlocker(app: "Music", reason: "is playing sound, or keeps the sound on", since: Date().addingTimeInterval(-5400), screen: false),
                                         SleepBlocker(app: "Time Machine", reason: "is making a backup", since: Date().addingTimeInterval(-600), screen: false)] : SleepKit.blockers()
        looked = true
    }
}

struct AwakeCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var a = model.awake
        Card {
            HStack(alignment: .top) {
                SectionHeader(title: "Sleep", subtitle: a.looked ? SleepKit.sentence(a.blockers) : nil, symbol: "moon.zzz")
                Spacer()
                Button { a.look() } label: { Label("Look Again", systemImage: "arrow.clockwise") }.buttonStyle(SoftButtonStyle())
            }
            ForEach(a.blockers ?? []) { b in
                Text("**\(b.app)** \(b.reason)\(b.since.map { ", since \($0.formatted(date: Calendar.current.isDateInToday($0) ? .omitted : .abbreviated, time: .shortened))" } ?? "")\(b.screen ? ". The screen stays on too." : ".")").font(.callout)
            }
            Divider()
            HStack(spacing: 12) {
                Toggle("Keep Awake", isOn: Binding { a.isOn } set: { $0 ? a.start(minutes: a.minutes) : a.stop() }).toggleStyle(.switch)
                Picker("For", selection: $a.minutes) {
                    Text("30 minutes").tag(30)
                    Text("1 hour").tag(60)
                    Text("2 hours").tag(120)
                    Text("5 hours").tag(300)
                    Text("Until I turn it off").tag(0)
                }
                .fixedSize()
                Toggle("Keep the screen on too", isOn: $a.screen)
                Spacer()
                Text(a.label).font(.callout).foregroundStyle(a.isOn ? Theme.safe : .secondary)
            }
            .onChange(of: a.minutes) { if a.isOn { a.start(minutes: a.minutes) } }
            .onChange(of: a.screen) { if a.isOn { a.start(minutes: a.minutes) } }
            Text("Ends by itself if you quit DiskLens. Closing the lid still puts a laptop to sleep, and it uses more battery.").font(.caption).foregroundStyle(.secondary)
        }
        .task { a.look() }
    }
}

// MARK: - Bigger text and controls

/// macOS has no text size setting for apps like this, so DiskLens enlarges its whole page instead.
enum Zoom {
    static let key = "pageZoom", steps = [1.0, 1.15, 1.3, 1.5]
    static func next(_ z: Double, _ by: Int) -> Double { steps[min(steps.count - 1, max(0, (steps.firstIndex { $0 >= z - 0.01 } ?? 0) + by))] }
}

struct Zoomed<Content: View>: View {
    @AppStorage(Zoom.key) private var zoom = 1.0
    @ViewBuilder var content: Content
    var body: some View {
        if zoom <= 1 { content } else {
            GeometryReader { g in
                content.frame(width: g.size.width / zoom, height: g.size.height / zoom).scaleEffect(zoom, anchor: .topLeading).frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
            }
        }
    }
}
