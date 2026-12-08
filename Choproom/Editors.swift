import SwiftUI

struct WaveView: View {
    let sample: Sample
    let selected: Int?
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            func x(_ frame: Int) -> CGFloat { w * CGFloat(frame)/CGFloat(sample.frames) }
            if let selected, selected < sample.count {
                let a = x(sample.cuts[selected]), b = x(sample.cuts[selected+1])
                context.fill(Path(CGRect(x:a,y:0,width:b-a,height:h)),with:.color(Paint.coral.opacity(0.16)))
            }
            let scale = CGFloat(max(sample.peaks.max() ?? 1, 0.02))
            var wave = Path()
            for (i,p) in sample.peaks.enumerated() {
                let x = w * (CGFloat(i)+0.5) / CGFloat(sample.peaks.count)
                let y = max(0.6, CGFloat(p)/scale*h*0.44)
                wave.move(to:CGPoint(x:x,y:h/2-y)); wave.addLine(to:CGPoint(x:x,y:h/2+y))
            }
            context.stroke(wave, with:.color(Paint.coral),lineWidth:max(1,w/CGFloat(max(1,sample.peaks.count))))
            for (i,cut) in sample.cuts.dropLast().enumerated() {
                let px = x(cut)
                var marker = Path(); marker.move(to:.init(x:px,y:0)); marker.addLine(to:.init(x:px,y:h))
                context.stroke(marker,with:.color(.white.opacity(selected == i ? 0.9 : 0.22)),lineWidth:1)
                if selected != nil { context.fill(Path(CGRect(x:px,y:0,width:5,height:5)),with:.color(.white.opacity(0.8))) }
            }
        }.background(Paint.panel).clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct ChopEditor: View {
    @ObservedObject var studio: Studio
    @State private var assignBank = false
    @State private var receipt = ""
    @Environment(\.horizontalSizeClass) private var widthClass
    var body: some View {
        if let sample = studio.sample {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 8) {
                    waveformTools(sample).frame(minWidth: 280, maxWidth: .infinity)
                    sliceMap(sample).frame(width: widthClass == .regular ? 260 : 190)
                }
                VStack(spacing: 8) { waveformTools(sample); sliceMap(sample) }
            }
            .confirmationDialog("Replace the first \(sample.count) pad assignments in bank \(bankLetters[studio.bank])?",
                                isPresented: $assignBank, titleVisibility: .visible) {
                Button("Map \(sample.count) chops") {
                    studio.assign(all: true)
                    receipt = "Mapped \(sample.count) chops to bank \(bankLetters[studio.bank])."
                }
                Button("Cancel", role: .cancel) {}
            }.onChange(of: sample.id) { _ in receipt = "" }
        } else {
            ContentUnavailableView("Choose a sample", systemImage: "waveform",
                                   description: Text("Import audio or record with the microphone above."))
        }
    }
    private func waveformTools(_ sample: Sample) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                DeskCaption("Choproom")
                Spacer()
                Text(String(format: "44.1 kHz · %.2f s", Double(sample.frames)/Double(sampleRate)))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            WaveTrimmer(studio: studio, s: sample).id(sample.id)
            HStack {
                Menu("Chop by", systemImage: "waveform.path") {
                    ForEach([1,4,8,16], id: \.self) { count in
                        Button("\(count) equal region\(count == 1 ? "" : "s")") {
                            studio.setCuts(Sample.equal(count, frames: sample.frames), for: sample.id)
                        }
                    }
                    Button("Detect transients") { studio.setCuts(sample.attacks, for: sample.id) }
                }
                Button("Split", systemImage: "scissors") { studio.split() }.disabled(sample.count == 16)
                Spacer()
                Button("Audition", systemImage: "speaker.wave.2.fill") { studio.audition() }
            }.buttonStyle(.bordered).font(.caption.bold())
            trim("Start", s: sample, boundary: studio.slice)
            trim("End", s: sample, boundary: studio.slice + 1)
        }.deskPanel()
    }
    private func sliceMap(_ sample: Sample) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                DeskCaption("Slices on pads")
                Spacer()
                Menu("Bank " + bankLetters[studio.bank]) {
                    ForEach(bankLetters.indices, id: \.self) { bank in
                        Button(bankLetters[bank]) { studio.selectBank(bank) }
                    }
                }.font(.caption.bold())
            }
            ForEach((0..<4).reversed(), id: \.self) { row in
                HStack(spacing: 3) {
                    ForEach(0..<4, id: \.self) { col in
                        let slice = row * 4 + col, n = studio.bank*16 + slice
                        let filled = slice < sample.count, tint = Paint.pad(slice)
                        Button {
                            studio.slice = slice
                            studio.audition()
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(padName(n)).font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
                                Text(filled ? "\(slice + 1)" : "—").font(.caption.bold())
                            }.frame(maxWidth: .infinity, minHeight: 30, alignment: .leading).padding(.leading, 4)
                                .background(filled ? tint.opacity(0.13) : Paint.raised, in: RoundedRectangle(cornerRadius: 4))
                                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(studio.slice == slice ? Paint.amber : Paint.line) }
                        }.buttonStyle(.plain).disabled(!filled)
                            .accessibilityLabel("Preview slice \(slice+1), maps to " + padName(n))
                    }
                }
            }
            Button("Map slices to bank " + bankLetters[studio.bank]) { assignBank = true }
                .font(.caption.bold()).buttonStyle(.borderedProminent).foregroundStyle(Paint.ground)
            Divider()
            Picker("Destination", selection: $studio.pad) {
                ForEach(0..<64, id: \.self) { Text(padName($0)).tag($0) }
            }.font(.caption)
            Button("Assign slice \(studio.slice + 1) to " + padName(studio.pad)) {
                studio.assign(all: false)
                receipt = "Assigned slice \(studio.slice + 1) to \(padName(studio.pad))."
            }.font(.caption).buttonStyle(.bordered)
            if !receipt.isEmpty { Text(receipt).font(.caption).foregroundStyle(Paint.mint) }
        }.deskPanel()
    }
    @ViewBuilder private func trim(_ label: String, s: Sample, boundary: Int) -> some View {
        let bounds = s.bounds(for:boundary), lo = bounds.lowerBound, hi = bounds.upperBound
        if lo < hi {
            VStack(spacing:1) {
                HStack { Text(label); Spacer(); Text(String(format:"%.3f s",Double(s.cuts[boundary])/Double(sampleRate))).monospacedDigit() }.font(.caption)
                Slider(value:Binding(get:{Double(s.cuts[boundary])},set:{studio.move(boundary,to:Int($0))}),in:Double(lo)...Double(hi),step:1).accessibilityLabel(label + " time")
            }
        }
    }
}

private struct HitSelection:Identifiable {
    let pattern:Int,pad:Int,step:Int
    var id:Int { (pattern*64+pad)*128+step }
}

private struct HitEditor:View {
    @ObservedObject var studio:Studio
    let hit:HitSelection
    @State var detail:StepDetail
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            Form {
                Stepper("Velocity · \(detail.velocity)",value:$detail.velocity,in:1...127)
                Slider(value:Binding(get:{Double(detail.velocity)},set:{detail.velocity=Int($0.rounded())}),in:1...127,step:1)
                    .accessibilityLabel("Hit velocity")
                ValueSlider(label:"Chance",readout:"\(detail.chance)%",value:Binding(get:{Double(detail.chance)},set:{detail.chance=Int($0.rounded())}),range:0...100)
                Picker("Hits per step",selection:$detail.repeats) {ForEach(1...4,id:\.self) {r in Text("\(r)×").tag(r)}}.pickerStyle(.segmented)
                Text("Chance is checked once per visit to this step. Repeats divide its interval evenly.").font(.footnote)
            }.navigationTitle(padName(hit.pad)+" · Step "+String(hit.step+1)).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {Button("Cancel") {dismiss()}}
                ToolbarItem(placement:.confirmationAction) {Button("Save hit") {
                    studio.editHit(pattern:hit.pattern,pad:hit.pad,step:hit.step,detail:detail);dismiss()
                }}
            }
        }
    }
}

struct StepEditor:View {
    @ObservedObject var studio:Studio
    let landscape:Bool
    @State private var page=0
    @State private var follow=true
    @State private var sounds=false
    @State private var clear=false
    @State private var applyBank=false
    @State private var editingHit:HitSelection?
    private var columns:Int {landscape ? 16 : 8}
    private var length:Int {4*studio.session.beats(studio.pattern)}
    private var lane:Lane {studio.session.patterns[studio.pattern][studio.pad]}
    private func note(_ ticks:Int)->String {
        switch ticks {case 0:return "Natural";case 1:return "1/16";case 2:return "1/8";case 4:return "1/4";case 8:return "1/2";case 16:return "1 bar";default:return "\(ticks)/16"}
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("Pattern").font(.headline)
                BankSelector(selected:studio.pattern) {studio.clock(pattern:$0);page=0}
                Spacer()
                Menu("Bank "+bankLetters[studio.bank]) {
                    ForEach(0..<4,id:\.self) {b in Button("Bank "+bankLetters[b]) {studio.selectBank(b)}}
                }
            }
            selectedSound
            Text("Tap a step to toggle it. Hold for velocity, chance and repeats.").font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("Track timing · "+padName(studio.pad)) {
                Picker("Step interval",selection:Binding(get:{lane.interval},set:{studio.setTrackTiming(interval:$0,gate:lane.gate)})) {
                    ForEach([1,2,4,8],id:\.self) {n in Text(note(n)).tag(n)}
                }
                Picker("Note length",selection:Binding(get:{lane.gate},set:{studio.setTrackTiming(interval:lane.interval,gate:$0)})) {
                    Text("Natural").tag(0)
                    ForEach(1...128,id:\.self) {n in Text(note(n)).tag(n)}
                }
                Picker("Track loop",selection:Binding(get:{lane.beats ?? 0},set:{studio.setLaneBeats($0==0 ? nil : $0)})) {
                    Text("Follow pattern").tag(0)
                    ForEach(1...32,id:\.self) {n in Text("\(n) beats").tag(n)}
                }
                Button("Use this interval and note length for bank "+bankLetters[studio.bank]) {applyBank=true}
                Button("Clear track steps",role:.destructive) {clear=true}
            }
            timeline
            DisclosureGroup("Pattern settings") {
                Stepper("Length · \(studio.session.beats(studio.pattern)) beats",value:Binding(get:{studio.session.beats(studio.pattern)},set:studio.setBeats),in:1...32)
                Stepper("\(Int(studio.session.tempo)) BPM",value:Binding(get:{Int(studio.session.tempo)},set:{studio.clock(tempo:Double($0))}),in:40...240)
                ValueSlider(label:"Swing",readout:"\(Int((50+studio.session.swing*50).rounded()))%",value:Binding(get:{studio.session.swing},set:{studio.clock(swing:$0)}),range:0...0.5)
            }
            AutomationEditor(studio:studio)
            HStack {
                Button("Resample",systemImage:"waveform.badge.plus") {Task {await studio.bounce(resample:true)}}
                Spacer()
                Button("Export WAV",systemImage:"square.and.arrow.up") {Task {await studio.bounce(resample:false)}}
            }.buttonStyle(.bordered)
        }.sheet(isPresented:$sounds) {TrackSoundChooser(studio:studio)}
        .sheet(item:$editingHit) {hit in
            HitEditor(studio:studio,hit:hit,detail:studio.session.patterns[hit.pattern][hit.pad].details?[hit.step] ?? StepDetail())
        }
        .confirmationDialog("Clear steps on "+padName(studio.pad)+"?",isPresented:$clear,titleVisibility:.visible) {
            Button("Clear steps",role:.destructive) {studio.clearLane()}
        }
        .confirmationDialog("Apply this timing to all 16 tracks in bank "+bankLetters[studio.bank]+"?",isPresented:$applyBank,titleVisibility:.visible) {
            Button("Apply to bank") {studio.setTrackTiming(interval:lane.interval,gate:lane.gate,bankWide:true)}
        }
    }
    private var selectedSound:some View {
        let p=studio.session.pads[studio.pad]
        return HStack {
            VStack(alignment:.leading) {
                Text(padName(studio.pad)+" · "+studio.padTitle(studio.pad)).font(.headline).lineLimit(1)
                if let s=studio.session.samples.first(where:{$0.id==p.sample}) {
                    Text(s.name+" · "+s.title(p.slice)).font(.caption2).lineLimit(1)
                }
            }
            if let s=studio.session.samples.first(where:{$0.id==p.sample}) {
                TrackWave(studio:studio,s:s,slice:p.slice).frame(maxWidth:.infinity).frame(height:35)
            } else {Spacer()}
            Button("Sound…") {sounds=true}
        }
    }
    private var timeline:some View {
        TimelineView(.animation(minimumInterval:0.05,paused:!studio.playing)) {_ in
            let head=studio.playing ? studio.head : -1
            let current=min((length-1)/columns,follow && head>=0 ? head/columns : page)
            let first=current*columns
            VStack(spacing:4) {
                HStack {
                    Button {follow=false;page=max(0,current-1)} label:{Image(systemName:"chevron.left")}
                        .disabled(current==0).accessibilityLabel("Previous beats")
                    Text("Beats \(first/4+1)–\(min(length,first+columns)/4)").font(.subheadline.monospacedDigit())
                    Button {follow=false;page=current+1} label:{Image(systemName:"chevron.right")}
                        .disabled(first+columns>=length).accessibilityLabel("Next beats")
                    Spacer()
                    Toggle("Follow",isOn:$follow).fixedSize().font(.caption)
                }
                HStack(spacing:3) {
                    Color.clear.frame(width:30,height:14)
                    Text("Track").font(.caption2).frame(width:landscape ? 86 : 65,alignment:.leading)
                    ForEach(0..<columns,id:\.self) {i in
                        Text(i%4==0 && first+i<length ? String((first+i)/4+1) : "·")
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).frame(maxWidth:.infinity)
                    }
                }
                ForEach(studio.bank*16..<studio.bank*16+16,id:\.self) {n in
                    row(n,first:first,head:head)
                }
            }
        }
    }
    private func row(_ n:Int,first:Int,head:Int)->some View {
        let track=studio.session.patterns[studio.pattern][n], loop=studio.session.laneTicks(studio.pattern,n)
        let tint=Paint.banks[n/16]
        return HStack(spacing:3) {
            ZStack {
                Image(systemName:"speaker.wave.2.fill").font(.caption).foregroundStyle(tint)
                PadTouch(label:"Preview "+studio.padTitle(n),press:{studio.hit(n,record:false)},release:{studio.release(n)})
            }.frame(width:30,height:34)
            Button {studio.pad=n} label:{
                VStack(alignment:.leading,spacing:0) {Text(padName(n)).font(.caption2.monospaced());Text(studio.padTitle(n)).font(.caption.bold()).lineLimit(1)}
                    .frame(width:landscape ? 86 : 65,alignment:.leading)
            }.buttonStyle(.plain).foregroundStyle(n==studio.pad ? tint : .primary)
            ForEach(0..<columns,id:\.self) {i in
                let tick=first+i, local=tick%loop,step=local/track.interval
                let playable=tick<length && local%track.interval==0
                let lit=playable && track.on(step)
                let detail=track.details?[step] ?? StepDetail()
                let edit={studio.pad=n;editingHit=HitSelection(pattern:studio.pattern,pad:n,step:step)}
                let toggle={studio.pad=n;studio.toggleStep(step)}
                RoundedRectangle(cornerRadius:4)
                    .fill(lit ? tint.opacity(0.35+0.65*Double(detail.velocity)/127) : (tick/4)%2==0 ? Paint.raised : Paint.panel)
                    .overlay {
                        if !playable {Capsule().fill(.gray.opacity(0.4)).frame(width:6,height:2)}
                        else if lit && detail.repeats>1 {Text("×"+String(detail.repeats)).font(.caption2.bold()).foregroundStyle(Paint.ground)}
                        else if lit && detail.chance<100 {Text("%").font(.caption2.bold()).foregroundStyle(Paint.ground)}
                    }
                    .overlay(RoundedRectangle(cornerRadius:4).stroke(head==tick ? Color.white : Color.clear,lineWidth:2))
                    .frame(maxWidth:.infinity,minHeight:32).contentShape(Rectangle())
                    .gesture(LongPressGesture(minimumDuration:0.35).exclusively(before:TapGesture()).onEnded {gesture in
                        switch gesture {case .first:edit();case .second:toggle()}
                    }).disabled(!playable)
                    .accessibilityElement().accessibilityAddTraits(.isButton)
                    .accessibilityLabel(padName(n)+", beat \(tick/4+1), sixteenth \(tick%4+1), "+(lit ? "on":"off"))
                    .accessibilityAction {if playable {toggle()}}
                    .accessibilityAction(named:"Edit hit") {if playable {edit()}}
            }
        }
    }
}

struct TrackWave:View {
    let studio:Studio,s:Sample,slice:Int
    var tint: Color = Paint.mint
    var body:some View {
        let core=studio.sound.core, slot=studio.session.samples.firstIndex {$0.id==s.id} ?? -1
        return Canvas {ctx,size in
            guard s.cuts.indices.contains(slice),s.cuts.indices.contains(slice+1) else {return}
            let count=max(1,Int(size.width));var lo=Array(repeating:Float(0),count:count),hi=lo
            guard cr_waveform(core,Int32(slot),Int32(s.cuts[slice]),Int32(s.cuts[slice+1]),Int32(count),&lo,&hi) else {return}
            var line=Path()
            for i in 0..<count {
                line.move(to:CGPoint(x:CGFloat(i),y:size.height*(0.5-0.48*Double(hi[i]))))
                line.addLine(to:CGPoint(x:CGFloat(i),y:size.height*(0.5-0.48*Double(lo[i]))+0.6))
            }
            ctx.stroke(line,with:.color(tint),lineWidth:1)
        }.background(Paint.panel).accessibilityLabel("Waveform for "+s.name)
    }
}

private struct TrackSoundChooser:View {
    @ObservedObject var studio:Studio
    @Environment(\.dismiss) private var dismiss
    @State private var selected:UUID?
    @State private var part=0
    private var sample:Sample? {studio.session.samples.first {$0.id==selected} ?? studio.session.samples.first}
    var body:some View {
        NavigationStack {
            Form {
                Picker("Sample",selection:Binding(get:{sample?.id},set:{selected=$0;part=0})) {
                    ForEach(studio.session.samples) {s in Text(s.name).tag(Optional(s.id))}
                }
                if let s=sample {
                    Picker("Chop",selection:$part) {ForEach(0..<s.count,id:\.self) {n in Text(s.title(n)).tag(n)}}
                    TrackWave(studio:studio,s:s,slice:part).frame(height:84)
                    Button("Preview sound",systemImage:"speaker.wave.2") {
                        if studio.startAudio() {cr_audition(studio.sound.core,SoundEngine.native(Pad(sample:s.id,slice:part),in:studio.session))}
                    }
                    Button("Assign to "+padName(studio.pad)) {
                        studio.selectSample(s.id);studio.slice=part;studio.assign(all:false);dismiss()
                    }
                }
            }.navigationTitle("Track sound").navigationBarTitleDisplayMode(.inline)
            .toolbar {Button("Cancel") {dismiss()}}
            .onAppear {let p=studio.session.pads[studio.pad];selected=p.sample;part=p.sample==nil ? 0 : p.slice}
        }
    }
}

struct ValueSlider: View {
    let label: String, readout: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var body: some View {
        VStack(spacing:2) {
            HStack { Text(label); Spacer(); Text(readout).foregroundStyle(.secondary).monospacedDigit() }.font(.subheadline)
            Slider(value:$value,in:range).accessibilityLabel(label).accessibilityValue(readout)
        }
    }
}
struct PadSettings: View {
    @ObservedObject var studio: Studio
    private func bind<T>(_ key: WritableKeyPath<Pad,T>) -> Binding<T> {
        Binding(get:{studio.session.pads[studio.pad][keyPath:key]},set:{studio.editPad(key,$0)})
    }
    var body: some View {
        let p = studio.session.pads[studio.pad]
        Form {
            Section("Pad name") {
                TextField("Use sample or note name",text:Binding(get:{p.customName ?? ""},set:{studio.renamePad(studio.pad,$0)}))
                if p.customName != nil {Button("Use original name") {studio.renamePad(studio.pad,"")}}
            }
            Section(studio.padTitle(studio.pad)) {
                ValueSlider(label:"Level",readout:"\(Int(p.level*100))%",value:bind(\.level),range:0...1)
                if p.instrumentNote == nil { ValueSlider(label:"Pan",readout:p.pan == 0 ? "Centre" : String(format:"%+.0f",p.pan*100),value:bind(\.pan),range: -1...1) }
                if p.instrumentNote == nil {
                    Picker("Sample playback",selection:Binding(get:{p.playbackMode},set:{studio.editPad(\.sampleMode,$0)})) {
                        Text("Stretch").tag(SampleMode.stretch)
                        Text("Repitch").tag(SampleMode.repitch)
                    }.pickerStyle(.segmented)
                    if p.playbackMode == .stretch {
                        Picker("Duration",selection:Binding(get:{p.fitBeats ?? 0},set:{studio.editPad(\.fitBeats,$0)})) {
                            Text("Percentage").tag(0)
                            ForEach(1...32,id:\.self) { Text("\($0) beats").tag($0) }
                        }
                        if (p.fitBeats ?? 0) == 0 {
                            ValueSlider(label:"Sample length",readout:"\(p.stretchPercent ?? 100)%",
                                value:Binding(get:{Double(p.stretchPercent ?? 100)},set:{studio.editPad(\.stretchPercent,Int($0.rounded()))}),range:25...400)
                        }
                    }
                }
                Stepper("Pitch  \(p.semitones) st",value:Binding(get:{p.semitones},set:{ newPitch in
                    if p.sampleMode == nil { studio.editPad(\.sampleMode,p.playbackMode) }
                    studio.editPad(\.semitones,newPitch)
                }),in: -24...24)
                Toggle("Mute",isOn:bind(\.mute))
                if p.instrumentNote == nil {
                Toggle("Reverse",isOn:bind(\.reverse)); Toggle("Hold to play",isOn:bind(\.gate))
                Picker("Choke group",selection:bind(\.choke)) {
                    Text("Off").tag(0); ForEach(1...4,id:\.self) { Text("Group \($0)").tag($0) }
                }
                }
            }
        }
    }
}
private enum RackEffect: String, CaseIterable {
    case compression = "Compressor", drive = "Saturation", crush = "Bitcrusher"
    case graphic = "Graphic EQ", cutoff = "Low-pass filter", delay = "Tempo delay", reverb = "Room reverb"
    var scopeStage:Int {
        switch self {case .compression:return 0;case .drive:return 1;case .crush:return 2
        case .cutoff:return 3;case .graphic:return 4;case .delay:return 5;case .reverb:return 6}
    }
    var key: WritableKeyPath<Rack,Double> {
        switch self {
        case .graphic: return \.cutoff // Graphic EQ uses its four band gains.
        case .compression: return \.compression
        case .drive: return \.drive
        case .crush: return \.crush
        case .cutoff: return \.cutoff
        case .delay: return \.delay
        case .reverb: return \.reverb
        }
    }
    func active(_ rack: Rack) -> Bool {
        if let enabled = rack.enabledEffects { return enabled.contains(rawValue) }
        if self == .graphic { return rack.highPassOn == true || rack.lowPassOn == true || (0..<4).contains { rack.band($0) != 0 } }
        return self == .cutoff ? rack.cutoff < 18_000 || rack.resonance > 0 : rack[keyPath:key] > 0
    }
}

struct EffectsView: View {
    @ObservedObject var studio: Studio
    var pad: Int? = nil
    var busID: UUID? = nil
    var masteringDesk = false
    @State private var selectedEffect = RackEffect.graphic
    @State private var showLimiter = false
    private var bus:MixerGroup? {studio.session.groups?.first {$0.id==busID}}
    @State private var plugins = false
    private var scopeTarget:Int {
        if let busID {return studio.session.groups?.firstIndex(where:{$0.id==busID}).map {65+$0} ?? -1}
        return pad ?? 64
    }
    private var rack: Rack { if busID != nil {return bus?.fx ?? Rack()}
        return pad.map { studio.session.pads[$0].fx ?? Rack() } ?? studio.session.rack }
    private var insert: PluginState? {
        if busID != nil {return nil}
        if let pad { return studio.session.pads[pad].insert }
        return studio.session.insert
    }
    private func setRack(_ updated: Rack) {
        if var group=bus {group.fx=updated;studio.setGroup(group)} else if let pad { studio.setPadRack(pad,updated) } else { studio.setMasterRack(updated) }
    }
    private func change(_ key: WritableKeyPath<Rack,Double>, _ value: Double) {
        var next = rack; next[keyPath:key] = value; setRack(next)
    }
    private func enable(_ effect: RackEffect, _ on: Bool) {
        var next = rack
        next.enabledEffects = RackEffect.allCases.filter { $0 == effect ? on : $0.active(rack) }.map(\.rawValue)
        if effect == .graphic { next.bands = Array(repeating:0,count:4);next.highPassOn=false;next.lowPassOn=false } else if effect == .cutoff {
            next.cutoff = on ? 8000 : 18000; next.resonance = 0
        } else { next[keyPath:effect.key] = on ? 0.25 : 0 }
        setRack(next)
    }
    var body: some View {
        Group {
            if masteringDesk { masterWorkspace } else { inlineRack }
        }
        .onAppear {cr_scope_select(studio.sound.core,Int32(scopeTarget))}
        .onChange(of:scopeTarget) {_,next in cr_scope_select(studio.sound.core,Int32(next))}
        .onDisappear {cr_scope_select(studio.sound.core,-1)}
        .sheet(isPresented:$plugins,onDismiss:{ studio.savePluginStates(); studio.flush() }) {
            PluginDesk(pad:pad,masterOnly:pad == nil,studio:studio)
        }
    }
    private var inlineRack: some View {
        VStack(alignment:.leading,spacing:12) {
            Text(busID != nil ? "Bus FX" : (pad == nil ? "Mastering" : "Pad FX")).font(.title2.bold())
            if busID==nil && pad==nil {
                ValueSlider(label:"Master output",readout:AutoControl.volume.display(studio.session.outputLevel ?? 1),
                            value:Binding(get:{studio.session.outputLevel ?? 1},set:studio.setOutputLevel),range:0...1)
            }
            if busID==nil {Toggle("Write automation",isOn:$studio.writeAutomation)}
            if let pad, studio.session.pads[pad].instrumentNote != nil && studio.sound.chain.padInstruments[pad] == nil {
                Button("Enable instrument channel") { Task { await studio.prepareInstrumentStrip(pad) } }
            } else {
                addMenu
                ForEach(RackEffect.allCases.filter { $0.active(rack) }, id: \.self) { effect in effectCard(effect) }
                if let insert {
                    Button { plugins = true } label: { Label(insert.name,systemImage:"puzzlepiece.extension") }
                }
                if pad==nil && busID==nil,let settings=studio.session.limiter {LimiterPanel(studio:studio,settings:settings)}
            }
        }
    }
    private var addMenu: some View {
        Menu {
            ForEach(RackEffect.allCases.filter { !$0.active(rack) }, id: \.self) { effect in
                Button(effect.rawValue) {
                    enable(effect, true)
                    selectedEffect = effect
                    showLimiter = false
                }
            }
            if pad == nil && busID == nil && studio.session.limiter == nil {
                Button("Master limiter") { studio.setLimiter(MasterLimit()); showLimiter = true }
            }
            if busID == nil { Button("AUv3 effect…") { plugins = true } }
        } label: { Label("Add FX", systemImage: "plus.circle.fill") }.buttonStyle(.bordered)
    }
    private func response(_ effect: RackEffect) -> some View {
        TimelineView(.animation(minimumInterval: 0.08, paused: !studio.playing || studio.session.automation?.isEmpty != false)) { _ in
            RackPlot(effect: effect, rack: busID != nil ? rack : studio.displayRack(rack, target: pad ?? 64),
                     bpm: studio.session.tempo, height: masteringDesk ? 138 : 82)
        }.frame(maxWidth: .infinity)
    }
    private func bandGain(_ i: Int) -> Binding<Double> {
        Binding(get: { rack.band(i) }, set: { gain in
            var next = rack
            if !RackEffect.graphic.active(next) {
                next.enabledEffects = RackEffect.allCases.filter { $0 == .graphic || $0.active(rack) }.map(\.rawValue)
            }
            var bands = (0..<4).map { next.band($0) }
            bands[i] = gain
            next.bands = bands
            setRack(next)
        })
    }
    private func effectCard(_ effect: RackEffect) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(effect.rawValue).font(.headline)
                Spacer()
                if effect.active(rack) {
                    Button { enable(effect, false) } label: { Image(systemName: "minus.circle") }
                        .accessibilityLabel("Remove " + effect.rawValue)
                } else {
                    Button("Add to chain") { enable(effect, true) }.font(.caption.bold())
                }
            }
            if masteringDesk { response(effect) }
            else {
                HStack(alignment: .top, spacing: 12) {
                    response(effect)
                    EffectWaveforms(studio: studio, target: scopeTarget, stage: effect.scopeStage).frame(maxWidth: .infinity)
                }
            }
            if effect == .graphic {
                let labels = ["100 Hz", "400 Hz", "1.6 kHz", "6.4 kHz"]
                if masteringDesk {
                    HStack(spacing: 4) {
                        ForEach(0..<4, id: \.self) { i in
                            let gain = bandGain(i)
                            DeskDial(label: labels[i], valueText: String(format: "%+.1f dB", gain.wrappedValue),
                                     value: Binding(get: { (gain.wrappedValue + 12) / 24 },
                                                    set: { gain.wrappedValue = $0*24 - 12 }))
                        }
                    }
                } else {
                    ForEach(0..<4, id: \.self) { i in
                        ValueSlider(label: labels[i], readout: String(format: "%+.1f dB", rack.band(i)),
                                    value: bandGain(i), range: -12...12)
                    }
                }
                if effect.active(rack) {
                    cutFilter("High-pass", frequency: \.highPassHz, enabled: \.highPassOn, initial: 80)
                    cutFilter("Low-pass", frequency: \.lowPassHz, enabled: \.lowPassOn, initial: 12000)
                }
            } else if effect.active(rack) {
                if effect == .cutoff {
                    ValueSlider(label: "Cutoff", readout: String(format: "%.1f kHz",rack.cutoff/1000),
                                value: Binding(get: { log10(rack.cutoff) }, set: { change(\.cutoff, pow(10,$0)) }),
                                range: log10(40.0)...log10(18000.0))
                    amount("Resonance", \.resonance)
                } else { amount("Amount", effect.key) }
            }
            if masteringDesk { EffectWaveforms(studio: studio, target: scopeTarget, stage: effect.scopeStage) }
        }.deskPanel()
    }

    private var masterWorkspace: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 8) {
                chain.frame(width: 145)
                masterDetail.frame(minWidth: 235, maxWidth: .infinity)
                outputPanel.frame(width: 126)
            }
            VStack(alignment: .leading, spacing: 8) { chain; masterDetail; outputPanel }
        }
    }
    private var chain: some View {
        VStack(alignment: .leading, spacing: 6) {
            DeskCaption("Master chain")
            ForEach(RackEffect.allCases.filter { $0.active(rack) || $0 == .graphic || $0 == selectedEffect }, id: \.self) { effect in
                Button { selectedEffect = effect; showLimiter = false } label: {
                    chainLabel(effect.rawValue, enabled: effect.active(rack), selected: !showLimiter && selectedEffect == effect)
                }.buttonStyle(.plain)
            }
            Button { showLimiter = true } label: {
                chainLabel("Limiter", enabled: studio.session.limiter != nil, selected: showLimiter)
            }.buttonStyle(.plain)
            if let insert {
                Button(insert.name, systemImage: "puzzlepiece.extension") { plugins = true }.font(.caption).lineLimit(2)
            }
            addMenu.font(.caption)
            Toggle("Write automation", isOn: $studio.writeAutomation).font(.caption)
            Button { Task { await studio.bounce(resample: false) } } label: {
                Label("Bounce WAV", systemImage: "square.and.arrow.up").font(.caption.bold()).frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).foregroundStyle(Paint.ground)
        }.deskPanel()
    }
    private func chainLabel(_ title: String, enabled: Bool, selected: Bool) -> some View {
        HStack(spacing: 5) {
            Circle().fill(enabled ? Paint.mint : Color.secondary.opacity(0.4)).frame(width: 6, height: 6)
            Text(title).font(.caption.bold()).lineLimit(2)
            Spacer()
        }.padding(7).background(selected ? Paint.amber.opacity(0.12) : Paint.raised, in: RoundedRectangle(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(selected ? Paint.amber : Paint.line) }
            .accessibilityValue(enabled ? "In chain" : "Available").accessibilityAddTraits(selected ? .isSelected : [])
    }
    @ViewBuilder private var masterDetail: some View {
        if showLimiter {
            if let settings = studio.session.limiter { LimiterPanel(studio: studio, settings: settings) }
            else { Button("Add master limiter") { studio.setLimiter(MasterLimit()) }.buttonStyle(.bordered).deskPanel() }
        } else { effectCard(selectedEffect) }
    }
    private var outputPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            DeskCaption("Master output")
            HStack {
                StereoPeakMeter(studio: studio, target: 64).frame(width: 22, height: 70)
                DeskDial(label: "Gain", valueText: gainReadout(studio.session.outputLevel ?? 1),
                         value: Binding(get: { studio.session.outputLevel ?? 1 }, set: studio.setOutputLevel))
            }
            if studio.session.limiter != nil {
                TimelineView(.periodic(from: .now, by: 0.15)) { _ in
                    let levels = cr_levels(studio.sound.core)
                    VStack(alignment: .leading, spacing: 4) {
                        meterValue("Integrated", levels.integrated, "LUFS")
                        meterValue("True peak", levels.truePeak, "dBTP")
                        meterValue("Reduction", levels.reduction, "dB")
                    }
                }
            }
        }.deskPanel()
    }
    private func meterValue(_ title: String, _ reading: Float, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            DeskCaption(title)
            Text(reading <= -199 ? "—" : String(format: "%.1f %@", reading, unit)).font(.caption.monospacedDigit())
        }
    }
    private func cutFilter(_ title:String,frequency:WritableKeyPath<Rack,Double?>,
                           enabled:WritableKeyPath<Rack,Bool?>,initial:Double) -> some View {
        VStack {
            Toggle(title,isOn:Binding(get:{rack[keyPath:enabled] == true},set:{on in
                var next=rack;next[keyPath:enabled]=on;setRack(next)
            }))
            if rack[keyPath:enabled] == true {
                let hz=rack[keyPath:frequency] ?? initial
                ValueSlider(label:"Cutoff",readout:String(format:"%.0f Hz",hz),value:Binding(get:{log10(hz)},set:{v in
                    var next=rack;next[keyPath:frequency]=pow(10,v);setRack(next)
                }),range:log10(20.0)...log10(20000.0))
            }
        }
    }
    private func amount(_ name: String,_ key: WritableKeyPath<Rack,Double>) -> some View {
        ValueSlider(label:name,readout:"\(Int((rack[keyPath:key]*100).rounded()))%",
                    value:Binding(get:{ rack[keyPath:key] },set:{ change(key,$0) }),range:0...1)
    }
}

private struct RackPlot: View {
    let effect: RackEffect
    let rack: Rack
    let bpm: Double
    var height: CGFloat = 82
    private static let room: [Float] = {
        var bins = Array(repeating:Float(0),count:160)
        cr_room_envelope(&bins,160)
        return bins
    }()
    private var scale: String {
        switch effect {
        case .graphic: return "20 Hz–20 kHz · gain −24 to +24 dB"
        case .cutoff: return "20 Hz–20 kHz · gain −48 to +18 dB"
        case .compression: return "Input → · Output ↑ · −60 to 0 dB"
        case .delay: return String(format:"Echo level · time 0–%.2f s",6*30/bpm)
        case .reverb: return "Wet impulse peak · −80 to 0 dB · 1 second"
        case .crush: return "Input → · Output ↑ · 16 quantisation levels in view"
        default: return "Input → · Output ↑ · −1 to +1"
        }
    }
    var body: some View {
        VStack(spacing:3) {
            Canvas { ctx,size in
                let w=size.width,h=size.height,m=rack.native
                var grid=Path(),line=Path()
                for i in 0...4 {
                    let x=w*CGFloat(i)/4, y=h*CGFloat(i)/4
                    grid.move(to:.init(x:x,y:0));grid.addLine(to:.init(x:x,y:h))
                    grid.move(to:.init(x:0,y:y));grid.addLine(to:.init(x:w,y:y))
                }
                ctx.stroke(grid,with:.color(.white.opacity(0.13)),lineWidth:1)
                if effect == .delay {
                    for i in 0...6 {
                        let v=i==0 ? 1 : rack.delay*pow(0.38,Double(i-1))
                        let x=w*CGFloat(i)/6
                        line.move(to:.init(x:x,y:h));line.addLine(to:.init(x:x,y:h*(1-v)))
                    }
                } else {
                    let count=max(2,Int(w))
                    for i in 0...count {
                        let t=Double(i)/Double(count)
                        let v:Double
                        switch effect {
                        case .graphic,.cutoff:
                            let db=cr_response(m,effect == .graphic,20*pow(1000,t))
                            v=effect == .graphic ? (db+24)/48 : (db+48)/66
                        case .compression:
                            let input=Float(pow(10,(60*t-60)/20))
                            v=(Double(20*log10(cr_transfer(m,0,input)))+60)/60
                        case .drive,.crush:
                            let extent=effect == .crush ? 8/pow(2,15-11*rack.crush) : 1
                            v=(Double(cr_transfer(m,effect == .drive ? 1 : 2,Float((t*2-1)*extent)))/extent+1)/2
                        case .reverb:
                            let peak=Double(Self.room[min(159,Int(t*160))])*rack.reverb
                            v=(20*log10(max(0.0001,peak))+80)/80
                        case .delay: v=0
                        }
                        let point=CGPoint(x:w*t,y:h*(1-min(1,max(0,v))))
                        if i==0 { line.move(to:point) } else { line.addLine(to:point) }
                    }
                }
                ctx.stroke(line,with:.color(Paint.amber),lineWidth:2)
                if effect == .graphic {
                    let frequencies=[100.0,400,1600,6400]
                    for (i,hz) in frequencies.enumerated() {
                        let x=w*log10(hz/20)/3, y=h*(0.5-cr_response(m,true,hz)/48)
                        ctx.fill(Path(ellipseIn:CGRect(x:x-3.5,y:y-3.5,width:7,height:7)),with:.color(Paint.banks[i]))
                    }
                }
            }.frame(height:height).padding(4).background(Paint.ground,in:RoundedRectangle(cornerRadius:6))
            Text(scale).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        }.accessibilityElement(children:.ignore).accessibilityLabel(effect.rawValue+" response. "+scale)
    }
}

private struct WaveTrimmer: View {
    @ObservedObject var studio: Studio
    let s: Sample
    @State private var span = 1.0
    @State private var origin = 0.0
    @State private var pinchSpan: Double?
    @State private var anchor = 0.0
    @State private var panStart: Double?
    @State private var dragFrame: Int?
    private func zoom(_ next: Double, around fraction:Double, anchor frame:Double) {
        span = min(1,max(1/Double(s.frames),next))
        origin = max(0,min(1-span,frame-fraction*span))
    }
    var body: some View {
        VStack(spacing: 5) {
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                Canvas { ctx, size in
                    let mid = size.height/2
                    var path = Path()
                    for (i, peak) in s.peaks.enumerated() {
                        let x = width * (CGFloat(i)+0.5)/CGFloat(s.peaks.count)
                        let h = max(0.5, min(1, CGFloat(peak))*mid)
                        path.move(to: .init(x:x,y:mid-h)); path.addLine(to: .init(x:x,y:mid+h))
                    }
                    ctx.stroke(path, with: .color(.secondary), lineWidth: 1)
                    let visible = CGRect(x: width*origin, y: 1, width: max(2,width*span), height: size.height-2)
                    ctx.fill(Path(visible), with: .color(Paint.amber.opacity(0.15)))
                    ctx.stroke(Path(visible.insetBy(dx:0.5,dy:0)), with: .color(Paint.amber), lineWidth: 1)
                }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    origin = max(0, min(1-span, g.location.x/width - span/2))
                })
            }.frame(height: 21).background(Paint.ground).accessibilityHidden(true)
            GeometryReader { geo in
                let w=max(1,geo.size.width), h=geo.size.height
                let start=Int(origin*Double(s.frames)), end=min(s.frames,max(start+1,Int((origin+span)*Double(s.frames))))
                let slot=studio.session.samples.firstIndex { $0.id == s.id } ?? -1
                let core=studio.sound.core, part=studio.slice
                ZStack(alignment:.topLeading) {
                    Canvas { ctx,size in
                        let count=max(2,Int(size.width))
                        var lo=Array(repeating:Float(0),count:count), hi=lo
                        guard cr_waveform(core,Int32(slot),Int32(start),Int32(end),Int32(count),&lo,&hi) else { return }
                        let x1=w*Double(s.cuts[part]-start)/Double(end-start)
                        let x2=w*Double(s.cuts[part+1]-start)/Double(end-start)
                        ctx.fill(Path(CGRect(x:x1,y:0,width:x2-x1,height:h)),with:.color(Paint.amber.opacity(0.16)))
                        var wave=Path()
                        for i in 0..<count {
                            let x=CGFloat(i)
                            wave.move(to:.init(x:x,y:h*(0.5-0.47*Double(hi[i]))))
                            wave.addLine(to:.init(x:x,y:h*(0.5-0.47*Double(lo[i]))+0.8))
                        }
                        ctx.stroke(wave,with:.color(Color(white:0.88)),lineWidth:1)
                        for (index, cut) in s.cuts.enumerated() where cut>=start && cut<=end {
                            let x=w*Double(cut-start)/Double(end-start)
                            var line=Path();line.move(to:.init(x:x,y:0));line.addLine(to:.init(x:x,y:h))
                            let tint = Paint.pad(index)
                            ctx.stroke(line, with:.color(tint), lineWidth:1)
                            if index < s.count {
                                ctx.draw(Text(String(index+1)).font(.caption2.bold()).foregroundStyle(tint), at: CGPoint(x:x+3,y:2), anchor:.topLeading)
                            }
                        }
                    }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged { g in
                        guard pinchSpan==nil else {return}
                        if panStart==nil {panStart=origin}
                        origin=max(0,min(1-span,(panStart ?? origin)-g.translation.width/w*span))
                    }.onEnded { g in
                        if abs(g.translation.width)<4 && pinchSpan==nil {
                            let f=start+Int(g.location.x/w*Double(end-start))
                            studio.slice=min(s.count-1,max(0,(s.cuts.lastIndex { $0<=f }) ?? 0))
                        }
                        panStart=nil
                    }).simultaneousGesture(MagnifyGesture().onChanged { g in
                        let f=g.startAnchor.x
                        if pinchSpan==nil { pinchSpan=span; anchor=origin+f*span }
                        zoom((pinchSpan ?? span)/g.magnification,around:f,anchor:anchor)
                    }.onEnded { _ in pinchSpan=nil; panStart=nil })
                    ForEach(0..<2,id:\.self) { side in
                        let boundary=part+side, frame=s.cuts[boundary]
                        if frame>=start && frame<=end {
                            let px=w*Double(frame-start)/Double(end-start)
                            Text(side==0 ? "START" : "END").font(.caption2.bold()).padding(4)
                                .background(side==0 ? Paint.mint : Paint.gold,in:Capsule()).foregroundStyle(Paint.ground)
                                .frame(width:52,height:44).contentShape(Rectangle())
                                .position(x:min(w-26,max(26,px)),y:side==0 ? 22 : h-22)
                                .gesture(DragGesture(minimumDistance:0).onChanged { g in
                                    if dragFrame==nil {dragFrame=frame}
                                    studio.move(boundary,to:(dragFrame ?? frame)+Int(g.translation.width/w*Double(end-start)))
                                }.onEnded { _ in dragFrame=nil })
                        }
                    }
                }.background(Paint.panel).clipped()
            }.frame(height:142)
            HStack {
                Button("−") { zoom(span*2,around:0.5,anchor:origin+span/2) }.accessibilityLabel("Zoom out")
                Text(String(format:"%.0f×",1/span)).monospacedDigit()
                Button("+") { zoom(span/2,around:0.5,anchor:origin+span/2) }.accessibilityLabel("Zoom in")
                Spacer()
                Button("Fit chop") {
                    let a=Double(s.cuts[studio.slice])/Double(s.frames), b=Double(s.cuts[studio.slice+1])/Double(s.frames)
                    zoom((b-a)*1.12,around:0.5,anchor:(a+b)/2)
                }
                Button("All") { span=1; origin=0 }
            }.buttonStyle(.bordered)
        }
    }
}

private struct AutomationEditor: View {
    @ObservedObject var studio:Studio
    @State private var master=false
    @State private var parameter=AutoControl.volume
    @State private var index=0
    var body: some View {
        DisclosureGroup("Automation") {
            VStack(alignment:.leading,spacing:8) {
                Toggle("Write fader moves while playing",isOn:$studio.writeAutomation)
                Picker("Channel",selection:$master) {
                    Text(padName(studio.pad)).tag(false);Text("Master").tag(true)
                }.pickerStyle(.segmented)
                let target=master ? 64 : studio.pad
                let control=master && parameter.rawValue<2 ? AutoControl.cutoff : parameter
                Picker("Control",selection:Binding(get:{control},set:{parameter=$0})) {
                    ForEach(AutoControl.allCases.filter { !master || $0.rawValue>=2 },id:\.self) { c in Text(c.title).tag(c) }
                }
                let length=studio.session.beats(studio.pattern)*4, step=min(index,length-1)
                Stepper("Step \(step+1) of \(length)",value:Binding(get:{step},set:{index=$0}),in:0...(length-1))
                let lane=studio.session.automation?.first { $0.pattern==studio.pattern && $0.target==target && $0.control==control }
                let points=lane?.points ?? [:]
                let earlier=points.keys.filter { $0<=step }.max() ?? points.keys.filter { $0<length }.max()
                let pad=master ? nil : studio.session.pads[target]
                let base=control.value(pad,master ? studio.session.rack : pad?.fx ?? Rack())
                let value=earlier.flatMap { points[$0] } ?? base
                ValueSlider(label:control.title,readout:control.display(value),
                    value:Binding(get:{value},set:{studio.point(target,control,step,$0)}),range:control.range)
                if points[step] != nil {
                    Button("Remove point") { studio.point(target,control,step,nil) }
                } else { Button("Add point") { studio.point(target,control,step,value) } }
            }.padding(.vertical,6)
        }
    }
}

private struct GroupMixer: View {
    @ObservedObject var studio:Studio
    @State private var edit:MixerGroup?
    @State private var fx:MixerGroup?
    var body: some View {
        VStack(alignment:.leading) {
            Button("Create bus",systemImage:"square.stack.3d.up") { edit=MixerGroup(name:"Bus "+String((studio.session.groups?.count ?? 0)+1),members:[]) }
            ForEach(studio.session.groups ?? []) { group in
                DisclosureGroup(group.name+" → Master · "+String(group.members.count)+" pads") {
                    ValueSlider(label:"Group volume",readout:AutoControl.volume.display(group.volume),
                        value:Binding(get:{group.volume},set:{ var g=group;g.volume=$0;studio.setGroup(g) }),range:0...1)
                    HStack {
                        Button(group.mute ? "Unmute" : "Mute") {var g=group;g.mute.toggle();studio.setGroup(g)}
                        Button(group.solo ? "Unsolo" : "Solo") {var g=group;g.solo.toggle();studio.setGroup(g)}
                        Button("Bus FX") {fx=group};Spacer();Button("Edit pads") {edit=group}
                    }.buttonStyle(.bordered)
                }
            }
        }.sheet(item:$edit) { group in
            GroupEditor(studio:studio,group:group)
        }.sheet(item:$fx) {g in
            NavigationStack {
                ScrollView {EffectsView(studio:studio,busID:g.id).padding()}
                    .navigationTitle(g.name+" → Master").navigationBarTitleDisplayMode(.inline)
                    .toolbar {Button("Done") {studio.flush();fx=nil}}
            }
        }
    }
}

private struct GroupEditor:View {
    @ObservedObject var studio:Studio
    @State var group:MixerGroup
    @State private var saving=false
    @State private var error:String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("Bus name") {
                    TextField("Bus name",text:$group.name)
                    HStack {ForEach(["Drums","Instruments","FX"],id:\.self) {name in
                        Button(name) {group.name=name}.buttonStyle(.bordered)
                    }}
                }
                Text("Output → Master · "+String(group.members.count)+" pads selected").font(.subheadline)
                ForEach(0..<4,id:\.self) { bank in
                    DisclosureGroup("Bank "+bankLetters[bank]) {
                        ForEach(bank*16..<bank*16+16,id:\.self) { n in
                            Toggle(padName(n)+" · "+studio.padTitle(n),isOn:Binding(get:{group.members.contains(n)},set:{ on in
                                if on {group.members.insert(n)} else {group.members.remove(n)}
                            }))
                        }
                    }
                }
                if studio.session.groups?.contains(where:{$0.id==group.id})==true {
                    Button("Remove bus and route pads to Master") {studio.setGroup(group,remove:true);studio.flush();dismiss()}
                }
            }.navigationTitle("Mixer bus").navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(saving)
            .alert("Mixer bus",isPresented:Binding(get:{error != nil},set:{if !$0 {error=nil}})) {Button("OK") {error=nil}} message:{Text(error ?? "")}
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {Button("Cancel") {dismiss()}}
                ToolbarItem(placement:.confirmationAction) {
                    Button(saving ? "Saving…" : "Save") {
                        saving=true
                        Task {
                            group.name=group.name.trimmingCharacters(in:.whitespacesAndNewlines)
                            if await studio.commitBus(group) {dismiss()} else {error=studio.message ?? "The bus could not be saved.";studio.message=nil}
                            saving=false
                        }
                    }.disabled(saving || group.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

struct PerformanceSheet:View {
    @ObservedObject var studio:Studio
    @Environment(\.dismiss) private var dismiss
    @State private var editing=false
    @State private var assignment:PerformanceControl?
    @State private var confirmGroove=false
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    Picker("Performance sheet",selection:Binding(get:{studio.sheetType},set:{studio.selectSheet($0)})) {
                        ForEach(PerformanceTemplate.allCases,id:\.self) {t in Text(t.rawValue).tag(t)}
                    }.pickerStyle(.segmented)
                    HStack {
                        Button(studio.playing ? "Stop" : "Play",systemImage:studio.playing ? "stop.fill":"play.fill") {studio.transport()}
                        Text("\(Int(studio.session.tempo)) BPM").font(.caption.monospacedDigit())
                        Spacer()
                        Button(editing ? "Play controls" : "Edit controls") {studio.releasePerformance();editing.toggle()}
                    }.buttonStyle(.bordered)
                    if editing {
                        Button("Add control",systemImage:"plus") {assignment=PerformanceControl("Filter",.cutoff)}
                    }
                    if studio.controls.isEmpty && !editing {
                        Button("Add your first control") {editing=true;assignment=PerformanceControl("Filter",.cutoff)}
                    }
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:130),spacing:10)],spacing:10) {
                        ForEach(studio.controls) { c in
                            if editing {
                                Button {assignment=c} label:{
                                    VStack {Image(systemName:c.hold==nil ? "dial.medium":"button.horizontal");Text(c.name);Text("Edit").font(.caption)}
                                        .frame(maxWidth:.infinity,minHeight:100).background(Paint.panel,in:RoundedRectangle(cornerRadius:10))
                                }.buttonStyle(.plain)
                            } else { PerformanceTile(studio:studio,c:c).midiAssignment(studio,.performance(c.id)) }
                        }
                    }
                    if studio.sheetType != .custom {
                        Button("Load "+studio.sheetType.rawValue+" groove",systemImage:"music.note.list") {confirmGroove=true}
                        if studio.session.performanceSheets?[PerformanceTemplate.custom.rawValue]?.isEmpty != false {
                            Button("Copy controls to Custom") {
                                let controls=studio.controls;studio.selectSheet(.custom);studio.saveControls(controls);editing=true
                            }
                        }
                    }
                    Toggle("Write automation",isOn:$studio.writeAutomation)
                }.padding()
            }.background(Paint.ground).navigationTitle("Perform").navigationBarTitleDisplayMode(.inline)
            .toolbar {ToolbarItem {MIDILearnButton(studio:studio)};ToolbarItem {Button("Done") {studio.releasePerformance();dismiss()}}}
            .confirmationDialog("Load an 8-beat groove at \(studio.sheetType.bpm) BPM into an empty pattern?",isPresented:$confirmGroove,titleVisibility:.visible) {
                Button("Load groove") {Task {await studio.loadGroove(studio.sheetType)}}
            }
            .sheet(item:$assignment) {control in PerformanceAssignment(studio:studio,c:control)}
            .onAppear {if studio.session.performanceSheets?[studio.sheetType.rawValue]==nil {studio.selectSheet(studio.sheetType)}}
            .onDisappear {studio.releasePerformance();studio.midiLearning=false}
        }
    }
}

private struct PerformanceTile:View {
    @ObservedObject var studio:Studio
    let c:PerformanceControl
    @State private var start:Double?
    var body:some View {
        let value=studio.performanceValue(c),t=c.fraction(value)
        let active=studio.heldControls.contains {$0.id==c.id}
        VStack(spacing:5) {
            if c.hold==nil && c.fader==true {
                Slider(value:Binding(get:{c.fraction(studio.performanceValue(c))},set:{studio.turn(c,c.mapped($0))}),in:0...1)
                    .padding(.horizontal,10).tint(Paint.mint).accessibilityLabel(c.name)
                Text(c.parameter.display(value)).font(.caption.monospacedDigit())
            } else if c.hold==nil {
                ZStack {
                    Circle().trim(from:0,to:0.75).stroke(Paint.raised,style:StrokeStyle(lineWidth:6,lineCap:.round))
                    Circle().trim(from:0,to:0.75*max(0,min(1,t))).stroke(Paint.mint,style:StrokeStyle(lineWidth:6,lineCap:.round))
                }.rotationEffect(.degrees(135)).frame(width:46,height:46)
                Text(c.parameter.display(value)).font(.caption.monospacedDigit())
            } else {
                Image(systemName:active ? "button.horizontal.fill":"button.horizontal").font(.title2)
                Text(active ? "Held" : "Hold").font(.caption)
            }
            Text(c.name).font(.headline).lineLimit(1)
            Text((c.target==64 ? "Master" : padName(c.target))+" · "+c.parameter.title).font(.caption2)
        }.frame(maxWidth:.infinity,minHeight:115)
        .background(active ? Paint.coral : Paint.panel,in:RoundedRectangle(cornerRadius:10))
        .overlay {
            if c.hold != nil {
                PadTouch(label:c.name+", hold switch",press:{studio.hold(c)},release:{studio.lift(c)})
            } else if c.fader != true {
                Color.clear.contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance:0).onChanged {g in
                        if start==nil {start=t}
                        studio.turn(c,c.mapped((start ?? t)-g.translation.height/140))
                    }.onEnded {_ in start=nil})
                    .accessibilityElement().accessibilityLabel(c.name).accessibilityValue(c.parameter.display(value))
                    .accessibilityAdjustableAction { direction in
                        studio.turn(c,c.mapped(t+(direction == .increment ? 0.025 : -0.025)))
                    }
            }
        }
    }
}

private struct PerformanceAssignment:View {
    @ObservedObject var studio:Studio
    @State var c:PerformanceControl
    private func limitRow(_ lower:Bool) -> some View {
        let current=lower ? c.limits.lowerBound : c.limits.upperBound
        let label=lower ? "Minimum" : "Maximum"
        func assign(_ value:Double) {
            if lower {c.minimum=min(c.limits.upperBound,value)} else {c.maximum=max(c.limits.lowerBound,value)}
        }
        return VStack(alignment:.leading) {
            ValueSlider(label:label,readout:c.parameter.display(current),
                value:Binding(get:{c.parameter.normalised(current)},set:{assign(c.parameter.fromNormalised($0))}),range:0...1)
            Button("Use current mix as "+label.lowercased()) {assign(studio.performanceValue(c))}
        }
    }
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            Form {
                TextField("Name",text:$c.name)
                Picker("Control type",selection:Binding(get:{c.hold != nil ? 2 : (c.fader==true ? 1 : 0)},set:{ kind in
                    c.fader=kind==1; c.hold=kind==2 ? c.mapped(0.75) : nil
                })) {
                    Text("Knob").tag(0);Text("Fader").tag(1);Text("Momentary switch").tag(2)
                }
                Picker("Channel",selection:$c.target) {
                    Text("Master").tag(64)
                    ForEach(0..<64,id:\.self) {n in
                        if studio.session.pads[n].instrumentNote==nil || studio.session.pads[n].hasInstrumentStrip {
                            Text(padName(n)+" · "+studio.padTitle(n)).tag(n)
                        }
                    }
                }.onChange(of:c.target) {_,target in
                    if target==64 && c.parameter.rawValue<2 {c.parameter = .cutoff}
                }
                Picker("Parameter",selection:$c.parameter) {
                    ForEach(AutoControl.allCases.filter {c.target<64 || $0.rawValue>=2},id:\.self) {p in Text(p.title).tag(p)}
                }.onChange(of:c.parameter) {_,p in
                    c.minimum=nil;c.maximum=nil
                    if c.hold != nil {c.hold=p.fromNormalised(0.75)}
                }
                Section("Performance range") {
                    limitRow(true);limitRow(false)
                    Button("Reset full range") {c.minimum=nil;c.maximum=nil}
                }
                if let v=c.hold {
                    ValueSlider(label:"Value while held",readout:c.parameter.display(c.clamp(v)),
                        value:Binding(get:{c.fraction(v)},set:{c.hold=c.mapped($0)}),range:0...1)
                }
                if studio.controls.contains(where:{$0.id==c.id}) {
                    Button("Remove control",role:.destructive) {studio.saveControls(studio.controls.filter {$0.id != c.id});dismiss()}
                }
            }.navigationTitle("Assign control").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {Button("Cancel") {dismiss()}}
                ToolbarItem(placement:.confirmationAction) {Button("Save") {
                    if let v=c.hold {c.hold=c.clamp(v)}
                    var items=studio.controls
                    if let i=items.firstIndex(where:{$0.id==c.id}) {items[i]=c} else {items.append(c)}
                    studio.saveControls(items);dismiss()
                }.disabled(c.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)}
            }
        }
    }
}

private enum ConsoleStrip:Hashable,Identifiable {
    case pad(Int), bus(UUID), master
    var id:Self {self}
}

struct StripMixer:View {
    @ObservedObject var studio:Studio
    let landscape:Bool
    @State private var padAnchor=0
    @State private var buses=false
    @State private var busAnchor=0
    @State private var effects:ConsoleStrip?
    @State private var manage=false
    private var groups:[MixerGroup] {studio.session.groups ?? []}
    private var count:Int {landscape ? 8 : 4}
    private var total:Int {buses ? groups.count : 16}
    private var page:Int {min((buses ? busAnchor : padAnchor)/count,max(0,total-1)/count)}
    private var first:Int {page*count+(buses ? 0 : studio.bank*16)}
    private var navigation:some View {
        HStack(spacing:6) {
            Menu {
                Button("Pad channels") {buses=false}
                Button("Bus channels") {buses=true}
                Button("Manage buses…") {manage=true}
                Toggle("Write automation",isOn:$studio.writeAutomation)
            } label:{Label(buses ? "Buses":"Pads",systemImage:"slider.vertical.3")}
            MIDILearnButton(studio:studio)
            if !buses {BankSelector(selected:studio.bank) {studio.selectBank($0);padAnchor=0}}
            Spacer(minLength:2)
            Button {jump(-1)} label:{Image(systemName:"chevron.left").frame(minWidth:25,minHeight:34)}
                .disabled(page==0).accessibilityLabel("Previous channels")
            Text(total==0 ? "0" : "\(page*count+1)–\(min((page+1)*count,total))")
                .font(.caption.monospacedDigit()).fixedSize()
            Button {jump(1)} label:{Image(systemName:"chevron.right").frame(minWidth:25,minHeight:34)}
                .disabled((page+1)*count>=total).accessibilityLabel("Next channels")
        }
    }
    private func jump(_ direction:Int) {
        let anchor=(page+direction)*count
        if buses {busAnchor=anchor} else {padAnchor=anchor}
    }
    private var overall:some View {
        HStack(spacing:6) {
            mixButton("Mute All",on:studio.session.allChannelsOn(solo:false),color:Paint.coral) {studio.toggleAllChannels(solo:false)}
            mixButton("Solo All",on:studio.session.allChannelsOn(solo:true),color:Paint.gold) {studio.toggleAllChannels(solo:true)}
        }.frame(maxWidth:landscape ? 155 : .infinity)
    }
    private func mixButton(_ title:String,on:Bool,color:Color,action:@escaping ()->Void) -> some View {
        Button(action:action) {
            Text(title).font(.caption.bold()).lineLimit(1).frame(maxWidth:.infinity,minHeight:landscape ? 26 : 40)
                .background(on ? color : Paint.raised,in:RoundedRectangle(cornerRadius:4))
                .foregroundStyle(on ? Paint.ground : .white)
        }.buttonStyle(.plain).accessibilityValue(on ? "On":"Off")
    }
    var body:some View {
        VStack(spacing:4) {
            if landscape {HStack(spacing:12) {navigation;overall}} else {navigation;overall}
            HStack(spacing:3) {
                if buses && groups.isEmpty {
                    Button("Create a bus",systemImage:"plus") {manage=true}.frame(maxWidth:.infinity)
                } else {
                    ForEach(0..<count,id:\.self) {i in
                        if !buses {padChannel(first+i)}
                        else if groups.indices.contains(first+i) {busChannel(groups[first+i])}
                        else {Color.clear.frame(maxWidth:.infinity)}
                    }
                }
                Divider()
                channel(title:"Master",subtitle:"Output",color:Paint.gold,level:Binding(get:{studio.session.outputLevel ?? 1},set:studio.setOutputLevel),
                        destination:.master,pan:nil,mute:nil,solo:nil)
            }
        }
        .onAppear {studio.midiPage=padAnchor/count*count}
        .onChange(of:padAnchor) {studio.midiPage=$0/count*count}
        .onDisappear {studio.midiLearning=false}
        .sheet(item:$effects) {strip in
            NavigationStack {
                ScrollView {
                    switch strip {
                    case .pad(let n):EffectsView(studio:studio,pad:n)
                    case .bus(let id):EffectsView(studio:studio,busID:id)
                    case .master:EffectsView(studio:studio)
                    }
                }.padding(.horizontal).navigationTitle("Effects").navigationBarTitleDisplayMode(.inline)
                .toolbar {Button("Done") {effects=nil}}
            }
        }
        .sheet(isPresented:$manage) {
            NavigationStack {ScrollView {GroupMixer(studio:studio).padding()}.navigationTitle("Mixer buses")
                .toolbar {Button("Done") {manage=false}}}
        }
    }
    private func padChannel(_ n:Int) -> some View {
        let p=studio.session.pads[n],available=p.instrumentNote==nil || studio.sound.chain.padInstruments[n] != nil
        return channel(title:padName(n),subtitle:studio.padTitle(n),color:Paint.pad(n),
                       level:Binding(get:{studio.session.pads[n].level},set:{studio.mixPad(n,\.level,$0)}),
                       destination:.pad(n),pan:Binding(get:{studio.session.pads[n].pan},set:{studio.mixPad(n,\.pan,$0)}),
                       mute:Binding(get:{studio.session.pads[n].mute},set:{studio.mixPad(n,\.mute,$0)}),
                       solo:Binding(get:{studio.session.pads[n].solo==true},set:{studio.mixPad(n,\.solo,$0)}),
                       available:available)
    }
    private func busChannel(_ group:MixerGroup) -> some View {
        channel(title:group.name,subtitle:"Bus",color:Paint.mint,level:Binding(get:{studio.session.groups?.first {$0.id==group.id}?.volume ?? 0},
            set:{v in if var g=studio.session.groups?.first(where:{$0.id==group.id}) {g.volume=v;studio.setGroup(g)}}),
            destination:.bus(group.id),pan:nil,mute:busFlag(group.id,\.mute),solo:busFlag(group.id,\.solo))
    }
    private func busFlag(_ id:UUID,_ key:WritableKeyPath<MixerGroup,Bool>) -> Binding<Bool> {
        Binding(get:{studio.session.groups?.first(where:{$0.id==id})?[keyPath:key] ?? false},set:{value in
            if var group=studio.session.groups?.first(where:{$0.id==id}) {
                group[keyPath:key]=value;studio.setGroup(group)
            }
        })
    }
    private func midiTarget(_ strip:ConsoleStrip,_ parameter:MixParameter)->MIDITarget {
        switch strip {
        case .master:return .master
        case let .pad(n):return .strip(n-first,parameter)
        case let .bus(id):return .bus(id,parameter)
        }
    }
    private func peakTarget(_ destination: ConsoleStrip) -> Int {
        switch destination {
        case .pad(let n): return n
        case .master: return 64
        case .bus(let id): return groups.firstIndex(where: { $0.id == id }).map { 65 + $0 } ?? -1
        }
    }
    private func channel(title: String, subtitle: String, color: Color, level: Binding<Double>, destination: ConsoleStrip,
                         pan: Binding<Double>?, mute: Binding<Bool>?, solo: Binding<Bool>?, available: Bool = true) -> some View {
        VStack(spacing: 3) {
            Capsule().fill(color).frame(height: 3).accessibilityHidden(true)
            Button { effects = destination } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(subtitle).font(.caption.bold())
                    Text(title + " · FX").font(.caption2.monospaced()).foregroundStyle(.secondary)
                }.lineLimit(1).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            }.accessibilityLabel("Effects for " + title)
            if let pan {
                StripPan(value: pan, label: title).midiAssignment(studio, midiTarget(destination,.pan)).disabled(!available)
            } else {
                Image(systemName: destination == .master ? "speaker.wave.2.fill" : "arrow.turn.down.right")
                    .foregroundStyle(color).frame(height: 26)
            }
            if available {
                HStack(spacing: 2) {
                    VerticalMixFader(value: level, color: color, label: title)
                        .midiAssignment(studio, midiTarget(destination,.volume))
                    StereoPeakMeter(studio: studio, target: peakTarget(destination)).frame(width: 9)
                }.frame(maxHeight: .infinity)
            } else {
                Button("Enable") {
                    if case .pad(let n) = destination { Task { await studio.prepareInstrumentStrip(n) } }
                }.font(.caption2).frame(maxHeight: .infinity)
            }
            Text(gainReadout(level.wrappedValue)).font(.caption2.monospacedDigit()).lineLimit(1)
            if let mute, let solo {
                HStack(spacing: 2) {
                    mixButton("M", on: mute.wrappedValue, color: Paint.coral) { mute.wrappedValue.toggle() }
                        .accessibilityLabel("Mute "+title).midiAssignment(studio,midiTarget(destination,.mute))
                    mixButton("S", on: solo.wrappedValue, color: Paint.gold) { solo.wrappedValue.toggle() }
                        .accessibilityLabel("Solo "+title).midiAssignment(studio,midiTarget(destination,.solo))
                }
            } else {
                Button("FX") { effects = destination }.font(.caption.bold()).frame(minHeight: landscape ? 26 : 40)
                    .accessibilityLabel("Effects for " + title)
            }
        }.padding(4).frame(maxWidth: .infinity, maxHeight: .infinity).deskPanel(2)
        .buttonStyle(.plain)
    }
}

private func gainReadout(_ gain: Double) -> String {
    gain > 0 ? String(format: "%.1f dB", 20 * log10(gain)) : "−∞ dB"
}

private struct StereoPeakMeter: View {
    let studio: Studio
    let target: Int
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.05)) { _ in
            let peak = cr_channel_peak(studio.sound.core, Int32(target))
            Canvas { ctx, size in
                let width = (size.width - 1)/2
                for (i, sample) in [peak.left, peak.right].enumerated() {
                    let db = 20 * log10(max(0.0001, Double(sample)))
                    let height = size.height * min(1, max(0, (db+60)/60))
                    let x = CGFloat(i)*(width+1)
                    ctx.fill(Path(CGRect(x:x,y:0,width:width,height:size.height)), with: .color(Paint.ground))
                    ctx.fill(Path(CGRect(x:x,y:size.height-height,width:width,height:height)), with: .color(Paint.mint))
                    if db > -6 {
                        let top = size.height-height
                        ctx.fill(Path(CGRect(x:x,y:top,width:width,height:max(0,size.height*0.1-top))),
                                 with: .color(db >= 0 ? Paint.coral : Paint.gold))
                    }
                }
            }
        }.accessibilityHidden(true)
    }
}

private struct StripPan:View {
    @Binding var value:Double
    let label:String
    @State private var start:Double?
    var body:some View {
        ZStack {
            Circle().fill(Paint.raised)
            Capsule().fill(Paint.mint).frame(width:2,height:9).offset(y:-6)
                .rotationEffect(.degrees(value*125))
        }.frame(width:24,height:24).frame(maxWidth:.infinity,minHeight:26).contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance:0).onChanged {g in
            if start==nil {start=value};value=min(1,max(-1,(start ?? value)+g.translation.width/38))
        }.onEnded {_ in start=nil})
        .accessibilityElement().accessibilityLabel("Pan "+label).accessibilityValue(AutoControl.pan.display(value))
        .accessibilityAdjustableAction {v in value=min(1,max(-1,value+(v == .increment ? 0.05 : -0.05)))}
    }
}

private struct VerticalMixFader:View {
    @Binding var value:Double
    let color:Color,label:String
    var body:some View {
        GeometryReader {geo in
            let w=geo.size.width,h=geo.size.height,travel=max(1,h-16)
            let y=8+(1-min(1,max(0,value)))*travel
            ZStack {
                Canvas {ctx,size in
                    var ticks=Path()
                    for i in 0...10 {
                        let dy=8+CGFloat(i)*travel/10
                        let length=w*(i%5==0 ? 0.64 : 0.4)
                        ticks.move(to:.init(x:(w-length)/2,y:dy));ticks.addLine(to:.init(x:(w+length)/2,y:dy))
                    }
                    ctx.stroke(ticks,with:.color(.white.opacity(0.22)),lineWidth:1)
                    ctx.fill(Path(roundedRect:CGRect(x:w/2-2,y:8,width:4,height:travel),cornerRadius:2),with:.color(.black))
                }
                RoundedRectangle(cornerRadius:3).fill(Color(white:0.83)).overlay(Capsule().fill(Paint.ground).frame(width:min(19,w*0.5),height:2))
                    .frame(width:min(30,w*0.8),height:15).position(x:w/2,y:y)
            }.contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged {g in value=min(1,max(0,1-(g.location.y-8)/travel))})
        }.accessibilityElement().accessibilityLabel(label+" volume").accessibilityValue(AutoControl.volume.display(value))
        .accessibilityAdjustableAction {d in value=min(1,max(0,value+(d == .increment ? 0.025 : -0.025)))}
    }
}

private struct LimiterPanel:View {
    @ObservedObject var studio:Studio
    let settings:MasterLimit
    private func bind(_ key:WritableKeyPath<MasterLimit,Double>) -> Binding<Double> {
        Binding(get:{settings[keyPath:key]},set:{v in var next=settings;next[keyPath:key]=v;studio.setLimiter(next)})
    }
    private func reading(_ x:Float,_ unit:String) -> String {
        x <= -199 ? "—" : String(format:"%.1f %@",x,unit)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text("Master limiter").font(.headline);Spacer()
                Button {studio.setLimiter(nil)} label:{Image(systemName:"minus.circle")}.accessibilityLabel("Remove master limiter")
            }
            Picker("Delivery reference",selection:Binding(get:{settings.reference},set:{ref in
                var next=settings;next.reference=ref;next.ceiling=ref.ceiling;studio.setLimiter(next)
            })) {ForEach(DeliveryReference.allCases,id:\.self) {ref in Text(ref.rawValue).tag(ref)}}
            Text("Loudness reference: \(Int(settings.reference.target)) LUFS integrated").font(.caption)
            HStack(alignment:.top,spacing:12) {
                VStack {Canvas {ctx,size in
                var diagonal=Path(),curve=Path()
                diagonal.move(to:CGPoint(x:0,y:size.height));diagonal.addLine(to:CGPoint(x:size.width,y:0))
                ctx.stroke(diagonal,with:.color(.white.opacity(0.22)),lineWidth:1)
                for i in 0...96 {
                    let input = -48+Double(i)*0.625
                    let output=min(settings.ceiling,input+settings.drive)
                    let pt=CGPoint(x:size.width*Double(i)/96,y:size.height*(1-max(0,min(1,(output+48)/60))))
                    if i==0 {curve.move(to:pt)} else {curve.addLine(to:pt)}
                }
                ctx.stroke(curve,with:.color(Paint.mint),lineWidth:2)
            }.frame(height:68).padding(3).background(Paint.ground,in:RoundedRectangle(cornerRadius:6))
            Text("Input → · Output ↑ · −48 to +12 dBFS").font(.caption2)
                }.frame(maxWidth:.infinity)
                EffectWaveforms(studio:studio,target:64,stage:7).frame(maxWidth:.infinity)
            }
            ValueSlider(label:"Input gain",readout:String(format:"%+.1f dB",settings.drive),value:bind(\.drive),range: -12...24)
            ValueSlider(label:"Sample ceiling",readout:String(format:"%.1f dBFS",settings.ceiling),value:bind(\.ceiling),range: -12...0)
            ValueSlider(label:"Release",readout:String(format:"%.0f ms",settings.release),value:bind(\.release),range:10...1000)
            TimelineView(.periodic(from:.now,by:0.1)) {_ in
                let m=cr_levels(studio.sound.core)
                VStack(alignment:.leading,spacing:4) {
                    LabeledContent("Gain reduction",value:reading(m.reduction,"dB"))
                    ProgressView(value:min(1,Double(m.reduction)/12)).tint(Paint.gold)
                    LabeledContent("True peak · max",value:reading(m.truePeak,"dBTP"))
                        .foregroundStyle(Double(m.truePeak)>settings.reference.ceiling ? Paint.gold : Color.primary)
                    LabeledContent("Momentary",value:reading(m.momentary,"LUFS"))
                    LabeledContent("Integrated",value:reading(m.integrated,"LUFS"))
                }.font(.subheadline.monospacedDigit())
            }
            Button("Reset measurements") {_ = cr_reset_meter(studio.sound.core)}
        }.padding(10).background(Paint.panel,in:RoundedRectangle(cornerRadius:10))
    }
}

private struct EffectWaveforms:View {
    let studio:Studio,target:Int,stage:Int
    var body:some View {
        TimelineView(.animation(minimumInterval:1.0/24)) { _ in
            var bins=Array(repeating:CRWaveBin(),count:192)
            let count=Int(cr_scope_read(studio.sound.core,Int32(target),Int32(stage),&bins,192))
            let scale=(0..<count).reduce(Float(1)) {m,i in
                let b=bins[i]
                return max(m,max(-b.inLow,b.inHigh),max(-b.outLow,b.outHigh))
            }
            VStack(spacing:3) {
                ForEach(0..<2,id:\.self) {row in
                    HStack(spacing:3) {
                        Text(row==0 ? "IN":"OUT").font(.caption2.bold()).frame(width:25)
                        Canvas {ctx,size in
                            var baseline=Path();baseline.move(to:.init(x:0,y:size.height/2));baseline.addLine(to:.init(x:size.width,y:size.height/2))
                            ctx.stroke(baseline,with:.color(.white.opacity(0.2)),lineWidth:1)
                            var wave=Path()
                            for i in 0..<count {
                                let b=bins[i],lo=row==0 ? b.inLow:b.outLow,hi=row==0 ? b.inHigh:b.outHigh
                                let x=size.width*(CGFloat(192-count+i)+0.5)/192
                                wave.move(to:.init(x:x,y:size.height*(0.5-0.46*CGFloat(hi/scale))))
                                wave.addLine(to:.init(x:x,y:size.height*(0.5-0.46*CGFloat(lo/scale))+0.5))
                            }
                            ctx.stroke(wave,with:.color(row==0 ? Paint.gold : Paint.mint),lineWidth:max(1,size.width/192))
                        }
                    }.frame(height:39)
                }
                Text("Stereo · 418 ms · shared scale").font(.caption2).foregroundStyle(.secondary)
            }.padding(.horizontal,4).background(Paint.ground,in:RoundedRectangle(cornerRadius:6))
            .accessibilityElement(children:.ignore).accessibilityLabel("Live input and output waveforms")
        }
    }
}
