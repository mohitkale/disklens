#if os(macOS)
import AppKit
import CoreImage
import Foundation
import Vision

/// Something private found in a picture. `box` is a fraction of the picture, from the top left.
public struct PrivateSpot: Identifiable, Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable { case face = "Face", text = "Private text", code = "QR code" }
    public var id: String { "\(kind.rawValue)\(box)" }
    public let kind: Kind
    public let box: CGRect
    /// What kind of private text: "Card number".
    public let detail: String

    public init(kind: Kind, box: CGRect, detail: String = "") {
        self.kind = kind
        self.box = box
        self.detail = detail
    }
}

/// Drawn on top of a picture. Positions are fractions of the picture, from the top left.
public struct PictureMark: Identifiable, Hashable, Sendable {
    public enum Kind: String, CaseIterable, Hashable, Sendable { case cover, blur, arrow, box, text }
    public let id: UUID
    public var kind: Kind
    public var from: CGPoint
    public var to: CGPoint
    public var text: String

    public init(kind: Kind, from: CGPoint, to: CGPoint, text: String = "") {
        id = UUID()
        self.kind = kind
        self.from = from
        self.to = to
        self.text = text
    }

    public init(_ spot: PrivateSpot) {
        self.init(kind: spot.kind == .face ? .blur : .cover, from: spot.box.origin, to: CGPoint(x: spot.box.maxX, y: spot.box.maxY))
    }

    public var rect: CGRect { CGRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y)) }
}

public enum PictureTools {
    public enum Backdrop: String, CaseIterable, Sendable { case none, light, dark, blue, sunset }

    // MARK: Finding

    static func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height) }

    static func lines(_ image: CGImage) -> [(text: String, box: CGRect)] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image).perform([req])
        return (req.results ?? []).compactMap { o in o.topCandidates(1).first.map { ($0.string, flip(o.boundingBox)) } }
    }

    static func faces(_ image: CGImage) -> [CGRect] {
        let req = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: image).perform([req])
        return (req.results ?? []).map { flip($0.boundingBox) }
    }

    static func label(_ k: SensitiveFinding.Kind) -> String { k.rawValue }

    /// Faces, QR codes and lines with card numbers, codes, passwords, IDs or email addresses.
    public static func privateSpots(in image: CGImage) -> [PrivateSpot] {
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        var out = faces(image).map { PrivateSpot(kind: .face, box: $0.insetBy(dx: -$0.width * 0.12, dy: -$0.height * 0.15).intersection(whole)) }
        let found = lines(image)
        // Some details only mean something together with the words around them ("Your code is" above "481 220").
        let context = SensitiveScanner.detect(in: found.map(\.text)).0
        for l in found {
            var kinds = SensitiveScanner.detect(in: [l.text]).0
            if context.contains(.code), l.text.range(of: #"(?<!\d)\d{4,8}(?!\d)|(?<!\d)\d{3}[ -]\d{3}(?!\d)"#, options: .regularExpression) != nil { kinds.insert(.code) }
            if context.contains(.id), l.text.filter(\.isNumber).count >= 9 { kinds.insert(.id) }
            if context.contains(.seed), l.text.split(separator: " ").count >= 3 { kinds.insert(.seed) }
            if let k = SensitiveFinding.Kind.allCases.first(where: kinds.contains) { out.append(PrivateSpot(kind: .text, box: l.box.insetBy(dx: -0.006, dy: -0.006).intersection(whole), detail: label(k))) }
        }
        let codes = VNDetectBarcodesRequest()
        codes.symbologies = [.qr]
        try? VNImageRequestHandler(cgImage: image).perform([codes])
        out += (codes.results ?? []).map { PrivateSpot(kind: .code, box: flip($0.boundingBox).insetBy(dx: -0.01, dy: -0.01).intersection(whole)) }
        return out
    }

    // MARK: Drawing

    /// The picture with everything drawn in. Covered parts are replaced, so there's nothing underneath.
    public static func render(_ image: CGImage, marks: [PictureMark], crop: CGRect? = nil, backdrop: Backdrop = .none) -> CGImage? {
        let w = image.width, h = image.height
        guard let ctx = context(w, h) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        func px(_ r: CGRect) -> CGRect { CGRect(x: r.minX * CGFloat(w), y: (1 - r.maxY) * CGFloat(h), width: r.width * CGFloat(w), height: r.height * CGFloat(h)) }
        func pt(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * CGFloat(w), y: (1 - p.y) * CGFloat(h)) }
        let unit = CGFloat(max(w, h)), red = CGColor(red: 0.9, green: 0.16, blue: 0.13, alpha: 1)
        // Covers first, so arrows and notes stay on top of them.
        for m in marks where m.kind == .cover || m.kind == .blur {
            let r = px(m.rect).integral.intersection(CGRect(x: 0, y: 0, width: w, height: h))
            guard r.width >= 1, r.height >= 1 else { continue }
            ctx.saveGState()
            if m.kind == .blur, let soft = mosaic(image, r) {
                ctx.interpolationQuality = .none
                ctx.draw(soft, in: r)
            } else {
                ctx.setFillColor(CGColor(gray: 0, alpha: 1))
                ctx.fill(r)
            }
            ctx.restoreGState()
        }
        for m in marks {
            ctx.setStrokeColor(red)
            ctx.setFillColor(red)
            ctx.setLineWidth(max(3, unit * 0.004))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            switch m.kind {
            case .cover, .blur: break
            case .box: ctx.stroke(px(m.rect))
            case .arrow:
                let a = pt(m.from), b = pt(m.to), angle = atan2(b.y - a.y, b.x - a.x), head = max(14, unit * 0.02)
                ctx.move(to: a)
                ctx.addLine(to: CGPoint(x: b.x - cos(angle) * head * 0.8, y: b.y - sin(angle) * head * 0.8))
                ctx.strokePath()
                ctx.move(to: b)
                for side in [0.45, -0.45] { ctx.addLine(to: CGPoint(x: b.x - cos(angle + side) * head * 1.3, y: b.y - sin(angle + side) * head * 1.3)) }
                ctx.closePath()
                ctx.fillPath()
            case .text:
                let p = pt(m.from), size = max(16, unit * 0.024)
                let bounds = (m.text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)])
                ctx.setFillColor(CGColor(gray: 1, alpha: 0.92))
                let pad = size * 0.35
                ctx.addPath(CGPath(roundedRect: CGRect(x: p.x - pad, y: p.y - bounds.height - pad, width: bounds.width + pad * 2, height: bounds.height + pad * 2), cornerWidth: pad, cornerHeight: pad, transform: nil))
                ctx.fillPath()
                PDFTools.draw(m.text, size: size, color: red, ctx: ctx) { _ in CGPoint(x: p.x, y: p.y - bounds.height * 0.8) }
            }
        }
        guard var out = ctx.makeImage() else { return nil }
        if let crop {
            let r = CGRect(x: crop.minX * CGFloat(w), y: crop.minY * CGFloat(h), width: crop.width * CGFloat(w), height: crop.height * CGFloat(h)).integral
            if r.width >= 2, r.height >= 2, let c = out.cropping(to: r), let fresh = context(c.width, c.height) {
                // Drawn again, because a cropped image can still carry the parts you cut off.
                fresh.draw(c, in: CGRect(x: 0, y: 0, width: c.width, height: c.height))
                out = fresh.makeImage() ?? c
            }
        }
        return backdrop == .none ? out : frame(out, backdrop)
    }

    static func context(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// Six by six big squares. A soft blur can sometimes be undone; averages this coarse can't.
    static func mosaic(_ image: CGImage, _ r: CGRect) -> CGImage? {
        let top = CGRect(x: r.minX, y: CGFloat(image.height) - r.maxY, width: r.width, height: r.height)
        guard let part = image.cropping(to: top), let small = context(6, 6) else { return nil }
        small.interpolationQuality = .high
        small.draw(part, in: CGRect(x: 0, y: 0, width: 6, height: 6))
        return small.makeImage()
    }

    static func frame(_ image: CGImage, _ b: Backdrop) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height), pad = max(40, max(w, h) * 0.06)
        guard let ctx = context(Int(w + pad * 2), Int(h + pad * 2)) else { return nil }
        let all = CGRect(x: 0, y: 0, width: w + pad * 2, height: h + pad * 2)
        func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(red: r, green: g, blue: b, alpha: 1) }
        let colors: [CGColor] = switch b {
        case .none, .light: [c(0.96, 0.96, 0.97), c(0.88, 0.9, 0.93)]
        case .dark: [c(0.2, 0.21, 0.25), c(0.08, 0.09, 0.12)]
        case .blue: [c(0.25, 0.47, 0.83), c(0.3, 0.68, 0.5)]
        case .sunset: [c(0.98, 0.6, 0.35), c(0.75, 0.3, 0.55)]
        }
        if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: all.maxY), end: CGPoint(x: all.maxX, y: 0), options: [])
        }
        let inner = CGRect(x: pad, y: pad, width: w, height: h), shape = CGPath(roundedRect: inner, cornerWidth: min(16, pad / 3), cornerHeight: min(16, pad / 3), transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -pad * 0.1), blur: pad * 0.4, color: CGColor(gray: 0, alpha: 0.4))
        ctx.addPath(shape)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(shape)
        ctx.clip()
        ctx.draw(image, in: inner)
        return ctx.makeImage()
    }

    // MARK: Saving, checked

    public struct Saved: Sendable {
        public let path: String?
        public let message: String

        public init(path: String?, message: String) {
            self.path = path
            self.message = message
        }
    }

    /// Saves a copy and reads it back: if anything can still be read or recognised in a covered part, it isn't saved.
    public static func save(_ path: String, marks: [PictureMark], crop: CGRect? = nil, backdrop: Backdrop = .none) -> Saved {
        guard let image = MediaLibrary.thumbnail(path, maxPixels: 12_000) else { return Saved(path: nil, message: "This picture couldn't be opened.") }
        let covers = marks.filter { $0.kind == .cover || $0.kind == .blur }
        // Crop and backdrop move things around, so check the full picture first.
        guard let full = render(image, marks: marks), let final = crop == nil && backdrop == .none ? full : render(image, marks: marks, crop: crop, backdrop: backdrop) else { return Saved(path: nil, message: "Couldn't draw the copy.") }
        if !covers.isEmpty, let covered = render(image, marks: covers), leaks(original: image, covered: covered, covers: covers) {
            return Saved(path: nil, message: "Something could still be read under a covered part, so nothing was saved. Make the cover a little bigger and try again.")
        }
        let src = URL(fileURLWithPath: path), ext = src.pathExtension.lowercased()
        let keep = ["png", "heic"].contains(ext) ? ext : "jpg"
        let dest = MediaConverter.uniqueURL(src.deletingLastPathComponent().appendingPathComponent("\(src.deletingPathExtension().lastPathComponent) (\(covers.isEmpty ? "marked up" : "covered")).\(keep)"))
        guard PictureFile.write(final, to: dest, quality: 0.92) else { return Saved(path: nil, message: "Couldn't save the copy.") }
        return Saved(path: dest.path, message: covers.isEmpty ? "Saved \(dest.lastPathComponent)" : "Saved \(dest.lastPathComponent). Checked: nothing covered can be read in it.")
    }

    static func leaks(original: CGImage, covered: CGImage, covers: [PictureMark]) -> Bool {
        func inside(_ box: CGRect) -> Bool {
            let area = box.width * box.height
            return area > 0 && covers.contains { let i = $0.rect.intersection(box); return !i.isNull && i.width * i.height > area * 0.6 }
        }
        if lines(covered).contains(where: { inside($0.box) && $0.text.filter { $0.isLetter || $0.isNumber }.count >= 3 }) { return true }
        return faces(covered).contains(where: inside)
    }

    // MARK: Capture text

    /// The words in a picture, top to bottom, keeping line breaks.
    public static func text(in image: CGImage) -> String {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        req.automaticallyDetectsLanguage = true
        // Small selections have small letters: enlarging them helps a lot.
        var source = image
        if image.height < 900, let ctx = context(image.width * 2, image.height * 2) {
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width * 2, height: image.height * 2))
            source = ctx.makeImage() ?? image
        }
        try? VNImageRequestHandler(cgImage: source).perform([req])
        return (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
#endif
