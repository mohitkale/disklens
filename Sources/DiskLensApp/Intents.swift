import AppIntents
import DiskLensCore
import Foundation
import UniformTypeIdentifiers

// Actions for Apple's Shortcuts app. Each works on a private temporary copy and hands back a new file;
// the file given to it is never changed. scripts/build-app.sh compiles this file on its own to tell
// Shortcuts about the actions, so it may only use DiskLensCore.

private struct ActionError: Error, CustomLocalizedStringResourceConvertible {
    let text: String
    var localizedStringResource: LocalizedStringResource { "\(text)" }
}

private enum Work {
    /// Runs `body` on a copy of each file.
    static func each(_ files: [IntentFile], _ body: (URL) async -> QuickActions.Result) async throws -> [IntentFile] {
        guard !files.isEmpty else { throw ActionError(text: "Give this action one or more files.") }
        var out: [IntentFile] = []
        for f in files {
            let url = try copy(f), r = await body(url)
            guard let made = r.url else { throw ActionError(text: "\(f.filename): \(r.message)") }
            out.append(IntentFile(data: try Data(contentsOf: made), filename: made.lastPathComponent, type: UTType(filenameExtension: made.pathExtension)))
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        return out
    }

    static func copy(_ f: IntentFile) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("disklens-action-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent((f.filename as NSString).lastPathComponent)
        try f.data.write(to: url)
        return url
    }
}

struct MakeSmallerIntent: AppIntent {
    static let title: LocalizedStringResource = "Make Files Smaller"
    static let description = IntentDescription("Makes smaller copies of pictures, videos and PDFs, on this Mac. Stops with a reason when a file is already compact.")
    @Parameter(title: "Files", supportedTypeIdentifiers: ["public.image", "public.movie", "com.adobe.pdf"]) var files: [IntentFile]
    static var parameterSummary: some ParameterSummary { Summary("Make \(\.$files) smaller") }
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> { .result(value: try await Work.each(files, QuickActions.smaller)) }
}

struct SafeCopyIntent: AppIntent {
    static let title: LocalizedStringResource = "Make Safe to Share"
    static let description = IntentDescription("Covers faces, codes and private numbers in pictures, redacts email addresses and numbers in PDFs, and removes places, devices and names from photos, videos, PDFs and Office files.")
    @Parameter(title: "Files", supportedTypeIdentifiers: ["public.image", "public.movie", "com.adobe.pdf", "public.item"]) var files: [IntentFile]
    static var parameterSummary: some ParameterSummary { Summary("Make \(\.$files) safe to share") }
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> { .result(value: try await Work.each(files, QuickActions.safeCopy)) }
}

enum PictureFormat: String, AppEnum {
    case jpeg, png, heic, tiff
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Picture Format"
    static let caseDisplayRepresentations: [PictureFormat: DisplayRepresentation] = [.jpeg: "JPEG", .png: "PNG", .heic: "HEIC", .tiff: "TIFF"]
}

struct ConvertPicturesIntent: AppIntent {
    static let title: LocalizedStringResource = "Convert Pictures"
    static let description = IntentDescription("Converts pictures to JPEG, PNG, HEIC or TIFF. Location and camera details are left out.")
    @Parameter(title: "Pictures", supportedTypeIdentifiers: ["public.image"]) var files: [IntentFile]
    @Parameter(title: "Format", default: .jpeg) var format: PictureFormat
    static var parameterSummary: some ParameterSummary { Summary("Convert \(\.$files) to \(\.$format)") }
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let f = ImageConvertOptions.Format(rawValue: format.rawValue) ?? .jpeg
        return .result(value: try await Work.each(files) { QuickActions.convert($0, to: f) })
    }
}

struct ReadTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Read Text in Pictures and PDFs"
    static let description = IntentDescription("Returns the words in a picture or PDF, scanned pages included.")
    @Parameter(title: "File", supportedTypeIdentifiers: ["public.image", "com.adobe.pdf"]) var file: IntentFile
    static var parameterSummary: some ParameterSummary { Summary("Read the text in \(\.$file)") }
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let url = try Work.copy(file)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let text = QuickActions.text(in: url)
        guard !text.isEmpty else { throw ActionError(text: "No text was found in \(file.filename).") }
        return .result(value: text)
    }
}

struct MergePDFsIntent: AppIntent {
    static let title: LocalizedStringResource = "Merge PDFs"
    static let description = IntentDescription("Joins PDFs into one, in the order given.")
    @Parameter(title: "PDFs", supportedTypeIdentifiers: ["com.adobe.pdf"]) var files: [IntentFile]
    static var parameterSummary: some ParameterSummary { Summary("Merge \(\.$files)") }
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        guard files.count > 1 else { throw ActionError(text: "Give this action two or more PDFs.") }
        let urls = try files.map(Work.copy)
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
        let out = try PDFTools.merge(urls.map(\.path), to: urls[0].deletingLastPathComponent().appendingPathComponent("Merged.pdf"))
        return .result(value: IntentFile(data: try Data(contentsOf: out), filename: "Merged.pdf", type: .pdf))
    }
}

struct FreeSpaceIntent: AppIntent {
    static let title: LocalizedStringResource = "Check Free Space"
    static let description = IntentDescription("Says how much space is free on this Mac and whether that's enough.")
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let s = QuickActions.spaceSentence()
        return .result(value: s, dialog: "\(s)")
    }
}
