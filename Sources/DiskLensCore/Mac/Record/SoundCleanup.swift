#if os(macOS)
import Accelerate
import Foundation

/// Less background noise and a more even voice, worked out with ordinary signal processing on this Mac.
/// First it learns what the recording sounds like when nobody speaks, then turns that part down.
public enum SoundCleanup {
    public struct Outcome: Sendable {
        public let url: URL
        public let quieterBy: Double
        public var sentence: String {
            quieterBy >= 3 ? "Background noise is about \(Int(quieterBy.rounded())) dB quieter next to the voice, and the loudness is more even."
                : "There was little steady background noise to remove. The loudness is more even."
        }
    }

    public static func clean(_ url: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Outcome {
        let profile = Profile()
        try await VideoEdit.readSound(url) { profile.add($0) }
        guard let p = profile.finish() else { throw VideoEdit.Failure("The sound is silent all the way through, so there's nothing to clean up.") }
        let out = VideoEdit.output(url, "clean sound"), cleaner = Cleaner(p)
        try await VideoEdit.write(url, to: out, .init(sound: cleaner), progress: progress)
        let after = Profile()
        try await VideoEdit.readSound(out) { after.add($0) }
        let gained = after.finish().map { $0.voice - $0.quiet } ?? 0
        return Outcome(url: out, quieterBy: max(0, gained - (p.voice - p.quiet)))
    }

    static let size = 1024, hop = 512, bins = 513

    /// One block of sound to frequencies and back.
    final class Transform {
        private let forward = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(size), .FORWARD)!
        private let backward = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(size), .INVERSE)!
        let window: [Float] = (0..<size).map { (i: Int) -> Float in
            let turn: Double = (Double(i) + 0.5) / Double(size)
            return Float(sin(Double.pi * turn))
        }
        var re = [Float](repeating: 0, count: size / 2), im = [Float](repeating: 0, count: size / 2)

        deinit { vDSP_DFT_DestroySetup(forward); vDSP_DFT_DestroySetup(backward) }

        func analyse(_ x: ArraySlice<Float>) {
            var a = [Float](repeating: 0, count: size / 2), b = a
            let base = x.startIndex
            for i in 0..<size / 2 { a[i] = x[base + 2 * i] * window[2 * i]; b[i] = x[base + 2 * i + 1] * window[2 * i + 1] }
            vDSP_DFT_Execute(forward, a, b, &re, &im)
        }
        /// Magnitudes of each frequency; the first and last share slot 0 in the packed format.
        func magnitudes() -> [Float] {
            var m = [Float](repeating: 0, count: bins)
            m[0] = abs(re[0]); m[bins - 1] = abs(im[0])
            for i in 1..<size / 2 { m[i] = (re[i] * re[i] + im[i] * im[i]).squareRoot() }
            return m
        }
        func synthesise(_ gains: [Float]) -> [Float] {
            re[0] *= gains[0]; im[0] *= gains[bins - 1]
            for i in 1..<size / 2 { re[i] *= gains[i]; im[i] *= gains[i] }
            var a = [Float](repeating: 0, count: size / 2), b = a
            vDSP_DFT_Execute(backward, re, im, &a, &b)
            var out = [Float](repeating: 0, count: size)
            let k = 1 / Float(2 * size)
            for i in 0..<size / 2 { out[2 * i] = a[i] * k * window[2 * i]; out[2 * i + 1] = b[i] * k * window[2 * i + 1] }
            return out
        }
    }

    struct Learned { let noise: [Float]; let quiet: Double; let voice: Double }

    /// What the quiet parts sound like, and how loud the voice is.
    final class Profile {
        private let t = Transform()
        private var rest: [Float] = []
        private var kept: [[Float]] = [], levels: [Float] = []
        private var every = 1, seen = 0

        func add(_ s: [Float]) {
            for i in stride(from: 0, to: s.count - 1, by: 2) { rest.append((s[i] + s[i + 1]) / 2) }
            var at = 0
            while rest.count - at >= size {
                let block = rest[at..<at + size]
                at += size
                let db = block.withUnsafeBufferPointer(AudioLevel.decibels)
                // Digital silence (a muted microphone) says nothing about the room.
                guard db > -85 else { continue }
                levels.append(db)
                seen += 1
                if seen % every == 0 {
                    t.analyse(block)
                    kept.append(t.magnitudes())
                    if kept.count > 4000 { kept = kept.enumerated().filter { $0.offset % 2 == 0 }.map(\.element); every *= 2 }
                }
            }
            rest.removeFirst(at)
        }

        func finish() -> Learned? {
            guard !kept.isEmpty else { return nil }
            let sorted = levels.sorted()
            func level(_ q: Double) -> Double { Double(sorted[min(sorted.count - 1, Int(Double(sorted.count) * q))]) }
            let noise = (0..<bins).map { b -> Float in let v = kept.map { $0[b] }.sorted(); return v[v.count / 8] }
            return Learned(noise: noise, quiet: level(0.1), voice: level(0.9))
        }
    }

    final class Cleaner: SoundProcessor {
        private let t = Transform(), p: Learned
        private var input: [[Float]] = [[], []], tail: [[Float]] = [[Float](repeating: 0, count: hop), [Float](repeating: 0, count: hop)]
        private var gains = [Float](repeating: 1, count: bins), loud: Float, skip = hop, owed = 0

        init(_ p: Learned) {
            self.p = p
            loud = Float(min(15, max(-12, -20 - p.voice)))
            // Starts with half a block of silence, so the very first samples are treated like all others.
            input = [[Float](repeating: 0, count: hop), [Float](repeating: 0, count: hop)]
        }

        func process(_ s: [Float]) -> [Float] {
            owed += s.count / 2
            for c in 0..<2 { input[c].append(contentsOf: stride(from: c, to: s.count, by: 2).map { s[$0] }) }
            return run()
        }

        /// Returns exactly as many samples as came in, so sound and picture stay in step.
        func flush() -> [Float] {
            for c in 0..<2 { input[c].append(contentsOf: [Float](repeating: 0, count: size * 2)) }
            return run()
        }

        private func run() -> [Float] {
            var out: [Float] = [], at = 0
            while input[0].count - at >= size {
                // The same gains for left and right, so voices don't wander.
                let mid = (0..<size).map { (input[0][at + $0] + input[1][at + $0]) / 2 }
                t.analyse(mid[...])
                let m = t.magnitudes(), level = mid.withUnsafeBufferPointer(AudioLevel.decibels)
                var g = [Float](repeating: 1, count: bins)
                for b in 0..<bins {
                    let r = m[b] > 1e-9 ? 4 * p.noise[b] / m[b] : 1
                    g[b] = max(0.1, 1 - min(1, r * r))
                }
                // Opens quickly for a word, closes slowly after it, so endings aren't cut.
                for b in 0..<bins { let n = (g[max(0, b - 1)] + g[b] + g[min(bins - 1, b + 1)]) / 3; gains[b] = n > gains[b] ? n : gains[b] * 0.8 + n * 0.2 }
                // Follows the voice slowly, and only while there is one.
                if Double(level) > p.quiet + 8 || p.voice - p.quiet < 8 { loud += (min(15, max(-12, -20 - level)) - loud) * 0.012 }
                let k = pow(10, loud / 20)
                var blocks: [[Float]] = []
                for c in 0..<2 {
                    t.analyse(input[c][at..<at + size])
                    let y = t.synthesise(gains)
                    blocks.append((0..<hop).map { tail[c][$0] + y[$0] })
                    tail[c] = Array(y[hop...])
                }
                at += hop
                if skip > 0 { skip = 0; continue }
                let n = min(hop, owed)
                owed -= n
                for i in 0..<n { out.append(limit(blocks[0][i] * k)); out.append(limit(blocks[1][i] * k)) }
            }
            for c in 0..<2 { input[c].removeFirst(at) }
            return out
        }

        /// Untouched up to 0.7, then rounded off so it never clips.
        private func limit(_ x: Float) -> Float { abs(x) <= 0.7 ? x : (x < 0 ? -1 : 1) * (0.7 + 0.25 * tanh((abs(x) - 0.7) / 0.25)) }
    }
}
#endif
