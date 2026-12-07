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
    @State private var handle: Int?
    @State private var tracking = false
    @State private var assignBank = false
    @State private var receipt = ""
    var body: some View {
        if let s = studio.sample {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Choproom").font(.title2.bold()); Spacer()
                    Text(String(format:"%.2f s",Double(s.frames)/Double(sampleRate))).monospacedDigit().foregroundStyle(.secondary)
                }
                GeometryReader { geo in
                    WaveView(sample:s, selected:studio.slice).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance:0).onChanged { gesture in
                            let width = max(1,geo.size.width)
                            let frame = Int(max(0,min(1,gesture.location.x/width))*CGFloat(s.frames))
                            if !tracking {
                                tracking = true
                                let nearest = (1..<s.count).min { abs(s.cuts[$0]-frame) < abs(s.cuts[$1]-frame) }
                                handle = nearest.flatMap { abs(CGFloat(s.cuts[$0]-frame)/CGFloat(s.frames)*width) < 10 ? $0 : nil }
                                studio.slice = handle ?? max(0,min(s.count-1,(s.cuts.lastIndex(where: { $0 <= frame }) ?? 0)))
                            }
                            if let handle, abs(gesture.translation.width)>1 { studio.move(handle,to:frame) }
                        }.onEnded { _ in tracking = false; handle = nil })
                }.frame(height: 102).accessibilityLabel("Sample waveform")
                HStack {
                    Menu("Auto-chop", systemImage: "waveform.path") {
                        ForEach([1,4,8,16],id:\.self) { n in
                            Button("\(n) equal region\(n == 1 ? "" : "s")") { studio.setCuts(Sample.equal(n,frames:s.frames),for:s.id) }
                        }
                        Button("Detect transients") { studio.setCuts(s.attacks,for:s.id) }
                    }
                    Spacer()
                    Button("Split",systemImage:"scissors") { studio.split() }.disabled(s.count == 16)
                }.buttonStyle(.bordered)
                HStack {
                    Button { studio.slice = max(0,studio.slice-1) } label: { Image(systemName:"chevron.left") }.disabled(studio.slice == 0).accessibilityLabel("Previous chop")
                    Text(String(format:"Chop %02d / %02d",studio.slice+1,s.count)).font(.system(.subheadline,design:.monospaced))
                    Button { studio.slice = min(s.count-1,studio.slice+1) } label: { Image(systemName:"chevron.right") }.disabled(studio.slice+1 >= s.count).accessibilityLabel("Next chop")
                    Spacer()
                    Button("Audition",systemImage:"speaker.wave.2.fill") { studio.audition() }.font(.subheadline)
                }.frame(minHeight:36)
                let part = studio.slice
                if part > 0 { trim("Start", s:s, boundary:part) }
                if part+1 < s.count { trim("End", s:s,boundary:part+1) }
                Divider()
                HStack {
                    Text("Destination").foregroundStyle(.secondary); Spacer()
                    Picker("Destination pad", selection:$studio.pad) { ForEach(0..<64,id:\.self) { Text(padName($0)).tag($0) } }
                }
                Button { studio.assign(all:false); receipt = "Assigned chop \(studio.slice+1) to \(padName(studio.pad))." } label: {
                    Label("Assign chop to " + padName(studio.pad),systemImage:"square.grid.2x2").frame(maxWidth:.infinity)
                }.buttonStyle(.borderedProminent).foregroundStyle(Paint.ground)
                Button("Map all chops to bank " + bankLetters[studio.bank]) { assignBank = true }.frame(maxWidth:.infinity)
                if !receipt.isEmpty { Text(receipt).font(.footnote).foregroundStyle(Paint.mint) }
            }
            .confirmationDialog("Replace the first \(s.count) pad assignments in bank \(bankLetters[studio.bank])?", isPresented:$assignBank,titleVisibility:.visible) {
                Button("Map \(s.count) chops") { studio.assign(all:true); receipt = "Mapped \(s.count) chops to bank \(bankLetters[studio.bank])." }
                Button("Cancel",role:.cancel) {}
            }.onChange(of:s.id) { _ in receipt = "" }
        }
    }
    @ViewBuilder private func trim(_ label: String, s: Sample, boundary: Int) -> some View {
        let lo = s.cuts[boundary-1]+1, hi = s.cuts[boundary+1]-1
        if lo < hi {
            VStack(spacing:1) {
                HStack { Text(label); Spacer(); Text(String(format:"%.3f s",Double(s.cuts[boundary])/Double(sampleRate))).monospacedDigit() }.font(.caption)
                Slider(value:Binding(get:{Double(s.cuts[boundary])},set:{studio.move(boundary,to:Int($0))}),in:Double(lo)...Double(hi),step:1).accessibilityLabel(label + " time")
            }
        }
    }
}

struct StepEditor: View {
    @ObservedObject var studio: Studio
    @State private var clear = false
    @State private var page = 0
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack { Text("Pattern").font(.title2.bold()); Spacer(); BankSelector(selected:studio.pattern) { studio.clock(pattern:$0) } }
            Stepper("Sequence length · \(studio.session.beats(studio.pattern)) beats",value:Binding(
                get:{studio.session.beats(studio.pattern)},set:{studio.setBeats($0)}),in:1...32)
            Stepper(value:Binding(get:{Int(studio.session.tempo)},set:{studio.clock(tempo:Double($0))}),in:40...240) {
                Text("\(Int(studio.session.tempo)) BPM").font(.title3.monospacedDigit())
            }
            ValueSlider(label:"Swing", readout:"\(Int((50+studio.session.swing*50).rounded()))%", value:Binding(get:{studio.session.swing},set:{studio.clock(swing:$0)}),range:0...0.5)
            HStack {
                Text("Pad lane").foregroundStyle(.secondary); Spacer()
                Picker("Pad lane",selection:$studio.pad) { ForEach(0..<64,id:\.self) { i in Text(padName(i)+" · "+studio.padTitle(i)).tag(i) } }
            }
            let lane = studio.session.patterns[studio.pattern][studio.pad]
            let steps = studio.session.laneSteps(studio.pattern,studio.pad)
            let lastPage = (steps-1)/16
            let visiblePage = min(page,lastPage)
            Picker("Pad loop",selection:Binding(get:{lane.beats ?? 0},set:{studio.setLaneBeats($0 == 0 ? nil : $0)})) {
                Text("Follow sequence").tag(0)
                ForEach(1...32,id:\.self) { Text("\($0) beats").tag($0) }
            }.pickerStyle(.menu)
            if lastPage > 0 {
                HStack {
                    Button { page = visiblePage-1 } label: { Image(systemName:"chevron.left") }
                        .disabled(visiblePage == 0).accessibilityLabel("Previous beats")
                    Spacer()
                    Text("Beats \(visiblePage*4+1)–\(min(visiblePage*4+4,steps/4))").monospacedDigit()
                    Spacer()
                    Button { page = visiblePage+1 } label: { Image(systemName:"chevron.right") }
                        .disabled(visiblePage == lastPage).accessibilityLabel("Next beats")
                }
            }
            TimelineView(.periodic(from:.now,by:0.05)) { _ in
                let current = studio.playing ? studio.head : -1
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:6),count:4),spacing:6) {
                    ForEach(visiblePage*16..<min(visiblePage*16+16,steps),id:\.self) { step in
                        let active = lane.on(step)
                        Button { studio.toggleStep(step) } label: {
                            Text(String(format:"%02d",step+1)).font(.system(.body,design:.monospaced,weight:.bold))
                                .foregroundStyle(active ? Paint.ground : .white)
                                .frame(maxWidth:.infinity,minHeight:42)
                                .background(active ? Paint.mint : Paint.raised,in:RoundedRectangle(cornerRadius:6))
                                .overlay(RoundedRectangle(cornerRadius:6).stroke(current >= 0 && current % steps == step ? .white : .clear,lineWidth:2))
                        }.buttonStyle(.plain).accessibilityLabel("Step \(step+1), \(active ? "on" : "off")")
                    }
                }
            }
            HStack {
                Button("Clear lane") { clear = true }.disabled(lane.pages.allSatisfy { $0 == 0 })
                Spacer()
                Text("1/16 steps").font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button("Resample",systemImage:"waveform.badge.plus") { Task { await studio.bounce(resample:true) } }
                Spacer()
                Button("Export WAV",systemImage:"square.and.arrow.up") { Task { await studio.bounce(resample:false) } }
            }.buttonStyle(.bordered)
        }.confirmationDialog("Clear this pad’s steps?",isPresented:$clear,titleVisibility:.visible) {
            Button("Clear lane",role:.destructive) { studio.clearLane() }; Button("Cancel",role:.cancel) {}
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
private struct MixerSelection: Identifiable {
    let id: Int
}

struct PadMixer: View {
    @ObservedObject var studio: Studio
    @State private var editing: MixerSelection?
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("Pad mixer").font(.title2.bold())
                Spacer()
                BankSelector(selected:studio.bank,select:studio.selectBank)
            }
            ForEach(0..<16,id:\.self) { position in
                let n = studio.bank * 16 + position
                let pad = studio.session.pads[n]
                VStack(alignment:.leading,spacing:4) {
                    HStack {
                        Text(padName(n)).font(.caption.monospaced().bold()).foregroundStyle(Paint.banks[studio.bank])
                        Text(studio.padTitle(n)).font(.headline).lineLimit(1)
                        Spacer()
                        Button("FX") { editing = MixerSelection(id:n) }
                            .buttonStyle(.bordered).accessibilityLabel("Effects for " + padName(n))
                    }
                    if pad.instrumentNote != nil && studio.sound.chain.padInstruments[n] == nil {
                        Button("Enable instrument channel") { Task { await studio.prepareInstrumentStrip(n) } }
                    } else {
                        HStack {
                            Slider(value:Binding(get:{studio.session.pads[n].level},set:{studio.mixPad(n,\.level,$0)}),in:0...1)
                                .accessibilityLabel("Volume " + padName(n))
                            Text("\(Int((pad.level*100).rounded()))%").font(.caption.monospacedDigit()).frame(minWidth:34)
                            mixerSwitch("Mute",active:pad.mute,color:Paint.coral) { studio.mixPad(n,\.mute,!pad.mute) }
                            mixerSwitch("Solo",active:pad.solo == true,color:Paint.gold) { studio.mixPad(n,\.solo,pad.solo != true) }
                        }
                    }
                }.padding(10).background(Paint.panel,in:RoundedRectangle(cornerRadius:10))
            }
        }
        .sheet(item:$editing) { selection in
            NavigationStack {
                ScrollView { EffectsView(studio:studio,pad:selection.id).padding() }
                    .navigationTitle(padName(selection.id) + " · " + studio.padTitle(selection.id))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Done") { editing = nil } }
            }
        }
    }
    private func mixerSwitch(_ title: String,active: Bool,color: Color,action: @escaping () -> Void) -> some View {
        Button(title,action:action).font(.caption.bold()).buttonStyle(.borderedProminent)
            .tint(active ? color : Paint.raised).foregroundStyle(active ? Paint.ground : .white)
            .accessibilityValue(active ? "On" : "Off")
    }
}

private enum RackEffect: String, CaseIterable {
    case compression = "Compressor", drive = "Saturation", crush = "Bitcrusher"
    case cutoff = "Low-pass filter", delay = "Tempo delay", reverb = "Room reverb"
    var key: WritableKeyPath<Rack,Double> {
        switch self {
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
        return self == .cutoff ? rack.cutoff < 18_000 || rack.resonance > 0 : rack[keyPath:key] > 0
    }
}

struct EffectsView: View {
    @ObservedObject var studio: Studio
    var pad: Int? = nil
    @State private var plugins = false
    private var rack: Rack { pad.map { studio.session.pads[$0].fx ?? Rack() } ?? studio.session.rack }
    private var insert: PluginState? {
        if let pad { return studio.session.pads[pad].insert }
        return studio.session.insert
    }
    private func setRack(_ updated: Rack) {
        if let pad { studio.setPadRack(pad,updated) } else { studio.setMasterRack(updated) }
    }
    private func change(_ key: WritableKeyPath<Rack,Double>, _ value: Double) {
        var next = rack; next[keyPath:key] = value; setRack(next)
    }
    private func enable(_ effect: RackEffect, _ on: Bool) {
        var next = rack
        next.enabledEffects = RackEffect.allCases.filter { $0 == effect ? on : $0.active(rack) }.map(\.rawValue)
        if effect == .cutoff {
            next.cutoff = on ? 8000 : 18000; next.resonance = 0
        } else { next[keyPath:effect.key] = on ? 0.25 : 0 }
        setRack(next)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text(pad == nil ? "Mastering" : "Pad FX").font(.title2.bold())
            if let pad, studio.session.pads[pad].instrumentNote != nil && studio.sound.chain.padInstruments[pad] == nil {
                Button("Enable instrument channel") { Task { await studio.prepareInstrumentStrip(pad) } }
            } else {
                Menu {
                    ForEach(RackEffect.allCases.filter { !$0.active(rack) },id:\.self) { effect in
                        Button(effect.rawValue) { enable(effect,true) }
                    }
                    Button("AUv3 effect…") { plugins = true }
                } label: { Label("Add FX",systemImage:"plus.circle.fill") }.buttonStyle(.bordered)
                ForEach(RackEffect.allCases.filter { $0.active(rack) },id:\.self) { effect in
                    VStack(alignment:.leading) {
                        HStack {
                            Text(effect.rawValue).font(.headline)
                            Spacer()
                            Button { enable(effect,false) } label: {
                                Image(systemName:"minus.circle")
                            }.accessibilityLabel("Remove " + effect.rawValue)
                        }
                        if effect == .cutoff {
                            ValueSlider(label:"Cutoff",readout:String(format:"%.1f kHz",rack.cutoff/1000),
                                        value:Binding(get:{log10(rack.cutoff)},set:{change(\.cutoff,pow(10,$0))}),
                                        range:log10(40.0)...log10(18000.0))
                            amount("Resonance",\.resonance)
                        } else { amount("Amount",effect.key) }
                    }.padding(10).background(Paint.panel,in:RoundedRectangle(cornerRadius:10))
                }
                if let insert {
                    Button { plugins = true } label: { Label(insert.name,systemImage:"puzzlepiece.extension") }
                }
            }
        }
        .sheet(isPresented:$plugins,onDismiss:{ studio.savePluginStates(); studio.flush() }) {
            PluginDesk(pad:pad,masterOnly:pad == nil,studio:studio)
        }
    }
    private func amount(_ name: String,_ key: WritableKeyPath<Rack,Double>) -> some View {
        ValueSlider(label:name,readout:"\(Int((rack[keyPath:key]*100).rounded()))%",
                    value:Binding(get:{ rack[keyPath:key] },set:{ change(key,$0) }),range:0...1)
    }
}
