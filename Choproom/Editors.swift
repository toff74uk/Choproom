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
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack { Text("Pattern").font(.title2.bold()); Spacer(); BankSelector(selected:studio.pattern) { studio.clock(pattern:$0) } }
            Stepper(value:Binding(get:{Int(studio.session.tempo)},set:{studio.clock(tempo:Double($0))}),in:40...240) {
                Text("\(Int(studio.session.tempo)) BPM").font(.title3.monospacedDigit())
            }
            ValueSlider(label:"Swing", readout:"\(Int((50+studio.session.swing*50).rounded()))%", value:Binding(get:{studio.session.swing},set:{studio.clock(swing:$0)}),range:0...0.5)
            HStack {
                Text("Pad lane").foregroundStyle(.secondary); Spacer()
                Picker("Pad lane",selection:$studio.pad) { ForEach(0..<64,id:\.self) { i in Text(padName(i)+" · "+studio.padTitle(i)).tag(i) } }
            }
            TimelineView(.periodic(from:.now,by:0.05)) { _ in
                let current = studio.playing ? studio.head : -1
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:6),count:4),spacing:6) {
                    ForEach(0..<16,id:\.self) { step in
                        let active = studio.session.patterns[studio.pattern][studio.pad] & (UInt16(1) << step) != 0
                        Button { studio.toggleStep(step) } label: {
                            Text(String(format:"%02d",step+1)).font(.system(.body,design:.monospaced,weight:.bold))
                                .foregroundStyle(active ? Paint.ground : .white)
                                .frame(maxWidth:.infinity,minHeight:42)
                                .background(active ? Paint.mint : Paint.raised,in:RoundedRectangle(cornerRadius:6))
                                .overlay(RoundedRectangle(cornerRadius:6).stroke(current == step ? .white : .clear,lineWidth:2))
                        }.buttonStyle(.plain).accessibilityLabel("Step \(step+1), \(active ? "on" : "off")")
                    }
                }
            }
            HStack {
                Button("Clear lane") { clear = true }.disabled(studio.session.patterns[studio.pattern][studio.pad] == 0)
                Spacer()
                Text("1 bar · 1/16").font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button("Resample",systemImage:"waveform.badge.plus") { Task { await studio.bounce(resample:true) } }
                Spacer()
                Button("Export WAV",systemImage:"square.and.arrow.up") { Task { await studio.bounce(resample:false) } }
            }.buttonStyle(.bordered)
        }.confirmationDialog("Clear this pad’s steps?",isPresented:$clear,titleVisibility:.visible) {
            Button("Clear lane",role:.destructive) { studio.setRow(studio.pad,0) }; Button("Cancel",role:.cancel) {}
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
                Stepper("Tune  \(p.semitones) st",value:bind(\.semitones),in: -24...24)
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
struct EffectsView: View {
    @ObservedObject var studio: Studio
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack { Text("Master FX").font(.title2.bold()); Spacer(); Button("Reset") { studio.resetFX() } }
            let cutoff = studio.session.rack.cutoff
            ValueSlider(label:"Low-pass filter",readout:cutoff >= 1000 ? String(format:"%.1f kHz",cutoff/1000) : "\(Int(cutoff)) Hz",
                        value:Binding(get:{log10(studio.session.rack.cutoff)},set:{studio.fx(\.cutoff,pow(10,$0))}),range:log10(40.0)...log10(18_000.0))
            slider("Resonance",\.resonance); slider("Compressor",\.compression)
            slider("Saturation",\.drive); slider("Bitcrusher",\.crush)
            slider("Tempo delay · ⅛",\.delay); slider("Room reverb",\.reverb)
        }
    }
    private func slider(_ name: String, _ key: WritableKeyPath<Rack,Double>) -> some View {
        let value = studio.session.rack[keyPath:key]
        return ValueSlider(label:name,readout:"\(Int((value*100).rounded()))%",value:Binding(get:{studio.session.rack[keyPath:key]},set:{studio.fx(key,$0)}),range:0...1)
    }
}
