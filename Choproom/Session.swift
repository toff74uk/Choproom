import Foundation

let bankLetters = ["A", "B", "C", "D"]
let sampleRate = 44_100
let maxSampleSeconds = 600
let sessionAudioSeconds = 720
let demoVoices = ["Kick", "Snare", "Closed hat", "Open hat", "Low tom", "Clap", "Rim", "Shaker", "Sub kick", "High tom", "Tick", "Conga", "Zap", "Ride", "Woodblock", "Noise"]
let discoVoices = ["Kick", "Snare", "Closed hat", "Open hat", "Handclap", "Tambourine", "Rim", "Shaker",
                   "Conga", "Bass pluck", "Disco stab", "Octave bass", "Low tom", "Ride", "Filter riser", "Downsweep"]
func padName(_ index: Int) -> String { String(format: "%@%02d", bankLetters[index / 16], index % 16 + 1) }

struct SampleTransient:Codable,Equatable {
    let frame:Int
    let strengthDB:Double
}
struct Sample: Codable, Identifiable {
    let id: UUID
    var name: String
    let file: String
    let frames: Int
    let peaks: [Float]
    let attacks: [Int]
    var cuts: [Int]
    var demo = false
    var discoKit: Bool?
    var factoryPack:FactorySoundPack?
    var chopOptions: ChopOptions?
    // Rebuilt from the immutable audio on load, including for legacy sessions.
    var attackOrder: [Int]?
    // Recomputed from source PCM at import/open, optional for legacy projects.
    var transientAnalysis:[SampleTransient]?
    var rankedAttacks: [Int] { attackOrder ?? Array(attacks.dropFirst().dropLast()) }

    static func equal(_ count: Int, frames: Int) -> [Int] {
        let n = min(frames, max(1, count))
        return (0...n).map { frames * $0 / n }
    }
    var count: Int { cuts.count - 1 }
    func bounds(for boundary: Int) -> ClosedRange<Int> {
        let lo = boundary == 0 ? 0 : cuts[boundary-1]+1
        let hi = boundary == count ? frames : cuts[boundary+1]-1
        return lo...hi
    }
    func title(_ slice: Int) -> String {
        if let pack=factoryPack,pack.names.indices.contains(slice){return pack.names[slice]}
        return demo && cuts == Self.equal(16, frames: frames) ? (discoKit == true ? discoVoices[slice] : demoVoices[slice]) : String(format: "Chop %02d", slice + 1)
    }
}

// Original synthesized factory sounds. Style references are descriptive;
 // no third-party ROM samples, recordings, logos or preset data are included.
enum FactorySoundPack:String,Codable,CaseIterable,Identifiable {
    case voltage="voltage-08",circuit="circuit-09",pulse="pulse-07",digital="digital-12",motion="motion-fx",house="house-hits"
    var id:String{rawValue}
    var title:String{
        switch self{case .voltage:return "Voltage 08";case .circuit:return "Circuit 09";case .pulse:return "Pulse 07";case .digital:return "Digital 12";case .motion:return "Motion FX";case .house:return "House Hits"}
    }
    var detail:String{
        switch self{
        case .voltage:return "808-style deep analogue drums"
        case .circuit:return "909-style punch and dance percussion"
        case .pulse:return "707-style digital drums and cymbals"
        case .digital:return "DMX-style punch and grain"
        case .motion:return "Transitions, impacts and synth FX"
        case .house:return "Pitched bass, chords and keyboard stabs · C"
        }
    }
    var names:[String]{
        switch self{
        case .voltage:return ["Deep kick","Short kick","Snare","Clap","Closed hat","Open hat","Low tom","Mid tom","High tom","Rim","Cowbell","Maraca","Cymbal","Clave","Sub hit C","Hand percussion"]
        case .circuit:return ["Punch kick","Hard kick","Snare","Clap","Closed hat","Open hat","Low tom","Mid tom","High tom","Rim","Ride","Shaker","Crash","Tambourine","Low conga","High conga"]
        case .pulse:return ["Kick 1","Kick 2","Snare 1","Clap","Closed hat","Open hat","Low tom","Mid tom","High tom","Rim","Cowbell","Ride","Crash","Tambourine","Snare 2","Shaker"]
        case .digital:return ["Digital kick","Short kick","Snare","Clap","Closed hat","Open hat","Low tom","Mid tom","High tom","Rim","Cowbell","Shaker","Crash","Tambourine","Low conga","High conga"]
        case .motion:return ["Noise riser","Noise fall","Sub impact","Reverse swell","Laser up","Laser down","Filter stab","Digital zap","Air burst","Tape stop","Metal hit","Space bell","Vinyl tick","Sweep hit","White noise","Transition"]
        case .house:return ["Sub bass C","Saw bass C","Acid bass C","FM bass C","Minor stab Cm","Major stab C","Minor 7 Cm7","Major 7 Cmaj7","Piano C","Electric keys C","Organ C","Brass C","Pluck C","Strings Cm","Bell C","Disco hit Cm"]
        }
    }
    var drumModel:Int32? {
        switch self {
        case .voltage:return 808
        case .circuit:return 909
        case .pulse:return 707
        case .digital:return 12
        case .motion,.house:return nil
        }
    }
    var isDrumKit:Bool {drumModel != nil}
    func duration(_ index:Int)->Double {
        if self == .motion{return [2,2,1.6,1.8,0.7,0.7,0.5,0.35,0.4,1.1,0.9,1.5,0.16,0.8,0.8,2][index]}
        if self == .house{return [0.8,0.7,0.65,0.7,0.8,0.8,0.85,0.85,1.4,1.4,1.1,0.85,0.55,1.6,1.6,0.75][index]}
        // New cut lengths distinguish revised packs from rendered audio in older songs.
        return [self == .voltage ? 1.65:0.72,0.42,0.56,0.50,0.16,0.88,0.65,0.52,0.45,0.18,
                self == .circuit ? 1.75:0.55, self == .pulse ? 1.75:0.25,2.0,0.30,0.80,0.42][index]
    }
    var cuts:[Int] {
        var result=[0];for i in 0..<names.count{result.append(result.last!+Int((duration(i)*Double(sampleRate)).rounded()))};return result
    }
}
enum SampleMode: String, Codable { case stretch, repitch }

enum SynthMode:Int,Codable,CaseIterable {
    case analogue,additive,fm,wavetable
    var title:String {["Virtual analogue","Additive","FM","Wavetable"][rawValue]}
    var panelTitle:String {["ANALOGUE","ADDITIVE","FM DIGITAL","WAVETABLE"][rawValue]}
    var detail:String {["3 oscillators · subtractive","8 harmonic partials","2-operator phase modulation","Cycle scan · spectral morph"][rawValue]}
    static var displayOrder:[Self]{[.analogue,.wavetable,.fm,.additive]}
}
// Raw normalized 1024-sample cycles, stored as compact little-endian float
// data, so a patch remains portable even if its original WAV is removed.
struct SynthWaveTable:Codable,Equatable {
    static let cycleSize=1024,maxCycles=32
    let key:UInt64
    let name:String
    let cycles:Int
    let sourceCycles:Int
    let pcm:Data
    init(name:String,cycles:Int,sourceCycles:Int,samples:[Float],key:UInt64=UInt64.random(in:1...UInt64.max)){
        self.key=key;self.name=String(name.prefix(80));self.cycles=cycles;self.sourceCycles=sourceCycles
        pcm=samples.withUnsafeBufferPointer{Data(buffer:$0)}
    }
    var samples:[Float]{
        guard pcm.count%4==0 else{return []}
        return pcm.withUnsafeBytes{raw in
            (0..<raw.count/4).map{raw.loadUnaligned(fromByteOffset:$0*4,as:Float.self)}
        }
    }
    var valid:Bool {
        guard key != 0,!name.isEmpty,name.count<=80,(1...Self.maxCycles).contains(cycles),
              sourceCycles>=cycles,sourceCycles<=4096,pcm.count==cycles*Self.cycleSize*4 else{return false}
        return samples.allSatisfy{$0.isFinite && abs($0)<=1.001}
    }
    func preview(position:Double,count:Int=128)->[Float]{
        guard (1...Self.maxCycles).contains(cycles),position.isFinite,(1...1024).contains(count),
              pcm.count==cycles*Self.cycleSize*4 else{return []}
        let data=samples,at=min(1,max(0,position))*Double(cycles-1)
        let a=Int(at),b=min(cycles-1,a+1),blend=Float(at-Double(a))
        return (0..<count).map{i in
            let offset=i*Self.cycleSize/max(1,count)
            return data[a*Self.cycleSize+offset]*(1-blend)+data[b*Self.cycleSize+offset]*blend
        }
    }
}
struct SavedSynthPatch:Codable,Identifiable,Equatable {
    var id=UUID()
    var name:String
    var settings:SynthSettings
    var valid:Bool{!name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && name.count<=64 && settings.valid}
}
// Independent from song folders; every project can recall the same user bank.
enum SynthPatchLibrary {
    static var url:URL {
        FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("LightStudio",isDirectory:true).appendingPathComponent("SynthPatches.json")
    }
    static func load(from url:URL=Self.url)throws->[SavedSynthPatch]{
        guard FileManager.default.fileExists(atPath:url.path) else{return []}
        let data=try Data(contentsOf:url)
        guard data.count<=32*1024*1024 else{throw StudioError("The patch bank exceeds the size limit.")}
        let patches=try JSONDecoder().decode([SavedSynthPatch].self,from:data)
        guard patches.count<=64,Set(patches.map(\.id)).count==patches.count,patches.allSatisfy(\.valid) else{throw StudioError("Invalid saved patch bank.")}
        return patches
    }
    static func save(_ patches:[SavedSynthPatch],to url:URL=Self.url)throws{
        guard patches.count<=64,Set(patches.map(\.id)).count==patches.count,patches.allSatisfy(\.valid) else{throw StudioError("Save up to 64 valid patches.")}
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONEncoder().encode(patches).write(to:url,options:.atomic)
    }
}
enum SynthWave:Int,Codable,CaseIterable {
    case legacy,sine,triangle,saw,square,pulse
    var title:String {["Legacy morph","Sine","Triangle","Saw","Square","Pulse"][rawValue]}
    static var oscillatorChoices:[Self] { [.sine,.triangle,.saw,.square,.pulse] }
}
enum SynthCharacter:Int,Codable,CaseIterable {
    case clean,ladder,driven,stateVariable
    var title:String {["Clean 12","Warm Ladder 24","Driven Circuit 12","Silky State Variable"][rawValue]}
}
enum SynthFilterMode:Int,Codable,CaseIterable {
    case lowPass,bandPass,highPass
    var title:String {["LP","BP","HP"][rawValue]}
}
enum SynthModTarget:Int,Codable,CaseIterable {
    case vibrato,cutoff,resonance,blend,pulseWidth
    var title:String {["Vibrato","Cutoff","Resonance","Osc blend","Pulse width"][rawValue]}
}
enum SynthLFOShape:Int,Codable,CaseIterable {
    case sine,triangle,square
    var title:String {["Sine","Triangle","Square"][rawValue]}
}
struct SynthSettings:Codable,Equatable {
    var mode=SynthMode.analogue
    var wavetable:SynthWaveTable?
    var patchName:String?
    var morph=0.25,ratio=2.0,index=1.8
    var attack=4.0,decay=180.0,sustain=0.5,release=100.0
    var cutoff=3500.0,resonance=0.15
    var harmonics:[Double]=[1,0.4,0.25,0.12,0.08,0.05,0.03,0.01]
    var mono=false
    // Optional stored properties keep old projects and the original oscillator sound intact.
    var pitchRise:Double?,fmDecay:Double?,hammer:Double?
    var sweep:Double {get{pitchRise ?? 0}set{pitchRise=newValue}}
    var indexDecay:Double {get{fmDecay ?? 0}set{fmDecay=newValue}}
    var strike:Double {get{hammer ?? 0}set{hammer=newValue}}
    var waveA:SynthWave?,waveB:SynthWave?
    var oscillatorMix:Double?,oscillatorDetune:Double?,oscillatorOctave:Int?
    var pulseWidth:Double?,subLevel:Double?,noiseLevel:Double?
    var character:SynthCharacter?,characterDrive:Double?,drift:Double?
    var filterMode:SynthFilterMode?,filterEnvAmount:Double?
    var filterAttack:Double?,filterDecay:Double?,filterSustain:Double?,filterRelease:Double?
    var voices:Int?
    var waveC:SynthWave?,oscillatorMixC:Double?,oscillatorTuneC:Double?
    var filterTracking:Double?,modRate:Double?,modAmount:Double?,modTarget:SynthModTarget?,modShape:SynthLFOShape?
    var wheelTarget:SynthModTarget?,wheelAmount:Double?,bendSemitones:Int?
    var thirdWave:SynthWave {get{waveC ?? .triangle}set{waveC=newValue}}
    var mixC:Double {get{oscillatorMixC ?? 0}set{oscillatorMixC=newValue}}
    var tuneC:Double {get{oscillatorTuneC ?? -12}set{oscillatorTuneC=newValue}}
    var tracking:Double {get{filterTracking ?? 0}set{filterTracking=newValue}}
    var lfoRate:Double {get{modRate ?? 5}set{modRate=newValue}}
    var lfoAmount:Double {get{modAmount ?? 0}set{modAmount=newValue}}
    var lfoTarget:SynthModTarget {get{modTarget ?? .vibrato}set{modTarget=newValue}}
    var lfoShape:SynthLFOShape {get{modShape ?? .sine}set{modShape=newValue}}
    var rockerTarget:SynthModTarget {get{wheelTarget ?? .vibrato}set{wheelTarget=newValue}}
    var rockerAmount:Double {get{wheelAmount ?? 0.5}set{wheelAmount=newValue}}
    var bendRange:Int {get{bendSemitones ?? 2}set{bendSemitones=newValue}}
    var wave:SynthWave {get{waveA ?? .legacy}set{waveA=newValue}}
    var secondWave:SynthWave {get{waveB ?? .saw}set{waveB=newValue}}
    var mixB:Double {get{oscillatorMix ?? 0}set{oscillatorMix=newValue}}
    var detune:Double {get{oscillatorDetune ?? 7}set{oscillatorDetune=newValue}}
    var width:Double {get{pulseWidth ?? 0.5}set{pulseWidth=newValue}}
    var sub:Double {get{subLevel ?? 0}set{subLevel=newValue}}
    var noise:Double {get{noiseLevel ?? 0}set{noiseLevel=newValue}}
    var model:SynthCharacter {get{character ?? .clean}set{character=newValue}}
    var colour:Double {get{characterDrive ?? 0}set{characterDrive=newValue}}
    var instability:Double {get{drift ?? 0}set{drift=newValue}}
    var filter:SynthFilterMode {get{filterMode ?? .lowPass}set{filterMode=newValue}}
    var envelopeAmount:Double {get{filterEnvAmount ?? 0}set{filterEnvAmount=newValue}}
    var envAttack:Double {get{filterAttack ?? 8}set{filterAttack=newValue}}
    var envDecay:Double {get{filterDecay ?? 250}set{filterDecay=newValue}}
    var envSustain:Double {get{filterSustain ?? 0}set{filterSustain=newValue}}
    var envRelease:Double {get{filterRelease ?? 180}set{filterRelease=newValue}}
    var voiceCount:Int { mono ? 1 : (voices ?? 0) }
    mutating func setVoices(_ count:Int){mono=count==1;voices=count==0 ? nil:count}
    static var productionInit:Self {
        var p=Self();p.wave = .saw;p.secondWave = .square;p.mixB=0.18
        p.detune=7;p.setVoices(8);p.cutoff=6500;p.sustain=0.65
        return p
    }
    var valid:Bool {
        let engineOK=(0...1).contains(morph) && (0.25...16).contains(ratio) && (0...12).contains(index)
        let motionOK=(-36...36).contains(sweep) && (0...5000).contains(indexDecay) && (0...1).contains(strike)
        let ampOK=(0.5...5000).contains(attack) && (1...5000).contains(decay) && (0...1).contains(sustain) && (1...5000).contains(release)
        let filterOK=(20...18000).contains(cutoff) && (0...1).contains(resonance) && (0...1).contains(colour)
        let oscillatorOK=(0...1).contains(mixB) && (-50...50).contains(detune) && (-2...2).contains(oscillatorOctave ?? 0)
        let shapeOK=(0.05...0.95).contains(width) && (0...1).contains(sub) && (0...1).contains(noise) && (0...1).contains(instability)
        let envOK=(-4...4).contains(envelopeAmount) && (0.5...5000).contains(envAttack) && (1...5000).contains(envDecay) && (0...1).contains(envSustain) && (1...5000).contains(envRelease)
        let extraOK=(0...1).contains(mixC) && (-24...24).contains(tuneC) && (0...1).contains(tracking)
        let modOK=(0.1...20).contains(lfoRate) && (0...1).contains(lfoAmount) && (0...1).contains(rockerAmount) && [2,5,7,12].contains(bendRange)
        return engineOK && motionOK && ampOK && filterOK && oscillatorOK && shapeOK && envOK && extraOK && modOK &&
            (wavetable?.valid ?? true) && (patchName?.count ?? 0)<=64 &&
            harmonics.count==8 && harmonics.allSatisfy{(-1...1).contains($0)} && [0,1,4,8,16].contains(voices ?? 0)
    }
    func native(note:Int)->CRSynth {
        var s=CRSynth();s.enabled=true;s.note=Int32(note);s.mode=Int32(mode.rawValue)
        s.morph=Float(morph);s.ratio=Float(ratio);s.index=Float(index);s.wavetableKey=wavetable?.key ?? 0
        s.pitchRise=Float(sweep);s.fmDecay=Float(indexDecay);s.hammer=Float(strike)
        s.attack=Float(attack);s.decay=Float(decay);s.sustain=Float(sustain);s.release=Float(release)
        s.cutoff=Float(cutoff);s.resonance=Float(resonance)
        s.waveA=Int32(wave.rawValue);s.waveB=Int32(secondWave.rawValue)
        s.oscMix=Float(mixB);s.detuneCents=Float(detune);s.oscOctave=Int32(oscillatorOctave ?? 0)
        s.pulseWidth=Float(width);s.subLevel=Float(sub);s.noiseLevel=Float(noise)
        s.character=Int32(model.rawValue);s.characterDrive=Float(colour);s.drift=Float(instability)
        s.filterMode=Int32(filter.rawValue);s.envAmount=Float(envelopeAmount)
        s.filterAttack=Float(envAttack);s.filterDecay=Float(envDecay);s.filterSustain=Float(envSustain);s.filterRelease=Float(envRelease)
        s.voiceLimit=Int32(voiceCount)
        s.waveC=Int32(thirdWave.rawValue);s.oscMixC=Float(mixC);s.oscTuneC=Float(tuneC)
        s.keyTrack=Float(tracking);s.lfoRate=Float(lfoRate);s.lfoAmount=Float(lfoAmount)
        s.lfoTarget=Int32(lfoTarget.rawValue);s.lfoShape=Int32(lfoShape.rawValue)
        s.wheelTarget=Int32(rockerTarget.rawValue);s.wheelAmount=Float(rockerAmount)
        withUnsafeMutableBytes(of:&s.harmonics){bytes in
            let v=bytes.bindMemory(to:Float.self)
            for i in 0..<min(8,harmonics.count){v[i]=Float(harmonics[i])}
        }
        return s
    }
}
enum LightSynthPreset:String,CaseIterable {
    case initial="Init analogue",sub="Deep sub",bass="Rubber bass",acid="Resonant acid",stab="Disco chord stab",
         pad="Silky pad",brass="Poly brass",lead="Wide lead",keys="Soft keys",
         wtInit="Init wavetable",wtPad="Glass motion",wtLead="Digital sweep",
         fmInit="Init FM",fmKeys="Electric keys",fmBass="Metal bass",
         addInit="Init additive",addOrgan="Harmonic organ",addBell="Crystal partials"
    var engine:SynthMode {
        switch self{
        case .wtInit,.wtPad,.wtLead:return .wavetable
        case .fmInit,.fmKeys,.fmBass:return .fm
        case .addInit,.addOrgan,.addBell:return .additive
        default:return .analogue
        }
    }
    static func initial(for mode:SynthMode)->Self {
        switch mode{case .analogue:return .initial;case .wavetable:return .wtInit;case .fm:return .fmInit;case .additive:return .addInit}
    }
    var settings:SynthSettings {
        var p=SynthSettings.productionInit
        p.mode=engine;p.patchName=rawValue
        switch self {
        case .initial:break
        case .sub:
            p.wave = .sine;p.secondWave = .triangle;p.mixB=0.12;p.sub=0.25;p.model = .ladder
            p.cutoff=650;p.colour=0.14;p.setVoices(1);p.decay=150;p.sustain=0.8;p.release=65
        case .bass:
            p.wave = .saw;p.secondWave = .pulse;p.mixB=0.25;p.sub=0.3;p.model = .ladder
            p.cutoff=700;p.resonance=0.33;p.colour=0.35;p.envelopeAmount=2;p.envDecay=180
            p.setVoices(1);p.decay=180;p.sustain=0.68;p.release=90
        case .acid:
            p.wave = .saw;p.mixB=0;p.model = .driven;p.cutoff=430;p.resonance=0.83
            p.colour=0.5;p.envelopeAmount=3.1;p.envDecay=140;p.setVoices(1);p.sustain=0.55;p.release=85
        case .stab:
            p.wave = .saw;p.secondWave = .square;p.mixB=0.32;p.detune=9;p.model = .stateVariable
            p.cutoff=1800;p.envelopeAmount=1.8;p.envDecay=130;p.colour=0.22;p.instability=0.13
            p.attack=3;p.decay=220;p.sustain=0.18;p.release=145;p.setVoices(8)
        case .pad:
            p.wave = .triangle;p.secondWave = .saw;p.mixB=0.4;p.detune=13;p.model = .stateVariable
            p.cutoff=4200;p.colour=0.12;p.instability=0.3;p.attack=650;p.decay=950;p.sustain=0.75;p.release=1400
            p.envelopeAmount=0.8;p.envAttack=900;p.envDecay=1200;p.envSustain=0.4;p.setVoices(8)
        case .brass:
            p.wave = .saw;p.secondWave = .saw;p.mixB=0.48;p.detune=11;p.model = .ladder
            p.cutoff=1450;p.envelopeAmount=2.1;p.envAttack=65;p.envDecay=270;p.envSustain=0.4
            p.attack=38;p.decay=380;p.sustain=0.7;p.release=220;p.colour=0.16;p.setVoices(8)
        case .lead:
            p.wave = .pulse;p.secondWave = .saw;p.width=0.34;p.mixB=0.42;p.detune=17
            p.cutoff=5600;p.resonance=0.25;p.model = .driven;p.colour=0.27;p.instability=0.12
            p.attack=8;p.sustain=0.85;p.release=170;p.setVoices(4)
        case .keys:
            p.wave = .triangle;p.secondWave = .sine;p.mixB=0.35;p.oscillatorOctave=1
            p.cutoff=3200;p.envelopeAmount=1.2;p.envDecay=320;p.attack=4;p.decay=600;p.sustain=0.28;p.release=280;p.setVoices(8)
        case .wtInit:p.morph=0.5;p.cutoff=10000
        case .wtPad:p.morph=0.18;p.attack=650;p.decay=1100;p.sustain=0.78;p.release=1600;p.cutoff=4800;p.lfoTarget = .blend;p.lfoRate=0.35;p.lfoAmount=0.6
        case .wtLead:p.morph=0.7;p.cutoff=7500;p.envelopeAmount=1.2;p.envDecay=450;p.release=220
        case .fmInit:p.ratio=1;p.index=0.8;p.cutoff=16000
        case .fmKeys:p.ratio=2;p.index=2.6;p.attack=3;p.decay=740;p.sustain=0.25;p.release=300;p.cutoff=8500
        case .fmBass:p.ratio=1.5;p.index=3.4;p.cutoff=3800;p.setVoices(1);p.decay=240;p.sustain=0.45;p.release=90
        case .addInit:p.harmonics=[1,0,0,0,0,0,0,0];p.cutoff=14000
        case .addOrgan:p.harmonics=[1,0.45,0.7,0.35,0.2,0.12,0.2,0.08];p.attack=8;p.sustain=0.9;p.release=70;p.cutoff=12000
        case .addBell:p.harmonics=[0.45,0.15,0.9,0.08,0.65,0.05,0.36,0.3];p.attack=2;p.decay=1600;p.sustain=0.08;p.release=780;p.cutoff=15000
        }
        return p
    }
}
struct Pad: Codable {
    var synth:SynthSettings?
    var synthNote:Int?
    var hasSound:Bool { sample != nil || instrumentNote != nil || synth != nil }
    var customName:String?
    var instrumentNote: Int?
    var sample: UUID?
    var slice = 0
    var level = 0.85
    var pan = 0.0
    var semitones = 0
    var sampleMode: SampleMode? = .stretch
    var stretchPercent: Int?
    var fitBeats: Int?
    // Older tuned pads used varispeed. Keep their pitch and timing when reopening a song.
    var playbackMode: SampleMode { sampleMode ?? (semitones == 0 ? .stretch : .repitch) }
    var reverse = false
    var gate = false
    var chopLoop: Bool?
    var chopRegion: ChopRegion?
    var mute = false
    var choke = 0
    // Optional fields keep the original session format readable.
    var solo: Bool?
    var fx: Rack?
    var insert: PluginState?
    var isolatedInstrument: Bool?
    var hasInstrumentStrip: Bool { instrumentNote != nil && isolatedInstrument == true }
}

struct CompressorSettings: Codable, Equatable {
    var threshold = -18.0, ratio = 4.0, attack = 10.0, release = 120.0, knee = 6.0, makeup = 0.0
    var native: CRCompressor { CRCompressor(enabled: true, threshold: Float(threshold), ratio: Float(ratio), attackMS: Float(attack), releaseMS: Float(release), kneeDB: Float(knee), makeupDB: Float(makeup)) }
    var valid: Bool { (-60...0).contains(threshold) && (1...20).contains(ratio) && (0.1...200).contains(attack) && (10...2000).contains(release) && (0...24).contains(knee) && (-12...24).contains(makeup) }
}
struct CrusherSettings: Codable, Equatable {
    var bits = 12.0, rate = 22050.0, drive = 0.0, cutoff = 18000.0
    var native: CRCrusher { CRCrusher(enabled: true, bits: Float(bits), rate: Float(rate), driveDB: Float(drive), cutoff: Float(cutoff)) }
    var valid: Bool { (2...24).contains(bits) && (200...44100).contains(rate) && (0...24).contains(drive) && (200...20000).contains(cutoff) }
}
struct ReverbSettings: Codable, Equatable {
    var decay = 1.2, preDelay = 15.0, size = 1.0, damping = 6500.0, lowCut = 150.0, width = 1.0
    var native: CRReverb { CRReverb(enabled: true, decay: Float(decay), preDelayMS: Float(preDelay), size: Float(size), damping: Float(damping), lowCut: Float(lowCut), width: Float(width)) }
    var valid: Bool { (0.2...12).contains(decay) && (0...200).contains(preDelay) && (0.5...1.4).contains(size) && (500...18000).contains(damping) && (20...1000).contains(lowCut) && (0...1).contains(width) }
}
enum EQShape: Int, Codable, CaseIterable {
    case bell, lowShelf, highShelf, notch
    var title: String { ["Bell", "Low shelf", "High shelf", "Notch"][rawValue] }
}

struct EQBand: Codable, Equatable {
    var hz: Double
    var q = 0.8
    var shape = EQShape.bell
    var bypass = false
    var valid: Bool { (20...20000).contains(hz) && (0.1...18).contains(q) }
    var native: CREQBand { CREQBand(hz: Float(hz), q: Float(q), shape: Int32(shape.rawValue), bypass: bypass) }
}

struct EQSettings: Codable {
    static let slopes = [6, 12, 18, 24, 30, 36, 48, 72, 96]
    var bands = [100.0, 400, 1600, 6400].map { EQBand(hz: $0) }
    var highPassSlope = 12, lowPassSlope = 12
    var trim = 0.0, bypass = false
    var valid: Bool {
        bands.count == 4 && bands.allSatisfy(\.valid) && Self.slopes.contains(highPassSlope)
            && Self.slopes.contains(lowPassSlope) && (-12...12).contains(trim)
    }
    var native: CREQOptions {
        CREQOptions(bands: (bands[0].native, bands[1].native, bands[2].native, bands[3].native),
                    highPassSlope: Int32(highPassSlope), lowPassSlope: Int32(lowPassSlope), trimDB: Float(trim), bypass: bypass)
    }
}

// A comparison slot contains only EQ parameters so switching A/B cannot alter the rest of the chain.
struct EQSnapshot: Codable {
    var detail: EQSettings?, gains: [Double]?
    var highHz: Double?, lowHz: Double?, highOn: Bool?, lowOn: Bool?
    init(_ rack: Rack) {
        detail = rack.eqSettings; gains = rack.bands
        highHz = rack.highPassHz; lowHz = rack.lowPassHz; highOn = rack.highPassOn; lowOn = rack.lowPassOn
    }
    func apply(to rack: inout Rack) {
        rack.eqSettings = detail; rack.bands = gains
        rack.highPassHz = highHz; rack.lowPassHz = lowHz; rack.highPassOn = highOn; rack.lowPassOn = lowOn
    }
    var valid: Bool {
        (detail?.valid ?? true) && (gains ?? []).allSatisfy { (-24...24).contains($0) }
            && [highHz, lowHz].compactMap { $0 }.allSatisfy { (20...20000).contains($0) }
    }
}

enum SaturationModel: Int, Codable, CaseIterable {
    case softClip, tube, tape, transformer, hardClip, foldback, fuzz, gentle
    var title: String { ["Soft clip","Tube","Tape","Transformer","Hard clip","Foldback","Fuzz","Gentle"][rawValue] }
}
struct SatBandSettings:Codable,Equatable {
    var model=SaturationModel.tube
    var driveDB=6.0,tone=0.0,outputDB=0.0,mix=0.5
    var valid:Bool {(0...36).contains(driveDB) && (-1...1).contains(tone) && (-24...12).contains(outputDB) && (0...1).contains(mix)}
    var native:CRSatBand {CRSatBand(model:Int32(model.rawValue),driveDB:Float(driveDB),tone:Float(tone),outputDB:Float(outputDB),mix:Float(mix))}
}
struct SaturationSettings: Codable, Equatable {
    var model = SaturationModel.tube
    var driveDB = 6.0, tone = 0.0, outputDB = 0.0
    var multiband:Bool?
    var lowCrossover:Double?,highCrossover:Double?
    var bands:[SatBandSettings]?
    var low:Double {lowCrossover ?? 180}
    var high:Double {highCrossover ?? 4000}
    var bandSettings:[SatBandSettings] {
        if let bands,bands.count==3{return bands}
        return [SatBandSettings(model:.tube,driveDB:3,tone:0,outputDB:-1,mix:0.5),
                SatBandSettings(model:.tape,driveDB:6,tone:0,outputDB:-2,mix:0.5),
                SatBandSettings(model:.gentle,driveDB:4,tone:0,outputDB:0,mix:0.35)]
    }
    var valid: Bool { (0...36).contains(driveDB) && (-1...1).contains(tone) && (-24...12).contains(outputDB) &&
        (40...2000).contains(low) && (low*2...16000).contains(high) &&
        (bands == nil || (bands?.count==3 && bands?.allSatisfy{ $0.valid } == true)) }
    var native: CRSaturation {
        var s=CRSaturation()
        s.enabled=true;s.model=Int32(model.rawValue);s.driveDB=Float(driveDB);s.tone=Float(tone);s.outputDB=Float(outputDB)
        s.multiband=multiband == true;s.lowCrossover=Float(low);s.highCrossover=Float(high)
        let b=bandSettings;s.bands=(b[0].native,b[1].native,b[2].native)
        return s
    }
}
struct ModulationSettings: Codable, Equatable {
    var mix = 0.0, rate = 0.35, depth = 3.0, delayMS = 15.0, feedback = 0.0, width = 1.0
    static var flange: Self { Self(mix:0, rate:0.2, depth:2, delayMS:3, feedback:0.45, width:0.5) }
    func valid(flange:Bool) -> Bool {
        (0...1).contains(mix) && (0.01...10).contains(rate) && (0...(flange ? 8.0 : 10.0)).contains(depth) &&
        ((flange ? 0.5 : 5.0)...(flange ? 8.0 : 30.0)).contains(delayMS) &&
        (-0.85...0.85).contains(feedback) && (0...1).contains(width)
    }
    var native: CRModulation {
        CRModulation(mix:Float(mix),rate:Float(rate),depth:Float(depth),delayMS:Float(delayMS),feedback:Float(feedback),width:Float(width))
    }
}
enum FilterCharacter:Int,Codable,CaseIterable {
    case digital,ms20Early,ms20Late,ladder,sem,acid
    var title:String {["Clean digital","MS-20 early inspired","MS-20 late inspired","Ladder inspired","SEM inspired","Acid inspired"][rawValue]}
}
struct DualFilterSettings:Codable,Equatable {
    var highOn=false,lowOn=true
    var highHz=80.0,lowHz=8000.0,highRes=0.0,lowRes=0.0,driveDB=0.0
    var highSlope=12,lowSlope=24
    var model=FilterCharacter.digital
    var valid:Bool {
        (20...20000).contains(highHz) && (20...20000).contains(lowHz) &&
        (0...1).contains(highRes) && (0...1).contains(lowRes) && (0...18).contains(driveDB) &&
        EQSettings.slopes.contains(highSlope) && EQSettings.slopes.contains(lowSlope)
    }
    var native:CRDualFilter {
        CRDualFilter(enabled:true,highOn:highOn,lowOn:lowOn,model:Int32(model.rawValue),
            highSlope:Int32(highSlope),lowSlope:Int32(lowSlope),highHz:Float(highHz),lowHz:Float(lowHz),
            highRes:Float(highRes),lowRes:Float(lowRes),driveDB:Float(driveDB))
    }
}
struct PhaserSettings:Codable,Equatable {
    var mix=0.0,rate=0.25,depth=0.65,centre=900.0,feedback=0.4,width=0.5
    var valid:Bool {(0...1).contains(mix) && (0.01...10).contains(rate) && (0...1).contains(depth) &&
        (80...6000).contains(centre) && (-0.8...0.8).contains(feedback) && (0...1).contains(width)}
    var native:CRPhaser {CRPhaser(mix:Float(mix),rate:Float(rate),depth:Float(depth),centre:Float(centre),feedback:Float(feedback),width:Float(width))}
}
struct ShapeSettings:Codable,Equatable {
    var mix=0.0,beats=1.0,phase=0.0
    var curve:[Double]=(0..<16).map { 1-exp(-Double($0)*0.38) }
    var valid:Bool {(0...1).contains(mix) && (0.0625...16).contains(beats) && (0...1).contains(phase) &&
        curve.count==16 && curve.allSatisfy{(0...1).contains($0)}}
    var native:CRShape {
        var s=CRShape();s.mix=Float(mix);s.beats=Float(beats);s.phase=Float(phase)
        withUnsafeMutableBytes(of:&s.curve){bytes in
            let values=bytes.bindMemory(to:Float.self)
            for i in 0..<min(curve.count,16){values[i]=Float(curve[i])}
        }
        return s
    }
}
struct DelaySettings:Codable,Equatable {
    var sync=true,pingPong=false
    var time=350.0,beats=0.5,feedback=0.38,lowCut=120.0,highCut=6500.0,spread=0.0,drive=0.0
    static let timeRange:ClosedRange<Double> = 1...12000
    static let beatRange:ClosedRange<Double> = 0.125...8
    var valid:Bool {
        Self.timeRange.contains(time) && Self.beatRange.contains(beats) && (0...0.95).contains(feedback) &&
        (20...2000).contains(lowCut) && (200...20000).contains(highCut) && (0...40).contains(spread) && (0...1).contains(drive)
    }
    var native:CRDelay {
        CRDelay(enabled:true,sync:sync,pingPong:pingPong,timeMS:Float(time),beats:Float(beats),feedback:Float(feedback),lowCut:Float(lowCut),highCut:Float(highCut),spreadMS:Float(spread),drive:Float(drive))
    }
}
struct Rack: Codable {
    var dualFilter:DualFilterSettings?
    var phaserSettings:PhaserSettings?
    var shapeSettings:ShapeSettings?
    var phaser:Double {
        get {phaserSettings?.mix ?? 0}
        set {var s=phaserSettings ?? PhaserSettings();s.mix=newValue;phaserSettings=s}
    }
    var shape:Double {
        get {shapeSettings?.mix ?? 0}
        set {var s=shapeSettings ?? ShapeSettings();s.mix=newValue;shapeSettings=s}
    }
    var saturation: SaturationSettings?
    var chorusSettings: ModulationSettings?
    var flangerSettings: ModulationSettings?
    var chorus: Double {
        get { chorusSettings?.mix ?? 0 }
        set { var s=chorusSettings ?? ModulationSettings(); s.mix=newValue; chorusSettings=s }
    }
    var flanger: Double {
        get { flangerSettings?.mix ?? 0 }
        set { var s=flangerSettings ?? .flange; s.mix=newValue; flangerSettings=s }
    }
    // Nil retains the original DSP and sound of saved projects.
    var compressor: CompressorSettings?
    var crusher: CrusherSettings?
    var room: ReverbSettings?
    var enabledEffects: [String]?
    // Optional for compatibility: existing sessions retain their original DSP order.
    var effectOrder: [String]?
    // Presence in the rack and processing state are deliberately independent.
    var bypassedEffects: [String]?
    func isBypassed(_ name:String) -> Bool {
        (bypassedEffects?.contains(name) ?? false) || (name == "Graphic EQ" && equalizer.bypass)
    }
    mutating func setBypass(_ name:String,_ bypass:Bool) {
        var names=Set(bypassedEffects ?? [])
        if bypass { names.insert(name) } else { names.remove(name) }
        bypassedEffects=names.isEmpty ? nil : names.sorted()
        if name == "Graphic EQ" {
            var settings=equalizer;settings.bypass=false;eqSettings=settings
        }
    }
    var bypassMask:UInt32 {
        let names=["Compressor","Saturation","Bitcrusher","Low-pass filter","Graphic EQ","Tempo delay","Room reverb","","Chorus","Flanger","Phaser","Light Shape"]
        return names.enumerated().reduce(UInt32(0)) { result,pair in
            result | (!pair.element.isEmpty && isBypassed(pair.element) ? UInt32(1)<<pair.offset : 0)
        }
    }
    var cutoff = 18_000.0
    var resonance = 0.0
    var filterHighPass: Bool?
    var filterSlope: Int?
    var drive = 0.0
    var crush = 0.0
    var compression = 0.0
    var delay = 0.0
    var echo:DelaySettings?
    var reverb = 0.0
    var highPassHz:Double?, lowPassHz:Double?
    var highPassOn:Bool?, lowPassOn:Bool?
    var eqSettings: EQSettings?
    var eqAlternate: EQSnapshot?
    var eqSlotB: Bool?
    var bands: [Double]?
    var equalizer: EQSettings { eqSettings ?? EQSettings() }
    mutating func compareEQ() {
        let current = EQSnapshot(self)
        let alternate = eqAlternate
        alternate?.apply(to: &self)
        eqAlternate = current; eqSlotB = !(eqSlotB ?? false)
    }
    func band(_ i:Int) -> Double { bands?.indices.contains(i) == true ? bands![i] : 0 }
    var native: CRMix {
        CRMix(cutoff: Float(cutoff), resonance: Float(resonance), drive: Float(drive), crush: Float(crush),
              compression: Float(compression), delay: Float(delay), reverb: Float(reverb), eq:(Float(band(0)),Float(band(1)),Float(band(2)),Float(band(3))),
              highPass:highPassOn == true ? Float(highPassHz ?? 80) : 0,
              lowPass:lowPassOn == true ? Float(lowPassHz ?? 12000) : 0,
              compressor: compressor?.native ?? CRCompressor(), crusher: crusher?.native ?? CRCrusher(), room: room?.native ?? CRReverb(),
              equalizer: eqSettings?.native ?? CREQOptions(),
              filterHighPass: filterHighPass == true, filterSlope: Int32(filterSlope ?? 0),
              saturation: saturation?.native ?? CRSaturation(),
              chorus: chorusSettings?.native ?? CRModulation(), flanger: flangerSettings?.native ?? CRModulation(), dual:dualFilter?.native ?? CRDualFilter(), phaser:phaserSettings?.native ?? CRPhaser(), shape:shapeSettings?.native ?? CRShape(), bypassMask:bypassMask, effectOrder:packedEffectOrder, echo:echo?.native ?? CRDelay())
    }
}

struct StepDetail:Codable,Equatable {
    var velocity=127,chance=100,repeats=1
    var valid:Bool {(1...127).contains(velocity) && (0...100).contains(chance) && (1...4).contains(repeats)}
}
struct Lane: Codable {
    var details:[Int:StepDetail]?
    var interval=1 // Units of a sixteenth note.
    var gate=0 // Zero preserves sample tails and the original instrument gate.
    var beats: Int?
    var pages = Array(repeating:UInt16(0), count:8)
    init() {}
    private enum CodingKeys: String, CodingKey { case beats, pages, interval, gate, details }
    init(from decoder: Decoder) throws {
        // Version 1 sessions stored each lane as a single 16-bit bar.
        if let old = try? decoder.singleValueContainer().decode(UInt16.self) {
            pages[0] = old; return
        }
        let box = try decoder.container(keyedBy:CodingKeys.self)
        details=try box.decodeIfPresent([Int:StepDetail].self,forKey:.details)
        interval=try box.decodeIfPresent(Int.self,forKey:.interval) ?? 1
        gate=try box.decodeIfPresent(Int.self,forKey:.gate) ?? 0
        beats = try box.decodeIfPresent(Int.self,forKey:.beats)
        pages = try box.decode([UInt16].self,forKey:.pages)
        guard details?.allSatisfy({(0..<128).contains($0.key) && $0.value.valid}) != false,[1,2,4,8].contains(interval),(0...128).contains(gate),pages.count == 8, beats.map({ (1...32).contains($0) }) ?? true else {
            throw StudioError("This pad lane has an invalid sequence length.")
        }
    }
    func on(_ step: Int) -> Bool { pages[step/16] & (UInt16(1) << (step%16)) != 0 }
    mutating func set(_ step: Int, on: Bool) {
        let bit = UInt16(1) << (step%16)
        if on { pages[step/16] |= bit } else { pages[step/16] &= ~bit; details?[step]=nil }
    }
    func sync(_ core: OpaquePointer, pattern: Int, pad: Int) {
        var modifiers=Array(repeating:CRStepDetail(),count:128)
        for (step,d) in details ?? [:] where (0..<128).contains(step) && d.valid {
            modifiers[step]=CRStepDetail(velocity:UInt8(d.velocity),chancePlusOne:UInt8(d.chance+1),repeats:UInt8(d.repeats))
        }
        cr_step_details(core,Int32(pattern),Int32(pad),&modifiers)
        _ = pages.withUnsafeBufferPointer { cr_timed_lane(core,Int32(pattern),Int32(pad),Int32(beats ?? 0),Int32(interval),Int32(gate),$0.baseAddress) }
    }
}

enum TrackSource: String, Codable, CaseIterable {
    case drums="Drums", chops="Chops", sampler="Sampler", audio="Audio clips", synth="Light Synth"
    // The raw value is persisted by older sessions; keep it unchanged.
    var displayName:String {self == .audio ? "Audio parts":rawValue}
}
struct BankTrack: Codable, Equatable {
    var name:String
    var source:TrackSource
}
struct Session: Codable {
    var trackSong:TrackSong?
    // Bank-backed tracks are an intermediate step toward unrestricted native tracks.
    var tracks:[BankTrack]?
    var sceneNames:[String]?
    var arrangement:[Int]?
    func track(_ bank:Int)->BankTrack {
        tracks?[bank] ?? BankTrack(name:"Bank "+bankLetters[bank],source:.drums)
    }
    func sceneName(_ scene:Int)->String {sceneNames?[scene] ?? "Set "+bankLetters[scene]}
    func clipExists(bank:Int,scene:Int)->Bool {
        patterns[scene][bank*16..<bank*16+16].contains { $0.pages.contains { $0 != 0 } }
    }
    mutating func copyClip(bank:Int,from:Int,to:Int,move:Bool)throws {
        guard (0..<4).contains(bank),(0..<4).contains(from),(0..<4).contains(to),from != to,
              clipExists(bank:bank,scene:from) else {throw StudioError("Choose a different, non-empty source part.")}
        guard !clipExists(bank:bank,scene:to) else {throw StudioError("Choose an empty part slot.")}
        guard beats(from)==beats(to) else {throw StudioError("Set the destination set to the same length before copying.")}
        let range=bank*16..<bank*16+16
        let source=Array(patterns[from][range])
        for (i,n) in range.enumerated(){patterns[to][n]=source[i];if move{patterns[from][n]=Lane()}}
        let lanes=(automation ?? []).filter{$0.pattern==from && range.contains($0.target)}
        var all=(automation ?? []).filter{ !($0.pattern==to && range.contains($0.target)) && !(move && $0.pattern==from && range.contains($0.target)) }
        all += lanes.map { lane in var result=lane;result.pattern=to;return result }
        automation=all
    }
    var midiMappings:[MIDIBinding]?
    var keyboardMode:KeyboardMode?
    var firstMIDINote:Int?
    var version = 1
    var samples: [Sample] = []
    var pads = Array(repeating: Pad(), count: 64)
    var patterns = Array(repeating: Array(repeating: Lane(), count: 64), count: 4)
    var patternLengths: [Int]?
    func beats(_ pattern: Int) -> Int { patternLengths?[pattern] ?? 4 }
    func laneTicks(_ pattern: Int, _ pad: Int) -> Int { 4 * min(beats(pattern), patterns[pattern][pad].beats ?? beats(pattern)) }
    func laneSteps(_ pattern:Int,_ pad:Int) -> Int {
        let spacing=patterns[pattern][pad].interval
        return (laneTicks(pattern,pad)+spacing-1)/spacing
    }
    // The grid and value lane show pattern time; short track loops repeat within it.
    func sequencerStep(pattern: Int, pad: Int, tick: Int) -> Int? {
        guard patterns.indices.contains(pattern), patterns[pattern].indices.contains(pad),
              (0..<beats(pattern)*4).contains(tick) else { return nil }
        let local = tick % laneTicks(pattern, pad)
        let interval = patterns[pattern][pad].interval
        return local % interval == 0 ? local / interval : nil
    }
    var tempo = 100.0
    var swing = 0.0
    var limiter:MasterLimit?
    var autoMasterBackup:AutoMasterBackup?
    var outputLevel:Double?
    var rack = Rack()
    var instrument: PluginState?
    var insert: PluginState?
    func plugin(_ slot: Slot) -> PluginState? { slot == .instrument ? instrument : insert }
    mutating func setPlugin(_ state: PluginState?, in slot: Slot) {
        if slot == .instrument { instrument = state } else { insert = state }
    }

    var surfaceLayouts:[SurfaceLayout]?
    var activeSurfaceID:UUID?
    var performanceSheets:[String:[PerformanceControl]]?
    var selectedSheet:String?
    var automation:[AutoLane]?
    var groups:[MixerGroup]?
    func group(_ n:Int) -> MixerGroup? { groups?.first { $0.members.contains(n) } }
    func allChannelsOn(solo:Bool) -> Bool {
        pads.allSatisfy {solo ? $0.solo==true : $0.mute} &&
            (groups ?? []).allSatisfy {solo ? $0.solo : $0.mute}
    }
    // Unallocated strips in a track-first project must not participate in solo.
    // A stale flag on an invisible or deleted strip must never silence the song.
    var mixerStrips:Set<Int> {
        if let song=trackSong {return Set(song.tracks.flatMap(\.renderStrips))}
        return Set(pads.indices)
    }
    func mixerSoloed(_ n:Int)->Bool {
        guard pads.indices.contains(n),mixerStrips.contains(n) else{return false}
        return pads[n].solo == true || group(n)?.solo == true
    }
    var hasMixerSolo:Bool {mixerStrips.contains{mixerSoloed($0)}}
    func audible(_ n: Int) -> Bool {
        let g=group(n)
        return !pads[n].mute && g?.mute != true && (!hasMixerSolo || mixerSoloed(n))
    }

    func validated() throws -> Self {
        let racks: [Rack] = [rack] + pads.compactMap(\.fx) + (groups ?? []).compactMap(\.fx)
        guard racks.allSatisfy({ ($0.compressor?.valid ?? true) && ($0.crusher?.valid ?? true) && ($0.room?.valid ?? true) && ($0.saturation?.valid ?? true)
            && ($0.echo?.valid ?? true) && ($0.dualFilter?.valid ?? true) && ($0.phaserSettings?.valid ?? true) && ($0.shapeSettings?.valid ?? true)
            && ($0.chorusSettings?.valid(flange:false) ?? true) && ($0.flangerSettings?.valid(flange:true) ?? true)
            && EQSettings.slopes.contains($0.filterSlope ?? 12) && EQSnapshot($0).valid && ($0.eqAlternate?.valid ?? true) })
        else { throw StudioError("An effect contains an invalid parameter value.") }
        let mixerGroups=groups ?? []
        guard mixerGroups.count<=64, Set(mixerGroups.map(\.id)).count==mixerGroups.count else {throw StudioError("Invalid mixer bus list.")}
        if let layouts=surfaceLayouts {
            guard layouts.count<=32,Set(layouts.map(\.id)).count==layouts.count,layouts.allSatisfy(\.valid),
                  Set(layouts.flatMap{$0.controls.map(\.id)}).count==layouts.flatMap(\.controls).count
            else{throw StudioError("Invalid performance layout.")}
        }
        for sheet in (performanceSheets ?? [:]).values {
            guard sheet.allSatisfy({(0...64).contains($0.target) && ($0.target<64 || $0.parameter.rawValue>=2)})
            else {throw StudioError("A performance control has an invalid destination.")}
        }
        for group in mixerGroups {
            guard group.members.allSatisfy({(0..<64).contains($0)}), (0...1).contains(group.volume)
            else {throw StudioError("This mixer group contains an invalid pad or volume.")}
        }
        for lane in automation ?? [] {
            guard (0..<4).contains(lane.pattern),(0...64).contains(lane.target),lane.target<64 || lane.control.rawValue>=2,
                lane.points.allSatisfy({(0..<128).contains($0.key) && lane.control.range.contains($0.value)})
            else {throw StudioError("This automation lane contains an invalid step or value.")}
        }
        guard (tracks == nil || tracks?.count == 4),
              (sceneNames == nil || sceneNames?.count == 4),
              (arrangement?.count ?? 0)<=128,
              (arrangement ?? []).allSatisfy({(0..<4).contains($0)}) else {throw StudioError("Invalid track or song metadata.")}
        let ids = Set(samples.map(\.id))
        guard patternLengths.map({ $0.count == 4 && $0.allSatisfy { (1...32).contains($0) } }) ?? true, version == 1, pads.count == 64, patterns.count == 4, patterns.allSatisfy({ $0.count == 64 }),
              samples.count <= 32, ids.count == samples.count,
              samples.allSatisfy({ s in
                  s.frames > 0 && s.frames <= maxSampleSeconds * sampleRate && s.file == URL(fileURLWithPath: s.file).lastPathComponent &&
                  (2...17).contains(s.cuts.count) && s.cuts[0] >= 0 && s.cuts[s.count] <= s.frames &&
                  (s.chopOptions.map { (0...100).contains($0.sensitivity) && (1...16).contains($0.equalCount) &&
                      [1,2,4].contains($0.gridBeats) && $0.voices.count == s.count && (-24...24).contains($0.pitch ?? 0) &&
                      $0.voices.allSatisfy{(-24...24).contains($0.pitch ?? 0)} } ?? true) &&
                  zip(s.cuts, s.cuts.dropFirst()).allSatisfy { $0.0 < $0.1 }
              }), pads.allSatisfy({ p in
                  if let synth=p.synth {return synth.valid && (0...127).contains(p.synthNote ?? -1) && p.instrumentNote==nil && p.sample==nil}
                  guard let id = p.sample else { return true }
                  return samples.contains { $0.id == id && (0..<16).contains(p.slice) && p.region(in: $0)?.valid(frames: $0.frames) == true }
              })
        else { throw StudioError("The saved session could not be read.") }
        for sample in samples {
            if let markers=sample.transientAnalysis {
                guard markers.count<=24000,
                      markers.allSatisfy({(0..<sample.frames).contains($0.frame) && (3...36).contains($0.strengthDB)}),
                      zip(markers,markers.dropFirst()).allSatisfy({$0.0.frame<$0.1.frame}) else {
                    throw StudioError("Invalid sample transient analysis.")
                }
            }
        }
        if let song=trackSong,!song.valid(in:self) {throw StudioError("Invalid independent track project.")}
        return self
    }
}

struct StudioError: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum AutoControl: Int, Codable, CaseIterable {
    case volume, pan, cutoff, resonance, compression, drive, crush, delay, reverb, low, lowMid, highMid, high, eqHighPass, eqLowPass
    var title: String {
        ["Volume","Pan","Cutoff","Resonance","Compression","Saturation","Bitcrusher","Delay","Reverb","EQ band 1","EQ band 2","EQ band 3","EQ band 4","EQ high-pass","EQ low-pass"][rawValue]
    }
    var range: ClosedRange<Double> {
        switch self {
        case .eqHighPass,.eqLowPass:return 20...20000
        case .cutoff: return 40...18000
        case .pan: return -1...1
        case .low,.lowMid,.highMid,.high: return -12...12
        default: return 0...1
        }
    }
    func value(_ pad:Pad?,_ rack:Rack) -> Double {
        switch self {
        case .volume: return pad?.level ?? 1
        case .pan: return pad?.pan ?? 0
        case .cutoff: return rack.cutoff
        case .resonance: return rack.resonance
        case .compression: return rack.compression
        case .drive: return rack.drive
        case .crush: return rack.crush
        case .delay: return rack.delay
        case .reverb: return rack.reverb
        case .eqHighPass:return rack.highPassHz ?? 80
        case .eqLowPass:return rack.lowPassHz ?? 12000
        default: return rack.band(rawValue-9)
        }
    }
    func display(_ value:Double) -> String {
        if self == .cutoff || self == .eqHighPass || self == .eqLowPass {return String(format:"%.0f Hz",value)}
        if rawValue>=9 {return String(format:"%+.1f dB",value)}
        if self == .pan {return abs(value)<0.005 ? "Centre" : String(format:"%.0f%% %@",abs(value)*100,value<0 ? "L":"R")}
        return String(format:"%.0f%%",value*100)
    }
}

struct AutoLane: Codable {
    var pattern:Int, target:Int, control:AutoControl
    var points:[Int:Double]
    func sync(_ core:OpaquePointer, clear:Bool=false) {
        var values=Array(repeating:Float.nan,count:128)
        if !clear {
            for (i,v) in points where values.indices.contains(i) && control.range.contains(v) {values[i]=Float(v)}
        }
        cr_scene_automation(core,Int32(pattern),Int32(target),Int32(control.rawValue),&values)
    }
}

struct MixerGroup: Codable,Identifiable {
    var id=UUID()
    var name:String
    var members:Set<Int>
    var fx:Rack?
    var volume=1.0
    var mute=false
    var solo=false
}

enum PerformanceTemplate:String,CaseIterable {
    case house="French House", hipHop="Hip Hop", custom="Custom"
    var bpm:Int {self == .hipHop ? 92 : 124}
    var controls:[PerformanceControl] {
        switch self {
        case .house: return [
            .init("Filter sweep",.cutoff),.init("Resonance",.resonance),
            .init("Stab level",.volume,target:10,fader:true,minimum:0.12,maximum:0.7),.init("Glue",.compression),.init("Drive",.drive),
            .init("Echo throw",.delay,hold:0.82),.init("Bass cut",.low,hold: -12)]
        case .hipHop: return [
            .init("Dust",.crush),.init("Warmth",.drive),
            .init("Kick level",.volume,target:0,fader:true,minimum:0.2,maximum:0.85),.init("Low end",.low),.init("Room",.reverb),
            .init("Underwater",.cutoff,hold:520),.init("Snare echo",.delay,target:1,hold:0.86)]
        case .custom:return []
        }
    }
}
struct PerformanceControl:Codable,Identifiable {
    var id=UUID()
    var name:String
    var target:Int
    var parameter:AutoControl
    var hold:Double?
    var fader:Bool?
    var minimum:Double?
    var maximum:Double?
    var limits:ClosedRange<Double> {
        let full=parameter.range
        let lo=max(full.lowerBound,min(full.upperBound,minimum ?? full.lowerBound))
        let hi=max(lo,min(full.upperBound,maximum ?? full.upperBound))
        return lo...hi
    }
    func clamp(_ value:Double) -> Double {max(limits.lowerBound,min(limits.upperBound,value))}
    func fraction(_ value:Double) -> Double {
        let low=parameter.normalised(limits.lowerBound),high=parameter.normalised(limits.upperBound)
        return high>low ? (parameter.normalised(clamp(value))-low)/(high-low) : 0
    }
    func mapped(_ position:Double) -> Double {
        let low=parameter.normalised(limits.lowerBound),high=parameter.normalised(limits.upperBound)
        return clamp(parameter.fromNormalised(low+max(0,min(1,position))*(high-low)))
    }
    init(_ name:String,_ parameter:AutoControl,target:Int=64,hold:Double?=nil,fader:Bool=false,minimum:Double?=nil,maximum:Double?=nil) {
        self.name=name;self.parameter=parameter;self.target=target;self.hold=hold;self.fader=fader;self.minimum=minimum;self.maximum=maximum
    }
}
extension AutoControl {
    func normalised(_ value:Double) -> Double {
        if self == .cutoff || self == .eqHighPass || self == .eqLowPass {return log(value/range.lowerBound)/log(range.upperBound/range.lowerBound)}
        return (value-range.lowerBound)/(range.upperBound-range.lowerBound)
    }
    func fromNormalised(_ fraction:Double) -> Double {
        let t=max(0,min(1,fraction))
        if self == .cutoff || self == .eqHighPass || self == .eqLowPass {return range.lowerBound*pow(range.upperBound/range.lowerBound,t)}
        return range.lowerBound+t*(range.upperBound-range.lowerBound)
    }
    func apply(_ value:Double,to rack:inout Rack) {
        switch self {
        case .eqHighPass:rack.highPassHz=value
        case .eqLowPass:rack.lowPassHz=value
        case .cutoff:rack.cutoff=value
        case .resonance:rack.resonance=value
        case .compression:rack.compression=value
        case .drive:rack.drive=value
        case .crush:rack.crush=value
        case .delay:rack.delay=value
        case .reverb:rack.reverb=value
        case .volume,.pan:break
        default:
            var bands=(0..<4).map {rack.band($0)}; bands[rawValue-9]=value;rack.bands=bands
        }
    }
}

enum DeliveryReference:String,Codable,CaseIterable {
    case cd="CD / PCM",mp3="MP3 / lossy",stream="Streaming",vinyl="Vinyl premaster",personal="Personal"
    var target:Double {switch self {case .cd:return -9;case .mp3,.stream:return -14;case .vinyl:return -16;case .personal:return -12}}
    var ceiling:Double {switch self {case .cd:return -0.3;case .mp3:return -2;case .stream:return -1;case .vinyl:return -3;case .personal:return -1}}
}
enum LimiterStyle:Int,Codable,CaseIterable {
    case legacy,transparent,punch,dense,safe
    var title:String {["Classic","Transparent","Punch","Dense","Safe"][rawValue]}
}
struct MasterLimit:Codable {
    var reference=DeliveryReference.stream
    var targetOverride:Double?
    var targetLoudness:Double {targetOverride ?? reference.target}
    var drive=0.0,ceiling = -1.0,release=100.0
    var bypassed:Bool?
    var truePeak:Bool?=true
    var factor:Int?=4
    var guardHop:Int?=128
    var style:LimiterStyle?,holdMS:Double?,stereoLink:Double?,dcFilter:Bool?
    var character:LimiterStyle {get{style ?? .legacy}set{style=newValue}}
    var hold:Double {get{holdMS ?? 0}set{holdMS=newValue}}
    var link:Double {get{stereoLink ?? 1}set{stereoLink=newValue}}
    var oversampling:Int {let x=factor ?? 4;return [4,8,16].contains(x) ? x:4}
    var lookaheadHop:Int {let x=guardHop ?? 128;return [128,192,256].contains(x) ? x:128}
    var latencyFrames:Int {truePeak == true ? 4*lookaheadHop:0}
    func sync(_ core:OpaquePointer,enabled:Bool) {
        let factor=enabled && truePeak == true ? Int32(oversampling):0
        cr_limiter_advanced(core,enabled && bypassed != true,Float(drive),Float(ceiling),Float(release),
                            factor,Int32(lookaheadHop),Int32(character.rawValue),Float(hold),Float(link),dcFilter == true)
    }
}
