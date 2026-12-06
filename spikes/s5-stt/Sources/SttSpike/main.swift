// S5: FluidAudio Parakeet TDT v3 — latency, real-time factor, and agent-name accuracy.
import Foundation
import FluidAudio

func wer(_ ref: String, _ hyp: String) -> Double {
    func norm(_ s: String) -> [String] {
        s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }
    let r = norm(ref), h = norm(hyp)
    var d = Array(0...h.count)
    for i in 1...max(r.count, 1) where !r.isEmpty {
        var prev = d[0]; d[0] = i
        for j in 1...max(h.count, 1) where !h.isEmpty {
            let tmp = d[j]
            d[j] = min(d[j] + 1, d[j - 1] + 1, prev + (r[i - 1] == h[j - 1] ? 0 : 1))
            prev = tmp
        }
    }
    return r.isEmpty ? 0 : Double(d[h.count]) / Double(r.count)
}

let args = CommandLine.arguments.dropFirst()
let pairs: [(URL, String)] = stride(from: 0, to: args.count, by: 2).map {
    let a = Array(args); return (URL(fileURLWithPath: a[$0]), a[$0 + 1])
}

let t0 = Date()
let models = try await AsrModels.downloadAndLoad(version: .v3)
let loadSec = Date().timeIntervalSince(t0)
let asr = AsrManager(config: .default)
try await asr.loadModels(models)
print(String(format: "model download+load: %.1fs", loadSec))

// Warm-up so the first measured run isn't paying ANE compile cost.
var warm = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
_ = try await asr.transcribe(pairs[0].0, decoderState: &warm)

for (url, ref) in pairs {
    var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
    let t = Date()
    let r = try await asr.transcribe(url, decoderState: &state)
    let wall = Date().timeIntervalSince(t)
    print(String(format: "[%@] audio=%.1fs wall=%.0fms RTF=%.0fx WER=%.1f%%", url.lastPathComponent, r.duration, wall * 1000, r.duration / wall, wer(ref, r.text) * 100))
    print("   ref: \(ref)\n   hyp: \(r.text)")
}
