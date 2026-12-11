import Foundation

enum ChopMethod: String, Codable, CaseIterable {
    case transient = "Transient", equal = "Equal", grid = "Grid", manual = "Manual"
}

enum ChopPlay: String, Codable, CaseIterable {
    case oneShot = "One shot", noteOn = "Note on", loop = "Loop"
}

// Musical duration is independent of the source selection and pitch.
enum ChopFit:Int,Codable,CaseIterable {
    case natural=0,note = -1,clip = -2
    case sixteenth=1,eighth=2,beat=4,twoBeats=8,bar=16,twoBars=32,fourBars=64,eightBars=128
    var title:String {
        switch self{
        case .natural:return "Original"
        case .note:return "Fit note"
        case .clip:return "Fit clip"
        case .sixteenth:return "1/16"
        case .eighth:return "1/8"
        case .beat:return "1 beat"
        case .twoBeats:return "2 beats"
        case .bar:return "1 bar"
        case .twoBars:return "2 bars"
        case .fourBars:return "4 bars"
        case .eightBars:return "8 bars"
        }
    }
    var fitted:Bool {self != .natural}
    func ticks(note:Int,remaining:Int)->Int {
        switch self{
        case .natural,.note:return min(max(1,note),max(1,remaining))
        case .clip:return max(1,remaining)
        default:return min(rawValue,max(1,remaining))
        }
    }
    func previewTicks(note:Int?,clip:Int?)->Int? {
        switch self{
        case .natural:return nil
        case .note:return note
        case .clip:return clip
        default:return rawValue
        }
    }
}
struct ChopVoice: Codable, Equatable {
    var play = ChopPlay.oneShot
    var reverse = false
    var pitch:Int?
    var stretch:Bool?
    var fit:ChopFit?
}

struct ChopRegion: Codable, Equatable {
    var start: Int
    var end: Int

    func valid(frames: Int) -> Bool { start >= 0 && end > start && end <= frames }
}

// Editor preferences affect future edits only. Visibility never creates cuts.
struct ChopAssistSettings:Equatable {
    var zeroCross=true,showTransients=true,snapTransients=false
    var thresholdDB=8.0
    static let zeroRadius=220 // ±5 ms at 44.1 kHz
    static let transientRadius=1323 // ±30 ms
    static let free=Self(zeroCross:false,showTransients:false,snapTransients:false)
    func target(_ frame:Int,in bounds:ClosedRange<Int>,sample:Sample,radius:Int=Self.transientRadius)->Int {
        let clamped=min(bounds.upperBound,max(bounds.lowerBound,frame))
        guard snapTransients else{return clamped}
        let candidates=sample.transients(threshold:thresholdDB).filter{
            bounds.contains($0.frame) && abs($0.frame-clamped)<=radius
        }
        return candidates.min{a,b in
            let da=abs(a.frame-clamped),db=abs(b.frame-clamped)
            return da==db ? a.strengthDB>b.strengthDB:da<db
        }?.frame ?? clamped
    }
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

    mutating func regenerate(_ method: ChopMethod, sample: Sample, tempo: Double, thresholdDB:Double?=nil) throws {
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
            if let thresholdDB {
                let detected=sample.transients(threshold:thresholdDB).filter{$0.frame>start && $0.frame<end}
                let strongest=detected.sorted{a,b in a.strengthDB==b.strengthDB ? a.frame<b.frame:a.strengthDB>b.strengthDB}
                points=[start]+strongest.prefix(15).map(\.frame).sorted()+[end]
            }else{
                let candidates = sample.rankedAttacks.filter { $0 > start && $0 < end }
                let take = Int((Double(candidates.count * options.sensitivity) / 100).rounded())
                points = [start] + candidates.prefix(take).sorted() + [end]
            }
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
    func transients(threshold:Double)->[SampleTransient] {
        // Old synthetic/test fixtures have ranked markers but not PCM analysis.
        // Real restored recordings are analysed during open.
        let all=transientAnalysis ?? rankedAttacks.enumerated().map{index,frame in
            SampleTransient(frame:frame,strengthDB:max(3,24-Double(index)))
        }
        return all.filter{(0..<frames).contains($0.frame) && $0.strengthDB>=threshold}
    }
    func region(_ part: Int) -> ChopRegion { ChopRegion(start: cuts[part], end: cuts[part+1]) }
    func voice(_ part: Int) -> ChopVoice {
        guard let voices=chopOptions?.voices,voices.indices.contains(part) else{return ChopVoice()}
        return voices[part]
    }
    func songRegion(_ part:Int)->SongSampleRegion? {
        guard (0..<count).contains(part) else{return nil}
        let r=region(part),v=voice(part)
        return SongSampleRegion(asset:id,start:r.start,end:r.end,pitch:v.pitch ?? chopOptions?.pitch ?? 0,
                                reverse:v.reverse,stretch:v.stretch ?? (chopOptions?.playbackMode == .stretch),fit:v.fit)
    }
}

extension Pad {
    func region(in sample: Sample) -> ChopRegion? {
        if let chopRegion { return chopRegion }
        guard (0..<sample.count).contains(slice) else { return nil }
        return sample.region(slice)
    }
}
