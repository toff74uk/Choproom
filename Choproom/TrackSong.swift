import Foundation

// Musical time is sixteenth-note ticks, independent of the render strip and audio clock.
// Tracks and clips have their own identity; strip numbers are implementation-only routing.
enum SongTrackKind:String,Codable,CaseIterable,Identifiable {
    case drumRack="Drum Rack",instrument="Instrument",oneShot="One shot",chops="Chops",audio="Audio"
    var id:Self{self}
    var icon:String {
        switch self{case .drumRack:return "square.grid.4x3.fill";case .instrument:return "pianokeys";case .oneShot:return "square.grid.3x3";case .chops:return "scissors";case .audio:return "waveform"}
    }
    var detail:String {
        switch self{case .drumRack:return "16 independent sample pads, one mixer channel";case .instrument:return "Light Synth or an AUv3 instrument";case .oneShot:return "A single drum or sample";case .chops:return "Slice a recording into playable sounds";case .audio:return "Loops, stems and recordings"}
    }
}
struct SongTrack:Codable,Identifiable {
    var id=UUID()
    var name:String
    let kind:SongTrackKind
    let strip:Int
    var plugin:PluginState?
    // The rack owns sixteen physical strips and one dedicated bus.
    // Existing single-strip tracks decode with nil for these optional fields.
    var rackStrips:[Int]?
    var rackBus:UUID?
    var rackSwing:Double?
    var padSwing:[Int:Double]?
    var renderStrips:[Int] { kind == .drumRack ? (rackStrips ?? []) : [strip] }
    func renderStrip(_ key:Int)->Int? {
        if kind != .drumRack {return strip}
        guard let rackStrips,rackStrips.indices.contains(key) else{return nil}
        return rackStrips[key]
    }
}
struct SongSampleRegion:Codable,Equatable {
    let asset:UUID
    var start:Int,end:Int
    var pitch=0
    var reverse=false
    var stretch=false
    var fit:ChopFit?
    var stretchPercent:Int? // optional, preserves old session compatibility
    var stretchRatio:Double {Double(min(400,max(25,stretchPercent ?? 100)))/100}
    var timing:ChopFit {fit ?? .natural}
    func valid(in project:Session)->Bool {
        guard let sample=project.samples.first(where:{$0.id==asset}) else{return false}
        return ChopRegion(start:start,end:end).valid(frames:sample.frames) && (-24...24).contains(pitch) && (25...400).contains(stretchPercent ?? 100)
    }
    func fittedFrames(ticks:Int,tempo:Double)->Int32 {
        Int32(max(1,min(Double(Int32.max), (Double(ticks)*Double(sampleRate)*60/(4*tempo)).rounded())))
    }
}
struct SongNote:Codable,Identifiable,Equatable {
    var id=UUID()
    var tick:Int,length:Int,key:Int
    var velocity:Double=0.8
    // Optional for backwards compatibility with earlier track-first sessions.
    // Old events retain 100% probability and the original one-shot sample tails.
    var probability:Int?
    var gateSample:Bool?
    var microShiftMS:Double?
    var ratchets:Int?
    // Optional per-hit articulation for the shared Steps editor.
    var gatePercent:Int?
    var pitchOffset:Int?
    var reverseOverride:Bool?
    var shiftMS:Double {microShiftMS ?? 0}
    var repeatCount:Int {ratchets ?? 1}
    var chancePercent:Int {probability ?? 100}
    // The audio region is pinned to the clip, not a mutable global chop index.
    var region:SongSampleRegion?
}
struct SongClip:Codable,Identifiable {
    var id=UUID()
    var track:UUID
    var name:String
    var position:Int? // nil = clip shelf only
    var length:Int
    var notes:[SongNote]=[]
    var jamSlot:Int? // nil retains the original packed Jam layout for old sessions
    // Clip-local source settings. Other clips retain their pinned audio regions.
    var chopOverrides:[Int:SongSampleRegion]?
    var stepSettings:StepSequencerSettings?
    func region(for key:Int)->SongSampleRegion? {
        chopOverrides?[key] ?? notes.first(where:{$0.key==key})?.region
    }
    var end:Int?{position.map{$0+length}}
}
// Stable for one transport run. Inserting a note cannot renumber a held voice.
final class PlaybackTokens {
    private struct Key:Hashable {let clip:UUID,note:UUID,start:Int,repeatIndex:Int}
    private var ids:[Key:Int]=[:]
    func token(_ clip:UUID,_ note:UUID,_ start:Int,_ repeatIndex:Int)->Int {
        let key=Key(clip:clip,note:note,start:start,repeatIndex:repeatIndex)
        if let existing=ids[key]{return existing}
        let next=ids.count+1
        ids[key]=next
        return next
    }
}

struct TrackSchedule {
    let events:[CRTrackEvent]
    let frames:Int64
    let ticks:Int
    let loop:Bool
    var needsStretchPreparation:Bool {
        events.contains{v in
            guard !v.release,v.stretch,v.clip>=0 else{return false}
            let frames=v.fitFrames>0 ? v.fitFrames:Int32((Double(v.end-v.start)*Double(v.durationRatio>0 ? v.durationRatio:1)).rounded())
            return frames != v.end-v.start || v.semitones != 0
        }
    }
}
struct TrackSong:Codable {
    static let maxTicks=16384, maxClips=512, maxEvents=65536
    var tracks:[SongTrack]=[]
    var clips:[SongClip]=[]
    var endTick:Int {clips.compactMap(\.end).max() ?? 0}
    // A recording target uses the actual transport position, not the editor cursor.
    // Jam parts repeat on their own lengths; arranged parts use their absolute offsets.
    func recordingLocation(track:UUID,tick:Double,launch:[UUID]?) -> (clip:SongClip,tick:Int)? {
        guard tick.isFinite,tick>=0 else{return nil}
        if let launch {
            guard let part=launch.compactMap({clip($0)}).first(where:{$0.track==track}) else{return nil}
            let local=tick.truncatingRemainder(dividingBy:Double(part.length))
            return (part,min(part.length-1,Int(local.rounded())))
        }
        guard let part=clips.first(where:{c in
            c.track==track && c.position.map{tick>=Double($0) && tick<Double($0+c.length)}==true
        }),let start=part.position else{return nil}
        return (part,min(part.length-1,max(0,Int((tick-Double(start)).rounded()))))
    }
    func track(_ id:UUID)->SongTrack?{tracks.first{$0.id==id}}
    func clip(_ id:UUID)->SongClip?{clips.first{$0.id==id}}
    func clips(for track:UUID)->[SongClip]{clips.filter{$0.track==track}}
    // Explicit cells are reserved first. Old clips occupy free cells in their
    // original order. Scene placement is independent of arrangement time.
    func jamSlots(for track:UUID)->[Int:SongClip] {
        var result:[Int:SongClip]=[:],unassigned:[SongClip]=[]
        for clip in clips(for:track) {
            if let row=clip.jamSlot,(0..<Self.maxClips).contains(row),result[row]==nil {result[row]=clip}
            else {unassigned.append(clip)}
        }
        var row=0
        for clip in unassigned {
            while result[row] != nil {row+=1}
            result[row]=clip
        }
        return result
    }
    mutating func pinJamSlots(for track:UUID) {
        let assigned=jamSlots(for:track)
        let rows=Dictionary(uniqueKeysWithValues:assigned.map{($0.value.id,$0.key)})
        for i in clips.indices where clips[i].track==track {clips[i].jamSlot=rows[clips[i].id]}
    }
    // Rearranging Jam changes only slot metadata. A populated destination
    // swaps with the original cell; a blank destination leaves a real gap.
    mutating func moveJamPart(_ id:UUID,to row:Int)throws {
        guard (0..<Self.maxClips).contains(row),let part=clip(id) else{throw StudioError("Choose a valid Jam slot.")}
        let slots=jamSlots(for:part.track)
        guard let old=slots.first(where:{$0.value.id==id})?.key,old != row else{return}
        pinJamSlots(for:part.track)
        guard let i=clips.firstIndex(where:{$0.id==id}) else{return}
        if let occupant=slots[row],let j=clips.firstIndex(where:{$0.id==occupant.id}){clips[j].jamSlot=old}
        clips[i].jamSlot=row
    }
    func valid(in project:Session)->Bool {
        guard tracks.count<=64,clips.count<=Self.maxClips,Set(tracks.map(\.id)).count==tracks.count,
              Set(tracks.map(\.strip)).count==tracks.count,Set(clips.map(\.id)).count==clips.count,
              (40...240).contains(project.tempo),tracks.allSatisfy({(0..<64).contains($0.strip) && !$0.name.isEmpty && $0.name.count<=64}) else{return false}
        let used=tracks.flatMap(\.renderStrips)
        guard used.allSatisfy({(0..<64).contains($0)}),Set(used).count==used.count else{return false}
        for track in tracks {
            if track.kind == .drumRack {
                guard let strips=track.rackStrips,strips.count==16,strips.first==track.strip,
                      let busID=track.rackBus,let group=project.groups?.first(where:{$0.id==busID}),
                      group.members==Set(strips),
                      strips.allSatisfy({n in project.pads[n].synth == nil && project.pads[n].instrumentNote == nil}),
                      track.plugin==nil,(50...75).contains(track.rackSwing ?? 50),
                      (track.padSwing ?? [:]).allSatisfy({(0..<16).contains($0.key) && (50...75).contains($0.value)})
                else{return false}
            }
            let p=project.pads[track.strip]
            if track.kind == .instrument {
                guard (p.synth != nil && track.plugin==nil) || (p.instrumentNote != nil && p.hasInstrumentStrip && track.plugin != nil) else{return false}
            } else if p.synth != nil || p.instrumentNote != nil || track.plugin != nil {return false}
            let rows=clips(for:track.id).compactMap(\.jamSlot)
            guard rows.allSatisfy({(0..<Self.maxClips).contains($0)}),Set(rows).count==rows.count else{return false}
            let arranged=clips(for:track.id).filter{$0.position != nil}.sorted{($0.position ?? 0)<($1.position ?? 0)}
            for (a,b) in zip(arranged,arranged.dropFirst()) {if (a.end ?? 0)>(b.position ?? 0){return false}}
        }
        var totalNotes=0
        for c in clips {
            guard let tr=track(c.track),(1...Self.maxTicks).contains(c.length),
                  (c.position.map{(0...Self.maxTicks-c.length).contains($0)} ?? true),
                  c.notes.count<=8192,Set(c.notes.map(\.id)).count==c.notes.count,c.stepSettings?.valid != false else{return false}
            totalNotes+=c.notes.count
            if totalNotes>Self.maxEvents{return false}
            if tr.kind == .audio && c.notes.count>1{return false}
            if let overrides=c.chopOverrides {
                guard tr.kind == .chops,overrides.count<=128,
                    overrides.allSatisfy({(0..<128).contains($0.key) && $0.value.valid(in:project)}) else{return false}
            }
            for n in c.notes {
                guard (0..<c.length).contains(n.tick),(1...c.length-n.tick).contains(n.length),
                      (0...127).contains(n.key),(0.01...1).contains(n.velocity),
                      (0...100).contains(n.chancePercent),(-60...60).contains(n.shiftMS),(1...8).contains(n.repeatCount),
                      (5...100).contains(n.gatePercent ?? 100),(-24...24).contains(n.pitchOffset ?? 0) else{return false}
                if tr.kind == .drumRack {if !(0..<16).contains(n.key) || n.region != nil{return false}}
                else if tr.kind == .instrument {if n.region != nil{return false}}
                else {
                    guard let r=n.region,let a=project.samples.first(where:{$0.id==r.asset}),
                          ChopRegion(start:r.start,end:r.end).valid(frames:a.frames),(-24...24).contains(r.pitch),(25...400).contains(r.stretchPercent ?? 100) else{return false}
                }
            }
        }
        return true
    }
    func availablePosition(track:UUID,length:Int,after:Int=0,ignoring:UUID?=nil)->Int? {
        guard self.track(track) != nil,length>0,length<=Self.maxTicks else{return nil}
        var candidate=max(0,after)
        for c in clips(for:track).filter({$0.position != nil && $0.id != ignoring}).sorted(by:{($0.position ?? 0)<($1.position ?? 0)}) {
            guard let start=c.position,let end=c.end else{continue}
            if candidate+length<=start{break}
            if candidate<end{candidate=end}
        }
        return candidate+length<=Self.maxTicks ? candidate:nil
    }
    func canPlace(_ c:SongClip,at:Int)->Bool {
        guard at>=0,at<=Self.maxTicks-c.length else{return false}
        return !clips.contains{$0.track==c.track && $0.id != c.id && ($0.position.map{$0<at+c.length} ?? false) && ($0.end ?? 0)>at}
    }
    // Gesture math is independent of zoom; commits occur only on release.
    static func snappedArrangementDelta(points:Double,tickWidth:Double)->Int {
        guard points.isFinite,tickWidth.isFinite,tickWidth>0 else{return 0}
        let beats=min(Double(maxTicks/4),max(-Double(maxTicks/4),points/tickWidth/4))
        return Int(beats.rounded())*4
    }
    func arrangementMove(_ c:SongClip,delta:Int)->(position:Int,valid:Bool) {
        let at=min(Self.maxTicks-c.length,max(0,(c.position ?? 0)+delta))
        return (at,canPlace(c,at:at))
    }
    func arrangementResize(_ c:SongClip,delta:Int)->Int {
        guard let start=c.position else{return c.length}
        let next=clips.filter{$0.id != c.id && $0.track==c.track}
            .compactMap(\.position).filter{$0>=start+c.length}.min() ?? Self.maxTicks
        let maximum=max(1,next-start)
        // Do not silently discard programmed notes when dragging. Audio can
        // be trimmed, and the explicit Length command remains available.
        let minimum=track(c.track)?.kind == .audio ? 1:
            max(1,c.notes.map{$0.tick+$0.length}.max() ?? 1)
        return min(maximum,max(minimum,c.length+delta))
    }
    mutating func move(_ id:UUID,to position:Int?)throws {
        guard let i=clips.firstIndex(where:{$0.id==id}) else{throw StudioError("Select a part first.")}
        if let position,!canPlace(clips[i],at:position){throw StudioError("Parts on the same track cannot overlap.")}
        clips[i].position=position
    }
    @discardableResult mutating func duplicate(_ id:UUID,at position:Int?=nil)throws->UUID {
        guard var c=clip(id),clips.count<Self.maxClips else{throw StudioError("Select a part or free a part slot.")}
        let p=position ?? (c.position == nil ? nil:availablePosition(track:c.track,length:c.length,after:c.end ?? 0))
        c.id=UUID();c.position=nil;c.jamSlot=nil;c.name=String((c.name+" copy").prefix(64))
        c.notes=c.notes.map{n in var v=n;v.id=UUID();return v}
        if let p {guard canPlace(c,at:p) else{throw StudioError("Choose an empty part of the track.")};c.position=p}
        else if clip(id)?.position != nil {throw StudioError("There is no room after this part.")}
        clips.append(c);return c.id
    }
    @discardableResult mutating func split(_ id:UUID,at tick:Int)throws->UUID {
        guard let i=clips.firstIndex(where:{$0.id==id}),clips.count<Self.maxClips else{throw StudioError("Select a part.")}
        let c=clips[i]
        guard let t=track(c.track),tick>0,tick<c.length else{throw StudioError("Choose a split point inside the part.")}
        var a=c,b=c;a.length=tick;b.id=UUID();b.jamSlot=nil;b.length=c.length-tick;b.position=c.position.map{$0+tick}
        a.notes=[];b.notes=[]
        for n in c.notes {
            if n.tick>=tick {var r=n;r.tick-=tick;b.notes.append(r);continue}
            var l=n;l.length=min(n.length,tick-n.tick)
            if n.tick+n.length>tick && (t.kind == .instrument || t.kind == .audio) {
                var r=n;r.id=UUID();r.tick=0;r.length=n.tick+n.length-tick
                if t.kind == .audio,let region=n.region {
                    let width=region.end-region.start
                    guard width>1 else{throw StudioError("The audio region is too short to split.")}
                    let cut=min(width-1,max(1,Int((Double(width)*Double(l.length)/Double(n.length)).rounded())))
                    var first=region,second=region
                    if region.reverse {first.start=region.end-cut;second.end=first.start}
                    else {first.end=region.start+cut;second.start=first.end}
                    l.region=first;r.region=second
                }
                b.notes.append(r)
            }
            a.notes.append(l)
        }
        let aLength=a.length,bLength=b.length
        for j in a.notes.indices{Self.applyTiming(&a.notes[j],clipLength:aLength)}
        for j in b.notes.indices{Self.applyTiming(&b.notes[j],clipLength:bLength)}
        clips[i]=a;clips.append(b);return b.id
    }
    static func applyTiming(_ n:inout SongNote,clipLength:Int) {
        guard let r=n.region,r.timing.fitted else{return}
        n.length=r.timing.ticks(note:n.length,remaining:clipLength-n.tick)
        n.gateSample=true
    }
    // A One Shot has one sound. Change that sound in all its parts, but
    // never replace hits pinned to a different asset or another track.
    // Note timing, probability, ratchets, velocity and IDs are untouched.
    mutating func setOneShotRegion(track id:UUID,region:SongSampleRegion)throws {
        guard track(id)?.kind == .oneShot else{throw StudioError("Select a One Shot track.")}
        for i in clips.indices where clips[i].track==id {
            for j in clips[i].notes.indices where clips[i].notes[j].region?.asset==region.asset {
                var updated=region
                updated.fit=clips[i].notes[j].region?.fit
                clips[i].notes[j].region=updated
            }
        }
    }
    mutating func setChop(clip id:UUID,key:Int,region:SongSampleRegion,addAtStart:Bool=false)throws {
        guard let i=clips.firstIndex(where:{$0.id==id}),track(clips[i].track)?.kind == .chops,
              (0..<128).contains(key) else{throw StudioError("Select a chop part first.")}
        var c=clips[i],overrides=c.chopOverrides ?? [:]
        let clipLength=c.length
        overrides[key]=region;c.chopOverrides=overrides
        for j in c.notes.indices where c.notes[j].key==key {
            let wasFitted=c.notes[j].region?.timing.fitted==true
            c.notes[j].region=region
            if wasFitted && !region.timing.fitted {c.notes[j].gateSample=false}
            Self.applyTiming(&c.notes[j],clipLength:clipLength)
        }
        if addAtStart && !c.notes.contains(where:{$0.key==key && $0.tick==0}) {
            var note=SongNote(tick:0,length:1,key:key,velocity:0.8,region:region)
            Self.applyTiming(&note,clipLength:c.length)
            c.notes.append(note)
        }
        clips[i]=c
    }
    mutating func editNote(clip clipID:UUID,note noteID:UUID,length:Int?=nil,velocity:Double?=nil,probability:Int?=nil,gateSample:Bool?=nil)throws {
        guard let i=clips.firstIndex(where:{$0.id==clipID}),
              let j=clips[i].notes.firstIndex(where:{$0.id==noteID}) else {throw StudioError("Select a note or hit first.")}
        var note=clips[i].notes[j]
        if let length {
            note.length=min(max(1,length),clips[i].length-note.tick)
            if note.region?.timing.fitted==true {note.region?.fit = .note}
            if let kind=track(clips[i].track)?.kind,kind == .oneShot || kind == .chops || kind == .drumRack {note.gateSample=true}
        }
        if let velocity {
            guard velocity.isFinite else{throw StudioError("Invalid velocity.")}
            note.velocity=min(1,max(0.01,velocity))
        }
        if let probability {note.probability=min(100,max(0,probability))}
        if let gateSample {note.gateSample=gateSample}
        clips[i].notes[j]=note
    }
    func nativeEvent(note:SongNote,track:SongTrack,project:Session,token:Int,frame:Int64=0)throws->CRTrackEvent {
        var v=CRTrackEvent()
        guard let strip=track.renderStrip(note.key) else{throw StudioError("Invalid drum pad.")}
        v.frame=frame;v.strip=Int32(strip);v.token=Int32(token);v.note=Int32(note.key);v.clip = -1
        v.velocity=Float(note.velocity);v.durationRatio=1
        v.chancePlusOne=UInt8(min(100,max(0,note.chancePercent))+1)
        if track.kind == .drumRack {
            let p=project.pads[strip]
            guard let index=project.samples.firstIndex(where:{$0.id==p.sample}),
                  let r=p.region(in:project.samples[index]) else{throw StudioError("Load a sample on this drum pad.")}
            v.clip=Int32(index);v.start=Int32(r.start);v.end=Int32(r.end)
            v.semitones=Int32(p.semitones);v.reverse=p.reverse
        } else if let r=note.region {
            guard let index=project.samples.firstIndex(where:{$0.id==r.asset}) else{throw StudioError("An audio source is missing.")}
            v.clip=Int32(index);v.start=Int32(r.start);v.end=Int32(r.end);v.semitones=Int32(r.pitch)
            v.reverse=r.reverse;v.stretch=r.stretch;v.durationRatio=Float(r.stretchRatio)
            if r.timing.fitted {
                v.stretch=true;v.fitFrames=r.fittedFrames(ticks:note.length,tempo:project.tempo)
            }else if track.kind == .audio && r.stretch {
                let target=Double(note.length)*60*Double(sampleRate)/(4*project.tempo)
                v.durationRatio=Float(max(0.25,min(4,target/Double(r.end-r.start))))
                v.fitFrames=r.fittedFrames(ticks:note.length,tempo:project.tempo)
            }
        }
        if v.clip>=0 && track.kind != .audio {
            v.semitones=Int32(max(-24,min(24,Int(v.semitones)+(note.pitchOffset ?? 0))))
            if let reverse=note.reverseOverride{v.reverse=reverse}
        }
        return v
    }
    func schedule(project:Session,launch:[UUID]?=nil,cycle:Range<Int>?=nil,tokens:PlaybackTokens?=nil)throws->TrackSchedule {
        guard valid(in:project) else{throw StudioError("The track project contains invalid part data.")}
        var placements:[(SongClip,Int)]=[]
        var length=endTick
        if let launch {
            let chosen=launch.compactMap{clip($0)}
            guard !chosen.isEmpty,chosen.count==launch.count,Set(chosen.map(\.track)).count==chosen.count else{throw StudioError("Choose one part per track to play.")}
            func gcd(_ a:Int,_ b:Int)->Int {var a=a,b=b;while b != 0{let r=a%b;a=b;b=r};return a}
            length=1
            for c in chosen {
                length=length/gcd(length,c.length)*c.length
                guard length<=4096 else{throw StudioError("These part lengths create too long a combined loop.")}
            }
            for c in chosen {for at in stride(from:0,to:length,by:c.length){placements.append((c,at))}}
        } else {placements=clips.compactMap{c in c.position.map{(c,$0)}}}
        guard length>0 else{throw StudioError("Add a part to Song first.")}
        let samplesPerTick=Double(sampleRate)*60/(project.tempo*4)
        func frame(_ tick:Int)->Int64{Int64((Double(tick)*samplesPerTick).rounded())}
        var events:[CRTrackEvent]=[]
        if let cycle {
            guard launch==nil,!cycle.isEmpty,cycle.lowerBound>=0,cycle.upperBound<=length else{
                throw StudioError("Select a cycle within Song.")
            }
        }
        let firstFrame=frame(cycle?.lowerBound ?? 0)
        let lastFrame=frame(cycle?.upperBound ?? length)
        var serial=1
        for (c,start) in placements {
            guard let t=track(c.track) else{continue}
            for original in c.notes {
                var n=original
                Self.applyTiming(&n,clipLength:c.length)
                if t.kind == .drumRack,let strip=t.renderStrip(n.key),project.pads[strip].sample==nil {continue}
                let swing=c.stepSettings?.swing.map{Double($0)} ?? (t.kind == .drumRack ? (t.padSwing?[n.key] ?? t.rackSwing ?? 50) : 50)
                let swingFrames=n.tick%2 == 1 ? Int64((samplesPerTick*(swing-50)/50).rounded()) : 0
                let micro=Int64((n.shiftMS*Double(sampleRate)/1000).rounded())+swingFrames
                let first=max(frame(start),min(frame(start+c.length)-1,frame(start+n.tick)+micro))
                let end=max(first+1,min(frame(start+c.length),frame(start+n.tick+n.length)+micro))
                let repeats=t.kind == .audio ? 1 : min(n.repeatCount,Int(end-first))
                for r in 0..<repeats {
                    let on=first+Int64(r)*(end-first)/Int64(repeats)
                    let boundary=first+Int64(r+1)*(end-first)/Int64(repeats)
                    let token=tokens?.token(c.id,n.id,start,r) ?? serial
                    serial+=1
                    var v=try nativeEvent(note:n,track:t,project:project,token:token,frame:on)
                    if n.region?.timing.fitted==true {v.fitFrames=Int32(min(Int64(Int32.max),max(1,boundary-on)))}
                    var off=v;off.release=true;off.clip = -1
                    let fullTail=(t.kind == .oneShot || t.kind == .chops || t.kind == .drumRack) && n.gateSample != true && n.region?.timing.fitted != true
                    let gate=Double(n.gatePercent ?? 100)/100
                    let gatedEnd=on+max(1,Int64((Double(boundary-on)*gate).rounded()))
                    off.frame=fullTail ? frame(start+c.length) : max(on+1,min(boundary,gatedEnd))
                    guard on<lastFrame,off.frame>firstFrame else{continue}
                    // Chase a held note at cycle-in. Start samples at the corresponding
                    // source offset, accounting for stretch, playback pitch and reverse.
                    if on<firstFrame && v.clip>=0 {
                        let source=Double(v.end-v.start)
                        let duration:Double
                        if v.fitFrames>0{duration=Double(v.fitFrames)}
                        else if v.stretch{duration=source*Double(v.durationRatio)}
                        else{duration=source/pow(2,Double(v.semitones)/12)}
                        let skipped=Double(firstFrame-on)
                        guard skipped<duration else{continue}
                        let trim=Int32(min(source-1,(source*skipped/duration).rounded(.down)))
                        if v.reverse{v.end-=trim}else{v.start+=trim}
                        if v.fitFrames>0{v.fitFrames=max(1,v.fitFrames-Int32(firstFrame-on))}
                    }
                    v.frame=max(0,on-firstFrame)
                    off.frame=min(lastFrame,off.frame)-firstFrame
                    events.append(v);events.append(off)
                    guard events.count<=131072 else{throw StudioError("This song exceeds the real-time event budget.")}
                }
            }
        }
        events.sort{a,b in a.frame != b.frame ? a.frame<b.frame:a.release != b.release ? a.release:a.token<b.token}
        return TrackSchedule(events:events,frames:lastFrame-firstFrame,ticks:cycle?.count ?? length,loop:launch != nil || cycle != nil)
    }
}
