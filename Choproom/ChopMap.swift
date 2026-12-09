import Foundation

enum ChopMethod: String, Codable, CaseIterable {
    case transient = "Transient", equal = "Equal", grid = "Grid", manual = "Manual"
}

enum ChopPlay: String, Codable, CaseIterable {
    case oneShot = "One shot", noteOn = "Note on", loop = "Loop"
}

struct ChopVoice: Codable, Equatable {
    var play = ChopPlay.oneShot
    var reverse = false
}

struct ChopRegion: Codable, Equatable {
    var start: Int
    var end: Int

    func valid(frames: Int) -> Bool { start >= 0 && end > start && end <= frames }
}

struct ChopOptions: Codable, Equatable {
    var method = ChopMethod.manual
    var sensitivity = 60
    var equalCount = 8
    var gridBeats = 1
    var snap = true
    var voices: [ChopVoice] = []
    var pitch:Int?
    var playbackMode:SampleMode?
}

struct ChopMap: Equatable {
    var cuts: [Int]
    var options: ChopOptions
    var selected: Int
    var count: Int { cuts.count - 1 }

    init(_ sample: Sample, selected: Int) {
        cuts = sample.cuts
        options = sample.chopOptions ?? ChopOptions()
        if options.voices.count != sample.count {
            options.voices = Array(repeating: ChopVoice(), count: sample.count)
        }
        self.selected = min(max(0, selected), sample.count - 1)
    }

    func region(_ part: Int) -> ChopRegion { ChopRegion(start: cuts[part], end: cuts[part+1]) }

    mutating func regenerate(_ method: ChopMethod, sample: Sample, tempo: Double) throws {
        let start = cuts[0], end = cuts[count], length = end - start
        var points: [Int]
        switch method {
        case .manual:
            options.method = method
            return
        case .equal:
            points = Sample.equal(options.equalCount, frames: length).map { start + $0 }
        case .grid:
            let grid = Double(sampleRate) * 60 / tempo * Double(options.gridBeats)
            let divisions = max(1, Int(ceil((Double(length) - 0.5) / grid)))
            guard divisions <= 16 else {
                throw StudioError("This grid needs \(divisions) pads. Choose a longer division or trim the sample to fit 16 pads.")
            }
            points = (0..<divisions).map { start + Int((Double($0) * grid).rounded()) } + [end]
        case .transient:
            let candidates = sample.rankedAttacks.filter { $0 > start && $0 < end }
            let take = Int((Double(candidates.count * options.sensitivity) / 100).rounded())
            points = [start] + candidates.prefix(take).sorted() + [end]
        }
        let previous = self
        cuts = points
        options.method = method
        options.voices = (0..<count).map { index in
            let old = previous.cuts.lastIndex { $0 <= points[index] } ?? 0
            return previous.options.voices[min(old, previous.count-1)]
        }
        selected = min(selected, count-1)
    }

    mutating func insert(at frame: Int) {
        guard count < 16, frame > cuts[0], frame < cuts[count],
              !cuts.contains(frame), let next = cuts.firstIndex(where: { $0 > frame }) else { return }
        options.voices.insert(options.voices[next-1], at: next)
        cuts.insert(frame, at: next)
        selected = next
    }

    mutating func remove(boundary: Int) {
        guard boundary > 0, boundary < count else { return }
        cuts.remove(at: boundary)
        options.voices.remove(at: boundary)
        if selected >= boundary { selected -= 1 }
    }

    mutating func move(_ boundary: Int, to frame: Int, frames: Int) {
        guard cuts.indices.contains(boundary) else { return }
        let lo = boundary == 0 ? 0 : cuts[boundary-1]+1
        let hi = boundary == count ? frames : cuts[boundary+1]-1
        cuts[boundary] = max(lo, min(hi, frame))
    }
}

extension Sample {
    func region(_ part: Int) -> ChopRegion { ChopRegion(start: cuts[part], end: cuts[part+1]) }
    func voice(_ part: Int) -> ChopVoice { chopOptions?.voices[part] ?? ChopVoice() }
}

extension Pad {
    func region(in sample: Sample) -> ChopRegion? {
        if let chopRegion { return chopRegion }
        guard (0..<sample.count).contains(slice) else { return nil }
        return sample.region(slice)
    }
}
