import SwiftUI

// Sequence and piano roll both edit SongClip.notes. Only editor preferences and
// arp settings live here; the generated events use the normal render scheduler.
enum StepRate:Int,Codable,CaseIterable,Identifiable {
    case sixteenth=1,eighth=2,quarter=4,half=8
    var id:Self{self}
    var title:String{switch self{case .sixteenth:return "1/16";case .eighth:return "1/8";case .quarter:return "1/4";case .half:return "1/2"}}
}
enum ArpOrder:String,Codable,CaseIterable,Identifiable {
    case up="Up",down="Down",upDown="Up/down",downUp="Down/up",played="As entered",random="Random",noRepeat="Random · no repeat",chord="Chord"
    var id:Self{self}
}
struct StepArpSettings:Codable,Equatable {
    var keys:[Int]=[60,64,67]
    var rate:StepRate = .sixteenth
    var order:ArpOrder = .up
    var octaves=1
    var gate=70
    var velocity=100
    var velocityVariation=12
    var density=100
    var chance=100
    var timingVariation=0
    var ratchets=1
    var seed:UInt64=42
    var mask=Array(repeating:true,count:16)
    var valid:Bool {
        keys.count<=128 && keys.allSatisfy{(0...127).contains($0)} &&
        (1...4).contains(octaves) && (5...100).contains(gate) &&
        (1...127).contains(velocity) && (0...63).contains(velocityVariation) &&
        (0...100).contains(density) && (0...100).contains(chance) &&
        (0...60).contains(timingVariation) && (1...8).contains(ratchets) && mask.count==16
    }
}
struct StepSequencerSettings:Codable,Equatable {
    var rate:StepRate = .sixteenth
    var swing:Int?
    var arp:StepArpSettings?
    var valid:Bool {(swing.map{(50...75).contains($0)} ?? true) && (arp?.valid ?? true)}
}
struct StepRandom:RandomNumberGenerator {
    var state:UInt64
    mutating func next()->UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z=state
        z=(z^(z>>30)) &* 0xBF58476D1CE4E5B9
        z=(z^(z>>27)) &* 0x94D049BB133111EB
        return z^(z>>31)
    }
}
struct StepArpEvent:Equatable {
    let tick:Int,key:Int,length:Int,velocity:Double,chance:Int,shift:Double,ratchets:Int,gate:Int
}
enum StepTools {
    // Distribute pulses evenly, rotate the result without changing density.
    static func euclidean(steps:Int,pulses:Int,rotation:Int)->[Bool] {
        guard steps>0,steps<=4096 else{return []}
        let p=min(steps,max(0,pulses))
        return (0..<steps).map{i in
            let x=((i-rotation)%steps+steps)%steps
            return (x*p)%steps<p
        }
    }
    static func arp(_ settings:StepArpSettings,range:Range<Int>,melodic:Bool)->[StepArpEvent] {
        guard settings.valid,!settings.keys.isEmpty,!range.isEmpty else{return []}
        var unique=[Int]()
        for k in settings.keys where !unique.contains(k){unique.append(k)}
        var pool=[Int]()
        for octave in 0..<(melodic ? settings.octaves:1) {
            for k in unique where k+octave*12<=127{pool.append(k+octave*12)}
        }
        if settings.order != .played{pool=Array(Set(pool)).sorted()}
        if settings.order == .down || settings.order == .downUp{pool.reverse()}
        if (settings.order == .upDown || settings.order == .downUp) && pool.count>2 {
            pool += Array(pool.dropFirst().dropLast().reversed())
        }
        guard !pool.isEmpty else{return []}
        var rng=StepRandom(state:settings.seed)
        var events=[StepArpEvent](),previous:Int?
        for (index,tick) in stride(from:range.lowerBound,to:range.upperBound,by:settings.rate.rawValue).enumerated() {
            let hits:[Int]
            switch settings.order {
            case .random: hits=[pool.randomElement(using:&rng)!]
            case .noRepeat:
                let options=pool.filter{$0 != previous}
                hits=[(options.isEmpty ? pool:options).randomElement(using:&rng)!]
            case .chord:hits=Array(Set(pool)).sorted()
            default:hits=[pool[index%pool.count]]
            }
            previous=hits.first
            guard settings.mask[index%16],Int.random(in:0..<100,using:&rng)<settings.density else{continue}
            for key in hits {
                let velocity=min(127,max(1,settings.velocity+Int.random(in:-settings.velocityVariation...settings.velocityVariation,using:&rng)))
                let shift=Int.random(in:-settings.timingVariation...settings.timingVariation,using:&rng)
                events.append(StepArpEvent(tick:tick,key:key,length:min(settings.rate.rawValue,range.upperBound-tick),
                    velocity:Double(velocity)/127,chance:settings.chance,shift:Double(shift),ratchets:settings.ratchets,gate:settings.gate))
            }
            if events.count>8192{return events}
        }
        return events
    }
    // Materialise a shorter lane cycle into the same clip data so piano roll,
    // Song, Jam and exports remain consistent. Other lanes are untouched.
    static func repeatLane(_ notes:[SongNote],key:Int,cycle:Int,length:Int)->[SongNote] {
        guard cycle>0,length>0 else{return notes}
        let source=notes.filter{$0.key==key && $0.tick<cycle}
        var result=notes.filter{$0.key != key}
        for start in stride(from:0,to:length,by:cycle) {
            for n in source where start+n.tick<length {
                var copy=n;if start>0{copy.id=UUID()}
                copy.tick=start+n.tick;copy.length=min(copy.length,length-copy.tick)
                if result.count>=8192{return notes}
                result.append(copy)
            }
        }
        return result
    }
}

private enum StepGestureMode:String,CaseIterable {case draw="Draw",select="Select"}
private enum StepRhythm:String,CaseIterable,Identifiable {case euclidean="Euclidean",random="Random"
    var id:Self{self}
}
struct LightSequenceDesk:View {
    @ObservedObject var studio:Studio
    let track:SongTrack,clip:SongClip
    @Environment(\.scenePhase) private var phase
    @State private var page=0
    @State private var octave=4
    @State private var lane=0
    @State private var cursor=0
    @State private var selected=Set<UUID>()
    @State private var mode=StepGestureMode.draw
    @State private var follow=true
    @State private var recordSteps=false
    @State private var autoAdvance=true
    @State private var showKeys=false
    @State private var velocity=100.0/127
    @State private var chance=100
    @State private var length=1
    @State private var ratchets=1
    @State private var gate=100
    @State private var micro=0.0
    @State private var shareClipboard:[SongNote]=[]
    @State private var undo:[SongClip]=[]
    @State private var redo:[SongClip]=[]
    @State private var rhythmSheet=false
    @State private var arpSheet=false
    @State private var confirmClear=false
    @State private var laneCycleSheet=false
    @State private var cycle=3
    @State private var lengthSheet=false
    @State private var desiredLength=16
    @State private var editingControl=false
    @State private var showDiscard=false
    private var hasDraft:Bool{studio.stepDraft(clip.id) != nil}
    private var current:SongClip{studio.stepDraft(clip.id) ?? studio.song.clip(clip.id) ?? clip}
    private var config:StepSequencerSettings{current.stepSettings ?? StepSequencerSettings()}
    private var rate:Int{config.rate.rawValue}
    private var pageSize:Int{rate*16}
    private var pageCount:Int{max(1,(current.length+pageSize-1)/pageSize)}
    private var pageStart:Int{min(page,pageCount-1)*pageSize}
    private var pageEnd:Int{min(current.length,pageStart+pageSize)}
    private var writable:Bool{studio.canEditSteps}
    private var melodic:Bool{track.kind == .instrument}
    private var isSample:Bool{!melodic}
    private var keys:[Int] {
        switch track.kind {
        case .instrument:
            let base=(octave+1)*12
            return Array(base...min(127,base+23))
        case .drumRack:return Array(0..<16)
        case .chops:
            let s=studio.session.samples.first{$0.id==studio.session.pads[track.strip].sample}
            let count=max(s?.count ?? 0,max((current.notes.map(\.key).max() ?? 0)+1,(current.chopOverrides?.keys.max() ?? 0)+1))
            return Array(0..<min(128,max(1,count)))
        default:return [0]
        }
    }
    private var selectedNotes:[SongNote]{current.notes.filter{selected.contains($0.id)}}
    private var scopedNotes:[SongNote]{current.notes.filter{$0.key==lane && (pageStart..<pageEnd).contains($0.tick)}}
    var body:some View {
        VStack(spacing:3){
            toolbar
            inspector
            TimelineView(.periodic(from:.now,by:0.06)){_ in
                let local=studio.stepPlayhead(clip.id)
                grid(playhead:local)
                    .onChange(of:local){_,value in
                        if follow,studio.playing,let tick=value{page=min(pageCount-1,max(0,Int(tick)/pageSize))}
                    }
            }
            if showKeys {
                if melodic {
                    SynthPerformanceKeyboard(studio:studio,track:track,
                        settings:studio.session.pads[track.strip].synth ?? .productionInit,height:68,onNote:{key in
                            if recordSteps{enter(key,velocity:velocity)}
                        })
                }else{
                    ScrollView(.horizontal,showsIndicators:false){
                        HStack(spacing:3){ForEach(keys,id:\.self){key in
                            Button(label(key)){if recordSteps{enter(key,velocity:velocity)};preview(key)}
                                .buttonStyle(FXButtonStyle(active:lane==key))
                        }}
                    }.frame(height:31)
                }
            }
        }.onAppear{lane=melodic ? 60:0;installInput()}
            .onDisappear{studio.stepInput=nil;studio.endStepPreview(clip.id)}
            .onChange(of:recordSteps){_,_ in installInput()}
            .onChange(of:phase){_,next in if next == .active{installInput()}}
            .onChange(of:current.length){_,_ in clampPage()}
            .onChange(of:current.notes.map(\.id)){_,ids in selected.formIntersection(ids)}
            .sheet(isPresented:$rhythmSheet){
                RhythmGeneratorSheet(maxSteps:max(1,(pageEnd-pageStart+rate-1)/rate),apply:generateRhythm)
            }
            .sheet(isPresented:$arpSheet){
                StepArpSheet(settings:initialArp,melodic:melodic,availableKeys:melodic ? Array(0...127):keys,
                             keyLabel:label,apply:{settings,whole in applyArp(settings,whole:whole)})
            }
            .sheet(isPresented:$laneCycleSheet){
                NavigationStack{
                    Form{
                        Text("Repeat the first cycle of \(label(lane)) across this part. Other lanes are unchanged. Every repeat remains visible and editable in Part.")
                        Stepper("Cycle · \(cycle) steps",value:$cycle,in:1...max(1,min(128,(current.length+rate-1)/rate)))
                        Button("Repeat lane"){commit{c in c.notes=StepTools.repeatLane(c.notes,key:lane,cycle:cycle*rate,length:c.length)};laneCycleSheet=false}
                    }.navigationTitle("Lane cycle").toolbar{Button("Cancel"){laneCycleSheet=false}}
                }
            }
            .sheet(isPresented:$lengthSheet){
                NavigationStack{
                    Form{
                        Text("Length uses the selected step resolution. Shortening trims the draft. Preview before committing.")
                        Picker("Steps",selection:$desiredLength){ForEach([16,32,64,128],id:\.self){Text("\($0)").tag($0)}}
                            .pickerStyle(.segmented)
                        Button("Apply length"){resize(desiredLength*rate);lengthSheet=false}
                    }.navigationTitle("Pattern length").toolbar{Button("Cancel"){lengthSheet=false}}
                }
            }
            .confirmationDialog("Clear the selected lane on this page?",isPresented:$confirmClear,titleVisibility:.visible){
                Button("Clear lane",role:.destructive){let start=pageStart,end=pageEnd;commit{c in c.notes.removeAll{$0.key==lane && (start..<end).contains($0.tick)}}}
            }
    }
    private var previewControls:some View {
        HStack(spacing:4){
            Button(studio.playing || studio.preparingStretch ? "Stop":"Preview",systemImage:studio.playing || studio.preparingStretch ? "stop.fill":"play.fill"){
                if studio.playing || studio.preparingStretch{studio.stopTrackSong()}else{studio.previewSteps(clip.id)}
            }.buttonStyle(FXButtonStyle(active:studio.stepPreviewID==clip.id))
            if hasDraft{
                Button("Commit",systemImage:"checkmark"){
                    if studio.commitSteps(clip.id){undo=[];redo=[];selected=[]}
                }.buttonStyle(FXButtonStyle(active:true)).disabled(!writable)
                Button("Discard"){showDiscard=true}.buttonStyle(FXButtonStyle())
                    .confirmationDialog("Discard your uncommitted changes?",isPresented:$showDiscard,titleVisibility:.visible){
                        Button("Discard draft",role:.destructive){
                            studio.discardSteps(clip.id);undo=[];redo=[];selected=[];clampPage()
                        }
                    }
            }
        }.fixedSize(horizontal:true,vertical:false)
    }
    private var toolbar:some View {
        ScrollView(.horizontal,showsIndicators:false){
            HStack(spacing:4){
                previewControls
                Text(current.name).font(.caption.bold()).lineLimit(1)
                Button{page=max(0,page-1);follow=false;cursor=pageStart}label:{Image(systemName:"chevron.left")}.buttonStyle(FXButtonStyle()).disabled(page==0)
                Text("\(page+1)/\(pageCount)").font(.system(size:11,design:.monospaced))
                Button{page=min(pageCount-1,page+1);follow=false;cursor=pageStart}label:{Image(systemName:"chevron.right")}.buttonStyle(FXButtonStyle()).disabled(page+1>=pageCount)
                Menu(config.rate.title){ForEach(StepRate.allCases){r in Button(r.title){commit{c in var s=c.stepSettings ?? StepSequencerSettings();s.rate=r;c.stepSettings=s};clampPage()}}}
                    .buttonStyle(FXButtonStyle()).disabled(!writable)
                Button("\((current.length+rate-1)/rate) steps"){desiredLength=[16,32,64,128].min(by:{abs($0-(current.length+rate-1)/rate)<abs($1-(current.length+rate-1)/rate)}) ?? 16;lengthSheet=true}.buttonStyle(FXButtonStyle()).disabled(!writable || studio.playing)
                Button(follow ? "Follow":"Follow off"){follow.toggle()}.buttonStyle(FXButtonStyle(active:follow))
                Button(mode.rawValue){mode=mode == .draw ? .select:.draw;selected=[]}.buttonStyle(FXButtonStyle(active:mode == .select))
                Button(recordSteps ? "Step in ON":"Step in",systemImage:"record.circle"){
                    recordSteps.toggle();if recordSteps{showKeys=true;follow=false}
                }.buttonStyle(FXButtonStyle(active:recordSteps)).disabled(!writable)
                if recordSteps{
                    Button(autoAdvance ? "Advance":"Chord"){autoAdvance.toggle()}.buttonStyle(FXButtonStyle(active:autoAdvance))
                    Button("Next"){advance()}.buttonStyle(FXButtonStyle())
                }
                Button(showKeys ? "Hide keys":"Keys"){showKeys.toggle()}.buttonStyle(FXButtonStyle(active:showKeys))
                if melodic{
                    Button("Oct −"){octave=max(0,octave-1)}.buttonStyle(FXButtonStyle())
                    Button("Oct +"){octave=min(8,octave+1)}.buttonStyle(FXButtonStyle())
                }
                Button("Arp",systemImage:"waveform.path"){arpSheet=true}.buttonStyle(FXButtonStyle()).disabled(!writable)
                Menu("Tools"){
                    Button("Generate rhythm"){rhythmSheet=true}
                    Button("Repeat lane cycle"){cycle=min(3,max(1,(current.length+rate-1)/rate));laneCycleSheet=true}
                    Menu("Swing"){
                        ForEach([50,54,58,62,66,70,75],id:\.self){v in Button("\(v)%"){commit{c in var s=c.stepSettings ?? StepSequencerSettings();s.swing=v;c.stepSettings=s}}}
                        Button("Track default"){commit{c in var s=c.stepSettings ?? StepSequencerSettings();s.swing=nil;c.stepSettings=s}}
                    }
                    Button("Select lane on page"){selected=Set(scopedNotes.map(\.id));mode = .select}
                    Button("Select page"){selected=Set(current.notes.filter{(pageStart..<pageEnd).contains($0.tick)}.map(\.id));mode = .select}
                    Button("Copy"){shareClipboard=selectedNotes.isEmpty ? scopedNotes:selectedNotes}
                    Button("Paste at cursor"){paste()}
                    Button("Duplicate page"){duplicatePage()}
                    Button("Shift lane right"){rotate(1)}
                    Button("Shift lane left"){rotate(-1)}
                    Button("Humanise"){humanise()}
                    Button("Clear lane on page",role:.destructive){confirmClear=true}
                }.buttonStyle(FXButtonStyle()).disabled(!writable)
                Button{recall(false)}label:{Image(systemName:"arrow.uturn.backward")}.buttonStyle(FXButtonStyle()).disabled(undo.isEmpty || !writable)
                Button{recall(true)}label:{Image(systemName:"arrow.uturn.forward")}.buttonStyle(FXButtonStyle()).disabled(redo.isEmpty || !writable)
            }.padding(.horizontal,3)
        }.frame(height:34)
    }
    private var inspector:some View {
        ScrollView(.horizontal,showsIndicators:false){
            HStack(spacing:4){
                Text(selectedNotes.isEmpty ? "\(label(lane)) · NEW":"\(selectedNotes.count) selected").font(.system(size:10,weight:.bold)).frame(minWidth:68)
                dial("Vel",get:{selectedNotes.first?.velocity ?? velocity},set:{v in if selectedNotes.isEmpty{velocity=v}else{editSelected{$0.velocity=v}}},range:0.01...1,format:{String(Int(($0*127).rounded()))})
                dial("Chance",get:{Double(selectedNotes.first?.chancePercent ?? chance)},set:{v in if selectedNotes.isEmpty{chance=Int(v.rounded())}else{editSelected{$0.probability=Int(v.rounded())}}},range:0...100,format:{String(Int($0))+"%"})
                dial("Length",get:{Double(selectedNotes.first?.length ?? length)},set:{v in if selectedNotes.isEmpty{length=Int(v.rounded())}else{editSelected{n in n.length=min(current.length-n.tick,Int(v.rounded()));if isSample{n.gateSample=true};if n.region?.timing.fitted==true{n.region?.fit = .note}}}},range:1...Double(max(2,min(current.length,128))),format:{String(Int($0))+"×1/16"})
                dial("Ratchet",get:{Double(selectedNotes.first?.repeatCount ?? ratchets)},set:{v in if selectedNotes.isEmpty{ratchets=Int(v.rounded())}else{editSelected{$0.ratchets=Int(v.rounded())}}},range:1...8,format:{String(Int($0))+"×"})
                dial("Shift",get:{selectedNotes.first?.shiftMS ?? micro},set:{v in if selectedNotes.isEmpty{micro=v.rounded()}else{editSelected{$0.microShiftMS=v.rounded()}}},range:-60...60,format:{String(format:"%+.0f ms",$0)})
                dial("Gate",get:{Double(selectedNotes.first?.gatePercent ?? gate)},set:{v in if selectedNotes.isEmpty{gate=Int(v.rounded())}else{editSelected{$0.gatePercent=Int(v.rounded());if isSample{$0.gateSample=true}}}},range:5...100,format:{String(Int($0))+"%"})
                if isSample && !selectedNotes.isEmpty{
                    Button(selectedNotes.allSatisfy{$0.gateSample==true} ? "Gate":"Tail"){let state = !selectedNotes.allSatisfy{$0.gateSample==true};editSelected{$0.gateSample=state}}.buttonStyle(FXButtonStyle())
                    dial("Pitch",get:{Double(selectedNotes.first?.pitchOffset ?? 0)},set:{v in editSelected{$0.pitchOffset=Int(v.rounded())}},range:-24...24,format:{String(format:"%+.0f st",$0)})
                    Button("Reverse"){let enabled = !selectedNotes.allSatisfy{effectiveReverse($0)};editSelected{$0.reverseOverride=enabled}}.buttonStyle(FXButtonStyle(active:selectedNotes.allSatisfy{effectiveReverse($0)}))
                }
                if !selectedNotes.isEmpty{
                    Button("Delete",systemImage:"trash"){let ids=selected;commit{$0.notes.removeAll{ids.contains($0.id)}};selected=[]}.buttonStyle(FXButtonStyle())
                    Button("Deselect"){selected=[]}.buttonStyle(FXButtonStyle())
                }
            }.padding(.horizontal,3)
        }.frame(height:42).background(Paint.panel).disabled(!writable)
    }
    private func dial(_ name:String,get:@escaping()->Double,set:@escaping(Double)->Void,range:ClosedRange<Double>,format:@escaping(Double)->String)->some View {
        let span=range.upperBound-range.lowerBound
        return DeskDial(label:name,valueText:format(get()),value:Binding(get:{min(1,max(0,(get()-range.lowerBound)/span))},set:{set(range.lowerBound+$0*span)}),
            compact:true,onEditingChanged:{active in
                if active && !editingControl{snapshot()}
                editingControl=active
            },entryScale:.linear(range)).frame(width:86)
    }
    private func grid(playhead:Double?)->some View {
        GeometryReader{geo in
            let labelWidth:CGFloat=track.kind == .drumRack ? 101:76
            let step=max(15,(geo.size.width-labelWidth-35)/16)
            let height:CGFloat=track.kind == .oneShot ? max(36,min(78,geo.size.height-24)):32
            ScrollView(.vertical){
                LazyVStack(alignment:.leading,spacing:2,pinnedViews:[.sectionHeaders]){
                    Section{
                        ForEach(keys,id:\.self){key in
                            HStack(spacing:2){
                                Button{
                                    lane=key;preview(key)
                                }label:{
                                    Text(label(key)).font(.system(size:10,weight:.semibold)).lineLimit(1)
                                        .frame(width:labelWidth,height:height,alignment:.leading).padding(.leading,3)
                                        .background(lane==key ? Paint.raised:Paint.panel)
                                }.buttonStyle(.plain)
                                ForEach(0..<16,id:\.self){i in
                                    let tick=pageStart+i*rate
                                    let notes=notesAt(key,tick)
                                    let exact=notes.filter{$0.tick==tick}
                                    let isSelected=notes.contains{selected.contains($0.id)}
                                    let playing=playhead.map{$0>=Double(tick) && $0<Double(tick+rate)} ?? false
                                    Button{tap(key,tick)}label:{
                                        cell(notes:notes,exact:exact,isSelected:isSelected,playing:playing,index:i)
                                            .frame(width:step,height:height)
                                    }.buttonStyle(.plain).disabled(tick>=current.length || !writable)
                                        .accessibilityLabel("\(label(key)), step \(tick/rate+1), \(notes.isEmpty ? "empty":"\(notes.count) events")")
                                        .contextMenu{
                                            Button("Select step"){selectCell(key,tick)}
                                            Button("Preview"){preview(key)}
                                        }
                                }
                            }
                        }
                    }header:{
                        HStack(spacing:2){
                            Text("LANE").font(.system(size:9,weight:.bold)).frame(width:labelWidth,alignment:.leading).padding(.leading,3)
                            ForEach(0..<16,id:\.self){i in
                                let tick=pageStart+i*rate
                                Button{cursor=tick;follow=false}label:{
                                    Text("\(tick/rate+1)").font(.system(size:9,design:.monospaced))
                                        .frame(width:step,height:18)
                                        .background(cursor==tick ? Paint.wave.opacity(0.45):Paint.ground)
                                }.buttonStyle(.plain).disabled(tick>=current.length)
                            }
                        }.background(Paint.ground)
                    }
                }
            }
        }
    }
    private func cell(notes:[SongNote],exact:[SongNote],isSelected:Bool,playing:Bool,index:Int)->some View{
        let note=notes.first
        let color=Paint.clip(track.strip)
        return ZStack{
            RoundedRectangle(cornerRadius:3).fill(note==nil ? (index/4%2==0 ? Paint.raised:Paint.panel):color.opacity(0.35+0.65*(note?.velocity ?? 0)))
            if let note {
                VStack(spacing:1){
                    Text(note.repeatCount>1 ? "\(note.repeatCount)×":exact.isEmpty ? "·":"").font(.system(size:9,weight:.bold))
                    if note.chancePercent<100{Text("\(note.chancePercent)%").font(.system(size:8,design:.monospaced))}
                }.foregroundStyle(.white)
            }
            if isSelected || playing{RoundedRectangle(cornerRadius:3).strokeBorder(playing ? .white:Paint.wave,lineWidth:2)}
        }
    }
    private func label(_ k:Int)->String{
        if melodic{return Studio.noteName(k)}
        if track.kind == .drumRack,let strip=track.renderStrip(k){return "\(k+1) "+studio.padTitle(strip)}
        return track.kind == .chops ? "Chop \(k+1)":"Hit"
    }
    private func notesAt(_ k:Int,_ t:Int)->[SongNote]{
        guard t<current.length else{return []}
        return current.notes.filter{$0.key==k && (t..<min(current.length,t+rate)).contains($0.tick)}
    }
    private func selectCell(_ k:Int,_ t:Int){
        lane=k;cursor=t;follow=false
        let ids=Set(notesAt(k,t).map(\.id))
        if ids.isSubset(of:selected){selected.subtract(ids)}else{selected.formUnion(ids)}
    }
    private func tap(_ key:Int,_ tick:Int){
        guard tick<current.length else{return}
        lane=key;cursor=tick;follow=false
        if mode == .select {selectCell(key,tick);return}
        let exact=current.notes.filter{$0.key==key && $0.tick==tick}
        if !exact.isEmpty{
            let ids=Set(exact.map(\.id));commit{$0.notes.removeAll{ids.contains($0.id)}}
            selected.subtract(ids)
        }else if let n=make(key:key,tick:tick,velocity:velocity){
            if commit({$0.notes.append(n)}) {selected=[n.id];preview(key)}
        }
    }
    private func make(key:Int,tick:Int,velocity:Double)->SongNote? {
        guard var n=studio.makeSongNote(track:track,key:key,tick:tick,length:min(length,current.length-tick),velocity:velocity,clip:current) else{studio.message="Load a sample or chop before adding hits.";return nil}
        n.probability=chance;n.ratchets=ratchets;n.microShiftMS=micro;n.gatePercent=gate
        if isSample {n.gateSample=gate<100 || length>1}
        TrackSong.applyTiming(&n,clipLength:current.length)
        return n
    }
    private func preview(_ key:Int){
        guard let token=studio.auditionSongNote(track:track.id,key:key,clipID:clip.id) else{return}
        DispatchQueue.main.asyncAfter(deadline:.now()+0.14){studio.releaseSongNote(track:track.id,key:key,token:token)}
    }
    private func effectiveReverse(_ n:SongNote)->Bool{
        n.reverseOverride ?? (track.kind == .drumRack ? track.renderStrip(n.key).map{studio.session.pads[$0].reverse} ?? false:n.region?.reverse ?? false)
    }
    private func snapshot(){undo.append(current);if undo.count>40{undo.removeFirst()};redo=[]}
    @discardableResult private func commit(_ edit:(inout SongClip)->Void)->Bool{
        guard writable else{return false}
        let old=current;var c=old;edit(&c)
        guard studio.stageSteps(c) else{return false}
        if !editingControl{undo.append(old);if undo.count>40{undo.removeFirst()};redo=[]}
        return true
    }
    private func recall(_ forward:Bool){
        guard let target=(forward ? redo.last:undo.last) else{return}
        let old=current
        guard studio.stageSteps(target) else{return}
        if forward{_ = redo.popLast();undo.append(old)}else{_ = undo.popLast();redo.append(old)}
        clampPage()
    }
    private func editSelected(_ edit:(inout SongNote)->Void){
        let ids=selected
        commit{c in let total=c.length;for i in c.notes.indices where ids.contains(c.notes[i].id){edit(&c.notes[i]);TrackSong.applyTiming(&c.notes[i],clipLength:total)}}
    }
    private func clampPage(){page=min(pageCount-1,max(0,page));cursor=min(current.length-1,max(0,cursor))}
    private func advance(){cursor=(cursor+rate)%current.length;page=cursor/pageSize}
    private func installInput(){
        if recordSteps{studio.stepInput={id,key,v in if id==track.id{enter(key,velocity:v)}}}else{studio.stepInput=nil}
    }
    private func enter(_ key:Int,velocity:Double){
        guard writable,recordSteps,(0..<current.length).contains(cursor),track.kind != .drumRack || (0..<16).contains(key), track.kind != .oneShot || key==0 else{return}
        guard let n=make(key:key,tick:cursor,velocity:velocity) else{return}
        if commit({c in c.notes.removeAll{$0.key==key && $0.tick==cursor};c.notes.append(n)}){
            lane=key;selected=[n.id];if autoAdvance{advance()}
        }
    }
    private func resize(_ size:Int){
        if commit({c in
            c.length=size
            c.notes=c.notes.compactMap{n in
                guard n.tick<size else{return nil};var v=n;v.length=min(v.length,size-v.tick);TrackSong.applyTiming(&v,clipLength:size);return v
            }
        }){clampPage()}
    }
    private func paste(){
        guard let first=shareClipboard.map(\.tick).min() else{return}
        let start=cursor,source=shareClipboard
        commit{c in
            for event in source{
                var n=event;n.id=UUID();n.tick=start+event.tick-first
                guard n.tick<c.length,!c.notes.contains(where:{$0.key==n.key && $0.tick==n.tick}) else{continue}
                n.length=min(n.length,c.length-n.tick);c.notes.append(n)
            }
        }
    }
    private func duplicatePage(){
        guard pageEnd<current.length else{studio.message="Extend the pattern before duplicating a page.";return}
        let source=current.notes.filter{(pageStart..<pageEnd).contains($0.tick)},offset=pageSize
        commit{c in for event in source{
            var n=event;n.id=UUID();n.tick += offset
            guard n.tick<c.length,!c.notes.contains(where:{$0.key==n.key && $0.tick==n.tick}) else{continue}
            n.length=min(n.length,c.length-n.tick);c.notes.append(n)
        }}
    }
    private func rotate(_ amount:Int){
        let start=pageStart,end=pageEnd,k=lane,span=end-start
        guard span>0 else{return}
        commit{c in for i in c.notes.indices where c.notes[i].key==k && (start..<end).contains(c.notes[i].tick){
            let t=c.notes[i].tick-start
            c.notes[i].tick=start+((t+amount*rate)%span+span)%span
            c.notes[i].length=min(c.notes[i].length,c.length-c.notes[i].tick)
        }}
    }
    private func humanise(){
        let ids=selected.isEmpty ? Set(scopedNotes.map(\.id)):selected
        commit{c in for i in c.notes.indices where ids.contains(c.notes[i].id){
            c.notes[i].velocity=min(1,max(0.01,c.notes[i].velocity+Double.random(in:-0.08...0.08)))
            c.notes[i].microShiftMS=min(60,max(-60,c.notes[i].shiftMS+Double.random(in:-10...10)))
        }}
    }
    private func generateRhythm(_ style:StepRhythm,_ pulses:Int,_ rotation:Int,_ density:Int){
        let count=max(1,(pageEnd-pageStart+rate-1)/rate)
        let mask=style == .euclidean ? StepTools.euclidean(steps:count,pulses:pulses,rotation:rotation):(0..<count).map{_ in Int.random(in:0..<100)<density}
        let start=pageStart,end=pageEnd,k=lane
        let events=mask.enumerated().compactMap{i,on in on && start+i*rate<end ? make(key:k,tick:start+i*rate,velocity:velocity):nil}
        if !mask.contains(true) || !events.isEmpty{commit{c in c.notes.removeAll{$0.key==k && (start..<end).contains($0.tick)};c.notes += events}}
    }
    private var initialArp:StepArpSettings{
        if let saved=config.arp{return saved}
        var s=StepArpSettings();s.rate=config.rate
        let notes=selectedNotes.isEmpty ? current.notes.filter{$0.tick==cursor}:selectedNotes
        let ks=Array(Set(notes.map(\.key))).sorted()
        s.keys=ks.isEmpty ? (melodic ? [lane,min(127,lane+4),min(127,lane+7)]:[lane]):ks
        return s
    }
    private func applyArp(_ settings:StepArpSettings,whole:Bool){
        let range=whole ? (0..<current.length):(pageStart..<pageEnd)
        let events=StepTools.arp(settings,range:range,melodic:melodic)
        guard events.count<=8192 else{studio.message="The arpeggio exceeds the part's event limit. Shorten it or reduce the chord size.";return}
        var generated=[SongNote]()
        for e in events{
            guard var n=studio.makeSongNote(track:track,key:e.key,tick:e.tick,length:e.length,velocity:e.velocity,clip:current) else{
                studio.message="Load all selected samples before generating the arpeggio.";return
            }
            n.probability=e.chance;n.microShiftMS=e.shift;n.ratchets=e.ratchets;n.gatePercent=e.gate
            if isSample{n.gateSample=true}
            TrackSong.applyTiming(&n,clipLength:current.length);generated.append(n)
        }
        let affected=Set(settings.keys)
        commit{c in
            c.notes.removeAll{range.contains($0.tick) && (melodic || affected.contains($0.key))}
            c.notes += generated
            var s=c.stepSettings ?? StepSequencerSettings();s.arp=settings;c.stepSettings=s
        }
    }
}
private struct RhythmGeneratorSheet:View {
    let maxSteps:Int,apply:(StepRhythm,Int,Int,Int)->Void
    @Environment(\.dismiss) private var dismiss
    @State private var style=StepRhythm.euclidean
    @State private var pulses=4
    @State private var rotation=0
    @State private var density=50
    var body:some View {
        NavigationStack{
            Form{
                Text("Changes only this lane on the draft page. Preview in Steps, then Commit or Discard.")
                Picker("Generator",selection:$style){ForEach(StepRhythm.allCases){Text($0.rawValue).tag($0)}}
                if style == .euclidean {
                    Stepper("Pulses · \(min(pulses,maxSteps))",value:$pulses,in:0...max(4,maxSteps))
                    Stepper("Rotation · \(rotation)",value:$rotation,in:0...max(1,maxSteps-1))
                    HStack(spacing:3){ForEach(Array(StepTools.euclidean(steps:maxSteps,pulses:pulses,rotation:rotation).enumerated()),id:\.offset){item in
                        RoundedRectangle(cornerRadius:3).fill(item.element ? Paint.wave:Paint.raised).frame(height:24)
                    }}
                }else{Stepper("Density · \(density)%",value:$density,in:0...100,step:5)}
                Button("Generate"){apply(style,pulses,rotation,density);dismiss()}
            }.navigationTitle("Rhythm generator").toolbar{Button("Cancel"){dismiss()}}
        }
    }
}
private struct StepArpSheet:View {
    @State var settings:StepArpSettings
    let melodic:Bool,availableKeys:[Int],keyLabel:(Int)->String,apply:(StepArpSettings,Bool)->Void
    @Environment(\.dismiss) private var dismiss
    @State private var whole=false
    @State private var confirm=false
    @State private var root=60
    var body:some View{
        NavigationStack{
            Form{
                Section("Notes · tap to add or remove"){
                    if melodic{
                        Picker("Root",selection:$root){ForEach(24...96,id:\.self){n in Text(Studio.noteName(n)).tag(n)}}
                        Menu("Chord presets"){
                            Button("Major"){chord([0,4,7])};Button("Minor"){chord([0,3,7])}
                            Button("Major 7"){chord([0,4,7,11])};Button("Minor 7"){chord([0,3,7,10])}
                            Button("Dominant 7"){chord([0,4,7,10])};Button("Sus 4"){chord([0,5,7])}
                            Button("Octaves"){chord([0,12])}
                        }
                    }
                    ScrollView(.horizontal,showsIndicators:true){
                        HStack(spacing:3){ForEach(melodic ? Array(max(0,root-12)...min(127,root+24)):availableKeys,id:\.self){k in
                            Button(keyLabel(k)){if settings.keys.contains(k){settings.keys.removeAll{$0==k}}else{settings.keys.append(k)}}
                                .buttonStyle(FXButtonStyle(active:settings.keys.contains(k)))
                        }}
                    }.frame(height:38)
                    Text(settings.keys.map(keyLabel).joined(separator:" · ")).font(.caption)
                    Button("Clear notes"){settings.keys=[]}
                }
                Section("Arpeggiator"){
                    Picker("Mode",selection:$settings.order){ForEach(ArpOrder.allCases){Text($0.rawValue).tag($0)}}
                    Picker("Rate",selection:$settings.rate){ForEach(StepRate.allCases){Text($0.title).tag($0)}}
                    if melodic{Stepper("Octaves · \(settings.octaves)",value:$settings.octaves,in:1...4)}
                    Stepper("Gate · \(settings.gate)%",value:$settings.gate,in:5...100,step:5)
                    Stepper("Ratchets · \(settings.ratchets)",value:$settings.ratchets,in:1...8)
                    HStack(spacing:3){ForEach(0..<16,id:\.self){i in
                        Button{settings.mask[i].toggle()}label:{RoundedRectangle(cornerRadius:3).fill(settings.mask[i] ? Paint.wave:Paint.raised).frame(height:22)}
                            .buttonStyle(.plain).accessibilityLabel("Arp step \(i+1), \(settings.mask[i] ? "on":"rest")")
                    }}
                }
                Section("Expression & randomisation"){
                    Stepper("Velocity · \(settings.velocity)",value:$settings.velocity,in:1...127)
                    Stepper("Velocity variation · ±\(settings.velocityVariation)",value:$settings.velocityVariation,in:0...63)
                    Stepper("Density · \(settings.density)%",value:$settings.density,in:0...100,step:5)
                    Stepper("Playback chance · \(settings.chance)%",value:$settings.chance,in:0...100,step:5)
                    Stepper("Timing variation · ±\(settings.timingVariation) ms",value:$settings.timingVariation,in:0...60)
                    Button("Randomise rests",systemImage:"shuffle"){settings.mask=(0..<16).map{_ in Bool.random()};if !settings.mask.contains(true){settings.mask[0]=true}}
                    Button("Re-roll random seed",systemImage:"dice"){settings.seed=UInt64.random(in:1...UInt64.max)}
                    Button("Randomise arp parameters",systemImage:"shuffle"){
                        settings.seed=UInt64.random(in:1...UInt64.max);settings.order=ArpOrder.allCases.randomElement() ?? .random
                        settings.rate=StepRate.allCases.randomElement() ?? .sixteenth
                        settings.gate=Int.random(in:5...20)*5;settings.octaves=melodic ? Int.random(in:1...3):1
                        settings.density=Int.random(in:12...20)*5;settings.velocityVariation=Int.random(in:0...24)
                        settings.timingVariation=Int.random(in:0...15);settings.ratchets=Int.random(in:1...3)
                    }
                }
                Section("Write to part"){
                    Toggle("Replace entire part (otherwise current page)",isOn:$whole)
                    Text("Generate creates a draft in Steps. Tap Preview to hear it, then Commit or Discard.").font(.caption)
                    Button("Generate arpeggio"){confirm=true}.disabled(settings.keys.isEmpty)
                }
            }.navigationTitle("Light Arp")
                .toolbar{Button("Cancel"){dismiss()}}
                .onAppear{root=min(96,max(24,settings.keys.first ?? 60))}
                .confirmationDialog("Replace notes in the draft range?",isPresented:$confirm,titleVisibility:.visible){
                    Button("Generate"){apply(settings,whole);dismiss()}
                    Button("Cancel",role:.cancel){}
                }message:{Text(melodic ? "Replaces instrument notes. Undo is available.":"Replaces hits only on selected sample lanes.")}
        }
    }
    private func chord(_ intervals:[Int]){settings.keys=intervals.map{min(127,root+$0)}}
}
