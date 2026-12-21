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
    @ObservedObject var focus:PatternFocus
    @AppStorage(DrumLaneOrder.preference) private var drumOrder:DrumLaneOrder = .bottomFirst
    private var octave:Int{get{focus.octave} nonmutating set{focus.octave=newValue}}
    private var lane:Int{get{focus.lane} nonmutating set{focus.lane=newValue}}
    private var cursor:Int{get{focus.tick} nonmutating set{focus.tick=newValue}}
    private var selected:Set<UUID>{get{focus.selected} nonmutating set{focus.selected=newValue}}
    @State private var mode=StepGestureMode.draw
    private var follow:Bool{get{focus.follow} nonmutating set{focus.follow=newValue}}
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
    @State private var generator:PhraseTool?
    @State private var generatorBase:SongClip?
    @State private var showEntry=false
    @State private var moreControls=false
    @State private var confirmClear=false
    @State private var editingControl=false
    private var hasDraft:Bool{studio.stepDraft(clip.id) != nil}
    private var current:SongClip{studio.editorPart(clip.id) ?? clip}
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
    // Only the vertical grid follows the display preference.
    private var gridKeys:[Int]{track.kind == .drumRack ? drumOrder.keys:keys}
    private var selectedNotes:[SongNote]{current.notes.filter{selected.contains($0.id)}}
    private var scopedNotes:[SongNote]{current.notes.filter{$0.key==lane && (pageStart..<pageEnd).contains($0.tick)}}
    var body:some View {
        Group {
            if let tool=generator,let base=generatorBase {
                PhraseDesk(studio:studio,part:base,tool:tool,melodic:melodic,keys:keys,lane:lane,
                    start:pageStart,end:pageEnd,rate:config.rate,label:label,initial:initialArp,
                    apply:{settings,whole,cycle in generate(settings,whole:whole,cycle:cycle,base:base,tool:tool)},
                    close:{accept in finishGenerator(accept,base:base)})
            }else{editorBody}
        }
        .onAppear{
            focus.reconcile(current)
            if !selected.isEmpty {mode = .select}
            page=focus.visibleTick(length:current.length,playhead:studio.stepPlayhead(clip.id))/pageSize
            installInput()
        }
        .onDisappear{studio.stepInput=nil}
        .onChange(of:recordSteps){_,_ in installInput()}
        .onChange(of:phase){_,next in if next == .active{installInput()}}
        .onChange(of:current.length){_,_ in clampPage()}
        .onChange(of:current.notes.map(\.id)){_,ids in selected.formIntersection(ids)}
    }
    private var editorBody:some View {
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
        }
            .confirmationDialog("Clear the selected lane on this page?",isPresented:$confirmClear,titleVisibility:.visible){
                Button("Clear lane",role:.destructive){let start=pageStart,end=pageEnd;commit{c in c.notes.removeAll{$0.key==lane && (start..<end).contains($0.tick)}}}
            }
    }
    private var previewControls:some View {
        HStack(spacing:4) {
            DraftPreviewButton(studio:studio,clipID:clip.id)
            if hasDraft {
                PatternDraftControls(studio:studio,clipID:clip.id){
                    undo=[];redo=[];focus.reconcile(current);clampPage()
                }
            }else{
                Text(mode == .draw ? "Tap to draft":"Select hits").font(.system(size:11,weight:.medium)).foregroundStyle(.secondary)
            }
        }.fixedSize(horizontal:true,vertical:false)
    }
    private func openGenerator(_ tool:PhraseTool){
        generatorBase=current;generator=tool;follow=false
        studio.stepInput=nil
    }
    private func finishGenerator(_ accept:Bool,base:SongClip){
        if accept{
            undo.append(base);if undo.count>40{undo.removeFirst()};redo=[]
        }else if !studio.stageSteps(base){return}
        generator=nil;generatorBase=nil;installInput()
    }
    private var toolbar:some View {
        PatternToolbar {
            previewControls
            Button(mode.rawValue,systemImage:mode == .draw ? "pencil":"selection.pin.in.out"){
                mode=mode == .draw ? .select:.draw;selected=[]
            }.buttonStyle(FXButtonStyle(active:mode == .select))
                .accessibilityHint(mode == .draw ? "Switch to selecting hits":"Switch to drawing hits")
            Button{page=max(0,page-1);follow=false;cursor=pageStart}label:{Image(systemName:"chevron.left")}.buttonStyle(FXButtonStyle()).disabled(page==0)
            Text("\(page+1)/\(pageCount)").font(.system(size:11,design:.monospaced))
            Button{page=min(pageCount-1,page+1);follow=false;cursor=pageStart}label:{Image(systemName:"chevron.right")}.buttonStyle(FXButtonStyle()).disabled(page+1>=pageCount)
            Spacer(minLength:0)
            if showEntry {
                entryControls
            }else{
                Button("Arp",systemImage:"waveform.path"){openGenerator(.arp)}.buttonStyle(FXButtonStyle()).disabled(!writable)
                Button("Rhythm"){openGenerator(.rhythm)}.buttonStyle(FXButtonStyle()).disabled(!writable)
                tools
            }
            Button(showEntry ? "Back":"Input"){showEntry.toggle()}.buttonStyle(FXButtonStyle(active:showEntry))
        }.padding(.horizontal,3).frame(height:34)
    }
    private var entryControls:some View{
        HStack(spacing:3){
            Menu(config.rate.title){
                ForEach(StepRate.allCases){r in
                    Button(r.title){commit{c in var s=c.stepSettings ?? StepSequencerSettings();s.rate=r;c.stepSettings=s};clampPage()}
                }
                Toggle("Follow playhead",isOn:$focus.follow)
                if melodic{
                    Menu("Octave"){ForEach(0...8,id:\.self){v in Button("C\(v)"){octave=v}}}
                }
            }.buttonStyle(FXButtonStyle()).disabled(!writable)
            Button("Step in",systemImage:"record.circle"){
                recordSteps.toggle();if recordSteps{showKeys=true;follow=false}
            }.buttonStyle(FXButtonStyle(active:recordSteps)).disabled(!writable)
            if recordSteps{
                Button(autoAdvance ? "Advance":"Chord"){autoAdvance.toggle()}.buttonStyle(FXButtonStyle(active:autoAdvance))
                Button("Next"){advance()}.buttonStyle(FXButtonStyle())
            }else{
                Button("Keys"){showKeys.toggle()}.buttonStyle(FXButtonStyle(active:showKeys))
            }
        }
    }
    private var tools:some View {
        HStack(spacing:3){
                Menu("Tools"){
                    Button("Lane cycle"){openGenerator(.cycle)}
                    Menu("Pattern length"){
                        ForEach([16,32,64,128],id:\.self){n in Button("\(n) steps"){resize(n*rate)}}
                    }.disabled(studio.playing && !studio.jamPlayback)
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
        }
    }
    private var inspector:some View {
        HStack(spacing:4){
            Button(moreControls ? "Main":"More"){moreControls.toggle()}.buttonStyle(FXButtonStyle(active:moreControls))
            Group{
                Text(selectedNotes.isEmpty ? "\(label(lane)) · NEW":"\(selectedNotes.count) selected").font(.system(size:10,weight:.bold)).frame(minWidth:68)
                if !moreControls{
                dial("Vel",get:{selectedNotes.first?.velocity ?? velocity},set:{v in if selectedNotes.isEmpty{velocity=v}else{editSelected{$0.velocity=v}}},range:0.01...1,format:{String(Int(($0*127).rounded()))})
                dial("Chance",get:{Double(selectedNotes.first?.chancePercent ?? chance)},set:{v in if selectedNotes.isEmpty{chance=Int(v.rounded())}else{editSelected{$0.probability=Int(v.rounded())}}},range:0...100,format:{String(Int($0))+"%"})
                dial("Length",get:{Double(selectedNotes.first?.length ?? length)},set:{v in if selectedNotes.isEmpty{length=Int(v.rounded())}else{editSelected{n in n.length=min(current.length-n.tick,Int(v.rounded()));if isSample{n.gateSample=true};if n.region?.timing.fitted==true{n.region?.fit = .note}}}},range:1...Double(max(2,min(current.length,128))),format:{String(Int($0))+"×1/16"})
                dial("Ratchet",get:{Double(selectedNotes.first?.repeatCount ?? ratchets)},set:{v in if selectedNotes.isEmpty{ratchets=Int(v.rounded())}else{editSelected{$0.ratchets=Int(v.rounded())}}},range:1...8,format:{String(Int($0))+"×"})
                }else{
                dial("Shift",get:{selectedNotes.first?.shiftMS ?? micro},set:{v in if selectedNotes.isEmpty{micro=v.rounded()}else{editSelected{$0.microShiftMS=v.rounded()}}},range:-60...60,format:{String(format:"%+.0f ms",$0)})
                dial("Gate",get:{Double(selectedNotes.first?.gatePercent ?? gate)},set:{v in if selectedNotes.isEmpty{gate=Int(v.rounded())}else{editSelected{$0.gatePercent=Int(v.rounded());if isSample{$0.gateSample=true}}}},range:5...100,format:{String(Int($0))+"%"})
                if isSample && !selectedNotes.isEmpty{
                    Button(selectedNotes.allSatisfy{$0.gateSample==true} ? "Gate":"Tail"){let state = !selectedNotes.allSatisfy{$0.gateSample==true};editSelected{$0.gateSample=state}}.buttonStyle(FXButtonStyle())
                    dial("Pitch",get:{Double(selectedNotes.first?.pitchOffset ?? 0)},set:{v in editSelected{$0.pitchOffset=Int(v.rounded())}},range:-24...24,format:{String(format:"%+.0f st",$0)})
                    Button("Reverse"){let enabled = !selectedNotes.allSatisfy{effectiveReverse($0)};editSelected{$0.reverseOverride=enabled}}.buttonStyle(FXButtonStyle(active:selectedNotes.allSatisfy{effectiveReverse($0)}))
                }
                }
                if !selectedNotes.isEmpty{
                    Button{let ids=selected;commit{$0.notes.removeAll{ids.contains($0.id)}};selected=[]}label:{Image(systemName:"trash")}.buttonStyle(FXButtonStyle()).accessibilityLabel("Delete selection")
                    Button("Deselect"){selected=[]}.buttonStyle(FXButtonStyle())
                }
            }
        }.frame(maxWidth:.infinity).frame(height:42).background(Paint.panel).disabled(!writable)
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
            ScrollViewReader{scroll in
            ScrollView(.vertical){
                LazyVStack(alignment:.leading,spacing:2,pinnedViews:[.sectionHeaders]){
                    Section{
                        ForEach(gridKeys,id:\.self){key in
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
                            }.id(key)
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
            .defaultScrollAnchor(track.kind == .drumRack && drumOrder == .bottomFirst && geo.size.height < 16*(height+2)+18 ? .bottom:.top)
            .onAppear{scroll.scrollTo(lane,anchor:.center)}
            .onChange(of:drumOrder){_,_ in
                if track.kind == .drumRack{scroll.scrollTo(lane,anchor:.center)}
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
        if recordSteps && generator==nil{studio.stepInput={id,key,v in if id==track.id{enter(key,velocity:v)}}}else{studio.stepInput=nil}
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
    private var initialArp:StepArpSettings{
        if let saved=config.arp{return saved}
        var s=StepArpSettings();s.rate=config.rate
        let notes=selectedNotes.isEmpty ? current.notes.filter{$0.tick==cursor}:selectedNotes
        let ks=Array(Set(notes.map(\.key))).sorted()
        s.keys=ks.isEmpty ? (melodic ? [lane,min(127,lane+4),min(127,lane+7)]:[lane]):ks
        return s
    }
    private func generate(_ settings:StepArpSettings,whole:Bool,cycle:Int,base:SongClip,tool:PhraseTool)->Bool{
        var result=base
        if tool == .cycle{
            result.notes=StepTools.repeatLane(base.notes,key:lane,cycle:cycle*rate,length:base.length)
            return studio.stageSteps(result)
        }
        let range=whole ? (0..<base.length):(pageStart..<pageEnd)
        guard !settings.keys.isEmpty else{return studio.stageSteps(base)}
        let events=StepTools.arp(settings,range:range,melodic:melodic)
        guard events.count<=8192 else{studio.message="Shorten the pattern or reduce the chord size.";return false}
        let affected=Set(settings.keys)
        result.notes.removeAll{range.contains($0.tick) && ((melodic && tool == .arp) || affected.contains($0.key))}
        var ids=[Int:UUID]()
        for n in current.notes{ids[n.tick*128+n.key]=n.id}
        for e in events{
            guard var n=studio.makeSongNote(track:track,key:e.key,tick:e.tick,length:e.length,velocity:e.velocity,clip:base) else{
                studio.message="Load all selected samples first.";return false
            }
            if let id=ids[e.tick*128+e.key]{n.id=id}
            n.probability=e.chance;n.microShiftMS=e.shift;n.ratchets=e.ratchets;n.gatePercent=e.gate
            if isSample{n.gateSample=tool == .arp || e.gate<100}
            TrackSong.applyTiming(&n,clipLength:base.length);result.notes.append(n)
        }
        if tool == .arp{
            var config=base.stepSettings ?? StepSequencerSettings()
            config.arp=settings;result.stepSettings=config
        }
        return studio.stageSteps(result)
    }
}

private enum PhraseTool:String {case arp="Light Arp",rhythm="Rhythm",cycle="Lane cycle"}

// Like the FX rack, one narrow control strip owns power and comparison.
// The audible draft is always regenerated from the same pre-edit part.
private struct PhraseDesk:View {
    @ObservedObject var studio:Studio
    let part:SongClip,tool:PhraseTool,melodic:Bool,keys:[Int],lane:Int,start:Int,end:Int,rate:StepRate
    let label:(Int)->String,initial:StepArpSettings
    let apply:(StepArpSettings,Bool,Int)->Bool
    let close:(Bool)->Void
    @State private var settings=StepArpSettings()
    @State private var ready=false
    @State private var enabled=false
    @State private var whole=false
    @State private var root=60
    @State private var bank=0
    @State private var pulses=4
    @State private var rotation=0
    @State private var cycle=3
    @State private var style=StepRhythm.euclidean
    @State private var manual=false
    private var amount:Int{max(1,min(16,(end-start+rate.rawValue-1)/rate.rawValue))}
    private var cycleMax:Int{max(1,min(128,(part.length+rate.rawValue-1)/rate.rawValue))}
    private var gates:[Bool]{
        if tool == .cycle{
            let hits=Set(part.notes.filter{$0.key==lane && $0.tick<cycle*rate.rawValue}.map{$0.tick/rate.rawValue})
            return (0..<16).map{hits.contains($0%cycle)}
        }
        if tool == .arp || manual{return settings.mask}
        let mask:[Bool]
        if style == .euclidean{
            mask=StepTools.euclidean(steps:amount,pulses:pulses,rotation:rotation)
        }else{
            var rng=StepRandom(state:settings.seed)
            mask=(0..<amount).map{_ in Int.random(in:0..<100,using:&rng)<settings.density}
        }
        return (0..<16).map{mask[$0%amount]}
    }
    private var phrase:StepArpSettings{
        var s=settings
        if tool == .rhythm{s.mask=gates;s.density=100}
        return s
    }
    @discardableResult private func sound(_ on:Bool)->Bool{
        guard studio.canEditSteps else{return false}
        if !on || (tool == .arp && settings.keys.isEmpty){
            guard studio.stageSteps(part) else{return false}
            enabled=false
            return !on
        }
        guard apply(phrase,whole,cycle) else{return false}
        enabled=true
        return true
    }
    private func refresh(){if ready{sound(true)}}
    private func load(){
        guard !ready else{return}
        if tool == .arp {
            settings=initial
            root=min(127,max(0,initial.keys.first ?? 60))
            bank=melodic ? root/12:root/16
        }else{
            settings.keys=[lane];settings.rate=rate;settings.gate=100
            settings.velocityVariation=0;settings.density=50
            pulses=min(4,amount);cycle=min(3,cycleMax)
        }
        // Initialising the controls must not overwrite the playing phrase.
        DispatchQueue.main.async{ready=true}
    }
    var body:some View{
        GeometryReader{geo in
            HStack(spacing:5){
                rail.frame(width:geo.size.width<690 ? 90:110)
                VStack(spacing:4){
                    if tool == .arp{
                        arpRow
                        voiceRow(height:max(42,min(88,geo.size.height*0.31)))
                        gateRow
                        keyRow
                    }else if tool == .rhythm{
                        rhythmRow
                        rhythmKnobs(height:max(44,min(90,geo.size.height*0.39)))
                        gateRow
                    }else{
                        cycleControls
                    }
                }.padding(4).frame(maxWidth:.infinity,maxHeight:.infinity).background(Paint.panel)
            }.buttonStyle(FXButtonStyle()).font(.caption).lineLimit(1).minimumScaleFactor(0.7)
        }
        .onAppear{load()}
        .onChange(of:settings){_,_ in refresh()}
        .onChange(of:whole){_,_ in refresh()}
        .onChange(of:pulses){_,_ in manual=false;refresh()}
        .onChange(of:rotation){_,_ in manual=false;refresh()}
        .onChange(of:cycle){_,_ in refresh()}
        .onChange(of:style){_,_ in manual=false;refresh()}
    }
    private var rail:some View{
        VStack(spacing:3){
            Button{sound(!enabled)}label:{
                HStack(spacing:4){
                    Image(systemName:"power").foregroundStyle(enabled ? Paint.mint:Color.secondary)
                    Text(tool.rawValue)
                }.frame(maxWidth:.infinity)
            }.buttonStyle(FXButtonStyle(active:enabled))
             .accessibilityLabel(enabled ? "Bypass and hear original":"Enable and hear generated notes")
            Text(enabled ? "DRAFT":"ORIGINAL").font(.system(size:9,weight:.bold)).foregroundStyle(enabled ? Paint.wave:Color.secondary)
            if !studio.isInPlayback(part.id) {
                Button("Preview"){
                    if sound(true){studio.previewSteps(part.id)}
                }.disabled(!studio.canEditSteps)
            }else{
                Text("Playing").font(.caption2).foregroundStyle(Paint.mint)
            }
            Spacer(minLength:0)
            Button("Keep draft"){
                if sound(true){close(true)}
            }.buttonStyle(FXButtonStyle(active:true)).disabled(!studio.canEditSteps || (tool == .arp && settings.keys.isEmpty))
            Button("Cancel"){close(false)}.disabled(!studio.canEditSteps)
        }.padding(3).background(Paint.panel)
    }
    private var arpRow:some View{
        HStack(spacing:3){
            Menu(settings.order.rawValue){
                ForEach(ArpOrder.allCases){mode in Button(mode.rawValue){settings.order=mode}}
            }.frame(maxWidth:145)
            ForEach(StepRate.allCases){r in Button(r.title){settings.rate=r}.buttonStyle(FXButtonStyle(active:settings.rate==r))}
            Spacer(minLength:0)
            Menu("Randomise",systemImage:"dice"){
                Button("New seed"){settings.seed=UInt64.random(in:1...UInt64.max)}
                Button("Rests"){settings.mask=(0..<16).map{$0==0 || Bool.random()}}
                Button("All steps on"){settings.mask=Array(repeating:true,count:16)}
                Button("Arp settings"){randomise()}
            }
            Button(whole ? "Part":"Page"){whole.toggle()}.buttonStyle(FXButtonStyle(active:whole))
        }
    }
    private func randomise(){
        var s=settings
        s.seed=UInt64.random(in:1...UInt64.max);s.order=ArpOrder.allCases.randomElement() ?? .random
        s.rate=StepRate.allCases.randomElement() ?? .sixteenth
        s.gate=Int.random(in:5...20)*5;s.octaves=melodic ? Int.random(in:1...3):1
        s.density=Int.random(in:12...20)*5;s.velocityVariation=Int.random(in:0...24)
        s.timingVariation=Int.random(in:0...15);s.ratchets=Int.random(in:1...3)
        settings=s
    }
    private func knob(_ name:String,_ value:Binding<Int>,_ upper:Int,_ height:CGFloat,_ lower:Int=0,_ suffix:String="")->some View{
        let span=Double(max(1,upper-lower))
        let range=Double(lower)...Double(max(lower+1,upper))
        return SynthHardwareKnob(label:name,readout:String(value.wrappedValue)+suffix,value:Binding(
            get:{Double(value.wrappedValue-lower)/span},
            set:{v in value.wrappedValue=min(upper,max(lower,lower+Int((v*span).rounded())))}),
            height:height,step:1/span,entryScale:.linear(range,unit:suffix))
            .disabled(upper<=lower)
    }
    private func voiceRow(height:CGFloat)->some View{
        HStack(spacing:3){
            if melodic{knob("Octaves",$settings.octaves,4,height,1)}
            knob("Gate",$settings.gate,100,height,5,"%")
            knob("Repeats",$settings.ratchets,8,height,1)
            knob("Velocity",$settings.velocity,127,height,1)
            knob("Vel ±",$settings.velocityVariation,63,height)
            knob("Time ±",$settings.timingVariation,60,height,0,"ms")
            knob("Density",$settings.density,100,height,0,"%")
            knob("Chance",$settings.chance,100,height,0,"%")
        }
    }
    private var gateRow:some View{
        let mask=gates
        let unit=tool == .arp ? settings.rate.rawValue:rate.rawValue
        let origin=whole || tool == .cycle ? 0:start
        let limit=whole || tool == .cycle ? part.length:end
        return TimelineView(.periodic(from:.now,by:0.06)){_ in
            let tick=studio.stepPlayhead(part.id).map{Int($0)} ?? -1
            let lit=tick>=origin && tick<limit ? ((tick-origin)/unit)%16 : -1
            HStack(spacing:3){
                ForEach(0..<16,id:\.self){i in
                    let active=origin+i*unit<limit
                    Button{
                        var updated=mask;updated[i].toggle();manual=true;settings.mask=updated
                    }label:{
                        Text(String(i+1)).font(.system(size:10,weight:.bold,design:.monospaced))
                            .foregroundStyle(mask[i] ? Color.black:Color.secondary)
                            .frame(maxWidth:.infinity,maxHeight:.infinity)
                            .background(mask[i] ? Paint.wave:(i%4==0 ? Paint.raised:Paint.ground),in:RoundedRectangle(cornerRadius:3))
                            .overlay(RoundedRectangle(cornerRadius:3).strokeBorder(lit==i ? Color.white:Color.clear,lineWidth:2))
                    }.buttonStyle(.plain).disabled(!active || tool == .cycle)
                        .opacity(active ? 1:0.25)
                        .accessibilityLabel("Step \(i+1), \(mask[i] ? "on":"rest")")
                }
            }
        }.frame(minHeight:24,maxHeight:tool == .rhythm ? 105:60)
    }
    private var keyRow:some View{
        let size=melodic ? 12:16
        let low=bank*size
        let high=melodic ? 127:(keys.last ?? 0)
        return HStack(spacing:3){
            Button{bank=max(0,bank-1)}label:{Image(systemName:"chevron.left")}.disabled(bank==0)
            ForEach(low...max(low,min(high,low+size-1)),id:\.self){key in
                let selected=settings.keys.contains(key)
                let dark=melodic && [1,3,6,8,10].contains(key%12)
                Button{
                    if selected{settings.keys.removeAll{$0==key}}
                    else{settings.keys.append(key);root=key}
                }label:{
                    Text(melodic ? label(key):String(key+1))
                        .font(.system(size:10,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.6)
                        .foregroundStyle(selected || (melodic && !dark) ? Color.black:Color.white)
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                        .background(selected ? Paint.gold:(dark ? Paint.ground:melodic ? Color(white:0.83):Paint.raised),in:RoundedRectangle(cornerRadius:3))
                }.buttonStyle(.plain).accessibilityLabel(label(key))
            }
            Button{bank=min(high/size,bank+1)}label:{Image(systemName:"chevron.right")}.disabled(bank>=high/size)
            if melodic{
                Menu("Chord"){
                    Button("Major"){chord([0,4,7])};Button("Minor"){chord([0,3,7])}
                    Button("Major 7"){chord([0,4,7,11])};Button("Minor 7"){chord([0,3,7,10])}
                    Button("Dominant 7"){chord([0,4,7,10])};Button("Sus 4"){chord([0,5,7])}
                    Button("Octaves"){chord([0,12])}
                }
            }
            Button{settings.keys=[]}label:{Image(systemName:"delete.left")}.accessibilityLabel("Clear notes")
        }.frame(minHeight:32,maxHeight:100)
    }
    private func chord(_ intervals:[Int]){settings.keys=intervals.map{root+$0}.filter{$0<=127};bank=root/12}
    private var rhythmRow:some View{
        HStack(spacing:4){
            Text(label(lane)).font(.caption.bold())
            ForEach(StepRhythm.allCases){v in
                Button(v.rawValue){style=v;manual=false;refresh()}.buttonStyle(FXButtonStyle(active:!manual && style==v))
            }
            Button("Re-roll",systemImage:"dice"){manual=false;style = .random;settings.seed=UInt64.random(in:1...UInt64.max)}
            Spacer()
            Text("Page \(start/(16*rate.rawValue)+1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
    private func rhythmKnobs(height:CGFloat)->some View{
        HStack(spacing:3){
            if style == .euclidean{
                knob("Pulses",$pulses,amount,height)
                knob("Rotate",$rotation,amount-1,height)
            }else{
                knob("Density",Binding(get:{settings.density},set:{manual=false;settings.density=$0}),100,height,0,"%")
            }
            knob("Velocity",$settings.velocity,127,height,1)
            knob("Vel ±",$settings.velocityVariation,63,height)
            knob("Time ±",$settings.timingVariation,60,height,0,"ms")
            knob("Gate",$settings.gate,100,height,5,"%")
            knob("Repeats",$settings.ratchets,8,height,1)
            knob("Chance",$settings.chance,100,height,0,"%")
        }
    }
    private var cycleControls:some View{
        VStack(spacing:8){
            Text("Repeat the first \(cycle) steps of \(label(lane)) across this part").font(.caption)
            HStack(spacing:5){
                knob("Cycle",$cycle,cycleMax,76,1).frame(maxWidth:100)
                ForEach([2,3,4,5,7,8,12,16],id:\.self){n in
                    Button(String(n)){cycle=n}.buttonStyle(FXButtonStyle(active:cycle==n)).disabled(n>cycleMax)
                }
            }
            gateRow
        }
    }
}
