import AVFoundation
import SwiftUI

@MainActor final class Studio: ObservableObject {
    @Published private(set) var session = Session()
    @Published var selectedSample: UUID? {
        didSet {
            if selectedSample != oldValue {
                undoChops.removeAll(); redoChops.removeAll(); gestureRecorded = nil
                stopChopPreview()
            }
        }
    }
    private(set) var undoChops: [ChopMap] = []
    private(set) var redoChops: [ChopMap] = []
    private var gestureRecorded: Bool?
    @Published var slice = 0
    @Published var pad = 0 { didSet { if oldValue/16 != pad/16 { midiPickup.removeAll() } } }
    @Published var surfaceHolds:[SurfaceHold]=[]
    @Published var midiLearning=false { didSet { if !midiLearning { midiTarget=nil } } }
    @Published var midiTarget:MIDITarget?
    @Published var midiDevices:[String]=[]
    @Published var midiHint=""
    var midiPickup:[MIDIAddress:Pickup]=[:]
    var midiNotes:[MIDIAddress:KeyboardVoice]=[:]
    var midiButtons:Set<MIDIAddress>=[]
    var midiActive=true
    var midiPage=0 { didSet { if oldValue != midiPage { midiPickup.removeAll() } } }
    var input:MIDIController?
    var stepInput:((UUID,Int,Double)->Void)?
    func setKeyboard(_ mode:KeyboardMode) { releaseMIDI();session.keyboardMode=mode;changed() }
    func setFirstNote(_ note:Int) { releaseMIDI();session.firstMIDINote=min(112,max(0,note));changed() }
    func learn(_ address:MIDIAddress,_ target:MIDITarget) {
        var list=session.midiMappings ?? []
        list.removeAll { $0.address==address || $0.target==target }
        list.append(MIDIBinding(address:address,target:target));session.midiMappings=list
        midiPickup.removeAll();changed()
    }
    func forget(_ binding:MIDIBinding) {
        releaseMIDI();session.midiMappings?.removeAll {$0.address==binding.address};changed()
    }
    @Published var pattern = 0
    @Published var playing = false
    @Published private(set) var songPlaying=false
    @Published private(set) var songPosition = -1
    private var songSeen=false
    func playSong() {
        let scenes=session.arrangement ?? []
        guard !playing,!scenes.isEmpty,startAudio() else {return}
        overdub=false
        let indices=scenes.map(Int32.init)
        guard indices.withUnsafeBufferPointer({cr_arrange(sound.core,$0.baseAddress,Int32($0.count))}) else {message="Could not queue the song.";return}
        songSeen=false;songPosition = -1;songPlaying=true;playing=true
        cr_transport(sound.core,true)
    }
    func refreshSongPosition() {
        guard songPlaying else {return}
        let p=Int(cr_song_position(sound.core))
        if p>=0 {songSeen=true;if songPosition != p {songPosition=p}}
        else if songSeen {
            songPlaying=false;playing=false;songPosition = -1;songSeen=false
            cr_arrange(sound.core,nil,0)
            cr_clock(sound.core,session.tempo,session.swing,Int32(pattern))
        }
    }
    func editArrangement(_ scenes:[Int]) {
        guard !playing,scenes.count<=128,scenes.allSatisfy({(0..<4).contains($0)}) else {return}
        session.arrangement=scenes;changed()
    }
    func configureSynth(bank:Int,settings:SynthSettings = SynthSettings.productionInit,root:Int=48) {
        guard !playing,(0..<4).contains(bank),settings.valid else{return}
        guard SoundEngine.registerWavetable(settings.wavetable,on:sound.core) else{message="Wavetable memory is full. Reopen the project before loading another table.";return}
        let range=bank*16..<bank*16+16
        guard range.allSatisfy({n in
            let p=session.pads[n];return p.synth != nil || (!p.hasSound && p.insert==nil)
        }) else{message="Choose an empty bank for Light Synth.";return}
        for n in range {
            let fresh=session.pads[n].synth==nil
            session.pads[n].synth=settings
            if fresh {session.pads[n].synthNote=min(127,max(0,root+n%16));session.pads[n].level=0.4;session.pads[n].gate=true}
            syncPad(n)
        }
        nameTrack(bank,name:session.track(bank).source == .synth ? session.track(bank).name:"Light Synth",source:.synth)
        changed()
    }
    func nameTrack(_ bank:Int,name:String,source:TrackSource) {
        guard (0..<4).contains(bank),!playing else {return}
        if session.tracks==nil {session.tracks=(0..<4).map{session.track($0)}}
        session.tracks?[bank]=BankTrack(name:name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? "Bank "+bankLetters[bank]:String(name.prefix(48)),source:source)
        changed()
    }
    func nameScene(_ scene:Int,name:String) {
        guard (0..<4).contains(scene),!playing else {return}
        if session.sceneNames==nil {session.sceneNames=(0..<4).map{session.sceneName($0)}}
        session.sceneNames?[scene]=String(name.prefix(32));changed()
    }
    func copyClip(bank:Int,from:Int,to:Int,move:Bool) {
        guard !playing else {return}
        do {
            var next=session
            try next.copyClip(bank:bank,from:from,to:to,move:move)
            let range=bank*16..<bank*16+16
            for lane in session.automation ?? [] where (lane.pattern==to || (move && lane.pattern==from)) && range.contains(lane.target) {lane.sync(sound.core,clear:true)}
            session=next
            for n in range {
                session.patterns[to][n].sync(sound.core,pattern:to,pad:n)
                if move {session.patterns[from][n].sync(sound.core,pattern:from,pad:n)}
            }
            for lane in session.automation ?? [] where lane.pattern==to && range.contains(lane.target){lane.sync(sound.core)}
            changed()
        } catch {message=error.localizedDescription}
    }
    func clearClip(bank:Int,scene:Int) {
        guard !playing,(0..<4).contains(bank),(0..<4).contains(scene) else {return}
        let range=bank*16..<bank*16+16
        for n in range {session.patterns[scene][n]=Lane();session.patterns[scene][n].sync(sound.core,pattern:scene,pad:n)}
        for lane in session.automation ?? [] where lane.pattern==scene && range.contains(lane.target){lane.sync(sound.core,clear:true)}
        session.automation=(session.automation ?? []).filter{!($0.pattern==scene && range.contains($0.target))}
        changed()
    }
    @Published var overdub = false
    @Published var recording = false
    @Published var busy = true
    @Published var ready = false
    @Published var message: String?
    @Published var exportURL: URL?
    let sound = SoundEngine()
    private var scopeOwner: UUID?
    func showScope(owner: UUID, target: Int) {
        scopeOwner = owner; cr_scope_select(sound.core, Int32(target))
    }
    func hideScope(owner: UUID) {
        guard scopeOwner == owner else { return }
        scopeOwner = nil; cr_scope_select(sound.core, -1)
    }
    private let folder: URL
    private let factoryDemo:Bool
    private let styleDemo:StyleDemo?
    private let migrateOriginalDemo:Bool
    private let trackFirst:Bool
    private var saveWork: Task<Void, Never>?
    private var dirty = false
    private var recorder: AVAudioRecorder?
    private var recordLimit: Task<Void, Never>?
    private var interrupted: NSObjectProtocol?
    private var initialized = false

    init(folder: URL? = nil,factoryDemo:Bool=false,trackFirst:Bool=false,migrateOriginalDemo:Bool=false,styleDemo:StyleDemo?=nil) {
        self.styleDemo=styleDemo
        self.factoryDemo=factoryDemo;self.trackFirst=trackFirst;self.migrateOriginalDemo=migrateOriginalDemo
        let base=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("LightStudio",isDirectory:true)
        let root=trackFirst ? base.appendingPathComponent("TrackSongs",isDirectory:true):base
        self.folder=folder ?? (factoryDemo ? root.appendingPathComponent("DiscoCircuit",isDirectory:true):root)
        interrupted = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let value = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if value == AVAudioSession.InterruptionType.began.rawValue {
                Task { @MainActor in self?.suspend() }
            } else if value == AVAudioSession.InterruptionType.ended.rawValue {
                Task { @MainActor in self?.midiActive = UIApplication.shared.applicationState == .active }
            }
        }
    }
    deinit { if let interrupted { NotificationCenter.default.removeObserver(interrupted) } }
    var sample: Sample? { session.samples.first { $0.id == selectedSample } }
    var bank: Int { pad / 16 }
    var head: Int { Int(cr_step(sound.core)) }
    var available: Int { sampleRate * sessionAudioSeconds - session.samples.reduce(0) { $0 + $1.frames } }
    private var manifest: URL { folder.appendingPathComponent("session.json") }

    func open() async {
        guard !initialized else { return }; initialized = true
        defer { busy = false }
        do {
            if migrateOriginalDemo && !FileManager.default.fileExists(atPath: manifest.path) {
                let old=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("LightStudio/DiscoCircuit",isDirectory:true)
                // Copy the original demo (including its audio assets) into a separate
                // track-first project only once. The source is never modified.
                if FileManager.default.fileExists(atPath:old.appendingPathComponent("session.json").path) {
                    let parent=folder.deletingLastPathComponent()
                    try FileManager.default.createDirectory(at:parent,withIntermediateDirectories:true)
                    let staged=parent.appendingPathComponent(UUID().uuidString,isDirectory:true)
                    defer{try? FileManager.default.removeItem(at:staged)}
                    try FileManager.default.copyItem(at:old,to:staged)
                    if FileManager.default.fileExists(atPath:folder.path) {throw StudioError("The original demo destination already exists. Its files have been preserved.")}
                    try FileManager.default.moveItem(at:staged,to:folder)
                }
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: manifest.path) {
                var stored = try JSONDecoder().decode(Session.self, from: Data(contentsOf: manifest)).validated()
                var budget = sampleRate * sessionAudioSeconds
                for (slot, asset) in stored.samples.enumerated() {
                    let url = folder.appendingPathComponent(asset.file)
                    let limit = budget
                    let decoded = try await Task.detached { try SampleIO.read(url, budget: limit) }.value
                    guard decoded.frames == asset.frames else { throw StudioError("The saved sample length has changed.") }
                    try sound.install(decoded, slot: slot); budget -= decoded.frames
                    stored.samples[slot].attackOrder = decoded.attackOrder
                    stored.samples[slot].transientAnalysis = decoded.transients
                }
                session = stored
                if trackFirst && factoryDemo && session.trackSong==nil {
                    convertCircuitToTracks()
                    dirty=true
                }
            } else {
                if let style=styleDemo {
                    try await installStyleDemo(style)
                } else if trackFirst && !factoryDemo {
                    session.trackSong=TrackSong();session.tempo=124;session.swing=0
                    session.outputLevel=0.85
                } else {
                    try await installDiscoDemo(bank:0,pattern:0)
                    session.tempo=124;session.swing=0.08
                    if factoryDemo {try await installCircuit()}
                    if trackFirst {convertCircuitToTracks()}
                }
                dirty = true
            }
            selectedSample = session.samples.first?.id
            SoundEngine.configure(sound.core, project: session, pattern: pattern)
            var missing: [String] = []
            for slot in Slot.allCases {
                if let state = session.plugin(slot) {
                    do { try sound.replace(try await HostedUnit.open(state,in:slot),in:slot) }
                    catch { missing.append(state.name) }
                }
            }
            for n in session.pads.indices {
                do {
                    if let state = session.pads[n].insert {
                        sound.chain.padInserts[n] = try await HostedUnit.open(state,in:.effect)
                    }
                    if session.pads[n].hasInstrumentStrip,
                       let state = session.trackSong?.tracks.first(where:{$0.strip==n})?.plugin ?? session.instrument {
                        sound.chain.padInstruments[n] = try await HostedUnit.open(state,in:.instrument)
                    }
                } catch { missing.append(padName(n) + ": " + error.localizedDescription) }
            }
            ready = true; flush()
            let controller=MIDIController()
            input=controller
            controller.start(onEvents:{ [weak self] events in self?.receiveMIDI(events) }, onSources:{ [weak self] names,removed in
                self?.midiDevices=names
                for source in removed {self?.releaseMIDI(source:source)}
            }, onError:{[weak self] reason in self?.midiHint=reason})
            if !missing.isEmpty { message = "Couldn’t restore " + missing.joined(separator:", ") + ". Its saved settings are in Plug-ins." }
            // Prewarm for immediate first-pad response. Capture stays off until Record Mic is pressed.
            try sound.start()
        } catch { message = error.localizedDescription }
    }
    private func installDiscoDemo(bank: Int, pattern b: Int) async throws {
        let kit: Sample
        if let existing = session.samples.first(where: { $0.discoKit == true && $0.cuts == Sample.equal(16,frames:$0.frames) }) {
            kit = existing
        } else {
            guard let url = Bundle.main.url(forResource:"DiscoHouse",withExtension:"flac") else { throw StudioError("The disco-house kit is missing.") }
            kit = try await addFile(url,name:"Disco House",demo:true)
            session.samples[session.samples.count-1].discoKit = true
        }
        if session.patternLengths == nil { session.patternLengths = Array(repeating:4,count:4) }
        session.patternLengths?[b] = 32
        for i in 0..<16 { session.pads[bank*16+i] = Pad(sample:kit.id,slice:i) }
        func rhythm(_ voice: Int,_ beats: Int,_ steps: [Int],_ volume: Double) {
            let index = bank*16+voice
            session.pads[index].level = volume * 0.70 // Headroom for layered kick, bass and FX transients.
            var lane = Lane(); lane.beats = beats
            for step in steps { lane.set(step,on:true) }
            session.patterns[b][index] = lane
        }
        rhythm(0,4,[0,4,8,12],0.80)
        rhythm(1,8,[4,12,20,28,31],0.38)
        rhythm(2,4,[0,3,7,8,11,15],0.34)
        rhythm(3,4,[2,6,10,14],0.46)
        rhythm(4,4,[4,12],0.53)
        rhythm(5,8,[6,14,22,26,30],0.36)
        rhythm(7,4,[1,3,5,7,9,11,13,15],0.31)
        rhythm(8,8,[10,19,25,30],0.39)
        rhythm(9,8,[0,6,10,16,22,27],0.57)
        rhythm(10,8,[2,11,18,26,30],0.44)
        rhythm(11,8,[14,29],0.45)
        rhythm(12,32,[123,125,127],0.50)
        rhythm(13,16,[32,48,56],0.33)
        rhythm(14,32,[112],0.46)
        rhythm(15,32,[0,64],0.46)
        selectedSample = kit.id; slice = 0
    }

    private func installCircuit() async throws {
        // Original sample material generated in-app; no commercial recording required.
        let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".wav")
        defer{try? FileManager.default.removeItem(at:url)}
        let frames=22050
        let chords=[[53,56,60,63],[49,53,56,60],[56,60,63,67],[51,55,58,62]]
        do {
            let file=try SampleIO.output(url)
            guard let buffer=AVAudioPCMBuffer(pcmFormat:SampleIO.format,frameCapacity:AVAudioFrameCount(frames)),let channels=buffer.floatChannelData else{throw StudioError("Demo source could not be generated.")}
            buffer.frameLength=AVAudioFrameCount(frames)
            for slice in 0..<16 {
                let notes=chords[slice%4]
                for n in 0..<frames {
                    let t=Double(n)/Double(sampleRate), env=min(1,t/0.012)*exp(-t*(slice<8 ? 4.2:1.8))*min(1,Double(frames-n)/300)
                    var l=0.0,r=0.0
                    for note in notes {
                        let f=440*pow(2,Double(note-69)/12),p=t*f*2*Double.pi
                        l+=sin(p)+0.33*sin(2*p)+0.16*sin(3*p)+0.12*sin(p*1.003)
                        r+=sin(p)+0.33*sin(2*p)+0.16*sin(3*p)+0.12*sin(p*0.997)
                    }
                    channels[0][n]=Float(l*env*0.075);channels[1][n]=Float(r*env*0.075)
                }
                try file.write(from:buffer)
            }
        }
        let chops=try await addFile(url,name:"Disco Circuit • original chord chops")
        session.samples[session.samples.count-1].cuts=Sample.equal(16,frames:chops.frames)
        guard let source=session.samples.last else{throw StudioError("Demo sample missing.")}
        session.tracks=[BankTrack(name:"Drums",source:.drums),BankTrack(name:"Disco chops",source:.chops),
                        BankTrack(name:"Mono bass",source:.synth),BankTrack(name:"Strings / FX",source:.synth)]
        session.sceneNames=["Intro","Groove","Break / build","Main drop"]
        session.arrangement=[0,1,1,2,2,3,3,0]
        session.patternLengths=[32,32,32,32]
        session.patterns=Array(repeating:Array(repeating:Lane(),count:64),count:4)
        for i in 0..<16 {
            session.pads[16+i]=Pad(sample:source.id,slice:i,level:0.42,pan:i%2==0 ? -0.12:0.12,semitones:i>=12 ? 12:0,sampleMode:.repitch,chopRegion:source.region(i))
            var bass=SynthSettings();bass.mode = .fm;bass.ratio=2;bass.index=0.9;bass.mono=true
            bass.attack=2;bass.decay=110;bass.sustain=0.6;bass.release=36;bass.cutoff=950
            var strings=SynthSettings();strings.mode = .additive;strings.attack=90;strings.decay=420;strings.sustain=0.7;strings.release=240;strings.cutoff=4500
            session.pads[32+i]=Pad(synth:bass,synthNote:29+i,level:0.34,gate:true)
            session.pads[48+i]=Pad(synth:strings,synthNote:53+i,level:0.16,gate:true)
        }
        func lane(_ b:Int,_ n:Int,_ beats:Int,_ hits:[Int],_ gate:Int=0) {
            var l=Lane();l.beats=beats;l.gate=gate
            for step in hits{l.set(step,on:true)}
            session.patterns[b][n]=l
        }
        for b in 0..<4 {
            let breakScene=b==2
            if !breakScene {
                lane(b,0,4,[0,4,8,12]);lane(b,4,4,[4,12]);lane(b,3,4,[2,6,10,14])
                lane(b,2,4,[0,3,7,8,11,15])
                if b>0{lane(b,7,4,[1,5,9,13]);lane(b,5,8,[6,14,26,30])}
            } else {
                lane(b,0,32,Array(stride(from:64,to:128,by:4)))
                lane(b,3,32,Array(stride(from:66,to:128,by:4)))
                lane(b,14,32,[112]);lane(b,15,32,[0])
            }
            for bar in 0..<8 {
                let chord=bar%4
                let hits=breakScene ? [2,10] : b==0 ? [2,10,14]:[2,6,11,14]
                for step in hits {
                    let n=16+chord+(step==11 && b==3 ? 4:0)
                    session.patterns[b][n].set(bar*16+step,on:true)
                }
                if !breakScene || bar>=4 {
                    let root=[0,8,3,10][chord]
                    for (j,step) in [2,5,8,10,14].enumerated() {
                        let n=32+min(15,root+(j==4 ? 7:0))
                        session.patterns[b][n].gate=2
                        session.patterns[b][n].set(bar*16+step,on:true)
                    }
                }
                if b>=2 {
                    for note in [0,3,7,10] {
                        let n=48+note
                        session.patterns[b][n].gate=14
                        session.patterns[b][n].set(bar*16,on:true)
                    }
                }
            }
        }
        var drums=Rack();drums.compressor=CompressorSettings(threshold:-14,ratio:3,attack:20,release:85,knee:5,makeup:0);drums.compression=0.7
        drums.bands=[1.0,0,-1.0,0]
        var disco=Rack();disco.drive=0.4;disco.saturation=SaturationSettings(model:.tape,driveDB:5,tone:-0.1,outputDB:-2,multiband:true)
        disco.compression=0.7;disco.compressor=CompressorSettings(threshold:-15,ratio:3,attack:12,release:110,knee:6,makeup:0)
        disco.chorus=0.18;disco.flanger=0.22;disco.phaser=0.28;disco.shape=0.7
        disco.highPassOn=true;disco.highPassHz=125
        var bass=Rack();bass.shape=0.75;bass.compression=0.8;bass.compressor=CompressorSettings(threshold:-18,ratio:4,attack:8,release:80,knee:5,makeup:1)
        bass.drive=0.3;bass.saturation=SaturationSettings(model:.tube,driveDB:3,tone:0,outputDB:-1)
        var strings=Rack();strings.chorus=0.4;strings.phaser=0.25;strings.reverb=0.16;strings.highPassOn=true;strings.highPassHz=250
        session.groups=[MixerGroup(name:"Drums",members:Set(0..<16),fx:drums,volume:0.75),
                        MixerGroup(name:"Disco chops",members:Set(16..<32),fx:disco,volume:0.85),
                        MixerGroup(name:"Mono bass",members:Set(32..<48),fx:bass,volume:0.85),
                        MixerGroup(name:"Strings / FX",members:Set(48..<64),fx:strings,volume:0.8)]
        var automation:[AutoLane]=[]
        for n in 16..<24 {
            var r=Rack();r.cutoff=12000;r.resonance=0.18
            r.dualFilter=DualFilterSettings(highOn:false,lowOn:true,highHz:80,lowHz:12000,highRes:0,lowRes:0.18,driveDB:2,highSlope:12,lowSlope:12,model:.ms20Early)
            session.pads[n].fx=r
            automation.append(AutoLane(pattern:0,target:n,control:.cutoff,points:[0:650,32:1300,64:3500,96:9000]))
            automation.append(AutoLane(pattern:2,target:n,control:.cutoff,points:[0:350,32:650,64:1500,96:6500,120:12000]))
        }
        session.automation=automation
        session.rack.bands=[0.5,0,-0.8,0.5]
        session.rack.compression=0.75
        session.rack.compressor=CompressorSettings(threshold:-12,ratio:2,attack:25,release:140,knee:6,makeup:0)
        var limit=MasterLimit();limit.reference = .cd;limit.ceiling = -0.3;limit.drive=2;limit.release=120
        session.limiter=limit
        session.outputLevel=1
    }

    func addDiscoDemo() async {
        guard ready, !busy, !recording else { return }
        guard let bank = (0..<4).first(where: { b in
            (b*16..<b*16+16).allSatisfy { n in
                let p = session.pads[n]
                return !p.hasSound && p.insert == nil && p.fx == nil &&
                    session.patterns.allSatisfy { $0[n].pages.allSatisfy { $0 == 0 } }
            }
        }), let b = session.patterns.indices.first(where: { b in
            session.patterns[b].allSatisfy { $0.pages.allSatisfy { $0 == 0 } }
        }) else { message = "The demo needs an empty pad bank and an empty pattern."; return }
        busy = true; defer { busy = false }
        do {
            try await installDiscoDemo(bank:bank,pattern:b)
            if playing { transport() }
            pad = bank*16; pattern = b
            SoundEngine.configure(sound.core,project:session,pattern:b)
            changed(); flush()
        } catch { message = error.localizedDescription }
    }

    // First open only. A finished demo is an ordinary editable project.
    private func installStyleDemo(_ style:StyleDemo) async throws {
        do {
            let kit=try await ensureFactoryAsset(style.pack)
            if style == .rock {
                let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".wav")
                defer {try? FileManager.default.removeItem(at:url)}
                try await Task.detached(priority:.userInitiated){try StyleDemo.writeGuitars(to:url)}.value
                _=try await addFile(url,name:"Fault Line • Guitar takes")
            }
            try style.arrange(in:&session,kit:kit)
            _=try session.validated()
        } catch {
            // There was no manifest at entry. Clean up only the assets just generated.
            for sample in session.samples {try? FileManager.default.removeItem(at:folder.appendingPathComponent(sample.file))}
            throw error
        }
    }

    private func addFile(_ url: URL, name: String, demo: Bool = false) async throws -> Sample {
        guard session.samples.count < 32 else { throw StudioError("This session already has 32 samples.") }
        let id = UUID(), ext = url.pathExtension
        let file = ext.isEmpty ? id.uuidString : id.uuidString + "." + ext
        let target = folder.appendingPathComponent(file), limit = available
        let decoded = try await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                // Decode first to enforce duration and memory limits before saving the source.
                let result = try SampleIO.read(url, budget: limit)
                try FileManager.default.copyItem(at: url, to: target)
                return result
            } catch { try? FileManager.default.removeItem(at: target); throw error }
        }.value
        do { try sound.install(decoded, slot: session.samples.count) }
        catch { try? FileManager.default.removeItem(at: target); throw error }
        let added = Sample(id: id, name: name, file: file, frames: decoded.frames, peaks: decoded.peaks, attacks: decoded.attacks,
                           cuts: Sample.equal(demo ? 16 : 1, frames: decoded.frames), demo: demo, attackOrder: decoded.attackOrder,
                           transientAnalysis:decoded.transients)
        session.samples.append(added)
        return added
    }
    func load(_ url: URL, name: String? = nil) async {
        guard ready, !busy, !recording else { return }
        busy = true; defer { busy = false }
        do {
            let s = try await addFile(url, name: name ?? url.deletingPathExtension().lastPathComponent)
            selectSample(s.id); changed(); flush()
        } catch { message = error.localizedDescription }
    }
    func selectSample(_ id: UUID) { selectedSample = id; slice = 0 }
    func changed() {
        dirty = true
        saveWork?.cancel()
        saveWork = Task { try? await Task.sleep(nanoseconds: 300_000_000); if !Task.isCancelled { flush() } }
    }
    func flush() {
        guard ready, dirty, surfaceHolds.isEmpty else { return }
        do { try JSONEncoder().encode(session).write(to: manifest, options: .atomic); dirty = false }
        catch { message = "Couldn't save this session. " + error.localizedDescription }
    }
    func selectBank(_ b: Int) { pad = b * 16 + pad % 16 }
    func selectTrackSample(_ bank: Int) {
        guard (0..<4).contains(bank) else { return }
        selectBank(bank)
        let range = bank*16..<bank*16+16
        let n = session.pads[pad].sample != nil ? pad : range.first(where: { session.pads[$0].sample != nil })
        if let n, let id = session.pads[n].sample, let source = session.samples.first(where: { $0.id == id }) {
            selectSample(id)
            slice = min(max(0, session.pads[n].slice), source.count-1)
        }
    }
    func padTitle(_ n: Int) -> String {
        let p = session.pads[n]
        if let name=p.customName?.trimmingCharacters(in:.whitespacesAndNewlines),!name.isEmpty {return name}
        if let note = p.synthNote,p.synth != nil {return Self.noteName(note+p.semitones)}
        if let note = p.instrumentNote { return Self.noteName(note + p.semitones) }
        guard let s = session.samples.first(where: { $0.id == p.sample }) else { return "Empty" }
        if let fixed = p.chopRegion, !s.cuts.indices.contains(p.slice+1) || fixed != s.region(p.slice) {
            return String(format: "Chop %02d", p.slice+1)
        }
        return s.count == 1 ? s.name : s.title(p.slice)
    }
    func renamePad(_ n:Int,_ name:String) {
        guard session.pads.indices.contains(n) else {return}
        session.pads[n].customName=name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? nil : name
        changed()
    }
    func startAudio() -> Bool {
        do { try sound.start(); return true } catch { message = error.localizedDescription; return false }
    }
    func hit(_ n: Int, velocity: Float = 1, record:Bool=true) {
        pad = n
        if session.pads[n].instrumentNote != nil && sound.chain.instrument == nil { message = "Load an instrument in Plug-ins to play this pad."; return }
        guard session.pads[n].hasSound, startAudio() else { return }
        cr_hit(sound.core, Int32(n), velocity)
        if playing && overdub && record {
            let tick=Int(cr_nearest_step(sound.core)) % session.laneTicks(pattern,n)
            let spacing=session.patterns[pattern][n].interval
            let step=((tick+spacing/2)/spacing) % session.laneSteps(pattern,n)
            session.patterns[pattern][n].set(step,on:true)
            var details=session.patterns[pattern][n].details ?? [:]
            var detail=details[step] ?? StepDetail()
            detail.velocity=max(1,min(127,Int((velocity*127).rounded())))
            details[step]=detail;session.patterns[pattern][n].details=details
            syncLane(n)
        }
    }
    func release(_ n: Int) { cr_release(sound.core, Int32(n)) }
    func stopChopPreview() {
        previewStretchWork?.cancel();previewStretchWork=nil;preparingPreview=false
        sampleHitGeneration=UUID()
        cr_stop_audition(sound.core)
    }

    func previewChop(_ source: Sample, part: Int, whole: Bool = false, repeatPreview: Bool = false) {
        guard (0..<source.count).contains(part) else{return}
        let r=whole ? SongSampleRegion(asset:source.id,start:0,end:source.frames):source.songRegion(part)
        if let r {previewSongRegion(r,repeatPreview:repeatPreview || (!whole && source.voice(part).play == .loop))}
    }
    // Raw audition is independent of the running song/clip transport.
    func previewSongRegion(_ region:SongSampleRegion,noteTicks:Int?=nil,clipTicks:Int?=nil,repeatPreview:Bool=false) {
        guard region.valid(in:session),let index=session.samples.firstIndex(where:{$0.id==region.asset}),startAudio() else{return}
        var voice=CRPad()
        voice.clip=Int32(index);voice.start=Int32(region.start);voice.end=Int32(region.end)
        voice.level=0.65;voice.semitones=Int32(region.pitch);voice.reverse=region.reverse
        voice.stretch=region.stretch;voice.durationRatio=Float(region.stretchRatio);voice.loop=repeatPreview
        if let ticks=region.timing.previewTicks(note:noteTicks,clip:clipTicks){
            voice.stretch=true;voice.fitFrames=region.fittedFrames(ticks:ticks,tempo:session.tempo)
        }
        stopChopPreview()
        let frames=voice.fitFrames>0 ? voice.fitFrames:Int32(max(1,(Double(voice.end-voice.start)*Double(voice.durationRatio)).rounded()))
        if voice.stretch && (frames != voice.end-voice.start || voice.semitones != 0) {
            preparingPreview=true
            let worker=stretchWorker,engine=sound,request=voice
            previewStretchWork=Task { [weak self] in
                let rendered=await worker.region(engine,clip:request.clip,start:request.start,end:request.end,pitch:request.semitones,reverse:request.reverse,frames:frames)
                guard let self,!Task.isCancelled else{return}
                self.preparingPreview=false;self.previewStretchWork=nil
                guard let rendered,let audio=rendered.take() else{self.message="Could not prepare the HQ preview. Try a shorter region.";return}
                if !cr_audition_prepared(engine.core,request,audio){self.message="Audio command queue full. Try Preview again."}
            }
        } else if !cr_audition(sound.core,voice){message="Audio command queue full. Try Preview again."}
    }

    func beginChopGesture() { gestureRecorded = false }
    func endChopGesture() { gestureRecorded = nil }

    func editChops(_ change: (inout ChopMap) throws -> Void) {
        guard let source = sample else { return }
        let before = ChopMap(source, selected: slice)
        var after = before
        do { try change(&after) } catch { message = error.localizedDescription; return }
        guard after != before else { return }
        if gestureRecorded != true {
            undoChops.append(before)
            if undoChops.count > 64 { undoChops.removeFirst() }
            if gestureRecorded != nil { gestureRecorded = true }
        }
        redoChops.removeAll()
        applyChops(after, to: source)
    }

    func recallChops(redo: Bool) {
        guard let source = sample else { return }
        let current = ChopMap(source, selected: slice)
        if redo, let next = redoChops.popLast() {
            undoChops.append(current); applyChops(next, to: source)
        } else if !redo, let previous = undoChops.popLast() {
            redoChops.append(current); applyChops(previous, to: source)
        }
    }

    private func applyChops(_ map: ChopMap, to source: Sample) {
        guard let index = session.samples.firstIndex(where: { $0.id == source.id }) else { return }
        stopChopPreview()
        // Existing projects link pads to indices. Pin their sounding regions before moving a cut.
        if source.cuts != map.cuts {
            for n in session.pads.indices where session.pads[n].sample == source.id && session.pads[n].chopRegion == nil {
                session.pads[n].chopRegion = source.region(session.pads[n].slice)
            }
        }
        session.samples[index].cuts = map.cuts
        session.samples[index].chopOptions = map.options
        slice = map.selected
        changed()
    }

    // Raw frame nudges and undo remain exact. Only explicitly assisted edits snap.
    func snapChopBoundary(_ frame:Int,source:Sample,bounds:ClosedRange<Int>,assist:ChopAssistSettings)->Int {
        let target=assist.target(frame,in:bounds,sample:source)
        return zeroChopBoundary(target,source:source,bounds:bounds,enabled:assist.zeroCross)
    }
    func zeroChopBoundary(_ frame:Int,source:Sample,bounds:ClosedRange<Int>,enabled:Bool)->Int {
        let target=min(bounds.upperBound,max(bounds.lowerBound,frame))
        guard enabled,let slot=session.samples.firstIndex(where:{$0.id==source.id}) else{return target}
        return Int(cr_zero_crossing(sound.core,Int32(slot),Int32(target),Int32(bounds.lowerBound),Int32(bounds.upperBound),Int32(ChopAssistSettings.zeroRadius)))
    }
    func move(_ boundary:Int,to frame:Int,assist:ChopAssistSettings = .free) {
        guard let source=sample,source.cuts.indices.contains(boundary) else{return}
        let snapped=snapChopBoundary(frame,source:source,bounds:source.bounds(for:boundary),assist:assist)
        editChops{$0.move(boundary,to:snapped,frames:source.frames)}
    }
    func insertChop(at frame:Int,assist:ChopAssistSettings) {
        guard let source=sample,source.count<16,frame>source.cuts[0],frame<source.cuts[source.count],
              let next=source.cuts.firstIndex(where:{$0>frame}),
              !source.cuts.contains(frame) else{return}
        let bounds=(source.cuts[next-1]+1)...(source.cuts[next]-1)
        let snapped=snapChopBoundary(frame,source:source,bounds:bounds,assist:assist)
        editChops{$0.insert(at:snapped)}
    }
    func regenerateChops(_ method:ChopMethod,assist:ChopAssistSettings,changing:(inout ChopOptions)->Void={_ in}) {
        guard let source=sample else{return}
        editChops{map in
            changing(&map.options)
            if method == .grid && map.options.method != .grid {
                let beats=Double(map.cuts[map.count]-map.cuts[0])*session.tempo/(60*Double(sampleRate))
                while beats>Double(16*map.options.gridBeats) && map.options.gridBeats<4{map.options.gridBeats*=2}
            }
            try map.regenerate(method,sample:source,tempo:session.tempo,thresholdDB:assist.thresholdDB)
            // Keep the selected outer extent and the order of all interior cuts.
            if method != .manual && assist.zeroCross && map.count>1 {
                for i in 1..<map.count {
                    let bounds=(map.cuts[i-1]+1)...(map.cuts[i+1]-1)
                    map.cuts[i]=zeroChopBoundary(map.cuts[i],source:source,bounds:bounds,enabled:true)
                }
            }
        }
    }
    func assign(all: Bool, to destination: Int? = nil, selected: Int? = nil) {
        guard let s = sample else { return }
        let first = destination ?? (all ? bank*16 : pad)
        let part = selected ?? slice
        guard session.pads.indices.contains(first), (0..<s.count).contains(part),
              !all || (first % 16 == 0 && first+s.count <= session.pads.count) else { return }
        let targets = all ? (0..<s.count).map { (first+$0, $0) } : [(first, part)]
        for (n, part) in targets {
            let voice = s.voice(part)
            session.pads[n].instrumentNote = nil
            session.pads[n].synth=nil;session.pads[n].synthNote=nil
            session.pads[n].sample = s.id; session.pads[n].slice = part
            session.pads[n].chopRegion = s.region(part)
            if let pitch=s.chopOptions?.pitch {session.pads[n].semitones=pitch}
            if let mode=s.chopOptions?.playbackMode {session.pads[n].sampleMode=mode}
            session.pads[n].reverse = voice.reverse; session.pads[n].gate = voice.play != .oneShot
            session.pads[n].chopLoop = voice.play == .loop
            syncPad(n)
        }
        if targets.contains(where: { sound.chain.padInstruments[$0.0] != nil }) {
          do {
            try sound.updateRouting {
                for (n, _) in targets {
                    sound.chain.padInstruments[n] = nil
                    session.pads[n].isolatedInstrument = nil
                }
            }
          } catch { message = error.localizedDescription }
        }
        changed()
    }
    private func syncPad(_ n: Int) { cr_pad(sound.core, Int32(n), SoundEngine.native(session.pads[n], in: session, number:n)) }
    func selectSurface(_ id:UUID) {
        guard surfaceLayouts.contains(where:{$0.id==id}) else{return}
        releaseMIDI();releaseSurfaceHolds();midiLearning=false
        session.activeSurfaceID=id;changed()
    }
    func ensureSurface() {
        guard surfaceLayouts.isEmpty else{return}
        var layout=SurfaceLayout(name:"My controller")
        let instrument=song.tracks.first{$0.kind == .instrument}
        let target:SurfaceTarget = instrument.map{.track($0.id)} ?? .master
        for (i,parameter) in [SurfaceParameter.volume,.cutoff,.resonance,.delay,.reverb,.drive].enumerated() {
            var c=SurfaceControl.make(.knob);c.name=parameter.rawValue;c.x=i
            c.primary=SurfaceBinding(target:parameter == .volume ? .master:target,targetName:parameter == .volume ? "Master":instrument?.name ?? "Master",parameter:parameter)
            layout.controls.append(c)
        }
        for (i,action) in [SurfaceTransport.play,.stop,.record].enumerated() {
            var c=SurfaceControl.make(.transport);c.x=i*2;c.y=1;c.w=2;c.name=action.rawValue;c.transport=action
            if action == .record,let instrument{c.primary.target = .track(instrument.id);c.primary.targetName=instrument.name}
            layout.controls.append(c)
        }
        if let instrument {
            var c=SurfaceControl.make(.keyboard);c.name=instrument.name;c.y=2;c.primary.target = .track(instrument.id);c.primary.targetName=instrument.name
            layout.controls.append(c)
        }
        session.surfaceLayouts=[layout];session.activeSurfaceID=layout.id;changed()
    }
    func addSurface(_ name:String,template:SurfaceLayout?=nil) {
        guard surfaceLayouts.count<32 else{message="Maximum 32 controller layouts.";return}
        var layout=SurfaceLayout(name:String(name.prefix(64)))
        if let template {
            // Different songs have different track UUIDs. Only bind an exact,
            // unambiguous name match with the matching destination type.
            func remap(_ b:SurfaceBinding)->SurfaceBinding {
                var result=b
                guard let old=b.target else{return b}
                if old == .master{return b}
                let options=surfaceTargets()
                if let existing=options.first(where:{$0.0==old}) {result.targetName=existing.1;return result}
                let hits=options.filter{candidate in
                    guard candidate.1==b.targetName else{return false}
                    switch (old,candidate.0) {case (.track,.track),(.bus,.bus):return true;default:return false}
                }
                result.target=hits.count==1 ? hits.first?.0:nil;return result
            }
            layout.controls=template.controls.map{source in
                var c=source;c.id=UUID();c.primary=remap(c.primary);c.secondary=remap(c.secondary);return c
            }
        }
        guard layout.valid else{return}
        var layouts=surfaceLayouts;layouts.append(layout);session.surfaceLayouts=layouts
        selectSurface(layout.id)
    }
    func saveSurface(_ layout:SurfaceLayout) {
        guard layout.valid,var layouts=session.surfaceLayouts,let i=layouts.firstIndex(where:{$0.id==layout.id}) else{return}
        releaseMIDI();releaseSurfaceHolds()
        let removed=Set(layouts[i].controls.filter{old in
            guard let next=layout.controls.first(where:{$0.id==old.id}) else{return true}
            return old.kind != next.kind
        }.map(\.id))
        session.midiMappings?.removeAll{binding in
            if case let .surface(id,_)=binding.target{return removed.contains(id)}
            return false
        }
        layouts[i]=layout;session.surfaceLayouts=layouts;changed()
    }
    func deleteSurface(_ id:UUID) {
        guard surfaceLayouts.count>1,let layout=surfaceLayouts.first(where:{$0.id==id}) else{return}
        releaseMIDI();releaseSurfaceHolds();midiLearning=false
        let removed=Set(layout.controls.map(\.id))
        session.midiMappings?.removeAll{binding in
            if case let .surface(id,_)=binding.target{return removed.contains(id)}
            return false
        }
        session.surfaceLayouts?.removeAll{$0.id==id}
        session.activeSurfaceID=surfaceLayouts.first?.id;changed()
    }

    @Published private(set) var heldControls:[PerformanceControl]=[]
    var sheetType:PerformanceTemplate {PerformanceTemplate(rawValue:session.selectedSheet ?? "") ?? .house}
    var controls:[PerformanceControl] {session.performanceSheets?[sheetType.rawValue] ?? []}
    func selectSheet(_ type:PerformanceTemplate) {
        releaseMIDI()
        releasePerformance()
        if session.performanceSheets==nil {session.performanceSheets=[:]}
        if session.performanceSheets?[type.rawValue]==nil {session.performanceSheets?[type.rawValue]=type.controls}
        session.selectedSheet=type.rawValue;changed()
    }
    func saveControls(_ items:[PerformanceControl]) {
        releaseMIDI()
        releasePerformance();let key=sheetType.rawValue
        session.performanceSheets?[key]=items;changed()
    }
    func performanceValue(_ c:PerformanceControl) -> Double {
        if let held=heldControls.last(where:{$0.target==c.target && $0.parameter==c.parameter}),let value=held.hold {return held.clamp(value)}
        let pad=session.pads.indices.contains(c.target) ? session.pads[c.target] : nil
        let rack=c.target==64 ? session.rack : pad?.fx ?? Rack()
        let step=head
        if playing, let lane=session.automation?.first(where:{$0.pattern==pattern && $0.target==c.target && $0.control==c.parameter}),
           let key=lane.points.keys.filter({$0<=step}).max() ?? lane.points.keys.filter({$0<session.beats(pattern)*4}).max(),
           let value=lane.points[key] {return value}
        return c.parameter.value(pad,rack)
    }
    func turn(_ c:PerformanceControl,_ proposed:Double) {
        let value=c.clamp(proposed)
        guard (0...64).contains(c.target) else {return}
        if c.parameter == .volume || c.parameter == .pan {
            guard c.target<64 else {return}
            if c.parameter == .volume {mixPad(c.target,\.level,value)} else {mixPad(c.target,\.pan,value)}
        } else {
            var rack=c.target==64 ? session.rack : session.pads[c.target].fx ?? Rack()
            c.parameter.apply(value,to:&rack)
            if c.parameter == .eqHighPass {rack.highPassOn=true}
            if c.parameter == .eqLowPass {rack.lowPassOn=true}
            let names=["","","Low-pass filter","Low-pass filter","Compressor","Saturation","Bitcrusher","Tempo delay","Room reverb"]
            let name=c.parameter.rawValue>=9 ? "Graphic EQ" : names[c.parameter.rawValue]
            if rack.enabledEffects != nil && rack.enabledEffects?.contains(name)==false {rack.enabledEffects?.append(name)}
            if c.target==64 {setMasterRack(rack)} else {setPadRack(c.target,rack)}
        }
    }
    private var holdOrigins:[UUID:Double]=[:]
    func hold(_ c:PerformanceControl) {
        guard let requested=c.hold,!heldControls.contains(where:{$0.id==c.id}) else {return}
        let value=c.clamp(requested)
        holdOrigins[c.id]=performanceValue(c);heldControls.append(c)
        cr_perform(sound.core,Int32(c.target),Int32(c.parameter.rawValue),Float(value))
        if writeAutomation,playing,head>=0 {point(c.target,c.parameter,head,value)}
    }
    func lift(_ c:PerformanceControl) {
        guard let i=heldControls.firstIndex(where:{$0.id==c.id}) else {return}
        let latest=heldControls.last(where:{$0.target==c.target && $0.parameter==c.parameter})?.id==c.id
        heldControls.remove(at:i)
        let was=holdOrigins.removeValue(forKey:c.id)
        if !latest {
            if let next=heldControls.dropFirst(i).first(where:{$0.target==c.target && $0.parameter==c.parameter}) {holdOrigins[next.id]=was}
            return
        }
        let next=heldControls.last(where:{$0.target==c.target && $0.parameter==c.parameter}).flatMap { held in held.hold.map {held.clamp($0)} }
        cr_perform(sound.core,Int32(c.target),Int32(c.parameter.rawValue),Float(next ?? .nan))
        if writeAutomation,playing,let v=next ?? was,head>=0 {point(c.target,c.parameter,head,v)}
    }
    func releasePerformance() {for c in heldControls.reversed() {lift(c)}}
    func loadGroove(_ type:PerformanceTemplate) async {
        guard type != .custom,ready,!busy,!recording else {return}
        guard let b=session.patterns.indices.first(where:{ index in
            session.patterns[index].allSatisfy { $0.pages.allSatisfy { $0==0 } } &&
                !(session.automation ?? []).contains { $0.pattern==index }
        }) else {message="All four patterns are in use. Clear a pattern to load a starter groove.";return}
        let kit=session.samples.first { $0.discoKit==true && $0.cuts==Sample.equal(16,frames:$0.frames) }
        let existing=(0..<4).first { bank in
            guard let kit else { return false }
            return (0..<16).allSatisfy { i in
                let p = session.pads[bank*16+i]
                return p.sample == kit.id && p.slice == i && p.instrumentNote == nil && p.region(in: kit) == kit.region(i)
            }
        }
        let empty=(0..<4).first { bank in (bank*16..<bank*16+16).allSatisfy {n in
            let p=session.pads[n];return !p.hasSound && p.fx==nil && p.insert==nil &&
                session.patterns.allSatisfy {$0[n].pages.allSatisfy {$0==0}} && session.group(n)==nil
        }}
        guard let bank=existing ?? empty else {message="The starter groove needs a free pad bank for its sounds.";return}
        busy=true;defer {busy=false}
        do {
            if existing==nil {try await installDiscoDemo(bank:bank,pattern:b)}
            if playing {transport()}
            releasePerformance();clock(tempo:Double(type.bpm),swing:type == .hipHop ? 0.18 : 0.08,pattern:b)
            selectBank(bank);setBeats(8)
            for i in 0..<16 {session.patterns[b][bank*16+i]=Lane()}
            let hits:[(Int,[Int])] = type == .house ? [
                (0,[0,4,8,12,16,20,24,28]),(4,[4,12,20,28]),(3,[2,6,10,14,18,22,26,30]),
                (7,[3,7,11,15,19,23,27,31]),(10,[2,7,10,18,23,26,30]),(9,[0,6,12,16,22,28])
            ] : [
                (0,[0,6,10,16,19,26,30]),(1,[4,12,20,28,31]),(2,[0,2,5,8,10,14,16,18,21,24,26,29,30]),
                (7,[7,15,23]),(11,[0,10,16,26]),(6,[11,27])
            ]
            for (i,steps) in hits {for step in steps {session.patterns[b][bank*16+i].set(step,on:true)}}
            SoundEngine.configure(sound.core,project:session,pattern:b)
            if bank != 0,var sheet=session.performanceSheets?[type.rawValue] {
                for preset in type.controls where preset.target<16 {
                    if let i=sheet.firstIndex(where:{$0.name==preset.name && $0.target==preset.target && $0.parameter==preset.parameter}) {
                        sheet[i].target=bank*16+preset.target
                    }
                }
                saveControls(sheet)
            }
            changed();flush()
        } catch {message=error.localizedDescription}
    }
    @Published var writeAutomation=false
    func commitBus(_ g:MixerGroup) async -> Bool {
        guard (session.groups?.count ?? 0) < 64 || session.groups?.contains(where:{$0.id==g.id})==true else {
            message="All 64 bus channels are in use.";return false
        }
        for n in g.members.sorted() where session.pads[n].instrumentNote != nil && sound.chain.padInstruments[n]==nil {
            await prepareInstrumentStrip(n)
            guard sound.chain.padInstruments[n] != nil else {return false}
        }
        setGroup(g);flush();return !dirty
    }
    func setGroup(_ group:MixerGroup, remove:Bool=false) {
        var group=group
        let rackTracks=song.tracks.filter{$0.kind == .drumRack}
        if let owner=rackTracks.first(where:{$0.rackBus==group.id}) {
            guard !remove else{message="Delete the drum rack track to remove its bus.";return}
            group.members=Set(owner.renderStrips)
        } else {
            group.members.subtract(rackTracks.flatMap(\.renderStrips))
        }
        var groups=session.groups ?? []
        let old=session.groups ?? []
        if remove {groups.removeAll { $0.id==group.id }} else {
            for i in groups.indices where groups[i].id != group.id {groups[i].members.subtract(group.members)}
            if let i=groups.firstIndex(where:{$0.id==group.id}) {groups[i]=group} else {groups.append(group)}
        }
        guard groups.count<=64 else {message="All 64 bus channels are in use.";return}
        session.groups=groups
        for (slot,g) in groups.enumerated() {
            let reset=slot>=old.count || old[slot].id != g.id
            SoundEngine.syncGroup(sound.core,slot:slot,group:g,project:session,reset:reset)
        }
        if old.count>groups.count {
            for slot in groups.count..<old.count {cr_group(sound.core,Int32(slot),false,false,0,Rack().native,false)}
        }
        if old.map(\.id) != groups.map(\.id) || old.first(where:{$0.id==group.id})?.members != group.members || old.first(where:{$0.id==group.id})?.mute != group.mute || old.first(where:{$0.id==group.id})?.solo != group.solo {
            for n in session.pads.indices {syncPad(n)}
        }
        changed()
    }
    func displayRack(_ base:Rack,target:Int) -> Rack {
        guard playing,let lanes=session.automation else {return base}
        var result=base
        let step=head, length=session.beats(pattern)*4
        for lane in lanes where lane.target==target && lane.pattern==pattern {
            guard let key=lane.points.keys.filter({ $0<=step }).max() ?? lane.points.keys.filter({ $0<length }).max(),
                  let value=lane.points[key] else {continue}
            lane.control.apply(value,to:&result)
        }
        return result
    }
    func point(_ target:Int,_ control:AutoControl,_ step:Int,_ value:Double?) {
        guard (0..<128).contains(step), (0...64).contains(target) else {return}
        var lanes=session.automation ?? []
        let idx=lanes.firstIndex { $0.pattern==pattern && $0.target==target && $0.control==control }
        var lane=idx.map {lanes[$0]} ?? AutoLane(pattern:pattern,target:target,control:control,points:[:])
        lane.points[step]=value; lane.sync(sound.core)
        if let idx { lanes[idx]=lane } else { lanes.append(lane) }
        session.automation=lanes.filter { !$0.points.isEmpty }; changed()
    }
    private func capture(_ n:Int,_ old:Pad?,_ new:Pad?,_ oldRack:Rack,_ newRack:Rack) {
        let step=head
        guard session.trackSong==nil,playing,writeAutomation,step>=0 else {return}
        for control in AutoControl.allCases {
            let value=control.value(new,newRack)
            if control.value(old,oldRack) != value {point(n,control,step,value)}
        }
    }
    func editPad<T>(_ key: WritableKeyPath<Pad,T>, _ value: T) { mixPad(pad,key,value) }
    func toggleAllChannels(solo:Bool) {
        let enabled = !session.allChannelsOn(solo:solo)
        var updated=session
        for n in updated.pads.indices {
            if solo {updated.pads[n].solo=enabled} else {updated.pads[n].mute=enabled}
        }
        if var groups=updated.groups {
            for i in groups.indices {
                if solo {groups[i].solo=enabled} else {groups[i].mute=enabled}
            }
            updated.groups=groups
        }
        session=updated
        for (i,g) in (updated.groups ?? []).enumerated() {
            SoundEngine.syncGroup(sound.core,slot:i,group:g,project:updated,reset:false)
        }
        for n in updated.pads.indices {syncPad(n)}
        changed()
    }
    // Refresh both sides of the routing graph on every solo topology change.
    func refreshMixerAudibility() {
        for (i,g) in (session.groups ?? []).enumerated() {
            SoundEngine.syncGroup(sound.core,slot:i,group:g,project:session,reset:false)
        }
        for n in session.pads.indices {syncPad(n)}
    }
    func clearMixerSolos() {
        for n in session.pads.indices {session.pads[n].solo=false}
        if var groups=session.groups {
            for i in groups.indices {groups[i].solo=false}
            session.groups=groups
        }
        refreshMixerAudibility();changed()
    }
    func mixPad<T>(_ n: Int, _ key: WritableKeyPath<Pad,T>, _ value: T) {
        let old=session.pads[n]
        session.pads[n][keyPath:key] = value
        capture(n,old,session.pads[n],Rack(),Rack())
        syncPad(n)
        if old.solo != session.pads[n].solo {refreshMixerAudibility()}
        let next=session.pads[n]
        if trackPlayback && (old.semitones != next.semitones || old.reverse != next.reverse ||
            old.chopRegion?.start != next.chopRegion?.start || old.chopRegion?.end != next.chopRegion?.end || old.sampleMode != next.sampleMode || old.slice != next.slice),
           song.tracks.contains(where:{$0.kind == .drumRack && $0.renderStrips.contains(n)}) {
            refreshLiveTimeline()
        }
        changed()
    }
    func setPadRack(_ n: Int, _ rack: Rack) {
        guard cr_pad_fx(sound.core,Int32(n),rack.native) else{message="Unable to update the channel effects. Audio memory or the control queue is full.";return}
        capture(n,nil,nil,session.pads[n].fx ?? Rack(),rack)
        session.pads[n].fx = rack;changed()
    }
    func prepareInstrumentStrip(_ n: Int) async {
        guard session.pads[n].instrumentNote != nil, sound.chain.padInstruments[n] == nil, !busy else { return }
        guard let source = sound.chain.instrument else { message = "Load the instrument in Plug-ins first."; return }
        busy = true; defer { busy = false }
        do {
            let unit = try await HostedUnit.open(try source.snapshot(),in:.instrument)
            try sound.updateRouting {
                source.resetAudio()
                sound.chain.padInstruments[n] = unit
                session.pads[n].isolatedInstrument = true
                syncPad(n); changed()
            }
        } catch { message = error.localizedDescription }
    }
    func refreshInstrumentPatch() {
        guard let source = sound.chain.instrument, !sound.chain.padInstruments.isEmpty else { return }
        let patch = source.av.auAudioUnit.fullStateForDocument ?? source.av.auAudioUnit.fullState
        do { try sound.updateRouting {
            for unit in sound.chain.padInstruments.values { unit.av.auAudioUnit.fullStateForDocument = patch }
        } } catch { message = error.localizedDescription }
    }
    func padInsert(_ choice: PluginChoice?, on n: Int) async {
        guard ready, !busy, !recording else { return }
        busy = true; defer { busy = false }
        do {
            let state = choice.map { PluginState(id:$0.id,name:$0.name) }
            var next: HostedUnit?
            if let state { next = try await HostedUnit.open(state,in:.effect) }
            try sound.updateRouting {
                sound.chain.padInserts[n] = next; session.pads[n].insert = state; changed()
            }
            flush()
        } catch { message = error.localizedDescription }
    }
    private var autoMasterLaunch:[UUID]?
    func analyseMaster(rack: Rack?=nil,limiter:MasterLimit?=nil) async throws -> AutoMasterMeasurement {
        guard ready,!busy,!recording,trackRecording==nil,!preparingStretch else{throw StudioError("Finish recording or audio preparation before analysing.")}
        guard session.insert==nil else{throw StudioError("Remove the master AUv3 insert before auto mastering. Track inserts are supported.")}
        guard !(session.automation ?? []).contains(where:{$0.target==64}) else{throw StudioError("Remove or print master FX automation before auto mastering.")}
        guard savePluginStates() else{throw StudioError("Could not save plug-in state before analysis.")}
        var snapshot=session
        if let rack{snapshot.rack=rack;snapshot.limiter=limiter}
        else {
            // Preserve creative effects, bypass the three replacement stages.
            for effect in [RackEffect.graphic,.compression,.drive]{snapshot.rack.setBypass(effect.rawValue,true)}
            snapshot.limiter=nil
            autoMasterLaunch=jamPlayback && !playingClipIDs.isEmpty ? playingClipIDs:nil
        }
        var plan:TrackSchedule?
        if snapshot.trackSong != nil{
            if autoMasterLaunch==nil,song.endTick==0{
                throw StudioError("Arrange your parts in Song or start the Jam you want to master.")
            }
            plan=try song.schedule(project:snapshot,launch:autoMasterLaunch)
            guard let plan,!plan.events.isEmpty else{throw StudioError("Add audible parts to the Song or Jam before analysing.")}
            guard Double(plan.frames)/Double(sampleRate)<=1200 else{throw StudioError("Analyse a song no longer than 20 minutes.")}
            for tr in song.tracks where tr.plugin != nil {
                guard sound.chain.padInstruments[tr.strip] != nil else{throw StudioError("Restore the instrument on "+tr.name+".")}
            }
        }
        for n in snapshot.pads.indices where snapshot.audible(n){
            let p=snapshot.pads[n]
            if p.insert != nil && sound.chain.padInserts[n]==nil{throw StudioError("Restore missing track inserts first.")}
            if p.hasInstrumentStrip && sound.chain.padInstruments[n]==nil{throw StudioError("Restore missing instruments first.")}
        }
        guard snapshot.instrument==nil || sound.chain.instrument != nil else{throw StudioError("Restore the instrument before analysing.")}
        busy=true;defer{busy=false}
        let isolated=playing ? try await sound.offlineChain():nil
        let resume=sound.running && isolated==nil
        if resume{sound.suspend()}
        defer{if resume{_=startAudio()}}
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer{try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("analysis.wav")
        if let plan{try await sound.bounceTimeline(project:snapshot,plan:plan,to:url,analysis:true,isolated:isolated)}
        else{try await sound.bounce(project:snapshot,pattern:pattern,to:url,fullSong:!(snapshot.arrangement ?? []).isEmpty,analysis:true,isolated:isolated)}
        return try await Task.detached(priority:.userInitiated){try AutoMasterAnalyzer.measure(url)}.value
    }
    @discardableResult private func setAutoMasterChain(_ rack:Rack,_ limit:MasterLimit?)->Bool{
        guard !busy,trackRecording==nil,!recording else{return false}
        guard cr_mix(sound.core,rack.native) else{message="Unable to update the master effects.";return false}
        session.rack=rack;session.limiter=limit
        (limit ?? MasterLimit()).sync(sound.core,enabled:limit != nil)
        changed();return true
    }
    func applyAutoMaster(_ proposal:AutoMasterProposal){
        let previous=AutoMasterBackup(rack:session.rack,limiter:session.limiter)
        guard setAutoMasterChain(proposal.rack,proposal.limit) else{return}
        if session.autoMasterBackup==nil{session.autoMasterBackup=previous;changed()}
    }
    func compareAutoMasterOriginal(){
        guard let previous=session.autoMasterBackup else{return}
        _=setAutoMasterChain(previous.rack,previous.limiter)
    }
    func restoreAutoMaster(){
        guard let previous=session.autoMasterBackup,setAutoMasterChain(previous.rack,previous.limiter) else{return}
        session.autoMasterBackup=nil;changed()
    }
    func setLimiter(_ settings:MasterLimit?) {
        session.limiter=settings
        (settings ?? MasterLimit()).sync(sound.core,enabled:settings != nil)
        changed()
    }
    func setOutputLevel(_ value:Double) {
        session.outputLevel=min(1,max(0,value))
        cr_output_level(sound.core,Float(session.outputLevel ?? 1))
        changed()
    }
    func setMasterRack(_ rack: Rack) {
        guard cr_mix(sound.core,rack.native) else{message="Unable to update mastering effects. Audio memory or the control queue is full.";return}
        capture(64,nil,nil,session.rack,rack)
        session.rack = rack;changed()
    }
    func fx(_ key: WritableKeyPath<Rack,Double>, _ value: Double) {
        session.rack[keyPath:key] = value; cr_mix(sound.core, session.rack.native); changed()
    }
    func resetFX() { session.rack = Rack(); cr_mix(sound.core, session.rack.native); changed() }
    func clock(tempo: Double? = nil, swing: Double? = nil, pattern: Int? = nil) {
        if trackPlayback {
            guard let tempo,tempo.isFinite,(40...240).contains(tempo),canEditSteps,
                  !cr_timeline_pending(sound.core) else{return}
            session.tempo=tempo;changed();refreshLiveTimeline()
            return
        }
        if let tempo { session.tempo = tempo }; if let swing { session.swing = swing }
        if let pattern, !songPlaying {self.pattern=pattern}
        if songPlaying {changed();return}
        cr_clock(sound.core, session.tempo, session.swing, Int32(self.pattern)); changed()
    }
    private func syncLane(_ n: Int) { session.patterns[pattern][n].sync(sound.core,pattern:pattern,pad:n); changed() }
    func setRow(_ n: Int, _ value: UInt16) {
        session.patterns[pattern][n].pages[0] = value; syncLane(n)
    }
    func editHit(pattern b:Int,pad n:Int,step:Int,detail:StepDetail) {
        guard (0..<4).contains(b),(0..<64).contains(n),(0..<session.laneSteps(b,n)).contains(step),detail.valid else {return}
        var lane=session.patterns[b][n];lane.set(step,on:true)
        var details=lane.details ?? [:];details[step]=detail==StepDetail() ? nil : detail
        lane.details=details.isEmpty ? nil : details;session.patterns[b][n]=lane
        lane.sync(sound.core,pattern:b,pad:n);changed()
    }
    func clearLane() {
        session.patterns[pattern][pad].details=nil
        session.patterns[pattern][pad].pages = Array(repeating:0,count:8); syncLane(pad)
    }
    func setBeats(_ beats: Int) {
        guard (1...32).contains(beats) else { return }
        if session.patternLengths == nil { session.patternLengths = Array(repeating:4,count:4) }
        session.patternLengths?[pattern] = beats
        cr_pattern_beats(sound.core,Int32(pattern),Int32(beats)); changed()
    }
    func setLaneBeats(_ beats: Int?) {
        if let beats {
            guard (1...32).contains(beats) else { return }
            if beats > session.beats(pattern) { setBeats(beats) }
        }
        session.patterns[pattern][pad].beats = beats; syncLane(pad)
    }
    func setTrackTiming(interval:Int,gate:Int,bankWide:Bool=false) {
        guard [1,2,4,8].contains(interval),(0...128).contains(gate) else {return}
        for n in (bankWide ? bank*16..<bank*16+16 : pad..<pad+1) {
            session.patterns[pattern][n].interval=interval
            session.patterns[pattern][n].gate=gate
            syncLane(n)
        }
    }
    func toggleStep(_ step: Int) {
        guard (0..<session.laneSteps(pattern,pad)).contains(step) else { return }
        let on = session.patterns[pattern][pad].on(step)
        session.patterns[pattern][pad].set(step,on:!on); syncLane(pad)
    }
    private func hasHits(_ n: Int) -> Bool {
        let lane = session.patterns[pattern][n]
        return (0..<session.laneSteps(pattern,n)).contains { lane.on($0) }
    }
    func transport() {
        if session.trackSong != nil {if playing || preparingStretch {stopTrackSong()} else {playTrackSong()};return}
        guard startAudio() else { return }
        if playing {
            playing=false;cr_transport(sound.core,false)
            if songPlaying {
                songPlaying=false;songPosition = -1;songSeen=false
                cr_arrange(sound.core,nil,0)
                cr_clock(sound.core,session.tempo,session.swing,Int32(pattern))
            }
        } else {
            cr_arrange(sound.core,nil,0)
            cr_clock(sound.core,session.tempo,session.swing,Int32(pattern))
            playing=true;cr_transport(sound.core,true)
        }
    }
    func suspend() {
        if trackPlayback || preparingStretch {stopTrackSong()}
        clearRecentMIDI()
        stopChopPreview()
        midiActive=false;releaseMIDI()
        stepInput=nil
        releasePerformance();releaseSurfaceHolds()
        if recording { finishMic() }
        playing = false;songPlaying=false;songPosition = -1;songSeen=false
        cr_transport(sound.core,false);cr_arrange(sound.core,nil,0)
        cr_clock(sound.core,session.tempo,session.swing,Int32(pattern))
        overdub = false; sound.suspend(); savePluginStates(); flush()
    }

    func toggleMic() async {
        if recording { finishMic(); return }
        guard ready, !busy else { return }
        busy = true; defer { busy = false }
        let audio = AVAudioSession.sharedInstance()
        let allowed = await withCheckedContinuation { continuation in
            audio.requestRecordPermission { continuation.resume(returning: $0) }
        }
        guard allowed else { message = "Allow microphone access in Settings to record a sample."; return }
        do {
            if playing { transport() }
            sound.suspend()
            try audio.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try audio.setActive(true)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
            let mic = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16])
            guard mic.record() else { throw StudioError("Recording could not start.") }
            recorder = mic; recording = true
            recordLimit = Task {
                try? await Task.sleep(nanoseconds: 119_000_000_000)
                if !Task.isCancelled && recording { finishMic() }
            }
        } catch { try? audio.setCategory(.playback); message = error.localizedDescription }
    }
    func finishMic() {
        guard let mic = recorder else { return }
        recordLimit?.cancel(); recordLimit = nil
        recording = false; mic.stop(); recorder = nil
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        let name = "Take " + String(session.samples.count)
        Task {
            await load(mic.url, name: name)
            try? FileManager.default.removeItem(at: mic.url)
        }
    }

    func bounce(resample: Bool, fullSong:Bool = false) async {
        guard !busy, ready, !recording else { return }
        for slot in Slot.allCases where session.plugin(slot) != nil && sound.chain.unit(slot) == nil {
            message = "Restore or remove the unavailable plug-in before bouncing."; return
        }
        for n in session.pads.indices where session.audible(n) {
            let lane = session.pads[n]
            if (lane.insert != nil && sound.chain.padInserts[n] == nil) ||
               (lane.hasInstrumentStrip && sound.chain.padInstruments[n] == nil) {
                message = "Restore the plug-in for " + padName(n) + " before bouncing."; return
            }
        }
        let scenes=fullSong ? (session.arrangement ?? []) : [pattern]
        guard !scenes.isEmpty else {message="Add sets to Song first.";return}
        func hasSongHits(_ n:Int)->Bool {scenes.contains{b in (0..<session.laneSteps(b,n)).contains{session.patterns[b][n].on($0)}}}
        let hasKeys=session.pads.indices.contains{hasSongHits($0) && session.pads[$0].instrumentNote != nil && session.audible($0)}
        if hasKeys && sound.chain.instrument == nil { message = "Load an instrument or mute its pad lanes before bouncing this pattern."; return }
        guard savePluginStates() else { return }
        guard session.pads.indices.contains(where: { hasSongHits($0) && session.pads[$0].hasSound && session.audible($0) }) else {
            message = "Add a hit to this pattern before bouncing it."; return
        }
        busy = true; defer { busy = false }
        if playing { transport() }
        let resume = sound.running
        sound.suspend()
        defer { if resume { _ = startAudio() } }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let name = fullSong ? "Song" : "Pattern " + bankLetters[pattern]
        let url = dir.appendingPathComponent("Light Studio - " + name + ".wav")
        let snapshot = session, p = pattern, engine = sound
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try await engine.bounce(project:snapshot,pattern:p,to:url,fullSong:fullSong)
            if resample {
                let s = try await addFile(url, name: name + " bounce"); selectSample(s.id); changed(); flush()
                try? FileManager.default.removeItem(at: dir)
            } else { exportURL = url }
        } catch { try? FileManager.default.removeItem(at: dir); message = error.localizedDescription }
    }

    static func noteName(_ number: Int) -> String {
        let n = max(0,min(127,number))
        return ["C","C♯","D","D♯","E","F","F♯","G","G♯","A","A♯","B"][n%12] + String(n/12-1)
    }
    func mapKeys(to bank: Int) async {
        let wasBusy = busy
        busy = true
        defer { busy = wasBusy }
        var units = sound.chain.padInstruments
        do {
            for n in (bank*16)..<(bank*16+16) where units[n] == nil && (session.pads[n].fx != nil || session.pads[n].insert != nil || session.group(n) != nil) {
                guard let source = sound.chain.instrument else { throw StudioError("Load an instrument first.") }
                units[n] = try await HostedUnit.open(try source.snapshot(),in:.instrument)
            }
            try sound.updateRouting { sound.chain.padInstruments = units }
        } catch { message = error.localizedDescription; return }
        for i in 0..<16 {
            let n = bank*16+i
            session.pads[n].isolatedInstrument = units[n] != nil
            session.pads[n].instrumentNote = 60+i
            session.pads[n].synth=nil;session.pads[n].synthNote=nil
            session.pads[n].sample = nil
            session.pads[n].chopRegion = nil; session.pads[n].chopLoop = nil
            session.pads[n].semitones = 0
            syncPad(n)
        }
        selectBank(bank); changed()
    }
    func choosePlugin(_ choice: PluginChoice?, slot: Slot) async {
        guard ready, !busy, !recording else { return }
        busy = true; defer { busy = false }
        do {
            let state = choice.map { PluginState(id:$0.id,name:$0.name) }
            var unit: HostedUnit?
            if let state { unit = try await HostedUnit.open(state,in:slot) }
            if playing { transport() }
            cr_transport(sound.core,false)
            var routed: [Int: HostedUnit] = [:]
            if slot == .instrument, let state {
                for n in session.pads.indices where session.pads[n].hasInstrumentStrip {
                    routed[n] = try await HostedUnit.open(state,in:.instrument)
                }
            }
            releaseMIDI()
            try sound.replace(unit,in:slot)
            if slot == .instrument { try sound.updateRouting { sound.chain.padInstruments = routed } }
            session.setPlugin(state,in:slot)
            if slot == .instrument, unit != nil, !session.pads.contains(where: { $0.instrumentNote != nil }) {
                if let empty = (0..<4).reversed().first(where: { b in
                    session.pads[(b*16)..<(b*16+16)].allSatisfy { !$0.hasSound }
                }) { await mapKeys(to:empty) }
            }
            changed(); flush()
        } catch { message = error.localizedDescription }
    }
    @discardableResult func savePluginStates() -> Bool {
        do {
            if var song=session.trackSong {
                for i in song.tracks.indices {
                    if let unit=sound.chain.padInstruments[song.tracks[i].strip],song.tracks[i].plugin != nil {song.tracks[i].plugin=try unit.snapshot()}
                }
                session.trackSong=song;changed()
            }
            for slot in Slot.allCases {
                if let unit = sound.chain.unit(slot) { session.setPlugin(try unit.snapshot(),in:slot); changed() }
            }
            for (n, unit) in sound.chain.padInserts { session.pads[n].insert = try unit.snapshot(); changed() }
            return true
        } catch { message = "Couldn’t save plug-in settings. " + error.localizedDescription; return false }
    }

    // MARK: Independent track projects
    @Published private(set) var trackPlayback=false
    // Read the engine clock only from lightweight TimelineViews. Do not publish
    // the playhead through Studio and rebuild every control at 30 Hz.
    private var playbackTokens=PlaybackTokens()
    @Published private(set) var cycleRange:Range<Int>?
    @Published var countIn=false
    var beatsBeforeRecording:Int? {
        guard trackPlayback,trackRecording != nil else{return nil}
        let frame=cr_timeline_frame(sound.core)
        guard frame < -1 else{return nil}
        return min(4,max(1,Int(ceil(Double(-frame-1)*session.tempo/(60*Double(sampleRate))))))
    }
    @Published private(set) var clickEnabled=false
    @Published private(set) var clickVolume=0.5
    func setClick(_ enabled:Bool,volume:Double?=nil){
        if let volume,volume.isFinite{clickVolume=min(1,max(0,volume))}
        clickEnabled=enabled;cr_metronome(sound.core,enabled,Float(clickVolume))
    }
    func setCycle(_ range:Range<Int>?){
        guard !playing,!preparingStretch else{return}
        if let range {
            guard !range.isEmpty,range.lowerBound>=0,range.upperBound<=song.endTick else{
                message="Select a range within the song.";return
            }
        }
        cycleRange=range
    }
    var trackPlayhead:Double {
        guard trackPlayback else{return 0}
        let frame=cr_timeline_frame(sound.core)
        let origin=jamPlayback ? 0:(cycleRange?.lowerBound ?? 0)
        return frame<0 ? 0:Double(origin)+Double(frame)*session.tempo*4/(60*Double(sampleRate))
    }
    @Published private(set) var jamPlayback=false
    @Published private(set) var trackRecording:UUID?
    private var trackSeen=false
    private struct HeldSongNote {let clip:UUID,note:SongNote,started:TimeInterval}
    private var heldSongNotes:[Int:HeldSongNote]=[:]
    private var recordedNotes:[UUID:[SongNote]]=[:]
    private var previewSerial = -1
    private var playingClipIDs:[UUID]=[]
    private var oneShotWork:Task<Void,Never>?
    @Published private(set) var preparingOneShot=false
    private func cancelOneShotWork(){oneShotWork?.cancel();oneShotWork=nil;preparingOneShot=false}
    private let stretchWorker=StretchWorker()
    private var timelineStretchWork:Task<Void,Never>?
    private var previewStretchWork:Task<Void,Never>?
    private var sampleHitGeneration=UUID()
    @Published private(set) var preparingStretch=false
    @Published private(set) var preparingPreview=false
    private func cancelTimelinePreparation(){
        timelineStretchWork?.cancel();timelineStretchWork=nil;preparingStretch=false
    }
    var canEditClipChops:Bool {canEditSteps}
    var canEditOneShot:Bool {!playing || (trackPlayback && trackRecording==nil && !preparingStretch && !cr_timeline_pending(sound.core))}
    func oneShotRegion(_ id:UUID)->SongSampleRegion? {
        guard let tr=song.track(id),tr.kind == .oneShot else{return nil}
        let p=session.pads[tr.strip]
        guard let asset=p.sample,let source=session.samples.first(where:{$0.id==asset}),
              let r=p.region(in:source) else{return nil}
        return SongSampleRegion(asset:asset,start:r.start,end:r.end,pitch:p.semitones,
                                reverse:p.reverse,stretch:p.playbackMode == .stretch,
                                stretchPercent:p.stretchPercent)
    }
    func editOneShot(_ id:UUID,region:SongSampleRegion) {
        guard canEditOneShot,let tr=song.track(id),tr.kind == .oneShot,
              session.pads[tr.strip].sample==region.asset,region.valid(in:session) else{return}
        // The edit changes only the source sound, never sequence timing.
        var r=region;r.fit=nil
        do {
            var draft=song
            try draft.setOneShotRegion(track:id,region:r)
            guard draft.valid(in:session) else{throw StudioError("Invalid One Shot settings.")}
            var p=session.pads[tr.strip]
            p.chopRegion=ChopRegion(start:r.start,end:r.end);p.semitones=r.pitch
            p.reverse=r.reverse;p.sampleMode=r.stretch ? .stretch:.repitch
            p.stretchPercent=r.stretchPercent
            session.pads[tr.strip]=p;session.trackSong=draft
            syncPad(tr.strip);changed()
            if trackPlayback && playing {refreshLiveTimeline()}
        }catch{message=error.localizedDescription}
    }
    // Rebuild from the musical model without stopping the audio device. The
    // render callback only swaps prepared plans and reconciles active notes.
    private func refreshLiveTimeline(){
        guard trackPlayback,playing else{return}
        cancelOneShotWork()
        preparingOneShot=true
        oneShotWork=Task { [weak self] in
            do{try await Task.sleep(for:.milliseconds(36))}catch{return}
            guard let self,!Task.isCancelled else{return}
            defer{if !Task.isCancelled{self.preparingOneShot=false;self.oneShotWork=nil}}
            do{
                // Never replace a deliberate quantised scene launch with an edit.
                while cr_timeline_pending(self.sound.core) && self.playing {
                    try await Task.sleep(for:.milliseconds(25))
                }
                guard !Task.isCancelled,self.trackPlayback,self.playing else{return}
                let ids=self.playingClipIDs
                var model=self.song
                if let id=self.stepPreviewID,let part=self.stepDraft(id){
                    model=try self.sequenceSong(part)
                }
                let tempo=self.session.tempo
                let plan=try model.schedule(project:self.session,launch:ids.isEmpty ? nil:ids,
                    cycle:ids.isEmpty ? self.cycleRange:nil,tokens:self.playbackTokens)
                let engine=self.sound
                let rendered=await self.stretchWorker.timeline(engine,plan)
                guard !Task.isCancelled,self.trackPlayback,self.playing,self.playingClipIDs==ids else{return}
                guard let rendered,let prepared=rendered.take() else{
                    throw StudioError("Could not prepare the live edit. The previous audio is still playing.")
                }
                guard cr_queue_tempo_edit(engine.core,prepared,tempo) else{
                    throw StudioError("The timeline changed during the edit. The previous audio is still playing.")
                }
            }catch is CancellationError{}catch{if !Task.isCancelled{self.message=error.localizedDescription}}
        }
    }
    func isInPlayback(_ id:UUID)->Bool{
        guard trackPlayback,let c=song.clip(id) else{return false}
        if jamPlayback{return playingClipIDs.contains(id)}
        guard let start=c.position else{return false}
        return cycleRange?.overlaps(start..<(start+c.length)) ?? true
    }
    @discardableResult private func changeLivePart(_ id:UUID,_ change:(inout TrackSong)throws->Void)->Bool{
        guard canEditSteps,let index=song.clips.firstIndex(where:{$0.id==id}) else{return false}
        do {
            // Piano Roll joins an existing Sequencer draft. Route every change
            // through the same validation and live refresh as the step grid.
            let pending=stepDraft(id)
            var candidate=song
            if let pending{candidate.clips[index]=pending}
            try change(&candidate)
            // Crossing the saved value mid-drag must not silently turn the
            // remainder of a Piano Roll edit into a direct write.
            if pending != nil{return stageSteps(candidate.clips[index],keepDraft:true)}
            guard candidate.valid(in:session) else{throw StudioError("This edit would create invalid part data.")}
            session.trackSong=candidate;changed()
            if isInPlayback(id){refreshLiveTimeline()}
            return true
        }catch{message=error.localizedDescription;return false}
    }
    @discardableResult func changeNotesLive(_ id:UUID,_ edit:(inout [SongNote])->Void)->Bool {
        changeLivePart(id){candidate in
            if let i=candidate.clips.firstIndex(where:{$0.id==id}){edit(&candidate.clips[i].notes)}
        }
    }
    func setRackSwing(_ id:UUID,key:Int?=nil,value:Double?){
        guard canEditSteps,let i=song.tracks.firstIndex(where:{$0.id==id && $0.kind == .drumRack}) else{return}
        var track=song.tracks[i]
        let amount=value.map{min(75,max(50,$0))}
        if let key {
            guard (0..<16).contains(key) else{return}
            var perPad=track.padSwing ?? [:];perPad[key]=amount;track.padSwing=perPad
        }else{track.rackSwing=amount}
        session.trackSong?.tracks[i]=track;changed()
        refreshLiveTimeline()
    }
    var song:TrackSong {session.trackSong ?? TrackSong()}
    func changeSong(_ change:(inout TrackSong)throws->Void) {
        guard session.trackSong != nil,!trackPlayback else{return}
        if preparingStretch{cancelTimelinePreparation()}
        do {
            var draft=song;try change(&draft)
            guard draft.valid(in:session) else{throw StudioError("This edit would create invalid part data.")}
            session.trackSong=draft;changed()
            if let range=cycleRange,range.upperBound>draft.endTick{cycleRange=nil}
        } catch{message=error.localizedDescription}
    }
    // In-memory drafts are intentionally outside Session, autosave and export.
    private struct StepDraft {let base:SongClip;var edit:SongClip}
    @Published private var stepDrafts:[UUID:StepDraft]=[:]
    @Published private(set) var stepPreviewID:UUID?
    func stepDraft(_ id:UUID)->SongClip? {stepDrafts[id]?.edit}
    func editorPart(_ id:UUID)->SongClip? {
        guard let saved=song.clip(id) else{return nil}
        return stepDraft(id) ?? saved
    }
    // A preview can also play the saved part without any pending changes.
    var previewingDraft:Bool {
        guard playing,let id=stepPreviewID else{return false}
        return stepDraft(id) != nil
    }
    private func sequenceSong(_ part:SongClip)throws->TrackSong {
        var candidate=song
        guard let i=candidate.clips.firstIndex(where:{$0.id==part.id}),
              candidate.clips[i].track==part.track,let track=candidate.track(part.track),
              track.kind != .audio else{throw StudioError("Choose a playable part.")}
        let original=candidate.clips[i]
        if let base=stepDrafts[part.id]?.base,
           original.notes != base.notes || original.length != base.length || original.stepSettings != base.stepSettings || original.chopOverrides != base.chopOverrides {
            throw StudioError("The saved part changed while you were editing. Discard the draft to load the newer part.")
        }
        candidate.clips[i].notes=part.notes
        candidate.clips[i].length=part.length
        candidate.clips[i].stepSettings=part.stepSettings
        guard candidate.valid(in:session) else{throw StudioError("Check the part length, event limit and overlap with the next part.")}
        return candidate
    }
    @discardableResult func stageSteps(_ part:SongClip,keepDraft:Bool=false)->Bool {
        guard canEditSteps,let saved=song.clip(part.id) else{return false}
        do{
            _=try sequenceSong(part)
            let base=stepDrafts[part.id]?.base ?? saved
            if playing && part.length != (stepDraft(part.id) ?? saved).length {
                guard jamPlayback else{throw StudioError("Stop Song before changing the arrangement length.")}
                _=try sequenceSong(part).schedule(project:session,launch:playingClipIDs)
            }
            if !keepDraft && part.notes==base.notes && part.length==base.length && part.stepSettings==base.stepSettings{
                stepDrafts[part.id]=nil
            }else{stepDrafts[part.id]=StepDraft(base:base,edit:part)}
            if isInPlayback(part.id){
                stepPreviewID=stepDraft(part.id)==nil ? nil:part.id
                refreshLiveTimeline()
            }
            return true
        }catch{message=error.localizedDescription;return false}
    }
    func stepPreviewPlan(_ id:UUID)throws->TrackSchedule {
        guard let part=editorPart(id) else{throw StudioError("Choose a part to preview.")}
        return try sequenceSong(part).schedule(project:session,launch:[id])
    }
    func previewSteps(_ id:UUID){
        guard canEditSteps,let part=editorPart(id) else{return}
        do{
            let candidate=try sequenceSong(part)
            if playing {
                if isInPlayback(id){
                    stepPreviewID=stepDraft(id)==nil ? nil:id
                    refreshLiveTimeline()
                }else if jamPlayback{
                    let ids=playingClipIDs.filter{song.clip($0)?.track != part.track}+[id]
                    _=try candidate.schedule(project:session,launch:ids)
                    stepPreviewID=id
                    launchJam(ids,previewSong:candidate)
                }else{message="This part is outside the playing Song range. Select its range in Arrange or launch it in Jam."}
                return
            }
            let plan=try candidate.schedule(project:session,launch:[id],tokens:playbackTokens)
            guard !plan.events.isEmpty else{throw StudioError("Add a note or load a sample to preview this part.")}
            stepPreviewID=id
            playTrackSong(launch:[id],previewPlan:plan)
            if !playing && !preparingStretch{stepPreviewID=nil}
        }catch{message=error.localizedDescription}
    }
    func endStepPreview(_ id:UUID){
        guard stepPreviewID==id else{return}
        stepPreviewID=nil
        if !playing && preparingStretch{cancelTimelinePreparation()}
        else if playing{refreshLiveTimeline()}
    }
    func discardSteps(_ id:UUID){
        stepDrafts[id]=nil;endStepPreview(id)
    }
    @discardableResult func commitSteps(_ id:UUID)->Bool {
        guard let part=stepDraft(id),canEditSteps else{return false}
        do {
            let candidate=try sequenceSong(part)
            if !part.notes.isEmpty{_=try candidate.schedule(project:session,launch:[id])}
            guard replaceStepPart(part) else{return false}
            stepDrafts[id]=nil
            if stepPreviewID==id{stepPreviewID=nil}
            return true
        }catch{message=error.localizedDescription;return false}
    }
    var canEditSteps:Bool {
        ready && !busy && !preparingStretch && trackRecording==nil && (!playing || trackPlayback)
    }
    func stepPlayhead(_ id:UUID)->Double? {
        // A part can be repositioned in Song while its draft is still open.
        // The arrangement owns the start tick, the audible version owns length.
        guard trackPlayback,let c=song.clip(id) else{return nil}
        let length=(stepPreviewID==id ? stepDraft(id)?.length:nil) ?? c.length
        let tick=trackPlayhead
        if jamPlayback {
            guard playingClipIDs.contains(id) else{return nil}
            return tick.truncatingRemainder(dividingBy:Double(length))
        }
        guard let start=c.position,tick>=Double(start),tick<Double(start+length) else{return nil}
        return tick-Double(start)
    }
    // Commit only the current part's sequence and editor settings. The normal
    // song validator protects source regions, arrangement bounds and event IDs.
    // Keep the current transport position and the other playing parts.
    @discardableResult func replaceStepPart(_ part:SongClip)->Bool {
        guard canEditSteps,let old=song.clip(part.id),old.track==part.track,
              let tr=song.track(part.track),tr.kind != .audio,
              !playing || jamPlayback || old.length==part.length else{message="Stop Song to change part length.";return false}
        do{
            var draft=song
            guard let i=draft.clips.firstIndex(where:{$0.id==part.id}) else{return false}
            draft.clips[i].notes=part.notes
            draft.clips[i].length=part.length
            draft.clips[i].stepSettings=part.stepSettings
            guard draft.valid(in:session) else{throw StudioError("The sequence is too large, overlaps another part or contains invalid notes.")}
            if playing {
                _=try draft.schedule(project:session,launch:jamPlayback ? playingClipIDs:nil,cycle:jamPlayback ? nil:cycleRange)
            }
            session.trackSong=draft;changed()
            if isInPlayback(part.id){refreshLiveTimeline()}
            return true
        }catch{message=error.localizedDescription;return false}
    }
    // A narrowly scoped live edit, not permission to mutate the running arrangement.
    func editClipChop(_ id:UUID,key:Int,region:SongSampleRegion,addAtStart:Bool=false) {
        guard canEditClipChops,region.valid(in:session) else{return}
        // Source overrides are outside the note/length/settings draft.
        guard stepDraft(id)==nil else{message="Commit or discard the draft before editing chop regions.";return}
        changeLivePart(id){try $0.setChop(clip:id,key:key,region:region,addAtStart:addAtStart)}
    }
    @discardableResult func addSongTrack(_ kind:SongTrackKind,name:String?=nil)->UUID? {
        guard session.trackSong != nil,!trackPlayback,!preparingStretch else{return nil}
        var draft=song
        let occupied=Set(draft.tracks.flatMap(\.renderStrips))
        let free=(0..<64).filter{!occupied.contains($0)}
        guard let slot=free.first else{message="The 64-channel render budget has been reached.";return nil}
        var tr=SongTrack(name:name ?? kind.rawValue+" "+String(draft.tracks.count+1),kind:kind,strip:slot)
        if kind == .drumRack {
            guard free.count>=16,(session.groups?.count ?? 0)<64 else{message="A drum rack needs 16 free render channels and one bus.";return nil}
            let strips=Array(free.prefix(16))
            let group=MixerGroup(name:tr.name,members:Set(strips))
            tr.rackStrips=strips;tr.rackBus=group.id
            for n in strips {
                session.pads[n]=Pad(level:0.65)
                syncPad(n);cr_pad_fx(sound.core,Int32(n),Rack().native)
            }
            draft.tracks.append(tr);session.trackSong=draft
            setGroup(group)
            pad=slot;changed();return tr.id
        }
        session.pads[slot]=kind == .instrument ? Pad(synth:SynthSettings.productionInit,synthNote:60,level:0.35,gate:true):Pad(level:0.65)
        draft.tracks.append(tr);session.trackSong=draft
        refreshMixerAudibility();cr_pad_fx(sound.core,Int32(slot),Rack().native)
        pad=slot;changed();return tr.id
    }
    func selectSongTrack(_ id:UUID) {
        guard let tr=song.track(id) else{return}
        if pad != tr.strip {releaseMIDI();sampleHitGeneration=UUID();pad=tr.strip}
        if let id=session.pads[tr.strip].sample,id != selectedSample {selectSample(id)}
    }
    func renameSongTrack(_ id:UUID,_ name:String){
        let clean=String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(64))
        guard !clean.isEmpty else{return}
        changeSong{draft in if let i=draft.tracks.firstIndex(where:{$0.id==id}){draft.tracks[i].name=clean}}
        if let bus=song.track(id)?.rackBus,var group=session.groups?.first(where:{$0.id==bus}) {group.name=clean;setGroup(group)}
    }
    func deleteSongTrack(_ id:UUID) {
        guard !playing,let tr=song.track(id) else{return}
        releaseMIDI();releaseSurfaceHolds()
        session.midiMappings?.removeAll{b in
            switch b.target {
            case .track(let target,_),.rackPad(let target,_,_):return target==id
            default:return false
            }
        }
        if var layouts=session.surfaceLayouts {
            for i in layouts.indices {for j in layouts[i].controls.indices {
                if layouts[i].controls[j].primary.target == .track(id) {layouts[i].controls[j].primary.target=nil}
                if layouts[i].controls[j].secondary.target == .track(id) {layouts[i].controls[j].secondary.target=nil}
            }}
            session.surfaceLayouts=layouts
        }
        do {try sound.updateRouting{
            for n in tr.renderStrips {
                cr_release(sound.core,Int32(n))
                sound.chain.padInstruments[n]=nil;sound.chain.padInserts[n]=nil
                session.pads[n]=Pad()
                syncPad(n);cr_pad_fx(sound.core,Int32(n),Rack().native)
            }
            var draft=song;draft.clips.removeAll{$0.track==id};draft.tracks.removeAll{$0.id==id}
            session.trackSong=draft
            if let bus=tr.rackBus,let g=session.groups?.first(where:{$0.id==bus}) {setGroup(g,remove:true)}
            for group in session.groups ?? [] where !group.members.isDisjoint(with:tr.renderStrips) {
                var g=group;g.members.subtract(tr.renderStrips);setGroup(g)
            }
            refreshMixerAudibility()
        }} catch{message=error.localizedDescription}
        changed()
    }
    @discardableResult func createSongClip(track id:UUID,length:Int=16,position:Int?=nil,library:Bool=false,jamSlot:Int?=nil)->UUID? {
        guard !trackPlayback,!preparingStretch,let tr=song.track(id),song.clips.count<TrackSong.maxClips else{return nil}
        var ticks=length,notes:[SongNote]=[]
        if tr.kind == .audio {
            guard var note=makeSongNote(track:tr,key:0,tick:0,length:1,velocity:1) else{message="Import audio for this track first.";return nil}
            let region=note.region!
            ticks=max(1,Int((Double(region.end-region.start)*session.tempo*4/(60*Double(sampleRate))*pow(2,-Double(region.pitch)/12)).rounded()))
            ticks=min(TrackSong.maxTicks,ticks);note.length=ticks
            note.region?.stretch=true;notes=[note]
        }
        guard ticks>0,ticks<=TrackSong.maxTicks else{return nil}
        var draft=song
        if let jamSlot {
            guard library,(0..<TrackSong.maxClips).contains(jamSlot),draft.jamSlots(for:id)[jamSlot]==nil else {
                message="Choose an empty Jam slot.";return nil
            }
            draft.pinJamSlots(for:id)
        }
        var clip=SongClip(track:id,name:tr.name,position:nil,length:ticks,notes:notes)
        clip.jamSlot=jamSlot
        draft.clips.append(clip)
        if !library {
            guard let at=position ?? draft.availablePosition(track:id,length:ticks,ignoring:clip.id) else{message="No free space on this track.";return nil}
            do{try draft.move(clip.id,to:at)}catch{message=error.localizedDescription;return nil}
        }
        guard draft.valid(in:session) else{message="The part exceeds the project limits.";return nil}
        session.trackSong=draft;changed();return clip.id
    }
    // Pin the other Jam cells before removing a clip. A deleted clip must leave
    // an empty cell rather than moving unrelated loops to different scenes.
    @discardableResult func deleteSongClip(_ id:UUID)->Bool {
        guard !playing,!trackPlayback,let target=song.clip(id) else{return false}
        changeSong{draft in
            draft.pinJamSlots(for:target.track)
            draft.clips.removeAll{$0.id==id}
        }
        return song.clip(id)==nil
    }
    func duplicateSongClip(_ id:UUID)->UUID? {
        guard !playing else{return nil}
        do {
            var draft=song;let new=try draft.duplicate(id)
            guard draft.valid(in:session) else{throw StudioError("Part limit reached.")}
            session.trackSong=draft;changed();return new
        }catch{message=error.localizedDescription;return nil}
    }
    func splitSongClip(_ id:UUID,at tick:Int)->UUID? {
        guard !playing else{return nil}
        do{
            var draft=song;let new=try draft.split(id,at:tick)
            guard draft.valid(in:session) else{throw StudioError("Could not split this part.")}
            session.trackSong=draft;changed();return new
        }catch{message=error.localizedDescription;return nil}
    }
    func placeSongClip(_ id:UUID){
        guard let c=song.clip(id),let at=song.availablePosition(track:c.track,length:c.length,ignoring:id) else{message="No free space on the track.";return}
        changeSong{try $0.move(id,to:at)}
    }
    func resizeSongClip(_ id:UUID,length:Int){
        guard !playing,(1...TrackSong.maxTicks).contains(length) else{return}
        changeSong{draft in
            guard let i=draft.clips.firstIndex(where:{$0.id==id}) else{return}
            var c=draft.clips[i]
            c.length=length
            c.notes=c.notes.compactMap{n in
                guard n.tick<length else{return nil}
                var v=n;v.length=min(n.length,length-n.tick)
                if draft.track(c.track)?.kind == .audio {v.length=length-v.tick}
                TrackSong.applyTiming(&v,clipLength:length)
                return v
            }
            if let start=c.position,!draft.canPlace(c,at:start){throw StudioError("The part would overlap another part.")}
            draft.clips[i]=c
        }
    }
    func assignSongSample(_ asset:UUID,to trackID:UUID,padKey:Int=0,slice:Int?=nil){
        guard !playing,let tr=song.track(trackID),tr.kind != .instrument,
              let slot=tr.renderStrip(padKey),let sample=session.samples.first(where:{$0.id==asset}),
              slice.map({(0..<sample.count).contains($0)}) ?? true else{return}
        var p=session.pads[slot];p.sample=asset;p.slice=slice ?? 0
        p.chopRegion=slice.map{sample.region($0)} ?? ChopRegion(start:0,end:sample.frames)
        p.sampleMode = .repitch;p.semitones=0;p.reverse=false;p.stretchPercent=nil
        if tr.kind == .drumRack {p.customName=slice.map{sample.title($0)} ?? sample.name}
        session.pads[slot]=p;selectSongTrack(trackID);selectSample(asset);syncPad(slot)
        changed();flush()
    }
    func factoryAsset(_ pack:FactorySoundPack)->Sample? {
        session.samples.first{$0.factoryPack==pack && $0.cuts==pack.cuts}
    }
    private func ensureFactoryAsset(_ pack:FactorySoundPack) async throws->Sample {
        if let existing=factoryAsset(pack){return existing}
        guard session.samples.count<32,let frames=pack.cuts.last,frames<=available else{
            throw StudioError("This project does not have room for another sound pack.")
        }
        let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".wav")
        defer{try? FileManager.default.removeItem(at:url)}
        try await Task.detached(priority:.userInitiated){try SampleIO.writeFactoryPack(pack,to:url)}.value
        let asset=try await addFile(url,name:pack.title)
        guard let i=session.samples.firstIndex(where:{$0.id==asset.id}),asset.frames==frames else{
            throw StudioError("Factory sound generation returned an unexpected duration.")
        }
        session.samples[i].cuts=pack.cuts;session.samples[i].factoryPack=pack
        changed();flush()
        return session.samples[i]
    }
    func prepareFactoryPack(_ pack:FactorySoundPack) async {
        guard ready,!busy,!playing,!preparingStretch else{return}
        busy=true;defer{busy=false}
        do{_=try await ensureFactoryAsset(pack)}catch{message=error.localizedDescription}
    }
    func loadFactoryRack(_ pack:FactorySoundPack,track id:UUID) async {
        guard ready,!busy,!playing,!preparingStretch,let tr=song.track(id),tr.kind == .drumRack,
              tr.renderStrips.count==16 else{return}
        busy=true;defer{busy=false}
        do {
            let asset=try await ensureFactoryAsset(pack)
            guard let current=song.track(id),current.renderStrips==tr.renderStrips,!playing else{return}
            // Keep routing, levels, mixer effects, and existing sequenced hits.
            for (key,slot) in tr.renderStrips.enumerated(){
                var p=session.pads[slot]
                p.sample=asset.id;p.slice=key;p.chopRegion=asset.region(key)
                p.customName=asset.title(key);p.semitones=0;p.reverse=false
                p.sampleMode = .repitch;p.stretchPercent=nil;p.fitBeats=nil;p.chopLoop=nil
                p.choke=pack.isDrumKit && (key==4 || key==5) ? 1:0
                session.pads[slot]=p;syncPad(slot)
            }
            selectSongTrack(id);changed();flush()
        }catch{message=error.localizedDescription}
    }
    func importSongSample(_ url:URL,to trackID:UUID,padKey:Int=0) async {
        guard !playing,!preparingStretch,!busy,ready,let tr=song.track(trackID),tr.kind != .instrument else{return}
        busy=true;defer{busy=false}
        do{
            let sample=try await addFile(url,name:url.deletingPathExtension().lastPathComponent)
            assignSongSample(sample.id,to:trackID,padKey:padKey)
            if tr.kind == .audio {_=createSongClip(track:trackID)}
            changed();flush()
        }catch{message=error.localizedDescription}
    }
    func setSongSynth(_ id:UUID,_ settings:SynthSettings){
        guard let tr=song.track(id),tr.kind == .instrument,tr.plugin==nil,settings.valid else{return}
        guard SoundEngine.registerWavetable(settings.wavetable,on:sound.core) else{message="Wavetable memory is full. Reopen the project before loading another table.";return}
        session.pads[tr.strip].synth=settings;syncPad(tr.strip);changed()
    }
    func chooseSongInstrument(_ id:UUID,_ choice:PluginChoice?) async {
        guard ready,!playing,!busy,let tr=song.track(id),tr.kind == .instrument,
              let i=song.tracks.firstIndex(where:{$0.id==id}) else{return}
        busy=true;defer{busy=false}
        do{
            let state=choice.map{PluginState(id:$0.id,name:$0.name)}
            var unit:HostedUnit?
            if let state{unit=try await HostedUnit.open(state,in:.instrument)}
            releaseMIDI()
            try sound.updateRouting{
                sound.chain.padInstruments[tr.strip]=unit
                var draft=song,p=session.pads[tr.strip]
                draft.tracks[i].plugin=state;session.trackSong=draft
                p.instrumentNote=state == nil ? nil:60;p.isolatedInstrument=state != nil
                p.synth=state == nil ? SynthSettings.productionInit:nil;p.synthNote=state == nil ? 60:nil
                session.pads[tr.strip]=p;syncPad(tr.strip)
            }
            changed();flush()
        }catch{message=error.localizedDescription}
    }
    func makeSongNote(track:SongTrack,key:Int,tick:Int,length:Int,velocity:Double,clip:SongClip?=nil)->SongNote?{
        guard (0...127).contains(key),length>0,tick>=0 else{return nil}
        guard let slot=track.renderStrip(key) else{return nil}
        let p=session.pads[slot]
        var note=SongNote(tick:tick,length:length,key:key,velocity:min(1,max(0.01,velocity)))
        if track.kind == .drumRack {return note}
        if track.kind == .chops,let clip,clip.track==track.id,let region=clip.region(for:key) {
            note.region=region;TrackSong.applyTiming(&note,clipLength:clip.length);return note
        }
        if track.kind != .instrument {
            guard let asset=p.sample,let source=session.samples.first(where:{$0.id==asset}) else{return nil}
            var region=ChopRegion(start:0,end:source.frames),pitch=p.semitones,reverse=p.reverse,stretch=p.playbackMode == .stretch
            if track.kind == .chops {
                guard let r=source.songRegion(key) else{return nil}
                note.region=r
                if let clip{TrackSong.applyTiming(&note,clipLength:clip.length)}
                return note
            }else if let r=p.region(in:source){region=r}
            note.region=SongSampleRegion(asset:asset,start:region.start,end:region.end,pitch:pitch,reverse:reverse,stretch:stretch,stretchPercent:track.kind == .oneShot ? p.stretchPercent:nil)
        }
        return note
    }
    @discardableResult func toggleSongNote(clip id:UUID,key:Int,tick:Int,length:Int=1,velocity:Double=0.8,probability:Int=100,gateSample:Bool=false)->UUID?{
        guard canEditSteps,let c=editorPart(id),let tr=song.track(c.track),tr.kind != .audio,(0..<c.length).contains(tick) else{return nil}
        var inserted:UUID?
        let applied=changeLivePart(id){draft in
            guard let i=draft.clips.firstIndex(where:{$0.id==id}) else{return}
            if let n=draft.clips[i].notes.firstIndex(where:{$0.tick==tick && $0.key==key}){
                draft.clips[i].notes.remove(at:n);return
            }
            guard var n=makeSongNote(track:tr,key:key,tick:tick,length:max(1,min(length,c.length-tick)),velocity:velocity,clip:c) else{throw StudioError("Choose a sample or chop first.")}
            n.probability=min(100,max(0,probability))
            if tr.kind == .oneShot || tr.kind == .chops || tr.kind == .drumRack {n.gateSample=gateSample}
            TrackSong.applyTiming(&n,clipLength:c.length)
            draft.clips[i].notes.append(n);inserted=n.id
        }
        return applied ? inserted:nil
    }
    func editSongNote(clip:UUID,note:UUID,length:Int?=nil,velocity:Double?=nil,probability:Int?=nil,gateSample:Bool?=nil){
        changeLivePart(clip){try $0.editNote(clip:clip,note:note,length:length,velocity:velocity,probability:probability,gateSample:gateSample)}
    }
    func deleteSongNote(clip:UUID,note:UUID){
        changeLivePart(clip){draft in
            guard let i=draft.clips.firstIndex(where:{$0.id==clip}) else{return}
            draft.clips[i].notes.removeAll{$0.id==note}
        }
    }
    func rackPadIssue(track id:UUID,key:Int)->String? {
        guard let tr=song.track(id),tr.kind == .drumRack,let slot=tr.renderStrip(key) else{return "Invalid rack pad"}
        let p=session.pads[slot]
        guard p.sample != nil else{return "Empty pad · Import a sample"}
        guard let group=session.group(slot),group.id==tr.rackBus else{return "Rack bus missing"}
        if p.mute{return "Pad muted"}
        if group.mute{return "Rack muted"}
        if !session.audible(slot){return "Muted by solo on another channel"}
        if p.level<=0{return "Pad fader at zero"}
        if group.volume<=0{return "Rack fader at zero"}
        if (session.outputLevel ?? 1)<=0{return "Master fader at zero"}
        return nil
    }
    func previewRack(track id:UUID,clip clipID:UUID) {
        guard !playing,let tr=song.track(id),tr.kind == .drumRack,let c=editorPart(clipID),c.track==id else{return}
        guard !c.notes.isEmpty else{message="Add hits to the rack sequence first.";return}
        guard c.notes.contains(where:{$0.chancePercent>0 && rackPadIssue(track:id,key:$0.key)==nil}) else{
            message="No audible hits. Check loaded samples, probability, mute/solo and faders.";return
        }
        if stepDraft(clipID) != nil{previewSteps(clipID)}
        else{playTrackSong(launch:[clipID])}
    }
    // Arm while the immutable render timeline keeps playing. The editor saves
    // the take on disarm; Jam queues the revised loop at its normal boundary.
    func recordablePart(track id:UUID,preferred:UUID?=nil,jam:[UUID]?=nil)->UUID? {
        guard let tr=song.track(id),tr.kind != .audio else{return nil}
        let launched=trackPlayback ? (playingClipIDs.isEmpty ? nil:playingClipIDs):jam
        if let launched {
            return launched.compactMap{song.clip($0)}.first{$0.track==id}?.id
        }
        if let preferred,let part=song.clip(preferred),part.track==id,part.position != nil{return preferred}
        return song.clips(for:id).filter{$0.position != nil}.min{($0.position ?? 0)<($1.position ?? 0)}?.id
    }
    func armLiveRecording(_ id:UUID) {
        guard stepDraft(id)==nil else{message="Commit or discard the draft before recording.";return}
        guard trackPlayback,playing,trackRecording==nil,!preparingStretch,
              !preparingOneShot,!cr_sound_edit_pending(sound.core),!cr_timeline_pending(sound.core),let part=song.clip(id),
              recordablePart(track:part.track,preferred:id)==id else{
            message="Select a playable part and wait for any queued Jam change first.";return
        }
        selectSongTrack(part.track)
        heldSongNotes.removeAll();recordedNotes.removeAll();trackRecording=id
    }
    // Optional retrospective capture lives outside Session and never changes a
    // take or an export until the player explicitly adds it to its source part.
    @Published var recordGrid:StepRate = .sixteenth
    @Published var preserveRecordTiming=false
    @Published private(set) var recentMIDICount=0
    private struct RecentMIDIHit {
        let clip:UUID,token:Int,tick:Double,tempo:Double,started:TimeInterval
        var note:SongNote
        var held:Bool
        mutating func finish(at time:TimeInterval) {
            guard held else{return}
            held=false
            note.length=max(1,Int((max(0,time-started)*tempo*4/60).rounded()))
        }
    }
    private var recentMIDI:[RecentMIDIHit]=[]
    func recentMIDICount(for id:UUID)->Int {
        recentMIDI.reduce(0){$0+($1.clip==id ? 1:0)}
    }
    func clearRecentMIDI(){recentMIDI.removeAll();recentMIDICount=0}
    static func recordPosition(_ local:Double,length:Int,tempo:Double,grid:StepRate,preserve:Bool)->(tick:Int,shift:Double) {
        guard local.isFinite,tempo.isFinite,tempo>0,length>0 else{return (0,0)}
        let step=grid.rawValue
        let tick=min((length-1)/step,Int((max(0,min(local,Double(length)))/Double(step)).rounded()))*step
        let shift=preserve ? min(60,max(-60,(local-Double(tick))*15000/tempo)):0
        return (tick,shift)
    }
    private func captureLocation(track id:UUID,performance:Bool)->(clip:SongClip,local:Double,armed:Bool)? {
        guard trackPlayback,playing,cr_timeline_frame(sound.core)>=0 else{return nil}
        if let arm=trackRecording {
            guard song.clip(arm)?.track==id else{return nil}
        }else {
            guard performance,stepInput==nil,stepPreviewID==nil,!preparingStretch,
                  !cr_timeline_pending(sound.core),song.track(id)?.kind != .audio else{return nil}
        }
        let tick=trackPlayhead,launch=playingClipIDs.isEmpty ? nil:playingClipIDs
        guard let location=song.recordingLocation(track:id,tick:tick,launch:launch) else{return nil}
        let clip=location.clip
        let local=launch==nil ? tick-Double(clip.position ?? 0):tick.truncatingRemainder(dividingBy:Double(clip.length))
        return (clip,local,trackRecording != nil)
    }
    private func finishRecentMIDI(_ token:Int?=nil) {
        let now=ProcessInfo.processInfo.systemUptime
        if let token {
            if let index=recentMIDI.lastIndex(where:{$0.held && $0.token==token}){recentMIDI[index].finish(at:now)}
        }else{
            for i in recentMIDI.indices where recentMIDI[i].held{recentMIDI[i].finish(at:now)}
        }
    }
    @discardableResult func captureRecentMIDI(_ id:UUID)->Bool {
        guard ready,!busy,trackRecording==nil,!preparingStretch,let part=song.clip(id) else{
            message="Choose an existing part and finish recording first.";return false
        }
        guard stepDraft(id)==nil else{message="Commit or discard the draft before capturing MIDI.";return false}
        let now=ProcessInfo.processInfo.systemUptime
        var occupied=Set(part.notes.map{$0.tick*128+$0.key}),added=[SongNote]()
        // Keep the latest performance at a repeated position. Existing notes win.
        for var hit in recentMIDI.reversed() where hit.clip==id && hit.tick<Double(part.length) {
            hit.finish(at:now)
            let position=Self.recordPosition(hit.tick,length:part.length,tempo:hit.tempo,grid:recordGrid,preserve:preserveRecordTiming)
            guard occupied.insert(position.tick*128+hit.note.key).inserted else{continue}
            var n=hit.note
            n.tick=position.tick;n.length=min(part.length-n.tick,n.length)
            n.microShiftMS=preserveRecordTiming ? position.shift:nil
            TrackSong.applyTiming(&n,clipLength:part.length)
            added.append(n)
        }
        guard !added.isEmpty else{message="No new notes to capture in this part on that grid.";return false}
        guard part.notes.count+added.count<=8192 else{message="The captured notes exceed this part’s note limit.";return false}
        guard changeNotesLive(id,{notes in notes.append(contentsOf:added.reversed())}) else{return false}
        recentMIDI.removeAll{$0.clip==id};recentMIDICount=recentMIDI.count
        return true
    }
    private func finishHeldSongNote(_ token:Int) {
        guard let held=heldSongNotes.removeValue(forKey:token),let clip=song.clip(held.clip) else{return}
        var n=held.note
        let elapsed=max(0,ProcessInfo.processInfo.systemUptime-held.started)
        n.length=min(clip.length-n.tick,max(1,Int((elapsed*session.tempo*4/60).rounded())))
        TrackSong.applyTiming(&n,clipLength:clip.length)
        if recordedNotes[clip.id,default:[]].count<8192{recordedNotes[clip.id,default:[]].append(n)}
    }
    func finishLiveRecording(relaunch:Bool=true) {
        guard trackRecording != nil else{return}
        for token in Array(heldSongNotes.keys){finishHeldSongNote(token)}
        let captured=recordedNotes
        heldSongNotes.removeAll();recordedNotes.removeAll();trackRecording=nil
        guard !captured.isEmpty else{return}
        var draft=song
        for i in draft.clips.indices {
            guard let notes=captured[draft.clips[i].id] else{continue}
            // Overdub without deleting existing notes or duplicating the same
            // pitch/grid position on repeated passes.
            for n in notes where !draft.clips[i].notes.contains(where:{$0.tick==n.tick && $0.key==n.key}) {
                if draft.clips[i].notes.count<8192{draft.clips[i].notes.append(n)}
            }
        }
        guard draft.valid(in:session) else{message="The take exceeds the project note limits.";return}
        session.trackSong=draft;changed()
        if relaunch && trackPlayback && playing {refreshLiveTimeline()}
    }
    @discardableResult func auditionSongNote(track id:UUID,key:Int,velocity:Double=0.8,clipID:UUID?=nil,performance:Bool=false)->Int?{
        let location=captureLocation(track:id,performance:performance)
        guard let tr=song.track(id),let slot=tr.renderStrip(key),
              tr.kind != .drumRack || session.pads[slot].sample != nil,
              let note=makeSongNote(track:tr,key:key,tick:0,length:1,velocity:velocity,clip:location?.clip ?? (clipID ?? trackRecording).flatMap{song.clip($0)}),startAudio() else{return nil}
        previewSerial=previewSerial <= -1000000 ? -1:previewSerial-1
        let token=previewSerial
        do {
            let event=try song.nativeEvent(note:note,track:tr,project:session,token:token)
            let frames=event.fitFrames>0 ? event.fitFrames:Int32(max(1,(Double(event.end-event.start)*Double(event.durationRatio>0 ? event.durationRatio:1)).rounded()))
            if event.clip>=0,event.stretch,(frames != event.end-event.start || event.semitones != 0) {
                if let cached=cr_cached_audio(sound.core,event.clip,event.start,event.end,event.semitones,event.reverse,frames) {
                    guard cr_track_hit_prepared(sound.core,event,cached) else{message="Audio command queue full. Try the pad again.";return nil}
                }else{
                    let worker=stretchWorker,engine=sound,generation=sampleHitGeneration
                    Task { [weak self] in
                        let rendered=await worker.region(engine,clip:event.clip,start:event.start,end:event.end,pitch:event.semitones,reverse:event.reverse,frames:frames)
                        guard let self,self.sampleHitGeneration==generation,self.song.track(id)?.strip==tr.strip else{return}
                        guard let rendered,let audio=rendered.take() else{self.message="Could not prepare the HQ chop.";return}
                        if !cr_track_hit_prepared(engine.core,event,audio){self.message="Audio command queue full. Try the pad again."}
                    }
                }
            }else {
                guard cr_track_hit(sound.core,event) else{message="Audio command queue full. Try the pad again.";return nil}
            }
            if let location {
                let clip=location.clip
                if !location.armed {
                    if recentMIDI.count>=512{recentMIDI.removeFirst()}
                    recentMIDI.append(RecentMIDIHit(clip:clip.id,token:token,tick:location.local,tempo:session.tempo,
                        started:ProcessInfo.processInfo.systemUptime,note:note,held:tr.kind == .instrument))
                    recentMIDICount=recentMIDI.count
                    return token
                }
                let pos=Self.recordPosition(location.local,length:clip.length,tempo:session.tempo,grid:recordGrid,preserve:preserveRecordTiming)
                var captured=note;captured.tick=pos.tick;captured.length=1
                captured.microShiftMS=preserveRecordTiming ? pos.shift:nil
                if tr.kind == .instrument {
                    if heldSongNotes.count<8192 {
                        heldSongNotes[token]=HeldSongNote(clip:clip.id,note:captured,started:ProcessInfo.processInfo.systemUptime)
                    }
                }else{
                    TrackSong.applyTiming(&captured,clipLength:clip.length)
                    if recordedNotes[clip.id,default:[]].count<8192{recordedNotes[clip.id,default:[]].append(captured)}
                }
            }
            return token
        }catch{message=error.localizedDescription;return nil}
    }
    func releaseSongNote(track id:UUID,key:Int,token:Int) {
        finishHeldSongNote(token);finishRecentMIDI(token)
        guard let tr=song.track(id),tr.kind == .instrument else{return}
        cr_track_release(sound.core,Int32(tr.strip),Int32(token),Int32(key))
    }
    private func startPreparedSong(_ prepared:OpaquePointer,launch:[UUID]?,record clip:UUID?) {
        // cr_install_timeline consumes the prepared result.
        releaseMIDI();sound.suspend()
        cr_transport(sound.core,false)
        guard cr_install_timeline(sound.core,prepared) else{message="The audio timeline could not be installed.";return}
        do{
            cr_clock(sound.core,session.tempo,0,0)
            guard cr_timeline_play_counted(sound.core,UInt32.random(in:1...UInt32.max),clip != nil && countIn ? 4:0,Float(clickVolume)) else{throw StudioError("The timeline could not start.")}
            trackSeen=false;recordedNotes.removeAll();heldSongNotes.removeAll();trackRecording=clip
            if let clip,let part=song.clip(clip){selectSongTrack(part.track)}
            jamPlayback=launch != nil
            playingClipIDs=launch ?? []
            try sound.start();trackPlayback=true;playing=true
        }catch{
            trackPlayback=false;playing=false;jamPlayback=false;playingClipIDs=[];trackRecording=nil;cr_timeline_stop(sound.core)
            message=error.localizedDescription
        }
    }
    func playTrackSong(launch:[UUID]?=nil,record clip:UUID?=nil,previewPlan:TrackSchedule?=nil){
        guard session.trackSong != nil,!playing,ready,!busy else{return}
        if let clip,stepDraft(clip) != nil {message="Commit or discard the draft before recording.";return}
        if let cycleRange,cycleRange.upperBound>song.endTick{self.cycleRange=nil}
        cancelTimelinePreparation()
        do{
            if previewPlan==nil{stepPreviewID=nil}
            let plan=try previewPlan ?? song.schedule(project:session,launch:launch,cycle:launch==nil ? cycleRange:nil,tokens:playbackTokens)
            for tr in song.tracks where tr.plugin != nil {
                guard sound.chain.padInstruments[tr.strip] != nil else{throw StudioError("Restore the instrument on "+tr.name+".")}
            }
            if plan.needsStretchPreparation {
                let worker=stretchWorker,engine=sound
                preparingStretch=true
                timelineStretchWork=Task { [weak self] in
                    let rendered=await worker.timeline(engine,plan)
                    guard let self,!Task.isCancelled else{return}
                    self.preparingStretch=false;self.timelineStretchWork=nil
                    guard self.ready,!self.busy,!self.playing else{return}
                    guard let rendered,let prepared=rendered.take() else{
                        self.message="HQ stretch could not prepare this timeline. Try a shorter region or fewer stretched parts.";return
                    }
                    self.startPreparedSong(prepared,launch:launch,record:clip)
                }
            }else{
                guard let prepared=plan.events.withUnsafeBufferPointer({cr_prepare_timeline(sound.core,$0.baseAddress,Int32($0.count),plan.frames,plan.loop)}) else{
                    throw StudioError("The audio timeline could not be prepared.")
                }
                startPreparedSong(prepared,launch:launch,record:clip)
            }
        }catch{message=error.localizedDescription}
    }
    func launchJam(_ ids:[UUID],previewSong:TrackSong?=nil) {
        guard ready,!busy,trackRecording==nil else{return}
        cancelOneShotWork()
        cancelTimelinePreparation()
        if ids.isEmpty {if jamPlayback{stopTrackSong()};return}
        if !playing {playTrackSong(launch:ids);return}
        guard jamPlayback else {stopTrackSong();playTrackSong(launch:ids);return}
        do {
            if previewSong==nil{stepPreviewID=nil}
            let plan=try (previewSong ?? song).schedule(project:session,launch:ids,tokens:playbackTokens)
            playingClipIDs=ids
            if plan.needsStretchPreparation {
                preparingStretch=true
                let worker=stretchWorker,engine=sound
                timelineStretchWork=Task { [weak self] in
                    let rendered=await worker.timeline(engine,plan)
                    guard let self,!Task.isCancelled else{return}
                    self.preparingStretch=false;self.timelineStretchWork=nil
                    guard self.playing,self.jamPlayback,self.trackRecording==nil else{return}
                    guard let rendered,let prepared=rendered.take() else{
                        self.message="HQ stretch could not prepare the edited loop. The previous loop is still playing.";return
                    }
                    if !cr_queue_prepared_timeline(engine.core,prepared){self.message="Could not queue the next set."}
                }
            }else{
                guard plan.events.withUnsafeBufferPointer({cr_timeline_queue(sound.core,$0.baseAddress,Int32($0.count),plan.frames)}) else{
                    throw StudioError("Could not queue the next set.")
                }
            }
        } catch {message=error.localizedDescription}
    }
    func refreshTrackPosition(){
        guard trackPlayback else{return}
        let frame=cr_timeline_frame(sound.core)
        if frame>=0{
            trackSeen=true
            // The view reads the clock independently; only playback-end changes Studio.
        }else if trackSeen{stopTrackSong()}
    }
    func stopTrackSong(){
        stepPreviewID=nil
        cancelOneShotWork();cancelTimelinePreparation();stopChopPreview()
        guard trackPlayback else{return}
        finishRecentMIDI();finishLiveRecording(relaunch:false)
        playingClipIDs=[];playbackTokens=PlaybackTokens()
        cr_timeline_stop(sound.core);trackPlayback=false;playing=false;jamPlayback=false;trackSeen=false
    }
    func exportTrackSong() async {
        guard !busy,ready,!recording else{return}
        do{
            let plan=try song.schedule(project:session)
            guard !plan.events.isEmpty else{throw StudioError("Add notes or audio to Song first.")}
            for tr in song.tracks where tr.plugin != nil {
                guard sound.chain.padInstruments[tr.strip] != nil else{throw StudioError("Restore the instrument on "+tr.name+".")}
            }
            for tr in song.tracks {
                for n in tr.renderStrips where session.pads[n].insert != nil {
                    guard sound.chain.padInserts[n] != nil else{throw StudioError("Restore the insert on "+tr.name+".")}
                }
            }
            guard savePluginStates() else{return}
            guard trackRecording==nil,!preparingStretch else{throw StudioError("Finish the take or wait for audio preparation before export.")}
            busy=true;defer{busy=false}
            let isolated=playing ? try await sound.offlineChain():nil
            let resume=sound.running && isolated==nil
            if resume{sound.suspend()}
            defer{if resume{_=startAudio()}}
            let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            let url=dir.appendingPathComponent("Light Studio - Song.wav")
            do{try await sound.bounceTimeline(project:session,plan:plan,to:url,isolated:isolated);exportURL=url}
            catch{try? FileManager.default.removeItem(at:dir);throw error}
        }catch{message=error.localizedDescription}
    }
    func makeSongBus(name:String,members:Set<Int>){
        guard !playing,!members.isEmpty else{return}
        let name=String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(64))
        guard !name.isEmpty else{return}
        setGroup(MixerGroup(name:name,members:members))
    }
    private func convertCircuitToTracks(){
        let old=session,scenes=old.arrangement ?? [0,1,2,3]
        var draft=TrackSong()
        var mapping:[Int:SongTrack]=[:]
        // Each drum receives its own channel. Chops, bass and strings each share a
        // dedicated track strip, not a bank. The source regions are pinned per hit.
        for n in 0..<16 where old.patterns.contains(where:{$0[n].pages.contains{$0 != 0}}){
            let tr=SongTrack(name:padTitle(n),kind:.oneShot,strip:n)
            mapping[n]=tr;draft.tracks.append(tr)
        }
        for (bank,name,kind) in [(1,"Disco chops",SongTrackKind.chops),(2,"Mono bass",.instrument),(3,"Additive strings",.instrument)] {
            let tr=SongTrack(name:name,kind:kind,strip:bank*16)
            draft.tracks.append(tr)
            for n in bank*16..<bank*16+16 {mapping[n]=tr}
            if kind == .instrument {session.pads[tr.strip].semitones=0}
        }
        var position=0
        for b in scenes {
            let length=old.beats(b)*4
            for tr in draft.tracks {
                var notes:[SongNote]=[]
                for n in 0..<64 where mapping[n]?.id==tr.id {
                    let p=old.pads[n],lane=old.patterns[b][n]
                    for tick in 0..<length {
                        guard let step=old.sequencerStep(pattern:b,pad:n,tick:tick),lane.on(step) else{continue}
                        let d=lane.details?[step]
                        var note=SongNote(tick:tick,length:min(length-tick,max(1,lane.gate)),key:tr.kind == .instrument ? min(127,max(0,(p.synthNote ?? 60)+p.semitones)):tr.kind == .chops ? p.slice:0,velocity:Double(d?.velocity ?? 127)/127)
                        if tr.kind != .instrument {
                            guard let id=p.sample,let sample=old.samples.first(where:{$0.id==id}),let r=p.region(in:sample) else{continue}
                            note.region=SongSampleRegion(asset:id,start:r.start,end:r.end,pitch:p.semitones,reverse:p.reverse,stretch:p.playbackMode == .stretch)
                        }
                        notes.append(note)
                    }
                }
                if !notes.isEmpty {draft.clips.append(SongClip(track:tr.id,name:old.sceneName(b),position:position,length:length,notes:notes))}
            }
            position+=length
        }
        if var groups=old.groups {
            for i in groups.indices {groups[i].members=Set(groups[i].members.compactMap{mapping[$0]?.strip})}
            session.groups=groups
        }
        let used=Set(draft.tracks.map(\.strip))
        for n in 0..<64 where !used.contains(n){session.pads[n]=Pad()}
        // Keep the original demo (with bank automation) independently available.
        // This converted song has independent clips, original stock effects and source material.
        session.automation=[];session.patterns=Array(repeating:Array(repeating:Lane(),count:64),count:4)
        session.arrangement=nil;session.trackSong=draft
        session.midiMappings=nil;session.performanceSheets=nil;session.selectedSheet=nil
    }

}
