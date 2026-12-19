import AVFoundation

// These owned results keep the engine alive until the prepared buffer/plan
// has either been transferred to the renderer or discarded. The worker
// touches only immutable sample storage and the thread-safe stretch cache.
final class PreparedStretchTimeline: @unchecked Sendable {
    private let owner:SoundEngine
    private var plan:OpaquePointer?
    init(owner:SoundEngine,plan:OpaquePointer){self.owner=owner;self.plan=plan}
    func take()->OpaquePointer? {defer{plan=nil};return plan}
    deinit{if let plan{cr_discard_timeline(plan)}}
}
final class PreparedStretchAudio: @unchecked Sendable {
    private let owner:SoundEngine
    private var audio:OpaquePointer?
    init(owner:SoundEngine,audio:OpaquePointer){self.owner=owner;self.audio=audio}
    func take()->OpaquePointer? {defer{audio=nil};return audio}
    deinit{if let audio{cr_discard_audio(audio)}}
}
// One worker per Studio. Expensive edits queue serially rather than
// competing with the audio thread or launching many concurrent FFT jobs.
actor StretchWorker {
    func timeline(_ engine:SoundEngine,_ plan:TrackSchedule)->PreparedStretchTimeline? {
        guard !Task.isCancelled else{return nil}
        let p=plan.events.withUnsafeBufferPointer{
            cr_prepare_timeline(engine.core,$0.baseAddress,Int32($0.count),plan.frames,plan.loop)
        }
        return p.map{PreparedStretchTimeline(owner:engine,plan:$0)}
    }
    func region(_ engine:SoundEngine,clip:Int32,start:Int32,end:Int32,pitch:Int32,reverse:Bool,frames:Int32)->PreparedStretchAudio? {
        guard !Task.isCancelled else{return nil}
        return cr_prepare_audio(engine.core,clip,start,end,pitch,reverse,frames).map{PreparedStretchAudio(owner:engine,audio:$0)}
    }
}


// Sample playback and hosted units share one render path. UI events enter the C engine’s control queue.
final class SoundEngine {
    let core: OpaquePointer
    let chain: PluginChain
    private let graph = AVAudioEngine()
    private let source: AVAudioSourceNode

    init() {
        let handle = cr_create()!
        core = handle
        let renderer = PluginChain(); chain = renderer
        source = AVAudioSourceNode(format: SampleIO.format) { _, _, frames, list in
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            guard buffers.count == 2, let left = buffers[0].mData, let right = buffers[1].mData else { return kAudio_ParamError }
            return renderer.process(handle, left: left.assumingMemoryBound(to: Float.self), right: right.assumingMemoryBound(to: Float.self), frames: Int(frames))
        }
        graph.attach(source)
        graph.connect(source, to: graph.mainMixerNode, format: SampleIO.format)
    }
    deinit { graph.stop(); graph.detach(source); cr_destroy(core) }

    func start() throws {
        guard !graph.isRunning else { return }
        let audio = AVAudioSession.sharedInstance()
        if audio.category != .playAndRecord { try audio.setCategory(.playback, mode: .default) }
        try? audio.setPreferredIOBufferDuration(0.0058)
        try audio.setActive(true)
        graph.prepare()
        try graph.start()
    }
    var running: Bool { graph.isRunning }
    func suspend() { graph.stop() }
    func replace(_ unit: HostedUnit?, in slot: Slot) throws {
        let resume = graph.isRunning, old = chain.unit(slot)
        graph.stop()
        chain.set(unit, in:slot)
        if resume {
            do { try start() } catch { chain.set(old,in:slot); try? start(); throw error }
        }
    }

    // Change render-owned routing only while the device callback is stopped.
    func updateRouting(_ change: () -> Void) throws {
        let resume = graph.isRunning
        graph.stop()
        change()
        if resume { try start() }
    }

    func install(_ sound: Decoded, slot: Int) throws {
        guard sound.data.withUnsafeBufferPointer({ cr_load(core, Int32(slot), $0.baseAddress, Int32(sound.frames)) }) else {
            throw StudioError("There is no room for this sample.")
        }
    }
    @discardableResult static func registerWavetable(_ table:SynthWaveTable?,on target:OpaquePointer)->Bool {
        guard let table else{return true}
        if cr_has_wavetable(target,table.key){return true}
        guard table.valid else{return false}
        return table.samples.withUnsafeBufferPointer{cr_load_wavetable(target,table.key,$0.baseAddress,Int32(table.cycles))}
    }
    static func native(_ pad: Pad, in project: Session, number:Int?=nil) -> CRPad {
        var p = CRPad()
        p.clip = -1
        p.solo = number.map{project.mixerSoloed($0)} ?? (pad.solo == true); p.isolated = pad.hasInstrumentStrip
        p.level = Float(pad.level); p.semitones = Int32(pad.semitones); p.muted = pad.mute
        p.pan=Float(pad.pan)
        if let number, let group=project.group(number) {
            p.muted = p.muted || group.mute
            p.busPlusOne=Int32((project.groups?.firstIndex(where:{$0.id==group.id}) ?? -1)+1)
        }
        if let synth=pad.synth {
            p.synth=synth.native(note:pad.synthNote ?? 60);p.gate=true
            p.semitones=Int32(pad.semitones);p.choke=Int32(synth.mono ? (project.trackSong == nil ? 10+(number ?? 0)/16 : 128+(number ?? 0)):pad.choke)
            return p
        }
        if let note = pad.instrumentNote { p.midiNotePlusOne = Int32(max(0,min(127,note))+1); return p }
        guard let i = project.samples.firstIndex(where: { $0.id == pad.sample }),
              let region = pad.region(in: project.samples[i]) else { return p }
        if pad.playbackMode == .stretch {
            p.stretch = true
            p.durationRatio = Float(min(400,max(25,pad.stretchPercent ?? 100))) / 100
            p.fitBeats = Int32(min(32,max(0,pad.fitBeats ?? 0)))
        }
        p.clip = Int32(i); p.start = Int32(region.start); p.end = Int32(region.end)
        p.semitones = Int32(pad.semitones); p.choke = Int32(pad.choke)
        if pad.choke>0,let number,let rack=project.trackSong?.tracks.first(where:{$0.kind == .drumRack && $0.renderStrips.contains(number)}) {
            p.choke=Int32(256+rack.strip*8+min(8,pad.choke))
        }
        p.level = Float(pad.level); p.pan = Float(pad.pan)
        p.reverse = pad.reverse; p.gate = pad.gate; p.loop = pad.chopLoop == true
        return p
    }
    @discardableResult static func syncGroup(_ target:OpaquePointer,slot:Int,group:MixerGroup,project:Session,reset:Bool) -> Bool {
        let audible = !group.mute && (!project.hasMixerSolo || group.members.contains {project.mixerSoloed($0)})
        return cr_group(target,Int32(slot),true,audible,Float(group.volume),(group.fx ?? Rack()).native,reset)
    }
    static func configure(_ target: OpaquePointer, project: Session, pattern: Int) {
        for (slot,group) in (project.groups ?? []).enumerated() {
            syncGroup(target,slot:slot,group:group,project:project,reset:false)
        }
        for b in project.patterns.indices { cr_pattern_beats(target,Int32(b),Int32(project.beats(b))) }
        for n in project.pads.indices {
            registerWavetable(project.pads[n].synth?.wavetable,on:target)
            cr_pad(target, Int32(n), native(project.pads[n], in: project, number:n))
            if let fx = project.pads[n].fx { cr_pad_fx(target, Int32(n), fx.native) }
            for b in project.patterns.indices { project.patterns[b][n].sync(target,pattern:b,pad:n) }
        }
        for lane in project.automation ?? [] { lane.sync(target) }
        (project.limiter ?? MasterLimit()).sync(target,enabled:project.limiter != nil)
        cr_output_level(target,Float(project.outputLevel ?? 1))
        cr_mix(target, project.rack.native)
        cr_clock(target, project.tempo, project.swing, Int32(pattern))
    }
    // A live monitor and an offline render must never share a plug-in render block.
    // Clone document-backed AU instances only when playback is still active.
    @MainActor func offlineChain() async throws ->PluginChain {
        let copy=PluginChain()
        func clone(_ unit:HostedUnit) async throws ->HostedUnit {
            let state=try unit.snapshot()
            guard state.document != nil else{throw StudioError("Stop playback to render "+state.name+" because it cannot share a saved state.")}
            return try await HostedUnit.open(state,in:unit.slot)
        }
        for slot in Slot.allCases {
            if let original=chain.unit(slot){copy.set(try await clone(original),in:slot)}
        }
        for (n,unit) in chain.padInserts {copy.padInserts[n]=try await clone(unit)}
        for (n,unit) in chain.padInstruments {copy.padInstruments[n]=try await clone(unit)}
        return copy
    }
    func bounce(project: Session, pattern: Int, to url: URL, fullSong:Bool = false,analysis:Bool=false,isolated:PluginChain?=nil) async throws {
        let renderer = isolated ?? chain
        renderer.resetAudio()
        defer { renderer.resetAudio() }
        guard let offline = cr_create(), let buffer = AVAudioPCMBuffer(pcmFormat: SampleIO.format, frameCapacity: 1024) else {
            throw StudioError("The WAV renderer could not start.")
        }
        defer { cr_destroy(offline) }
        cr_share_clips(offline, core)
        Self.configure(offline, project: project, pattern: pattern)
        let scenes=fullSong ? (project.arrangement ?? []) : [pattern]
        if fullSong {
            let indices=scenes.map(Int32.init)
            guard !indices.isEmpty,indices.withUnsafeBufferPointer({cr_arrange(offline,$0.baseAddress,Int32($0.count))}) else {throw StudioError("Invalid song timeline.")}
        }
        cr_transport(offline, true)
        let file = try (analysis ? SampleIO.analysisOutput(url):SampleIO.output(url))
        let length = Int((Double(sampleRate) * 60 * Double(scenes.reduce(0){$0+project.beats($1)}) / project.tempo).rounded())
        try renderFile(renderer:renderer,core:offline,buffer:buffer,file:file,length:length,delay:project.limiter?.latencyFrames ?? 0,dither:!analysis && fullSong && project.limiter?.reference == .cd)
    }
    func bounceTimeline(project:Session,plan:TrackSchedule,to url:URL,analysis:Bool=false,isolated:PluginChain?=nil) async throws {
        let renderer=isolated ?? chain
        renderer.resetAudio();defer{renderer.resetAudio()}
        guard let offline=cr_create(),let buffer=AVAudioPCMBuffer(pcmFormat:SampleIO.format,frameCapacity:1024) else{throw StudioError("The song renderer could not start.")}
        defer{cr_destroy(offline)}
        cr_share_clips(offline,core);Self.configure(offline,project:project,pattern:0)
        cr_clock(offline,project.tempo,0,0)
        guard plan.events.withUnsafeBufferPointer({cr_timeline_set(offline,$0.baseAddress,Int32($0.count),plan.frames,false)}),
              cr_timeline_play(offline) else{throw StudioError("Could not prepare the song renderer.")}
        let file=try (analysis ? SampleIO.analysisOutput(url):SampleIO.output(url))
        try renderFile(renderer:renderer,core:offline,buffer:buffer,file:file,length:Int(plan.frames),delay:project.limiter?.latencyFrames ?? 0,dither:!analysis && project.limiter?.reference == .cd)
    }
    private func renderFile(renderer:PluginChain,core offline:OpaquePointer,buffer:AVAudioPCMBuffer,file:AVAudioFile,length:Int,delay:Int,dither:Bool)throws {
        let total=length+delay
        var rendered=0,written=0,seed:UInt32=0x9f8312ab
        func noise()->Float {seed ^= seed<<13;seed ^= seed>>17;seed ^= seed<<5;return Float(seed)/Float(UInt32.max)}
        while rendered<total {
            if rendered==length {cr_transport(offline,false)}
            let n=min(1024,rendered<length ? length-rendered:total-rendered)
            buffer.frameLength=AVAudioFrameCount(n)
            let status=renderer.process(offline,left:buffer.floatChannelData![0],right:buffer.floatChannelData![1],frames:n)
            guard status==noErr else {throw StudioError("A plug-in could not render this song (audio error "+String(status)+").")}
            let skip=min(n,max(0,delay-rendered)),count=min(n-skip,length-written)
            if count>0 {
                for ch in 0..<2 {
                    let samples=buffer.floatChannelData![ch]
                    for i in 0..<count {
                        let x=samples[i+skip]
                        samples[i]=dither ? x+(noise()-noise())/32768:x
                    }
                }
                buffer.frameLength=AVAudioFrameCount(count)
                try file.write(from:buffer);written+=count
            }
            rendered+=n
        }
    }
}
