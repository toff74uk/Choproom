import Foundation

let bankLetters = ["A", "B", "C", "D"]
let sampleRate = 44_100
let demoVoices = ["Kick", "Snare", "Closed hat", "Open hat", "Low tom", "Clap", "Rim", "Shaker", "Sub kick", "High tom", "Tick", "Conga", "Zap", "Ride", "Woodblock", "Noise"]
func padName(_ index: Int) -> String { String(format: "%@%02d", bankLetters[index / 16], index % 16 + 1) }

struct Sample: Codable, Identifiable {
    let id: UUID
    var name: String
    let file: String
    let frames: Int
    let peaks: [Float]
    let attacks: [Int]
    var cuts: [Int]
    var demo = false

    static func equal(_ count: Int, frames: Int) -> [Int] {
        let n = min(frames, max(1, count))
        return (0...n).map { frames * $0 / n }
    }
    var count: Int { cuts.count - 1 }
    func title(_ slice: Int) -> String {
        demo && cuts == Self.equal(16, frames: frames) ? demoVoices[slice] : String(format: "Chop %02d", slice + 1)
    }
}

struct Pad: Codable {
    var instrumentNote: Int?
    var sample: UUID?
    var slice = 0
    var level = 0.85
    var pan = 0.0
    var semitones = 0
    var reverse = false
    var gate = false
    var mute = false
    var choke = 0
    // Optional fields keep the original session format readable.
    var solo: Bool?
    var fx: Rack?
    var insert: PluginState?
    var isolatedInstrument: Bool?
    var hasInstrumentStrip: Bool { instrumentNote != nil && isolatedInstrument == true }
}

struct Rack: Codable {
    var enabledEffects: [String]?
    var cutoff = 18_000.0
    var resonance = 0.0
    var drive = 0.0
    var crush = 0.0
    var compression = 0.0
    var delay = 0.0
    var reverb = 0.0
    var native: CRMix {
        CRMix(cutoff: Float(cutoff), resonance: Float(resonance), drive: Float(drive), crush: Float(crush),
              compression: Float(compression), delay: Float(delay), reverb: Float(reverb))
    }
}

struct Session: Codable {
    var version = 1
    var samples: [Sample] = []
    var pads = Array(repeating: Pad(), count: 64)
    var patterns = Array(repeating: Array(repeating: UInt16(0), count: 64), count: 4)
    var tempo = 100.0
    var swing = 0.0
    var rack = Rack()
    var instrument: PluginState?
    var insert: PluginState?
    func plugin(_ slot: Slot) -> PluginState? { slot == .instrument ? instrument : insert }
    mutating func setPlugin(_ state: PluginState?, in slot: Slot) {
        if slot == .instrument { instrument = state } else { insert = state }
    }

    func audible(_ n: Int) -> Bool {
        !pads[n].mute && (pads[n].solo == true || !pads.contains { $0.solo == true })
    }

    func validated() throws -> Self {
        let ids = Set(samples.map(\.id))
        guard version == 1, pads.count == 64, patterns.count == 4, patterns.allSatisfy({ $0.count == 64 }),
              samples.count <= 32, ids.count == samples.count,
              samples.allSatisfy({ s in
                  s.frames > 0 && s.frames <= 120 * sampleRate && s.file == URL(fileURLWithPath: s.file).lastPathComponent &&
                  (2...17).contains(s.cuts.count) && s.cuts.first == 0 && s.cuts.last == s.frames &&
                  zip(s.cuts, s.cuts.dropFirst()).allSatisfy { $0.0 < $0.1 }
              }), pads.allSatisfy({ p in
                  guard let id = p.sample else { return true }
                  return samples.contains { $0.id == id && (0..<$0.count).contains(p.slice) }
              })
        else { throw StudioError("The saved session could not be read.") }
        return self
    }
}

struct StudioError: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
