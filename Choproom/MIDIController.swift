import CoreMIDI
import SwiftUI

enum KeyboardMode:String,Codable,CaseIterable { case pads="Pads", instrument="Instrument" }
enum MixParameter:String,Codable { case volume,pan,mute,solo }
enum MIDITarget:Hashable,Codable {
    case strip(Int,MixParameter),bus(UUID,MixParameter),master,performance(UUID)
    case track(UUID,MixParameter),rackPad(UUID,Int,MixParameter),surface(UUID,Int)
    var label:String {
        switch self {
        case let .strip(i,p):return "Strip \(i+1) "+p.rawValue
        case let .bus(_,p):return "Bus "+p.rawValue
        case .master:return "Master volume"
        case .performance:return "Performance control"
        case let .track(_,p):return "Track "+p.rawValue
        case let .rackPad(_,key,p):return "Drum pad \(key+1) "+p.rawValue
        case let .surface(_,axis):return axis==1 ? "Perform Y":"Perform control"
        }
    }
}
struct MIDIAddress:Hashable,Codable {
    let source:Int32,channel:Int,number:Int
    let cc:Bool
}
struct MIDIBinding:Codable {let address:MIDIAddress,target:MIDITarget}
struct MIDIInputEvent {
    let address:MIDIAddress,value:Int
    init?(source:Int32,word:UInt32) {
        guard word>>28==2 else {return nil}
        let status=Int(word>>16)&255,kind=status>>4
        guard [8,9,11].contains(kind) else {return nil}
        address=MIDIAddress(source:source,channel:status&15,number:Int(word>>8)&127,cc:kind==11)
        value=kind==8 ? 0 : Int(word)&127
    }
}
struct Pickup {
    var previous:Double?,applied:Double?
    mutating func accepts(_ next:Double,current:Double)->Bool {
        let captured=applied.map {abs($0-current)<0.0001} ?? false
        let crossed=previous.map {($0-current)*(next-current)<=0} ?? false
        let accept=captured || crossed || abs(next-current)<=0.5/127
        previous=next;applied=accept ? next : nil
        return accept
    }
}
enum KeyboardVoice:Equatable {case pad(Int), instrument(Int,Int,Int), track(UUID,Int,Int)}

// Core MIDI owns the event-list storage only for the duration of the callback.
final class MIDIController {
    private var client=MIDIClientRef(),port=MIDIPortRef()
    private var endpoints:[MIDIEndpointRef:Int32]=[:]
    private var changed:(([String],[Int32])->Void)?
    func start(onEvents:@escaping ([MIDIInputEvent])->Void,onSources:@escaping ([String],[Int32])->Void,onError:(String)->Void) {
        changed=onSources
        let status=MIDIClientCreateWithBlock("Light Studio" as CFString,&client) { [weak self] _ in
            DispatchQueue.main.async { self?.refresh() }
        }
        guard status==0 else {onError("MIDI unavailable (\(status)).");return}
        let result=MIDIInputPortCreateWithProtocol(client,"Controller input" as CFString,._1_0,&port) { list,context in
            guard let context else {return}
            let source=Int32(truncatingIfNeeded:Int(bitPattern:context))
            let batch=Self.decode(list,source:source)
            if !batch.isEmpty {DispatchQueue.main.async {onEvents(batch)}}
        }
        guard result==0 else {onError("MIDI input unavailable (\(result)).");return}
        refresh()
    }
    static func decode(_ list:UnsafePointer<MIDIEventList>,source:Int32)->[MIDIInputEvent] {
        var packet=cr_first_packet(list)!
        var events=[MIDIInputEvent]()
        for _ in 0..<list.pointee.numPackets {
            var i=0
            while i<Int(packet.pointee.wordCount) {
                let word=cr_packet_word(packet,UInt32(i))
                if let event=MIDIInputEvent(source:source,word:word) {events.append(event)}
                i += [1,1,1,2,2,4,1,1,2,2,2,3,3,4,4,4][Int(word>>28)]
            }
            packet=UnsafePointer(MIDIEventPacketNext(packet))
        }
        return events
    }
    private func refresh() {
        guard port != 0 else {return}
        var found=[MIDIEndpointRef:Int32](),names=[String]()
        for i in 0..<MIDIGetNumberOfSources() {
            let endpoint=MIDIGetSource(i)
            guard endpoint != 0 else {continue}
            var id:Int32=0
            if MIDIObjectGetIntegerProperty(endpoint,kMIDIPropertyUniqueID,&id) != 0 || id==0 {id=Int32(bitPattern:endpoint)}
            if endpoints[endpoint] != id {
                if endpoints[endpoint] != nil {MIDIPortDisconnectSource(port,endpoint)}
                guard MIDIPortConnectSource(port,endpoint,UnsafeMutableRawPointer(bitPattern:Int(id)))==0 else {continue}
            }
            found[endpoint]=id
            var name:Unmanaged<CFString>?
            MIDIObjectGetStringProperty(endpoint,kMIDIPropertyDisplayName,&name)
            names.append(name.map {$0.takeRetainedValue() as String} ?? "MIDI input")
        }
        for endpoint in endpoints.keys where found[endpoint]==nil {MIDIPortDisconnectSource(port,endpoint)}
        let removed=Set(endpoints.values).subtracting(found.values)
        endpoints=found;changed?(names.sorted(),Array(removed))
    }
    deinit {if port != 0 {MIDIPortDispose(port)};if client != 0 {MIDIClientDispose(client)}}
}

extension Studio {
    private func resolvedPad(_ strip:Int)->Int {bank*16+midiPage+strip}
    private func button(_ target:MIDITarget)->Bool {
        switch target {
        case let .strip(_,p),let .bus(_,p),let .track(_,p),let .rackPad(_,_,p):return p == .mute || p == .solo
        case let .surface(id,_):
            guard let c=surfaceControl(id) else{return false}
            return [.toggle,.momentary,.drum,.transport].contains(c.kind)
        case let .performance(id):return controls.first {$0.id==id}?.hold != nil
        case .master:return false
        }
    }
    private func trackStrip(_ target:MIDITarget)->(Int,MixParameter)? {
        switch target {
        case let .track(id,p):
            guard let tr=song.track(id),tr.kind != .drumRack else{return nil}
            return (tr.strip,p)
        case let .rackPad(id,key,p):
            guard let tr=song.track(id),tr.kind == .drumRack,let strip=tr.renderStrip(key) else{return nil}
            return (strip,p)
        default:return nil
        }
    }
    func midiTargetLabel(_ target:MIDITarget)->String {
        switch target{
        case let .track(id,p):return (song.track(id)?.name ?? "Missing track")+" · "+p.rawValue
        case let .rackPad(id,key,p):return (song.track(id)?.name ?? "Missing rack")+" / \(key+1) · "+p.rawValue
        case let .bus(id,p):return (session.groups?.first{$0.id==id}?.name ?? "Missing bus")+" · "+p.rawValue
        case let .surface(id,axis):
            if let c=surfaceControl(id){return c.name+(c.kind == .xy ? (axis==1 ? " · Y":" · X"):"")}
            return "Missing control"
        default:return target.label
        }
    }
    private func stripLevel(_ n:Int,_ p:MixParameter)->Double? {
        guard session.pads.indices.contains(n) else{return nil}
        let pad=session.pads[n]
        guard pad.instrumentNote==nil || sound.chain.padInstruments[n] != nil else{return nil}
        return p == .pan ? (pad.pan+1)/2 : pad.level
    }
    private func level(_ target:MIDITarget)->Double? {
        switch target {
        case .master:return session.outputLevel ?? 1
        case let .strip(i,p):return stripLevel(resolvedPad(i),p)
        case .track,.rackPad:
            guard let (n,p)=trackStrip(target) else{return nil}
            return stripLevel(n,p)
        case let .surface(id,axis):
            guard let c=surfaceControl(id) else{return nil}
            return surfaceFraction(c,axis:axis)
        case let .bus(id,_):return session.groups?.first {$0.id==id}?.volume
        case let .performance(id):
            guard let c=controls.first(where:{$0.id==id}) else {return nil}
            return c.fraction(performanceValue(c))
        }
    }
    private func applyStripMIDI(_ n:Int,_ p:MixParameter,value:Double,down:Bool) {
        guard session.pads.indices.contains(n) else{return}
        switch p {
        case .volume:mixPad(n,\.level,value)
        case .pan:mixPad(n,\.pan,2*value-1)
        case .mute:if down {mixPad(n,\.mute,!session.pads[n].mute)}
        case .solo:if down {mixPad(n,\.solo,session.pads[n].solo != true)}
        }
    }
    private func applyMIDI(_ target:MIDITarget,value:Double,down:Bool) {
        switch target {
        case .master:setOutputLevel(value)
        case let .performance(id):
            guard let c=controls.first(where:{$0.id==id}) else {return}
            if c.hold != nil {if down {hold(c)} else {lift(c)}} else {turn(c,c.mapped(value))}
        case let .bus(id,p):
            guard var g=session.groups?.first(where:{$0.id==id}) else {return}
            switch p {case .mute:if down {g.mute.toggle()};case .solo:if down {g.solo.toggle()};case .volume:g.volume=value;case .pan:return}
            setGroup(g)
        case let .strip(i,p):applyStripMIDI(resolvedPad(i),p,value:value,down:down)
        case .track,.rackPad:
            if let (n,p)=trackStrip(target){applyStripMIDI(n,p,value:value,down:down)}
        case let .surface(id,axis):
            guard let c=surfaceControl(id) else{return}
            if button(target){surfacePress(c,down:down)}else{surfaceTurn(c,value,axis:axis)}
        }
    }
    private func endNote(_ key:MIDIAddress) {
        guard let voice=midiNotes.removeValue(forKey:key),!midiNotes.values.contains(voice) else {return}
        switch voice {
        case .pad(let n):release(n)
        case let .instrument(n,ch,note):cr_keyboard(sound.core,Int32(n),Int32(ch),Int32(note),0)
        case let .track(id,note,token):releaseSongNote(track:id,key:note,token:token)
        }
    }
    func releaseMIDI(source:Int32?=nil) {
        for key in Array(midiNotes.keys) where source==nil || key.source==source {endNote(key)}
        for key in Array(midiButtons) where source==nil || key.source==source {
            if let target=session.midiMappings?.first(where:{$0.address==key})?.target {
                switch target {
                case .performance,.surface:applyMIDI(target,value:0,down:false)
                default:break
                }
            }
            midiButtons.remove(key)
        }
        midiPickup=midiPickup.filter {source != nil && $0.key.source != source}
    }
    func receiveMIDI(_ events:[MIDIInputEvent]) {
        guard midiActive,ready else {return}
        for event in events {
            let key=event.address,v=event.value
            if !key.cc && v==0 {endNote(key)}
            if busy && v>0 {continue}
            if midiLearning,let target=midiTarget {
                guard key.cc || (button(target) && v>0) else {continue}
                if button(target) && (key.cc ? v<64:v==0) {continue}
                releaseMIDI();learn(key,target);midiTarget=nil;midiLearning=false
                if button(target) {midiButtons.insert(key)}
                midiHint="Assigned "+midiTargetLabel(target)
                continue
            }
            if let target=session.midiMappings?.first(where:{$0.address==key})?.target {
                if case let .surface(id,_)=target,activeSurface?.controls.contains(where:{$0.id==id}) != true {continue}
                if button(target) {
                    let down=key.cc ? v>=64:v>0
                    if down,midiButtons.insert(key).inserted {applyMIDI(target,value:1,down:true)}
                    if !down,midiButtons.remove(key) != nil {applyMIDI(target,value:0,down:false)}
                } else if let current=level(target) {
                    let next=Double(v)/127
                    if midiPickup[key,default:Pickup()].accepts(next,current:current) {
                        applyMIDI(target,value:next,down:true)
                        midiPickup[key]?.applied=level(target)
                    }
                }
                continue
            }
            guard !key.cc,v>0 else {continue}
            endNote(key)
            if let track=session.trackSong?.tracks.first(where:{$0.strip==pad}) {
                let note=track.kind == .instrument ? key.number:(track.kind == .chops || track.kind == .drumRack) ? key.number-(session.firstMIDINote ?? 36):0
                if (0...127).contains(note){stepInput?(track.id,note,Double(v)/127)}
                if let token=auditionSongNote(track:track.id,key:note,velocity:Double(v)/127,performance:true){midiNotes[key] = .track(track.id,note,token)}
            } else if session.pads[pad].synth != nil {
                if startAudio(),cr_keyboard(sound.core,Int32(pad),Int32(key.channel),Int32(key.number),Int32(v)) {
                    midiNotes[key] = .instrument(pad,key.channel,key.number)
                }
            } else if session.keyboardMode == .instrument {
                guard sound.chain.instrument != nil,let n=session.pads[pad].instrumentNote != nil ? pad : session.pads.firstIndex(where:{$0.instrumentNote != nil}),startAudio() else {continue}
                if cr_keyboard(sound.core,Int32(n),Int32(key.channel),Int32(key.number),Int32(v)) {
                    midiNotes[key] = .instrument(n,key.channel,key.number)
                }
            } else {
                let i=key.number-(session.firstMIDINote ?? 36)
                guard (0..<16).contains(i) else {continue}
                let n=bank*16+i
                hit(n,velocity:Float(v)/127);midiNotes[key] = .pad(n)
            }
        }
    }
}

extension View {
    @MainActor func midiAssignment(_ studio:Studio,_ target:MIDITarget)->some View {
        overlay {
            if studio.midiLearning {
                Button {studio.midiTarget=target} label:{
                    RoundedRectangle(cornerRadius:4).fill(Color.white.opacity(0.06))
                        .overlay(RoundedRectangle(cornerRadius:4).stroke(studio.midiTarget==target ? Paint.gold : Paint.mint))
                }.buttonStyle(.plain).accessibilityLabel("Assign "+studio.midiTargetLabel(target))
            }
        }
    }
}
struct MIDILearnButton:View {
    @ObservedObject var studio:Studio
    var body:some View {
        Button {studio.midiLearning.toggle()} label:{
            Label(studio.midiLearning ? (studio.midiTarget==nil ? "Tap control" : "Move controller") : "Learn",systemImage:"pianokeys")
                .font(.caption.bold())
        }.accessibilityHint("Tap again to cancel")
    }
}
struct MIDISettings:View {
    @ObservedObject var studio:Studio
    @Environment(\.dismiss) var dismiss
    var body:some View {
        NavigationStack {
            Form {
                Section("Controllers") {
                    Text(studio.midiDevices.isEmpty ? "Connect a USB MIDI controller." : studio.midiDevices.joined(separator:", "))
                    if !studio.midiHint.isEmpty {Text(studio.midiHint)}
                }
                Section("Keyboard") {
                    if studio.session.trackSong != nil {
                        Text("Keys play the selected track. Select a track in Song or tap MIDI keys on a Perform keyboard.")
                    } else {
                    Picker("Play",selection:Binding(get:{studio.session.keyboardMode ?? .pads},set:studio.setKeyboard)) {
                        ForEach(KeyboardMode.allCases,id:\.self) {Text($0.rawValue).tag($0)}
                    }.pickerStyle(.segmented)
                    if studio.session.keyboardMode != .instrument {
                        let n=studio.session.firstMIDINote ?? 36
                        Stepper("First pad: "+Studio.noteName(n)+" (\(n))",value:Binding(get:{studio.session.firstMIDINote ?? 36},set:studio.setFirstNote),in:0...112)
                    } else {Text("Load an AUv3 instrument in Plug-ins and select one of its pads to play it chromatically.")}
                    }
                }
                Section("MIDI Learn") {
                    Text("In Mix or Perform, tap Learn, tap a control, then move its hardware knob, fader or button. Continuous controls take over when they reach the screen value.")
                    ForEach(studio.session.midiMappings ?? [],id:\.address) {b in
                        HStack {
                            Text("\(b.address.cc ? "CC":"Note") \(b.address.number) · Ch \(b.address.channel+1) → "+studio.midiTargetLabel(b.target))
                            Spacer()
                            Button("Remove") {studio.forget(b)}
                        }
                    }
                }
            }.navigationTitle("MIDI").navigationBarTitleDisplayMode(.inline)
            .toolbar {Button("Done") {dismiss()}}
        }
    }
}
