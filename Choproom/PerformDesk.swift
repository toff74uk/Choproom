import SwiftUI

// A surface belongs to the song, with reusable presets stored separately.
// Destinations use durable track/bus IDs, never the currently selected strip.
enum SurfaceTarget: Codable, Hashable {
    case master, track(UUID), bus(UUID)
}
enum SurfaceKind: String, Codable, CaseIterable, Identifiable {
    case knob="Knob", fader="Fader", toggle="Toggle", momentary="Momentary", xy="XY pad", keyboard="Keyboard", drum="Trigger pad", transport="Transport"
    var id:Self {self}
    var icon:String {
        switch self {
        case .knob:return "dial.medium";case .fader:return "slider.vertical.3"
        case .toggle:return "switch.2";case .momentary:return "button.horizontal"
        case .xy:return "move.3d";case .keyboard:return "pianokeys"
        case .drum:return "square.grid.2x2";case .transport:return "playpause"
        }
    }
    var isParameter:Bool {[.knob,.fader,.toggle,.momentary,.xy].contains(self)}
}
enum SurfaceParameter: String, Codable, CaseIterable, Identifiable {
    case volume="Volume", pan="Pan", mute="Mute", solo="Solo"
    case cutoff="FX cutoff", resonance="FX resonance", compression="Compression", drive="Saturation", crush="Bitcrusher", delay="Delay", reverb="Reverb", low="EQ band 1", lowMid="EQ band 2", highMid="EQ band 3", high="EQ band 4", highPass="EQ high-pass", lowPass="EQ low-pass"
    case filterBypass="Filter bypass", delayBypass="Delay bypass", reverbBypass="Reverb bypass", compressorBypass="Compressor bypass", saturationBypass="Saturation bypass", eqBypass="EQ bypass", crushBypass="Bitcrusher bypass"
    case synthCutoff="Synth cutoff", synthResonance="Synth resonance", attack="Attack", decay="Decay", sustain="Sustain", release="Release", morph="Wavetable morph", fmIndex="FM index", lfoRate="LFO rate", lfoAmount="LFO amount", synthDrive="Synth drive"
    var id:Self{self}
    var auto:AutoControl? {
        switch self {
        case .cutoff:return .cutoff;case .resonance:return .resonance;case .compression:return .compression
        case .drive:return .drive;case .crush:return .crush;case .delay:return .delay;case .reverb:return .reverb
        case .low:return .low;case .lowMid:return .lowMid;case .highMid:return .highMid;case .high:return .high
        case .highPass:return .eqHighPass;case .lowPass:return .eqLowPass
        default:return nil
        }
    }
    var bypass:String? {
        switch self {
        case .filterBypass:return "Low-pass filter";case .delayBypass:return "Tempo delay";case .reverbBypass:return "Room reverb"
        case .compressorBypass:return "Compressor";case .saturationBypass:return "Saturation";case .eqBypass:return "Graphic EQ";case .crushBypass:return "Bitcrusher"
        default:return nil
        }
    }
    var synth:WritableKeyPath<SynthSettings,Double>? {
        switch self {
        case .synthCutoff:return \.cutoff;case .synthResonance:return \.resonance
        case .attack:return \.attack;case .decay:return \.decay;case .sustain:return \.sustain;case .release:return \.release
        case .morph:return \.morph;case .fmIndex:return \.index;case .lfoRate:return \.lfoRate;case .lfoAmount:return \.lfoAmount;case .synthDrive:return \.colour
        default:return nil
        }
    }
    var binary:Bool {self == .mute || self == .solo || bypass != nil}
    var range:ClosedRange<Double> {
        if let auto{return auto.range}
        switch self {
        case .pan:return -1...1;case .synthCutoff:return 20...18000
        case .attack:return 0.5...5000;case .decay,.release:return 1...5000
        case .fmIndex:return 0...12;case .lfoRate:return 0.1...20
        default:return 0...1
        }
    }
    var logarithmic:Bool {[.cutoff,.highPass,.lowPass,.synthCutoff,.attack,.decay,.release,.lfoRate].contains(self)}
    func normal(_ value:Double)->Double {
        let r=range,v=min(r.upperBound,max(r.lowerBound,value))
        return logarithmic ? log(v/r.lowerBound)/log(r.upperBound/r.lowerBound):(v-r.lowerBound)/(r.upperBound-r.lowerBound)
    }
    func actual(_ fraction:Double)->Double {
        let r=range,t=min(1,max(0,fraction))
        return logarithmic ? min(r.upperBound,r.lowerBound*pow(r.upperBound/r.lowerBound,t)):r.lowerBound+t*(r.upperBound-r.lowerBound)
    }
    func display(_ value:Double)->String {
        if binary{return value>=0.5 ? "On":"Off"}
        if let auto{return auto.display(value)}
        switch self {
        case .pan:return AutoControl.pan.display(value)
        case .synthCutoff:return String(format:"%.0f Hz",value)
        case .attack,.decay,.release:return String(format:"%.0f ms",value)
        case .lfoRate:return String(format:"%.2f Hz",value)
        case .fmIndex:return String(format:"%.2f",value)
        default:return String(format:"%.0f%%",value*100)
        }
    }
}
struct SurfaceTargetOption:Identifiable {let target:SurfaceTarget;let name:String;var id:SurfaceTarget{target}}
struct SurfaceBinding: Codable, Equatable {
    var target:SurfaceTarget? = .master
    var targetName="Master"
    var parameter:SurfaceParameter = .volume
    // Endpoints are normalised to each parameter's full range. Reversed limits
    // are intentional (e.g. a clockwise bass cut).
    var minimum=0.0, maximum=1.0
    var valid:Bool {minimum.isFinite && maximum.isFinite && (0...1).contains(minimum) && (0...1).contains(maximum)}
    func value(_ fraction:Double)->Double {parameter.actual(minimum+(maximum-minimum)*min(1,max(0,fraction)))}
    func fraction(_ value:Double)->Double {
        guard abs(maximum-minimum)>0.00001 else{return 0}
        return min(1,max(0,(parameter.normal(value)-minimum)/(maximum-minimum)))
    }
}
enum SurfaceTransport: String, Codable, CaseIterable {case play="Play",stop="Stop",record="Record"}
enum SurfaceTint: String,Codable,CaseIterable {case mint="Mint",gold="Gold",blue="Blue",pink="Pink",white="White"
    var color:Color {
        switch self {case .mint:return Color(red:0.28,green:0.83,blue:0.65);case .gold:return Color(red:0.95,green:0.7,blue:0.25);case .blue:return .blue;case .pink:return .pink;case .white:return .white}
    }
}
struct SurfaceControl: Codable, Identifiable, Equatable {
    var id=UUID()
    var name:String
    var kind:SurfaceKind
    var tint:SurfaceTint = .mint
    var x=0,y=0,w=1,h=1
    var primary=SurfaceBinding()
    var secondary=SurfaceBinding(parameter:.cutoff)
    var triggerNote=0
    var transport:SurfaceTransport = .play
    static func make(_ kind:SurfaceKind)->Self {
        var c=Self(name:kind.rawValue,kind:kind)
        if kind == .keyboard {c.w=6;c.h=2;c.primary.target=nil;c.primary.targetName=""}
        if kind == .xy {c.w=2;c.h=2}
        if kind == .fader {c.h=2}
        if kind == .drum {c.primary.target=nil;c.primary.targetName=""}
        if kind == .toggle || kind == .momentary {c.primary.parameter = .filterBypass}
        return c
    }
    var geometryValid:Bool {x>=0 && y>=0 && (1...6).contains(w) && (1...4).contains(h) && x+w<=6 && y+h<=40 && (kind != .keyboard || (w>=4 && h>=2))}
    var valid:Bool {geometryValid && name.count<=64 && primary.valid && secondary.valid && (0...127).contains(triggerNote)}
    func overlaps(_ other:Self)->Bool {x<other.x+other.w && x+w>other.x && y<other.y+other.h && y+h>other.y}
}
struct SurfaceLayout: Codable, Identifiable, Equatable {
    var id=UUID()
    var name:String
    var controls:[SurfaceControl]=[]
    var valid:Bool {
        guard name.count<=64,controls.count<=64,Set(controls.map(\.id)).count==controls.count,controls.allSatisfy(\.valid) else{return false}
        return controls.enumerated().allSatisfy {i,c in !controls.dropFirst(i+1).contains(where:c.overlaps)}
    }
    func fits(_ c:SurfaceControl)->Bool {c.geometryValid && !controls.contains{$0.id != c.id && c.overlaps($0)}}
    func place(_ c:SurfaceControl)->SurfaceControl? {
        for y in 0..<40 {for x in 0..<6 {
            var next=c;next.x=x;next.y=y
            if fits(next){return next}
        }}
        return nil
    }
}
struct SurfacePresetStore {
    static let key="LightStudio.SurfacePresets.v1"
    static func load()->[SurfaceLayout] {
        guard let data=UserDefaults.standard.data(forKey:key),let layouts=try? JSONDecoder().decode([SurfaceLayout].self,from:data) else{return []}
        return layouts.filter(\.valid)
    }
    static func save(_ layout:SurfaceLayout) {
        var layouts=load()
        var copy=layout;copy.id=UUID()
        layouts.removeAll{$0.name==copy.name}
        layouts.append(copy)
        if let data=try? JSONEncoder().encode(Array(layouts.suffix(32))){UserDefaults.standard.set(data,forKey:key)}
    }
}

extension Studio {
    var surfaceLayouts:[SurfaceLayout]{session.surfaceLayouts ?? []}
    var activeSurface:SurfaceLayout? {surfaceLayouts.first{$0.id==session.activeSurfaceID} ?? surfaceLayouts.first}
    func surfaceControl(_ id:UUID)->SurfaceControl? {surfaceLayouts.lazy.compactMap{$0.controls.first{$0.id==id}}.first}
    func surfaceTargets()->[(SurfaceTarget,String)] {
        [(.master,"Master")] + song.tracks.map{(.track($0.id),$0.name)} + (session.groups ?? []).filter{g in !song.tracks.contains{$0.rackBus==g.id}}.map{(.bus($0.id),$0.name)}
    }
    func surfaceTrack(_ target:SurfaceTarget?)->SongTrack? {
        if case let .track(id)?=target{return song.track(id)}
        return nil
    }
    private func surfaceBus(_ target:SurfaceTarget)->MixerGroup? {
        let id:UUID?
        switch target{case .bus(let b):id=b;case .track(let t):id=song.track(t)?.rackBus;case .master:id=nil}
        return (session.groups ?? []).first{$0.id==id}
    }
    func surfaceParameters(_ target:SurfaceTarget?)->[SurfaceParameter] {
        guard let target else{return []}
        if let track=surfaceTrack(target) {
            return SurfaceParameter.allCases.filter{p in
                if p.synth != nil{return track.kind == .instrument && track.plugin==nil}
                return p != .pan || track.kind != .drumRack
            }
        }
        if target == .master {return SurfaceParameter.allCases.filter{$0.synth==nil && $0 != .pan && $0 != .mute && $0 != .solo}}
        if surfaceBus(target) != nil {return SurfaceParameter.allCases.filter{$0.synth==nil && $0 != .pan}}
        return []
    }
    func surfaceValue(_ b:SurfaceBinding)->Double? {
        guard let target=b.target,surfaceParameters(target).contains(b.parameter) else{return nil}
        let p=b.parameter,track=surfaceTrack(target),bus=surfaceBus(target)
        let pad=track.flatMap{session.pads.indices.contains($0.strip) ? session.pads[$0.strip]:nil}
        let rack=target == .master ? session.rack:(bus?.fx ?? pad?.fx ?? Rack())
        if let key=p.synth{return pad?.synth?[keyPath:key]}
        if let auto=p.auto{return auto.value(nil,rack)}
        if let name=p.bypass{return rack.isBypassed(name) ? 1:0}
        switch p {
        case .volume:
            if target == .master{return session.outputLevel ?? 1}
            return bus?.volume ?? pad?.level
        case .pan:return pad?.pan
        case .mute:return (bus?.mute ?? pad?.mute ?? false) ? 1:0
        case .solo:return (bus?.solo ?? pad?.solo ?? false) ? 1:0
        default:return nil
        }
    }
    func setSurfaceValue(_ b:SurfaceBinding,_ value:Double) {
        guard value.isFinite,let target=b.target,surfaceParameters(target).contains(b.parameter) else{return}
        let p=b.parameter,v=min(p.range.upperBound,max(p.range.lowerBound,value))
        let track=surfaceTrack(target)
        let bus=surfaceBus(target)
        if let key=p.synth,let track,var synth=session.pads[track.strip].synth {
            synth[keyPath:key]=v;setSongSynth(track.id,synth);return
        }
        if p == .volume || p == .pan || p == .mute || p == .solo {
            if target == .master {if p == .volume{setOutputLevel(v)};return}
            if var group=bus {
                switch p{case .volume:group.volume=v;case .mute:group.mute=v>=0.5;case .solo:group.solo=v>=0.5;default:return}
                setGroup(group);return
            }
            guard let track else{return}
            switch p {
            case .volume:mixPad(track.strip,\.level,v);case .pan:mixPad(track.strip,\.pan,v)
            case .mute:mixPad(track.strip,\.mute,v>=0.5);case .solo:mixPad(track.strip,\.solo,v>=0.5)
            default:break
            }
            return
        }
        var rack=target == .master ? session.rack:(bus?.fx ?? track.flatMap{session.pads[$0.strip].fx} ?? Rack())
        if let auto=p.auto {
            auto.apply(v,to:&rack)
            if auto == .eqHighPass{rack.highPassOn=true}
            if auto == .eqLowPass{rack.lowPassOn=true}
            let names=["","","Low-pass filter","Low-pass filter","Compressor","Saturation","Bitcrusher","Tempo delay","Room reverb"]
            let name=auto.rawValue>=9 ? "Graphic EQ":names[auto.rawValue]
            if rack.enabledEffects != nil && rack.enabledEffects?.contains(name)==false {rack.enabledEffects?.append(name)}
        } else if let name=p.bypass {rack.setBypass(name,v>=0.5)}
        else{return}
        if target == .master {setMasterRack(rack)}
        else if var bus {bus.fx=rack;setGroup(bus)}
        else if let track {setPadRack(track.strip,rack)}
    }
    func surfaceFraction(_ c:SurfaceControl,axis:Int=0)->Double? {
        let b=axis==1 ? c.secondary:c.primary
        return surfaceValue(b).map{b.fraction($0)}
    }
    func surfaceTurn(_ c:SurfaceControl,_ fraction:Double,axis:Int=0) {
        let b=axis==1 ? c.secondary:c.primary
        setSurfaceValue(b,b.value(fraction))
    }
    func surfacePress(_ c:SurfaceControl,down:Bool) {
        switch c.kind {
        case .toggle:
            if down,let current=surfaceFraction(c){surfaceTurn(c,current<0.5 ? 1:0)}
        case .momentary:
            if down {
                guard !surfaceHolds.contains(where:{$0.control.id==c.id}),let original=surfaceValue(c.primary) else{return}
                surfaceHolds.append(SurfaceHold(control:c,original:original));surfaceTurn(c,1)
            } else if let index=surfaceHolds.firstIndex(where:{$0.control.id==c.id}) {
                let held=surfaceHolds.remove(at:index)
                let matching=surfaceHolds.indices.filter{surfaceHolds[$0].control.primary.target==held.control.primary.target && surfaceHolds[$0].control.primary.parameter==held.control.primary.parameter}
                if let next=matching.first(where:{$0>=index}) {surfaceHolds[next].original=held.original}
                else if let last=matching.last {surfaceTurn(surfaceHolds[last].control,1)}
                else {setSurfaceValue(held.control.primary,held.original)}
            }
        case .drum:
            if down,let tr=surfaceTrack(c.primary.target),tr.kind != .audio,tr.kind != .instrument {
                _=auditionSongNote(track:tr.id,key:tr.kind == .oneShot ? 0:c.triggerNote,performance:true)
            }
        case .transport:
            guard down else{return}
            switch c.transport {
            case .play:if !playing{playTrackSong()}
            case .stop:stopTrackSong()
            case .record:
                if trackRecording != nil{finishLiveRecording();return}
                if let tr=surfaceTrack(c.primary.target) ?? song.tracks.first(where:{$0.strip==pad}),let part=recordablePart(track:tr.id) {
                    if playing{armLiveRecording(part)}else{playTrackSong(record:part)}
                }else {message="Choose a playable part for recording."}
            }
        default:break
        }
    }
    func releaseSurfaceHolds() {
        for item in surfaceHolds.reversed(){surfacePress(item.control,down:false)}
    }
}
struct SurfaceHold {var control:SurfaceControl;var original:Double}

struct PerformDesk:View {
    @ObservedObject var studio:Studio
    var selectTrack:(UUID)->Void={_ in}
    @State private var editing=false
    @State private var assignment:SurfaceControl?
    @State private var rename=false
    @State private var creating=false
    @State private var name=""
    @State private var deleteConfirm=false
    @State private var presets:[SurfaceLayout]=[]
    private var layout:SurfaceLayout?{studio.activeSurface}
    var body:some View {
        VStack(spacing:4) {
            header
            if let layout {
                GeometryReader{geo in
                    let gap:CGFloat=4
                    let width=max(1,(geo.size.width-5*gap)/6)
                    let row:CGFloat=max(78,min(116,geo.size.height/2))
                    let end=max(2,layout.controls.map{$0.y+$0.h}.max() ?? 0)
                    ScrollView(.vertical) {
                        ZStack(alignment:.topLeading){
                            if editing {
                                gridBackground(rows:min(40,end+1),cell:width,row:row,gap:gap)
                            }
                            ForEach(layout.controls){c in
                                if editing {
                                    SurfaceEditTile(c:c,cell:width,row:row,gap:gap,
                                        fits:{layout.fits($0)},
                                        commit:{next in replace(next,in:layout)},
                                        edit:{assignment=c})
                                        .position(x:CGFloat(c.x)*(width+gap)+(CGFloat(c.w)*(width+gap)-gap)/2,
                                                  y:CGFloat(c.y)*(row+gap)+(CGFloat(c.h)*(row+gap)-gap)/2)
                                } else {
                                    SurfaceTile(studio:studio,c:c,selectTrack:selectTrack)
                                        .frame(width:CGFloat(c.w)*(width+gap)-gap,height:CGFloat(c.h)*(row+gap)-gap)
                                        .position(x:CGFloat(c.x)*(width+gap)+(CGFloat(c.w)*(width+gap)-gap)/2,
                                                  y:CGFloat(c.y)*(row+gap)+(CGFloat(c.h)*(row+gap)-gap)/2)
                                }
                            }
                            if layout.controls.isEmpty {
                                Button("Add your first control",systemImage:"plus"){editing=true}
                                    .buttonStyle(FXButtonStyle()).padding(18)
                            }
                        }.frame(width:geo.size.width,height:CGFloat(editing ? min(40,end+1):end)*(row+gap)-gap,alignment:.topLeading)
                    }.coordinateSpace(name:"performCanvas")
                }
            }
        }
        .onAppear {studio.ensureSurface();presets=SurfacePresetStore.load()}
        .onDisappear {studio.releaseMIDI();studio.releaseSurfaceHolds();studio.midiLearning=false}
        .sheet(item:$assignment){c in
            if let layout {
                SurfaceInspector(studio:studio,c:c,layout:layout,save:{next in replace(next,in:layout)},remove:{
                    var next=layout;next.controls.removeAll{$0.id==c.id};studio.saveSurface(next)
                })
            }
        }
        .alert(creating ? "New layout":"Rename layout",isPresented:Binding(get:{creating || rename},set:{if !$0{creating=false;rename=false}})){
            TextField("Layout name",text:$name)
            Button("Save"){
                let title=String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(64))
                if creating{studio.addSurface(title.isEmpty ? "Controller":title);editing=true}
                else if var layout{layout.name=title.isEmpty ? layout.name:title;studio.saveSurface(layout)}
                creating=false;rename=false
            }
            Button("Cancel",role:.cancel){creating=false;rename=false}
        }
        .confirmationDialog("Delete this controller layout?",isPresented:$deleteConfirm,titleVisibility:.visible){
            Button("Delete layout",role:.destructive){if let layout{studio.deleteSurface(layout.id)}}
        }message:{Text("The song and any saved preset are not deleted.")}
    }
    private var header:some View {
        HStack(spacing:5) {
            Menu {
                ForEach(studio.surfaceLayouts){l in
                    Button{studio.selectSurface(l.id)}label:{Label(l.name,systemImage:l.id==layout?.id ? "checkmark":"rectangle.grid.2x2")}
                }
                Divider()
                Button("New blank layout",systemImage:"plus"){name="";creating=true}
                Button("Rename layout",systemImage:"pencil"){name=layout?.name ?? "";rename=true}
                if let layout {
                    Button("Duplicate layout",systemImage:"plus.square.on.square"){studio.addSurface(layout.name+" copy",template:layout);editing=true}
                    Button("Save as reusable preset",systemImage:"square.and.arrow.down"){
                        var preset=layout
                        let names=studio.surfaceTargets()
                        for i in preset.controls.indices {
                            if let name=names.first(where:{$0.0==preset.controls[i].primary.target})?.1 {preset.controls[i].primary.targetName=name}
                            if let name=names.first(where:{$0.0==preset.controls[i].secondary.target})?.1 {preset.controls[i].secondary.targetName=name}
                        }
                        SurfacePresetStore.save(preset);presets=SurfacePresetStore.load()
                    }
                }
                if !presets.isEmpty {
                    Menu("Load preset"){
                        ForEach(presets){p in Button(p.name){studio.addSurface(p.name,template:p);editing=true}}
                    }
                }
                Button("Delete layout",systemImage:"trash",role:.destructive){deleteConfirm=true}.disabled(studio.surfaceLayouts.count<=1)
            }label:{
                Label(layout?.name ?? "Perform",systemImage:"rectangle.grid.2x2").font(.caption.bold()).lineLimit(1)
            }.buttonStyle(FXButtonStyle())
            if editing {
                Menu {
                    ForEach(SurfaceKind.allCases){kind in
                        Button(kind.rawValue,systemImage:kind.icon){
                            guard let layout,layout.controls.count<64 else{return}
                            var c=SurfaceControl.make(kind)
                            if kind == .keyboard,let tr=studio.song.tracks.first(where:{$0.kind == .instrument}) {
                                c.primary.target = .track(tr.id);c.primary.targetName=tr.name;c.name=tr.name
                            }
                            if kind == .drum,let tr=studio.song.tracks.first(where:{[.drumRack,.oneShot,.chops].contains($0.kind)}) {
                                c.primary.target = .track(tr.id);c.primary.targetName=tr.name
                            }
                            if let placed=layout.place(c){assignment=placed}
                            else{studio.message="Not enough free space in this layout."}
                        }
                    }
                }label:{Label("Add",systemImage:"plus").font(.caption.bold())}.buttonStyle(FXButtonStyle())
                Text("Drag to move · tap to edit").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            } else {
                MIDILearnButton(studio:studio).buttonStyle(FXButtonStyle(active:studio.midiLearning))
                if studio.midiLearning {
                    Text(studio.midiTarget==nil ? "Tap a control":"Move hardware control").font(.caption2).foregroundStyle(Paint.mint)
                }
            }
            Spacer(minLength:0)
            Button(editing ? "Done":"Edit layout",systemImage:editing ? "checkmark":"slider.horizontal.3"){
                studio.releaseMIDI();studio.releaseSurfaceHolds();studio.midiLearning=false;editing.toggle()
            }.buttonStyle(FXButtonStyle(active:editing))
        }.frame(height:32)
    }
    private func replace(_ c:SurfaceControl,in layout:SurfaceLayout){
        var updated=layout
        guard updated.fits(c) else{return}
        if let index=updated.controls.firstIndex(where:{$0.id==c.id}){updated.controls[index]=c}
        else{updated.controls.append(c)}
        studio.saveSurface(updated)
    }
    private func gridBackground(rows:Int,cell:CGFloat,row:CGFloat,gap:CGFloat)->some View {
        Canvas{context,size in
            for y in 0..<rows {for x in 0..<6 {
                let rect=CGRect(x:CGFloat(x)*(cell+gap),y:CGFloat(y)*(row+gap),width:cell,height:row)
                context.stroke(Path(roundedRect:rect,cornerRadius:4),with:.color(Paint.line),style:StrokeStyle(lineWidth:1,dash:[4,4]))
            }}
        }.allowsHitTesting(false)
    }
}
private struct SurfaceEditTile:View {
    let c:SurfaceControl,cell:CGFloat,row:CGFloat,gap:CGFloat
    let fits:(SurfaceControl)->Bool,commit:(SurfaceControl)->Void,edit:()->Void
    @State private var delta:CGSize = .zero
    private func moved(_ size:CGSize)->SurfaceControl{
        var next=c
        next.x=min(6-c.w,max(0,c.x+Int((size.width/(cell+gap)).rounded())))
        next.y=min(40-c.h,max(0,c.y+Int((size.height/(row+gap)).rounded())))
        return next
    }
    var body:some View {
        let next=moved(delta)
        VStack(spacing:4){
            Image(systemName:c.kind.icon).font(.title3).foregroundStyle(c.tint.color)
            Text(c.name).font(.caption.bold()).lineLimit(1)
            Text("\(c.w) × \(c.h) · Edit").font(.caption2).foregroundStyle(.secondary)
        }.frame(width:CGFloat(c.w)*(cell+gap)-gap,height:CGFloat(c.h)*(row+gap)-gap)
            .background(Paint.panel,in:RoundedRectangle(cornerRadius:5))
            .overlay(RoundedRectangle(cornerRadius:5).stroke(fits(next) ? c.tint.color:Color.red,lineWidth:1))
            .contentShape(Rectangle())
            .onTapGesture(perform:edit)
            .gesture(DragGesture(minimumDistance:8,coordinateSpace:.named("performCanvas")).onChanged{delta=$0.translation}.onEnded{g in
                let destination=moved(g.translation);delta = .zero
                if fits(destination){commit(destination)}
            })
            .offset(x:CGFloat(next.x-c.x)*(cell+gap),y:CGFloat(next.y-c.y)*(row+gap))
            .zIndex(delta == .zero ? 0:1)
            .accessibilityLabel(c.name+" · Edit "+c.kind.rawValue)
            .accessibilityAction{edit()}
    }
}
private struct SurfaceInspector:View {
    @ObservedObject var studio:Studio
    @State var c:SurfaceControl
    let layout:SurfaceLayout,save:(SurfaceControl)->Void,remove:()->Void
    @Environment(\.dismiss) private var dismiss
    private var isExisting:Bool{layout.controls.contains{$0.id==c.id}}
    var body:some View {
        NavigationStack {
            Form {
                Section("Control") {
                    TextField("Name",text:$c.name)
                    Picker("Colour",selection:$c.tint){ForEach(SurfaceTint.allCases,id:\.self){t in Label(t.rawValue,systemImage:"circle.fill").foregroundStyle(t.color).tag(t)}}
                    Picker("Type",selection:$c.kind){ForEach(SurfaceKind.allCases){kind in Text(kind.rawValue).tag(kind)}}
                        .onChange(of:c.kind){_,kind in
                            let defaults=SurfaceControl.make(kind)
                            c.w=max(defaults.w,kind == .keyboard ? 4:1);c.h=defaults.h
                            c.x=min(c.x,6-c.w);c.y=min(c.y,40-c.h)
                            if kind == .keyboard || kind == .drum {c.primary.target=nil;c.primary.targetName=""}
                        }
                }
                Section("Layout") {
                    Stepper("Column \(c.x+1)",value:$c.x,in:0...max(0,6-c.w))
                    Stepper("Row \(c.y+1)",value:$c.y,in:0...max(0,40-c.h))
                    Stepper("Width \(c.w)",value:$c.w,in:(c.kind == .keyboard ? 4:1)...max(c.kind == .keyboard ? 4:1,6-c.x))
                    Stepper("Height \(c.h)",value:$c.h,in:(c.kind == .keyboard ? 2:1)...max(c.kind == .keyboard ? 2:1,min(4,40-c.y)))
                    if !layout.fits(c){Text("That position overlaps another control. Choose an empty area.").foregroundStyle(.red)}
                }
                if c.kind.isParameter {
                    SurfaceBindingEditor(studio:studio,heading:c.kind == .xy ? "X axis":"Destination",binding:$c.primary,binaryAllowed:c.kind == .toggle || c.kind == .momentary)
                    if c.kind == .xy {SurfaceBindingEditor(studio:studio,heading:"Y axis",binding:$c.secondary,binaryAllowed:false)}
                }else if c.kind == .keyboard {
                    instrumentPicker
                }else if c.kind == .drum {
                    triggerPicker
                }else if c.kind == .transport {
                    Section("Transport"){
                        Picker("Action",selection:$c.transport){ForEach(SurfaceTransport.allCases,id:\.self){Text($0.rawValue).tag($0)}}
                        if c.transport == .record {
                            Picker("Record track",selection:$c.primary.target){
                                Text("Selected track").tag(nil as SurfaceTarget?)
                                ForEach(studio.song.tracks.filter{$0.kind != .audio}){tr in Text(tr.name).tag(Optional(SurfaceTarget.track(tr.id)))}
                            }.onChange(of:c.primary.target){_,_ in c.primary.targetName=studio.surfaceTrack(c.primary.target)?.name ?? ""}
                        }
                    }
                }
                if isExisting {Button("Delete control",role:.destructive){remove();dismiss()}}
            }
            .navigationTitle("Edit "+c.kind.rawValue).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction){Button("Cancel"){dismiss()}}
                ToolbarItem(placement:.confirmationAction){Button("Save"){
                    c.name=String(c.name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(64))
                    if c.name.isEmpty{c.name=c.kind.rawValue}
                    save(c);dismiss()
                }.disabled(!layout.fits(c) || !c.valid)}
            }
        }
    }
    private var instrumentPicker:some View {
        Section("Keyboard"){
            Picker("Instrument track",selection:$c.primary.target){
                Text("Unassigned").tag(nil as SurfaceTarget?)
                ForEach(studio.song.tracks.filter{$0.kind == .instrument}){tr in Text(tr.name).tag(Optional(SurfaceTarget.track(tr.id)))}
            }.onChange(of:c.primary.target){_,_ in c.primary.targetName=studio.surfaceTrack(c.primary.target)?.name ?? ""}
        }
    }
    private var triggerPicker:some View {
        Section("Trigger"){
            Picker("Track",selection:$c.primary.target){
                Text("Unassigned").tag(nil as SurfaceTarget?)
                ForEach(studio.song.tracks.filter{[.oneShot,.chops,.drumRack].contains($0.kind)}){tr in Text(tr.name).tag(Optional(SurfaceTarget.track(tr.id)))}
            }.onChange(of:c.primary.target){_,_ in c.primary.targetName=studio.surfaceTrack(c.primary.target)?.name ?? "";c.triggerNote=0}
            if let tr=studio.surfaceTrack(c.primary.target),tr.kind != .oneShot {
                let high=tr.kind == .drumRack ? 15:127
                Stepper("Pad / slice \(c.triggerNote+1)",value:$c.triggerNote,in:0...high)
            }
        }
    }
}
private struct SurfaceBindingEditor:View {
    @ObservedObject var studio:Studio
    let heading:String
    @Binding var binding:SurfaceBinding
    let binaryAllowed:Bool
    private var choices:[SurfaceParameter]{studio.surfaceParameters(binding.target).filter{binaryAllowed || !$0.binary}}
    var body:some View {
        Section(heading){
            Picker("Target",selection:$binding.target) {
                Text("Unassigned").tag(nil as SurfaceTarget?)
                ForEach(studio.surfaceTargets().map{SurfaceTargetOption(target:$0.0,name:$0.1)}){option in Text(option.name).tag(Optional(option.target))}
            }.onChange(of:binding.target){_,target in
                binding.targetName=studio.surfaceTargets().first{$0.0==target}?.1 ?? ""
                if !choices.contains(binding.parameter){binding.parameter=choices.first ?? .volume}
            }
            if !choices.isEmpty {
                Picker("Parameter",selection:$binding.parameter){
                    ForEach(choices){p in Text(p.rawValue).tag(p)}
                }.onChange(of:binding.parameter){_,_ in binding.minimum=0;binding.maximum=1}
                if !binding.parameter.binary {
                    VStack(alignment:.leading){
                        Text("Minimum · "+binding.parameter.display(binding.parameter.actual(binding.minimum)))
                        Slider(value:$binding.minimum,in:0...1)
                    }
                    VStack(alignment:.leading){
                        Text("Maximum · "+binding.parameter.display(binding.parameter.actual(binding.maximum)))
                        Slider(value:$binding.maximum,in:0...1)
                    }
                }
            } else if !binding.targetName.isEmpty {
                Text("Reassign "+binding.targetName+" to a track or bus in this song.").foregroundStyle(.secondary)
            }
        }
    }
}
private struct SurfaceTile:View {
    @ObservedObject var studio:Studio
    let c:SurfaceControl
    let selectTrack:(UUID)->Void
    @State private var knobStart:Double?
    private var value:Double?{studio.surfaceValue(c.primary)}
    private var fraction:Double{studio.surfaceFraction(c) ?? 0}
    private var active:Bool {c.kind == .momentary ? studio.surfaceHolds.contains{$0.control.id==c.id}:fraction>=0.5}
    var body:some View {
        VStack(spacing:3){
            HStack(spacing:3){
                Text(c.name).font(.system(size:11,weight:.bold)).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength:0)
                if studio.midiLearning && c.kind == .xy {
                    Button("X"){studio.midiTarget = .surface(c.id,0)}.buttonStyle(FXButtonStyle(active:studio.midiTarget == .surface(c.id,0)))
                    Button("Y"){studio.midiTarget = .surface(c.id,1)}.buttonStyle(FXButtonStyle(active:studio.midiTarget == .surface(c.id,1)))
                }
            }.foregroundStyle(c.tint.color)
            face.frame(maxWidth:.infinity,maxHeight:.infinity)
            if c.kind.isParameter && c.kind != .xy {
                Text(value.map{c.primary.parameter.display($0)} ?? "Unassigned").font(.system(size:10,design:.monospaced)).lineLimit(1)
            }
        }.padding(5).frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(Paint.panel,in:RoundedRectangle(cornerRadius:5))
            .overlay(RoundedRectangle(cornerRadius:5).strokeBorder(c.tint.color.opacity(active && (c.kind == .toggle || c.kind == .momentary) ? 1:0.28),lineWidth:1))
            .overlay {
                if studio.midiLearning && c.kind != .keyboard && c.kind != .xy {
                    Color.clear.midiAssignment(studio,.surface(c.id,0))
                }
            }
            .onDisappear{if c.kind == .momentary{studio.surfacePress(c,down:false)}}
    }
    @ViewBuilder private var face:some View {
        switch c.kind {
        case .knob:
            if value != nil {
                GeometryReader{geo in
                    let d=min(geo.size.width,geo.size.height)
                    ZStack{
                        Circle().trim(from:0,to:0.75).stroke(Paint.raised,style:StrokeStyle(lineWidth:4,lineCap:.round))
                        Circle().trim(from:0,to:0.75*fraction).stroke(c.tint.color,style:StrokeStyle(lineWidth:4,lineCap:.round))
                    }.rotationEffect(.degrees(135)).frame(width:max(12,d-8),height:max(12,d-8)).frame(maxWidth:.infinity,maxHeight:.infinity)
                }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged{g in
                    if knobStart==nil{knobStart=fraction}
                    studio.surfaceTurn(c,(knobStart ?? fraction)-Double(g.translation.height)/120)
                }.onEnded{_ in knobStart=nil})
                .accessibilityAdjustableAction{direction in studio.surfaceTurn(c,fraction+(direction == .increment ? 0.025:-0.025))}
            }else{missing}
        case .fader:
            if value != nil {
                VerticalMixFader(value:Binding(get:{fraction},set:{studio.surfaceTurn(c,$0)}),color:c.tint.color,label:c.name,largeCap:true)
                    .padding(.horizontal,8)
            }else{missing}
        case .toggle:
            Button{studio.surfacePress(c,down:true)}label:{Image(systemName:active ? "switch.2":"circle").font(.title2).frame(maxWidth:.infinity,maxHeight:.infinity)}
                .buttonStyle(FXButtonStyle(active:active)).disabled(value==nil)
        case .momentary:
            ZStack{
                RoundedRectangle(cornerRadius:5).fill(active ? c.tint.color.opacity(0.55):Paint.raised)
                Image(systemName:active ? "button.horizontal.fill":"button.horizontal").font(.title2)
                PadTouch(label:c.name,press:{studio.surfacePress(c,down:true)},release:{studio.surfacePress(c,down:false)})
            }.disabled(value==nil)
        case .xy:
            if let x=studio.surfaceFraction(c),let y=studio.surfaceFraction(c,axis:1){
                GeometryReader{geo in
                    ZStack {
                        RoundedRectangle(cornerRadius:4).fill(Paint.ground)
                        Path{p in
                            for i in 1..<4 {
                                let fx=geo.size.width*CGFloat(i)/4,fy=geo.size.height*CGFloat(i)/4
                                p.move(to:CGPoint(x:fx,y:0));p.addLine(to:CGPoint(x:fx,y:geo.size.height))
                                p.move(to:CGPoint(x:0,y:fy));p.addLine(to:CGPoint(x:geo.size.width,y:fy))
                            }
                        }.stroke(Paint.line,lineWidth:1)
                        Circle().fill(c.tint.color).frame(width:14,height:14).position(x:max(7,min(geo.size.width-7,x*geo.size.width)),y:max(7,min(geo.size.height-7,(1-y)*geo.size.height)))
                    }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged{g in
                        studio.surfaceTurn(c,Double(g.location.x/max(1,geo.size.width)))
                        studio.surfaceTurn(c,1-Double(g.location.y/max(1,geo.size.height)),axis:1)
                    })
                }.allowsHitTesting(!studio.midiLearning)
                Text(c.primary.parameter.rawValue+" / "+c.secondary.parameter.rawValue).font(.system(size:9)).lineLimit(1)
            }else{missing}
        case .keyboard:
            if let track=studio.surfaceTrack(c.primary.target),track.kind == .instrument {
                HStack {
                    Button(studio.pad==track.strip ? "MIDI keys ✓":"MIDI keys"){selectTrack(track.id);studio.selectSongTrack(track.id)}.font(.caption2).buttonStyle(FXButtonStyle(active:studio.pad==track.strip))
                    Spacer()
                    Text(track.name).font(.caption2).foregroundStyle(.secondary)
                }
                GeometryReader{geo in
                    SynthPerformanceKeyboard(studio:studio,track:track,settings:studio.session.pads[track.strip].synth ?? .productionInit,height:max(24,geo.size.height))
                }
            }else{missing}
        case .drum:
            Button{studio.surfacePress(c,down:true)}label:{
                VStack{Image(systemName:"square.grid.2x2").font(.title3);Text("Hit").font(.caption2)}
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            }.buttonStyle(FXButtonStyle()).disabled(studio.surfaceTrack(c.primary.target)==nil)
        case .transport:
            Button{studio.surfacePress(c,down:true)}label:{
                Image(systemName:c.transport == .play ? "play.fill":c.transport == .stop ? "stop.fill":"record.circle")
                    .font(.title2).frame(maxWidth:.infinity,maxHeight:.infinity)
            }.buttonStyle(FXButtonStyle(active:c.transport == .record ? studio.trackRecording != nil:c.transport == .play && studio.playing))
        }
    }
    private var missing:some View {Text("Assign in Edit").font(.caption2).foregroundStyle(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity)}
}
