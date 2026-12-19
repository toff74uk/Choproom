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
        }.background(Paint.panel).clipShape(RoundedRectangle(cornerRadius: 2))
    }
}

struct SequencerLayout {
    let inspector: Bool
    let columns: Int
    let labelWidth: CGFloat = 132
    let gap: CGFloat = 3
    init(width: CGFloat) {
        inspector = width >= 1160
        let gridWidth = width - (inspector ? 256 : 0)
        columns = gridWidth >= 896 ? 16 : 8
    }
}

private struct SequenceSelection {
    let pattern: Int, pad: Int, tick: Int
}

struct StepEditor: View {
    @ObservedObject var studio: Studio
    let landscape: Bool
    @State private var firstTick = 0
    @State private var follow = true
    @State private var sounds = false
    @State private var settings = false
    @State private var showInspector = false
    @State private var clear = false
    @State private var applyBank = false
    @State private var selection: SequenceSelection?
    @State private var velocityMode = false
    private var length: Int { 4 * studio.session.beats(studio.pattern) }
    private var lane: Lane { studio.session.patterns[studio.pattern][studio.pad] }
    private var selectedTick: Int? {
        guard let selection, selection.pattern == studio.pattern, selection.pad == studio.pad,
              selection.tick < length else { return nil }
        return selection.tick
    }
    private var selectedStep: Int? {
        selectedTick.flatMap { studio.session.sequencerStep(pattern: studio.pattern, pad: studio.pad, tick: $0) }
    }
    private func note(_ ticks: Int) -> String {
        switch ticks {
        case 0: return "Natural"
        case 1: return "1/16"
        case 2: return "1/8"
        case 4: return "1/4"
        case 8: return "1/2"
        case 16: return "1 bar"
        default: return "\(ticks)/16"
        }
    }
    var body: some View {
        GeometryReader { geo in
            let layout = SequencerLayout(width: geo.size.width)
            TimelineView(.animation(minimumInterval: 0.05, paused: !studio.playing)) { _ in
                let head = studio.playing ? studio.head : -1
                let first = min((length - 1) / layout.columns, max(0, follow && head >= 0 ? head / layout.columns : firstTick / layout.columns)) * layout.columns
                VStack(spacing: 6) {
                    toolbar(first: first, layout: layout)
                    HStack(alignment: .top, spacing: 8) {
                        grid(first: first, head: head, layout: layout)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if layout.inspector {
                            ScrollView { inspector }.frame(width: 248)
                                .frame(maxHeight: .infinity).background(Paint.panel)
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $sounds) { TrackSoundChooser(studio: studio) }
        .sheet(isPresented: $showInspector) {
            NavigationStack {
                ScrollView { inspector.padding() }
                    .background(Paint.ground).navigationTitle("Step controls")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Done") { showInspector = false } }
            }.presentationDetents([.large])
        }
        .sheet(isPresented: $settings) { trackSettings }
        .onAppear {
            if selection == nil { selection = SequenceSelection(pattern: studio.pattern, pad: studio.pad, tick: 0) }
        }
        .onChange(of: studio.pattern) { _, _ in firstTick = 0; selection = nil }
        .onChange(of: length) { _, _ in firstTick = min(firstTick, length - 1) }
    }
    private func toolbar(first: Int, layout: SequencerLayout) -> some View {
        HStack(spacing: 4) {
            Menu {
                ForEach(0..<4, id: \.self) { pattern in
                    Button("Pattern " + bankLetters[pattern]) { studio.clock(pattern: pattern) }
                }
            } label: { Text("PAT " + bankLetters[studio.pattern]).frame(minWidth: 32, minHeight: 36) }
                .accessibilityLabel("Choose pattern").accessibilityValue(bankLetters[studio.pattern])
            Menu {
                ForEach(0..<4, id: \.self) { bank in
                    Button("Bank " + bankLetters[bank]) { studio.selectBank(bank) }
                }
            } label: { Text("BANK " + bankLetters[studio.bank]).frame(minWidth: 48, minHeight: 36) }
                .accessibilityLabel("Choose track bank").accessibilityValue(bankLetters[studio.bank])
            Rectangle().fill(Paint.line).frame(width: 1, height: 24)
            Button { follow = false; firstTick = max(0, first - layout.columns) } label: {
                Image(systemName: "chevron.left").frame(width: 32, height: 36)
            }.disabled(first == 0).accessibilityLabel("Previous steps")
            VStack(spacing: 1) {
                Text("\(first + 1)–\(min(length, first + layout.columns))").monospacedDigit()
                DeskCaption("of \(length) steps")
            }.frame(minWidth: 50)
            Button { follow = false; firstTick = first + layout.columns } label: {
                Image(systemName: "chevron.right").frame(width: 32, height: 36)
            }.disabled(first + layout.columns >= length).accessibilityLabel("Next steps")
            Button { firstTick = first; follow.toggle() } label: {
                Image(systemName: "play.rectangle").frame(width: 32, height: 36)
                    .background(follow ? Paint.accent.opacity(0.18) : Color.clear)
            }.foregroundStyle(follow ? Paint.accent : .secondary)
                .accessibilityLabel("Follow playhead").accessibilityValue(follow ? "On" : "Off")
            Spacer(minLength: 0)
            Button { velocityMode.toggle() } label: {
                Text("VEL").frame(width: 32, height: 36)
                    .background(velocityMode ? Paint.accent : Color.clear)
            }.accessibilityLabel("Edit velocity on step blocks").accessibilityValue(velocityMode ? "On" : "Off")
            Button { sounds = true } label: {
                Image(systemName: "waveform").frame(width: 32, height: 36)
            }.accessibilityLabel("Preview or assign track sound")
            Button { settings = true } label: {
                Text("TRACK").frame(minWidth: 42, minHeight: 36)
            }.accessibilityLabel("Track and pattern settings")
            if !layout.inspector {
                Button { showInspector = true } label: {
                    Text("EDIT").frame(minWidth: 32, minHeight: 36)
                }.accessibilityLabel("Edit selected step")
            }
        }.font(.system(size: 10, weight: .medium)).padding(.horizontal, 6).background(Paint.panel)
    }
    private func grid(first: Int, head: Int, layout: SequencerLayout) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: layout.gap) {
                DeskCaption("Tracks · " + bankLetters[studio.bank]).frame(width: layout.labelWidth, alignment: .leading)
                ForEach(0..<layout.columns, id: \.self) { column in
                    let tick = first + column
                    Text(tick < length ? String(tick + 1) : "—")
                        .font(.system(size: 10, weight: tick % 4 == 0 ? .bold : .regular)).monospacedDigit()
                        .frame(maxWidth: .infinity).frame(height: 20)
                        .background(tick == head ? Paint.accent : Color.clear)
                        .foregroundStyle(tick == head ? .white : .secondary)
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(spacing: 3) {
                        ForEach(studio.bank * 16..<studio.bank * 16 + 16, id: \.self) { number in
                            trackRow(number, first: first, head: head, layout: layout).id(number)
                        }
                    }
                }.onAppear { proxy.scrollTo(studio.pad, anchor: .center) }
                    .onChange(of: studio.bank) { _, _ in proxy.scrollTo(studio.pad, anchor: .center) }
            }
        }.deskPanel(6)
    }
    private func trackRow(_ number: Int, first: Int, head: Int, layout: SequencerLayout) -> some View {
        let pad = studio.session.pads[number]
        return HStack(spacing: layout.gap) {
            HStack(spacing: 0) {
                HStack(spacing: 0) {
                    Rectangle().fill(Paint.track(number)).frame(width: 3)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(studio.padTitle(number)).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                        Text(padName(number)).font(.system(size: 9)).foregroundStyle(.secondary)
                    }.padding(.leading, 5).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .accessibilityHidden(true)
                .overlay {
                    PadTouch(label: "Preview " + padName(number) + ", " + studio.padTitle(number),
                             press: { studio.hit(number, record: false) },
                             release: { studio.release(number) })
                }
                Button { studio.mixPad(number, \.mute, !pad.mute) } label: {
                    Text("M").font(.system(size: 11, weight: .medium)).frame(width: 44, height: 44)
                        .foregroundStyle(pad.mute ? .white : .secondary)
                        .background(pad.mute ? Paint.accent : Color.clear)
                }.accessibilityLabel("Mute " + padName(number)).accessibilityValue(pad.mute ? "On" : "Off")
            }.frame(width: layout.labelWidth, height: 44)
                .background(studio.pad == number ? Paint.raised : Paint.panel)
            ForEach(0..<layout.columns, id: \.self) { column in
                stepCell(number, tick: first + column, head: head, inlineInspector: layout.inspector)
            }
        }.frame(height: 44)
    }
    private func select(_ number: Int, tick: Int) {
        follow = false
        firstTick = tick
        studio.pad = number
        selection = SequenceSelection(pattern: studio.pattern, pad: number, tick: tick)
    }
    private func stepCell(_ number: Int, tick: Int, head: Int, inlineInspector: Bool) -> some View {
        let track = studio.session.patterns[studio.pattern][number]
        let step = studio.session.sequencerStep(pattern: studio.pattern, pad: number, tick: tick)
        let active = step.map { track.on($0) } ?? false
        let detail = step.flatMap { track.details?[$0] } ?? StepDetail()
        let chosen = number == studio.pad && tick == selectedTick
        let toggle = {
            guard let step else { return }
            select(number, tick: tick); studio.toggleStep(step)
        }
        let edit = {
            guard step != nil else { return }
            select(number, tick: tick)
            if !inlineInspector { showInspector = true }
        }
        let block = ZStack(alignment: .bottom) {
            Rectangle().fill((tick / 4) % 2 == 0 ? Paint.raised : Paint.ground)
            if active {
                Rectangle().fill(Paint.accent.opacity(number == studio.pad ? 1 : 0.7))
                    .frame(height: max(6, 38 * Double(detail.velocity) / 127)).padding(3)
            }
            if step == nil {
                Text("—").foregroundStyle(.secondary).frame(maxHeight: .infinity)
            } else if active && (velocityMode || chosen || detail.repeats > 1 || detail.chance < 100) {
                Text(velocityMode || chosen ? String(detail.velocity) : detail.repeats > 1 ? "×\(detail.repeats)" : "\(detail.chance)%")
                    .font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                    .frame(maxHeight: .infinity)
            }
            Rectangle().strokeBorder(chosen ? Color.white : head == tick ? Paint.accent : Paint.line, lineWidth: chosen || head == tick ? 2 : 0.5)
        }.frame(maxWidth: .infinity).frame(height: 44).contentShape(Rectangle())
        return Group {
            if velocityMode && active {
                block.highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                    guard let step else { return }
                    select(number, tick: tick)
                    var next = studio.session.patterns[studio.pattern][number].details?[step] ?? StepDetail()
                    next.velocity = min(127, max(1, Int(((41 - gesture.location.y) / 38 * 127).rounded())))
                    studio.editHit(pattern: studio.pattern, pad: number, step: step, detail: next)
                })
            } else {
                block.gesture(LongPressGesture(minimumDuration: 0.35).exclusively(before: TapGesture()).onEnded { gesture in
                    switch gesture { case .first: edit(); case .second: if velocityMode { edit() } else { toggle() } }
                })
            }
        }.opacity(step == nil ? 0.35 : 1)
            .accessibilityElement().accessibilityAddTraits(.isButton)
            .accessibilityLabel(padName(number) + ", beat \(tick / 4 + 1), sixteenth \(tick % 4 + 1)")
            .accessibilityValue(step == nil ? "Outside track interval" : active ? "On, velocity \(detail.velocity), chance \(detail.chance) percent, \(detail.repeats) hits" : "Off")
            .accessibilityHint(velocityMode ? "Drag vertically to change velocity." : "Tap to toggle. Hold to edit. Enable VEL to drag velocity on the block.")
            .accessibilityAction { toggle() }.accessibilityAction(named: "Edit hit") { edit() }
            .accessibilityAdjustableAction { direction in
                guard let step, active else { return }
                var next = detail; next.velocity = min(127, max(1, detail.velocity + (direction == .increment ? 1 : -1)))
                studio.editHit(pattern: studio.pattern, pad: number, step: step, detail: next)
            }
    }
    private func hitBinding(_ step: Int, _ key: WritableKeyPath<StepDetail, Int>) -> Binding<Double> {
        Binding(get: { Double((lane.details?[step] ?? StepDetail())[keyPath: key]) }, set: { value in
            var detail = lane.details?[step] ?? StepDetail()
            detail[keyPath: key] = Int(value.rounded())
            studio.editHit(pattern: studio.pattern, pad: studio.pad, step: step, detail: detail)
        })
    }
    private var inspector: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    DeskCaption(selectedTick.map { "Step \($0 + 1)" } ?? "Step controls")
                    Text(studio.padTitle(studio.pad)).font(.headline).lineLimit(2)
                }
                Spacer()
                ZStack {
                    Image(systemName: "speaker.wave.2").foregroundStyle(Paint.accent)
                    PadTouch(label: "Preview " + studio.padTitle(studio.pad), press: { studio.hit(studio.pad, record: false) }, release: { studio.release(studio.pad) })
                }.frame(width: 44, height: 44)
            }
            if let sample = studio.session.samples.first(where: { $0.id == studio.session.pads[studio.pad].sample }) {
                TrackWave(studio: studio, s: sample, slice: studio.session.pads[studio.pad].slice, region: studio.session.pads[studio.pad].chopRegion, tint: Paint.accent).frame(height: 34)
            }
            if let step = selectedStep {
                let detail = lane.details?[step] ?? StepDetail()
                Toggle("Step on", isOn: Binding(get: { lane.on(step) }, set: { on in
                    if lane.on(step) != on { studio.toggleStep(step) }
                }))
                HStack {
                    ParameterKnob(label: "Velocity", readout: "\(detail.velocity)", value: hitBinding(step, \.velocity), range: 1...127)
                    ParameterKnob(label: "Chance", readout: "\(detail.chance)%", value: hitBinding(step, \.chance), range: 0...100)
                }
                VStack(alignment: .leading, spacing: 5) {
                    DeskCaption("Ratchets · hits per step")
                    Picker("Hits per step", selection: Binding(get: { detail.repeats }, set: { value in
                        var next = lane.details?[step] ?? StepDetail(); next.repeats = value
                        studio.editHit(pattern: studio.pattern, pad: studio.pad, step: step, detail: next)
                    })) { ForEach(1...4, id: \.self) { Text("\($0)×").tag($0) } }.pickerStyle(.segmented)
                }
                Text("Changes apply immediately. Short track loops repeat the same hit throughout the pattern.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Tap a step to switch it on or off. Hold a step to select it without changing the rhythm.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Divider()
            HStack { DeskCaption("Interval"); Spacer(); Text(note(lane.interval)).font(.caption) }
            HStack { DeskCaption("Note length"); Spacer(); Text(note(lane.gate)).font(.caption) }
            HStack { DeskCaption("Track loop"); Spacer(); Text("\(studio.session.laneTicks(studio.pattern, studio.pad) / 4) beats").font(.caption) }
            Text("\(Int((50 + studio.session.swing * 50).rounded()))% swing · \(studio.session.beats(studio.pattern)) beat pattern")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Paint.panel)
    }
    private var trackSettings: some View {
        NavigationStack {
            Form {
                Section("Track · " + padName(studio.pad)) { trackTimingSettings }
                Section("Pattern " + bankLetters[studio.pattern]) { patternTimingSettings }
                Section("Automation") { AutomationEditor(studio: studio) }
                Section("Audio") {
                    Button("Resample pattern") { settings = false; Task { await studio.bounce(resample: true) } }
                    Button("Export WAV") { settings = false; Task { await studio.bounce(resample: false) } }
                }
            }.navigationTitle("Track & pattern").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { settings = false } }
                .confirmationDialog("Clear steps on " + padName(studio.pad) + "?", isPresented: $clear, titleVisibility: .visible) {
                    Button("Clear steps", role: .destructive) { studio.clearLane() }
                }
                .confirmationDialog("Apply timing to all tracks in bank " + bankLetters[studio.bank] + "?", isPresented: $applyBank, titleVisibility: .visible) {
                    Button("Apply to bank") { studio.setTrackTiming(interval: lane.interval, gate: lane.gate, bankWide: true) }
                }
        }
    }
    private var trackTimingSettings: some View {
        let interval = Binding<Int>(get: { lane.interval }, set: { studio.setTrackTiming(interval: $0, gate: lane.gate) })
        let gate = Binding<Int>(get: { lane.gate }, set: { studio.setTrackTiming(interval: lane.interval, gate: $0) })
        let beats = Binding<Int>(get: { lane.beats ?? 0 }, set: { studio.setLaneBeats($0 == 0 ? nil : $0) })
        return Group {
            Text(studio.padTitle(studio.pad)).foregroundStyle(.secondary)
            Picker("Step interval", selection: interval) {
                Text("1/16").tag(1)
                Text("1/8").tag(2)
                Text("1/4").tag(4)
                Text("1/2").tag(8)
            }
            Picker("Note length", selection: gate) {
                Text("Natural").tag(0)
                ForEach(1...128, id: \.self) { value in Text(note(value)).tag(value) }
            }
            Picker("Track loop", selection: beats) {
                Text("Follow pattern").tag(0)
                ForEach(1...32, id: \.self) { value in Text("\(value) beats").tag(value) }
            }
            Button("Apply timing to bank " + bankLetters[studio.bank]) { applyBank = true }
            Button("Clear track steps", role: .destructive) { clear = true }
        }
    }
    private var patternTimingSettings: some View {
        let beats = Binding<Int>(get: { studio.session.beats(studio.pattern) }, set: studio.setBeats)
        let tempo = Binding<Int>(get: { Int(studio.session.tempo) }, set: { studio.clock(tempo: Double($0)) })
        let swing = Binding<Double>(get: { studio.session.swing }, set: { studio.clock(swing: $0) })
        return Group {
            Stepper("Length · \(studio.session.beats(studio.pattern)) beats", value: beats, in: 1...32)
            Stepper("\(Int(studio.session.tempo)) BPM", value: tempo, in: 40...240)
            ValueSlider(label: "Swing", readout: "\(Int((50 + studio.session.swing * 50).rounded()))%", value: swing, range: 0...0.5)
        }
    }
}

struct TrackWave:View {
    let studio:Studio,s:Sample,slice:Int
    var region: ChopRegion? = nil
    var tint: Color = Paint.mint
    var body:some View {
        let core=studio.sound.core, slot=studio.session.samples.firstIndex {$0.id==s.id} ?? -1
        return Canvas {ctx,size in
            guard let bounds = region ?? ((0..<s.count).contains(slice) ? s.region(slice) : nil) else {return}
            let count=max(1,Int(size.width));var lo=Array(repeating:Float(0),count:count),hi=lo
            guard cr_waveform(core,Int32(slot),Int32(bounds.start),Int32(bounds.end),Int32(count),&lo,&hi) else {return}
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
                        studio.previewChop(s, part: part)
                    }
                    Button("Assign to "+padName(studio.pad)) {
                        studio.selectSample(s.id);studio.slice=part;studio.assign(all:false);dismiss()
                    }
                }
            }.navigationTitle("Track sound").navigationBarTitleDisplayMode(.inline)
            .toolbar {Button("Cancel") {dismiss()}}
            .onAppear {
                let p = studio.session.pads[studio.pad]
                selected = p.sample
                part = min(p.slice, max(0, (sample?.count ?? 1)-1))
            }.onDisappear { studio.stopChopPreview() }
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

// Timing units share one conversion model across tracks, buses and master.
// Except for explicitly synchronized processors, entering a beat value stores
// its equivalent physical duration at the current song tempo.
enum FXTiming:CaseIterable {
    case milliseconds,seconds,hertz,beats
    static func beatMS(_ bpm:Double)->Double{60000/min(240,max(40,bpm))}
    func display(_ raw:Double,bpm:Double,inBeats:Bool)->Double {
        let ms=Self.beatMS(bpm)
        switch self {
        case .milliseconds:return inBeats ? raw/ms:raw
        case .seconds:return inBeats ? raw*1000/ms:raw
        case .hertz:return inBeats ? 1000/(raw*ms):raw
        case .beats:return inBeats ? raw:raw*ms
        }
    }
    func native(_ value:Double,bpm:Double,inBeats:Bool)->Double {
        let ms=Self.beatMS(bpm)
        switch self {
        case .milliseconds:return inBeats ? value*ms:value
        case .seconds:return inBeats ? value*ms/1000:value
        case .hertz:return inBeats ? 1000/(value*ms):value
        case .beats:return inBeats ? value:value/ms
        }
    }
    func range(_ limits:ClosedRange<Double>,bpm:Double,inBeats:Bool)->ClosedRange<Double> {
        let a=display(limits.lowerBound,bpm:bpm,inBeats:inBeats),b=display(limits.upperBound,bpm:bpm,inBeats:inBeats)
        return min(a,b)...max(a,b)
    }
    func text(_ raw:Double,bpm:Double,inBeats:Bool)->String {
        let v=display(raw,bpm:bpm,inBeats:inBeats)
        if inBeats{return String(format:"%.4g beat%@",v,abs(v-1)<1e-6 ? "":"s")}
        if self == .seconds{return String(format:"%.2f s",v)}
        if self == .hertz{return String(format:"%.2f Hz",v)}
        return String(format:v<10 ? "%.2f ms":"%.0f ms",v)
    }
}
struct FXTimingKnob:View {
    let label:String
    @Binding var value:Double
    let range:ClosedRange<Double>,timing:FXTiming,bpm:Double,inBeats:Bool
    var logarithmic=false
    var body:some View {
        ParameterKnob(label:label,readout:timing.text(value,bpm:bpm,inBeats:inBeats),
                      value:Binding(get:{timing.display(value,bpm:bpm,inBeats:inBeats)},set:{v in
                          value=min(range.upperBound,max(range.lowerBound,timing.native(v,bpm:bpm,inBeats:inBeats)))
                      }),range:timing.range(range,bpm:bpm,inBeats:inBeats),logarithmic:logarithmic,
                      entryScale:.actual(timing.range(range,bpm:bpm,inBeats:inBeats),logarithmic:logarithmic,
                                         unit:inBeats ? "beats":timing == .seconds ? "s":timing == .hertz ? "Hz":"ms"))
    }
}

// A single non-scrolling layout for all rack targets. Compact dials preserve
// vertical drag and exact-value entry without competing with a scroll gesture.
private struct CompactFXKey:EnvironmentKey {static let defaultValue=false}
extension EnvironmentValues {
    var compactFX:Bool {
        get{self[CompactFXKey.self]}
        set{self[CompactFXKey.self]=newValue}
    }
}
struct FXParameterGrid:Layout {
    static let gap:CGFloat=3
    static let rowHeight:CGFloat=40
    static func columns(_ width:CGFloat)->Int {max(1,Int((max(1,width.isFinite ? width:320)+gap)/79))}
    static func height(_ width:CGFloat,_ count:Int)->CGFloat {
        let cols=columns(width),rows=max(1,(count+cols-1)/cols)
        return CGFloat(rows)*rowHeight+CGFloat(rows-1)*gap
    }
    func sizeThatFits(proposal:ProposedViewSize,subviews:Subviews,cache:inout ())->CGSize {
        let proposed=proposal.width ?? 320
        let width=proposed.isFinite ? proposed:320
        return CGSize(width:width,height:Self.height(width,subviews.count))
    }
    func placeSubviews(in bounds:CGRect,proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) {
        let cols=Self.columns(bounds.width),gap=Self.gap
        let cell=max(1,(bounds.width-CGFloat(cols-1)*gap)/CGFloat(cols))
        for (i,view) in subviews.enumerated() {
            view.place(at:CGPoint(x:bounds.minX+CGFloat(i%cols)*(cell+gap)+cell/2,
                                  y:bounds.minY+CGFloat(i/cols)*(Self.rowHeight+gap)+Self.rowHeight/2),
                       anchor:.center,proposal:ProposedViewSize(width:cell,height:Self.rowHeight))
        }
    }
}
struct ParameterKnob: View {
    let label: String, readout: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var logarithmic = false
    var entryScale:KnobEntryScale?=nil
    @Environment(\.compactFX) private var compactFX
    private var lower: Double { logarithmic ? log(range.lowerBound) : range.lowerBound }
    private var upper: Double { logarithmic ? log(range.upperBound) : range.upperBound }
    var body: some View {
        DeskDial(label: label, valueText: readout, value: Binding(get: {
            let bounded = min(range.upperBound, max(range.lowerBound, value))
            return ((logarithmic ? log(bounded) : bounded) - lower) / (upper - lower)
        }, set: { fraction in
            let mapped = lower + fraction * (upper - lower)
            value = logarithmic ? exp(mapped) : mapped
        }),compact:compactFX,entryScale:entryScale ?? .actual(range,logarithmic:logarithmic,unit:KnobEntryScale.unit(from:readout)))
            .frame(minWidth:compactFX ? 0:58,minHeight:compactFX ? 36:56)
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
                if p.instrumentNote == nil && p.synth == nil {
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
                if p.instrumentNote == nil && p.synth == nil {
                Toggle("Reverse",isOn:bind(\.reverse)); Picker("Trigger", selection: Binding(get: { p.chopLoop == true ? ChopPlay.loop : p.gate ? .noteOn : .oneShot }, set: { mode in
                    studio.editPad(\.gate, mode != .oneShot)
                    studio.editPad(\.chopLoop, mode == .loop)
                })) { ForEach(ChopPlay.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                Picker("Choke group",selection:bind(\.choke)) {
                    Text("Off").tag(0); ForEach(1...4,id:\.self) { Text("Group \($0)").tag($0) }
                }
                }
            }
        }
    }
}
enum RackEffect: String, CaseIterable {
    case compression = "Compressor", drive = "Saturation", crush = "Bitcrusher"
    case graphic = "Graphic EQ", cutoff = "Low-pass filter", delay = "Tempo delay", reverb = "Room reverb"
    case chorus = "Chorus", flanger = "Flanger", phaser = "Phaser", shape = "Light Shape"
    var title: String {
        switch self {
        case .graphic: return "Parametric EQ"
        case .cutoff: return "Filter"
        default: return rawValue
        }
    }
    var scopeStage:Int {
        switch self {case .compression:return 0;case .drive:return 1;case .crush:return 2
        case .cutoff:return 3;case .graphic:return 4;case .delay:return 5;case .reverb:return 6
        case .chorus:return 8;case .flanger:return 9;case .phaser:return 10;case .shape:return 11}
    }
    var key: WritableKeyPath<Rack,Double> {
        switch self {
        case .graphic: return \.cutoff // EQ band gain automation keeps the original slot numbers.
        case .compression: return \.compression
        case .drive: return \.drive
        case .crush: return \.crush
        case .cutoff: return \.cutoff
        case .delay: return \.delay
        case .reverb: return \.reverb
        case .chorus: return \.chorus
        case .flanger: return \.flanger
        case .phaser:return \.phaser
        case .shape:return \.shape
        }
    }
    func active(_ rack: Rack) -> Bool {
        if let enabled = rack.enabledEffects { return enabled.contains(rawValue) }
        if self == .graphic { return rack.highPassOn == true || rack.lowPassOn == true || (0..<4).contains { rack.band($0) != 0 } }
        if self == .cutoff,let dual=rack.dualFilter {return dual.highOn || dual.lowOn}
        if self == .cutoff { return rack.filterHighPass == true || rack.filterSlope != nil || rack.cutoff < 18_000 || rack.resonance > 0 }
        return rack[keyPath:key] > 0
    }
}

extension Rack {
    static var defaultEffectOrder: [RackEffect] {
        RackEffect.allCases.sorted { $0.scopeStage < $1.scopeStage }
    }
    var orderedEffects: [RackEffect] {
        var seen = Set<RackEffect>()
        return ((effectOrder ?? []).compactMap(RackEffect.init(rawValue:)) + Self.defaultEffectOrder)
            .filter { seen.insert($0).inserted }
    }
    var activeEffects: [RackEffect] { orderedEffects.filter { $0.active(self) } }
    var packedEffectOrder: UInt64 {
        guard effectOrder != nil else { return 0 }
        return orderedEffects.enumerated().reduce(UInt64(0)) { packed, entry in
            packed | (UInt64(entry.element.scopeStage + 1) << (4 * entry.offset))
        }
    }
    mutating func placeEffectLast(_ effect: RackEffect) {
        effectOrder = (orderedEffects.filter { $0 != effect } + [effect]).map(\.rawValue)
    }
    mutating func reorderActiveEffects(_ desired: [RackEffect]) {
        let active = activeEffects
        guard desired.count == active.count, Set(desired) == Set(active) else { return }
        var iterator = desired.makeIterator()
        effectOrder = orderedEffects.map { effect in
            effect.active(self) ? (iterator.next() ?? effect).rawValue : effect.rawValue
        }
    }
}

// Effects use deliberately sized controls rather than platform-styled menu pickers.
// Keeping the visible label to one line prevents a narrow grid proposal from
// expanding the row vertically and covering the analyzer or adjacent controls.
struct FXMenuOption {
    let title: String
    var selected = false
    var destructive = false
    let action: () -> Void
}

struct FXMenu: View {
    let title: String
    let value: String
    var width: CGFloat = 90
    var icon: String = "chevron.down"
    var showTitle = true
    let options: [FXMenuOption]
    @Environment(\.compactFX) private var compactFX
    var body: some View {
        Menu {
            ForEach(options.indices,id:\.self) {i in
                let option=options[i]
                Button(role:option.destructive ? .destructive:nil,action:option.action) {
                    if option.selected {Label(option.title,systemImage:"checkmark")}
                    else {Text(option.title)}
                }
            }
        } label: {
            VStack(spacing:2) {
                HStack(spacing:4) {
                    if !value.isEmpty {
                        Text(value).font(.system(size:11,weight:.semibold))
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    Image(systemName:icon).font(.system(size:10,weight:.semibold))
                }
                if showTitle {Text(title).font(.system(size:9)).foregroundStyle(.secondary).lineLimit(1)}
            }.padding(.horizontal,compactFX ? 2:5)
                .frame(width:compactFX && showTitle ? nil:width,height:showTitle ? (compactFX ? 36:40):32)
                .frame(maxWidth:compactFX && showTitle ? .infinity:nil)
                .background(Paint.raised,in:RoundedRectangle(cornerRadius:3))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(title).accessibilityValue(value)
            .disabled(options.isEmpty)
    }
}

// Do not anchor scrollable choices to the tiny landscape button. A large sheet
// keeps all rows reachable even when the button is near the top of the screen.
struct FXChoiceSheet:View {
    let title:String
    let options:[FXMenuOption]
    let close:()->Void
    var body:some View {
        VStack(spacing:0) {
            HStack {
                Text(title).font(.system(size:16,weight:.semibold))
                Spacer()
                Button("Done",action:close).buttonStyle(FXButtonStyle())
            }.padding(.horizontal,16).padding(.vertical,8)
            Divider()
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach(options.indices,id:\.self) {i in
                        let option=options[i]
                        Button(role:option.destructive ? .destructive:nil) {
                            close();option.action()
                        } label: {
                            HStack(spacing:12) {
                                Text(option.title).font(.system(size:15,weight:option.selected ? .semibold:.regular))
                                    .foregroundStyle(option.destructive ? Color.red:Color.primary)
                                Spacer()
                                if option.selected {Image(systemName:"checkmark").foregroundStyle(Paint.wave)}
                            }.padding(.horizontal,16).frame(minHeight:44).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityAddTraits(option.selected ? .isSelected:[])
                        if i != options.count-1 {Divider().padding(.leading,16)}
                    }
                }.frame(maxWidth:560)
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
            .background(Paint.panel)
            .preferredColorScheme(.dark)
    }
}

@MainActor
func fxChoice<T: Hashable>(_ title: String, selection: Binding<T>, values: [T],
                           width: CGFloat = 90, label: @escaping (T) -> String) -> some View {
    FXMenu(title: title, value: label(selection.wrappedValue), width: width,
           options: values.map { item in
        FXMenuOption(title: label(item), selected: item == selection.wrappedValue) {
            selection.wrappedValue = item
        }
    })
}

struct FXButtonStyle: ButtonStyle {
    var active = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 11, weight: .semibold))
            .lineLimit(1).minimumScaleFactor(0.75)
            .padding(.horizontal, 6).frame(minHeight: 32)
            .background(active ? Paint.accent.opacity(0.45) : Paint.raised,
                        in: RoundedRectangle(cornerRadius: 3))
            .opacity(configuration.isPressed ? 0.65 : 1)
            .contentShape(Rectangle())
    }
}

// Track, pad, bus and master FX all share this workspace. Selection changes
// the displayed editor, not the rack order or the audio routing.
enum FXDisplayMode:String,CaseIterable {
    case spectrum="Spectrum",waveform="Waveform",curve="Curve"
    static func choices(for effect:RackEffect)->[Self] {
        if effect == .shape{return [.waveform,.spectrum]}
        if effect == .graphic || effect == .cutoff{return [.spectrum]}
        if effect == .drive || effect == .crush{return [.spectrum,.waveform,.curve]}
        return [.spectrum,.waveform]
    }
}
struct EffectsView: View {
    @ObservedObject var studio: Studio
    var pad: Int? = nil
    var busID: UUID? = nil
    @State private var selectedEffect: RackEffect
    @State private var satBand=1
    @State private var showLimiter:Bool
    @State private var showAutoMaster=false
    @State private var editingOrder = false
    @State private var displayMode=FXDisplayMode.spectrum
    @State private var shapeMode=FXDisplayMode.waveform
    @AppStorage("fx.timeInBeats") private var timeInBeats=false
    @State private var eqNode = EQNode.one
    @State private var scopeOwner = UUID()
    init(studio: Studio, pad: Int? = nil, busID: UUID? = nil, initialEffect: RackEffect? = nil, initialLimiter: Bool = false) {
        self.studio=studio;self.pad=pad;self.busID=busID
        let source: Rack
        if let busID {source=studio.session.groups?.first{$0.id==busID}?.fx ?? Rack()}
        else if let pad{source=studio.session.pads[pad].fx ?? Rack()}
        else{source=studio.session.rack}
        _selectedEffect=State(initialValue:initialEffect ?? source.activeEffects.first ?? .graphic)
        _showLimiter=State(initialValue:initialLimiter && pad==nil && busID==nil)
    }
    private var isMaster:Bool{pad==nil && busID==nil}
    private var targetTitle:String {
        if busID != nil{return bus?.name ?? "Bus"}
        if let pad {
            return studio.song.tracks.first{$0.strip==pad && $0.kind != .drumRack}?.name ?? studio.padTitle(pad)
        }
        return "Master"
    }
    private var chainEffects:[RackEffect] {
        let active=rack.activeEffects
        if showLimiter || active.contains(selectedEffect){return active}
        return active+[selectedEffect]
    }
    private func selectEffect(_ effect:RackEffect) {
        if selectedEffect != effect || showLimiter {displayMode = .spectrum;eqNode = .one;satBand=1}
        selectedEffect=effect;showLimiter=false
    }
    private func removeEffect(_ effect:RackEffect) {
        let index=rack.activeEffects.firstIndex(of:effect) ?? 0
        enable(effect,false)
        if !showLimiter && selectedEffect==effect {
            let remaining=rack.activeEffects
            selectEffect(remaining.isEmpty ? .graphic:remaining[min(index,remaining.count-1)])
        }
    }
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
        if busID != nil {
            guard var group=bus else{return}
            group.fx=updated;studio.setGroup(group)
        } else if let pad {studio.setPadRack(pad,updated)}
        else {studio.setMasterRack(updated)}
    }
    private func change(_ key: WritableKeyPath<Rack,Double>, _ value: Double) {
        var next = rack; next[keyPath:key] = value; setRack(next)
    }
    private func enable(_ effect: RackEffect, _ on: Bool) {
        var next = rack
        if on && !effect.active(rack) { next.placeEffectLast(effect) }
        next.enabledEffects = next.orderedEffects.filter { $0 == effect ? on : $0.active(rack) }.map(\.rawValue)
        next.setBypass(effect.rawValue,false)
        if effect == .graphic {
            next.bands = nil; next.highPassOn = false; next.lowPassOn = false
            next.eqSettings = nil; next.eqAlternate = nil; next.eqSlotB = nil
        } else if effect == .cutoff {
            next.cutoff = on ? 8000 : 18000; next.resonance = 0
            next.filterHighPass = nil; next.filterSlope = on ? 12 : nil
            next.dualFilter=on ? (next.dualFilter ?? DualFilterSettings()):nil
        } else { next[keyPath:effect.key] = on ? 0.25 : 0 }
        if on {
            if effect == .compression { next.compressor = next.compressor ?? CompressorSettings(); next.compression = 1 }
            if effect == .crush { next.crusher = next.crusher ?? CrusherSettings(); next.crush = 1 }
            if effect == .reverb { next.room = next.room ?? ReverbSettings() }
            if effect == .delay { next.echo = next.echo ?? DelaySettings() }
            if effect == .drive { next.saturation = next.saturation ?? SaturationSettings(); next.drive = 0.5 }
            if effect == .chorus || effect == .flanger { next[keyPath:effect.key] = 0.5 }
        }
        setRack(next)
    }
    private func toggleBypass(_ effect:RackEffect) {
        guard effect.active(rack) else {return}
        var next=rack
        next.setBypass(effect.rawValue,!rack.isBypassed(effect.rawValue))
        setRack(next)
    }
    private func power(_ effect:RackEffect,compact:Bool=false) -> some View {
        let bypassed=rack.isBypassed(effect.rawValue)
        return Button { toggleBypass(effect) } label: {
            HStack(spacing:3) {
                Image(systemName:"power").font(.system(size:12,weight:.semibold))
                if !compact {Text(bypassed ? "BYPASSED" : "ON").font(.system(size:9,weight:.semibold))}
            }.foregroundStyle(bypassed ? Color.secondary : Color.white)
                .frame(minWidth:28,minHeight:32)
                .padding(.horizontal,compact ? 0 : 5)
                .background(bypassed ? Paint.ground : Paint.raised,in:RoundedRectangle(cornerRadius:3))
        }.buttonStyle(.plain).accessibilityLabel((bypassed ? "Enable " : "Bypass ")+effect.title)
            .accessibilityValue(bypassed ? "Bypassed" : "On")
    }
    var body: some View {
        Group {
            if busID != nil && bus==nil {
                VStack(spacing:6){
                    Image(systemName:"slider.horizontal.3").font(.title2)
                    Text("This bus is no longer available").font(.caption)
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            }else if let pad,studio.session.pads[pad].instrumentNote != nil && studio.sound.chain.padInstruments[pad]==nil {
                VStack(spacing:8){
                    Text(targetTitle).font(.headline)
                    Button("Enable instrument channel"){Task{await studio.prepareInstrumentStrip(pad)}}.buttonStyle(FXButtonStyle())
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            }else{rackWorkspace}
        }
        .controlSize(.small)
        .font(.system(size: 12))
        .onAppear { studio.showScope(owner: scopeOwner, target: scopeTarget) }
        .onChange(of:scopeTarget) {_,next in studio.showScope(owner: scopeOwner, target: next) }
        .onDisappear { studio.hideScope(owner: scopeOwner) }
        .sheet(isPresented: $editingOrder) { orderSheet }
        .sheet(isPresented:$plugins,onDismiss:{ studio.savePluginStates(); studio.flush() }) {
            PluginDesk(pad:pad,masterOnly:pad == nil,studio:studio)
        }
    }
    private var addMenu: some View {
        Menu {
            ForEach(RackEffect.allCases.filter { !$0.active(rack) }, id: \.self) { effect in
                Button(effect.title) {
                    enable(effect, true)
                    selectEffect(effect)
                }
            }
            if isMaster && studio.session.limiter == nil {
                Button("Master limiter") { studio.setLimiter(MasterLimit()); showLimiter = true }
            }
            if busID == nil { Button("AUv3 effect…") { plugins = true } }
        } label: { Label("Add FX", systemImage: "plus").font(.system(size: 11, weight: .semibold)).lineLimit(1) }
            .buttonStyle(FXButtonStyle())
            .disabled(busID != nil && rack.activeEffects.count==RackEffect.allCases.count)
    }
    private func response(_ effect: RackEffect, height: CGFloat) -> some View {
        TimelineView(.animation(minimumInterval: 0.08, paused: !studio.playing || studio.session.automation?.isEmpty != false)) { _ in
            RackPlot(effect: effect, rack: busID != nil ? rack : studio.displayRack(rack, target: pad ?? 64),
                     bpm: studio.session.tempo, height: height)
        }.frame(maxWidth: .infinity)
    }
    private func setEQ(_ edited: Rack) {
        var next = edited
        if !RackEffect.graphic.active(rack) { next.placeEffectLast(.graphic) }
        next.enabledEffects = next.orderedEffects.filter { $0 == .graphic || $0.active(rack) }.map(\.rawValue)
        setRack(next)
    }
    private func moveEQ(_ node: EQNode, _ hz: Double, _ gain: Double?) {
        var next = rack; node.move(hz: hz, gain: gain, in: &next); setEQ(next)
    }
    private var eqInspector: some View { EQInspector(rack: rack, node: $eqNode, update: setEQ) }
    private var compressor: CompressorSettings {
        rack.compressor ?? CompressorSettings(threshold: -6 - 24*rack.compression,
            ratio: 1 / (1 - 0.75*rack.compression), attack: 4.52, release: 64.8, knee: 0, makeup: 0)
    }
    private var crusher: CrusherSettings {
        rack.crusher ?? CrusherSettings(bits: 16 - 11*rack.crush, rate: 44100, drive: 0, cutoff: 20000)
    }
    private func compressorBinding(_ key: WritableKeyPath<CompressorSettings, Double>) -> Binding<Double> {
        Binding(get: { compressor[keyPath:key] }, set: { value in
            var next = rack, settings = compressor; settings[keyPath:key] = value
            if next.compressor == nil { next.compression = next.compression > 0 ? 1 : 0 }
            next.compressor = settings; setRack(next)
        })
    }
    private func crusherBinding(_ key: WritableKeyPath<CrusherSettings, Double>) -> Binding<Double> {
        Binding(get: { crusher[keyPath:key] }, set: { value in
            var next = rack, settings = crusher; settings[keyPath:key] = value
            if next.crusher == nil { next.crush = next.crush > 0 ? 1 : 0 }
            next.crusher = settings; setRack(next)
        })
    }
    private func roomBinding(_ key: WritableKeyPath<ReverbSettings, Double>) -> Binding<Double> {
        Binding(get: { (rack.room ?? ReverbSettings())[keyPath:key] }, set: { value in
            var next = rack, settings = next.room ?? ReverbSettings(); settings[keyPath:key] = value
            next.room = settings; setRack(next)
        })
    }
    private func mixBinding(_ effect: RackEffect) -> Binding<Double> {
        Binding(get: {
            if effect == .compression && rack.compressor == nil { return rack.compression > 0 ? 1 : 0 }
            if effect == .crush && rack.crusher == nil { return rack.crush > 0 ? 1 : 0 }
            return rack[keyPath:effect.key]
        }, set: { value in
            var next = rack
            if effect == .compression { next.compressor = compressor }
            if effect == .crush { next.crusher = crusher }
            if effect == .reverb { next.room = next.room ?? ReverbSettings() }
            next[keyPath:effect.key] = value; setRack(next)
        })
    }
    private func knob(_ title: String, _ binding: Binding<Double>, _ range: ClosedRange<Double>,
                      _ format: String, log: Bool = false) -> some View {
        ParameterKnob(label: title, readout: String(format: format, binding.wrappedValue),
                      value: binding, range: range, logarithmic: log)
    }
    private func timeKnob(_ title:String,_ binding:Binding<Double>,_ range:ClosedRange<Double>,
                          _ timing:FXTiming = .milliseconds,log:Bool=false)->some View {
        FXTimingKnob(label:title,value:binding,range:range,timing:timing,bpm:studio.session.tempo,
                     inBeats:timeInBeats,logarithmic:log)
    }
    private func satBinding(_ key:WritableKeyPath<SaturationSettings,Double>) -> Binding<Double> {
        Binding(get:{ (rack.saturation ?? SaturationSettings())[keyPath:key] },set:{ value in
            var next=rack, s=rack.saturation ?? SaturationSettings()
            s[keyPath:key]=value;next.saturation=s;setRack(next)
        })
    }
    private var satSettings:SaturationSettings {rack.saturation ?? SaturationSettings()}
    private func editSat(_ change:(inout SaturationSettings)->Void) {
        var next=rack,s=satSettings;change(&s);next.saturation=s;setRack(next)
    }
    private func bandBinding(_ key:WritableKeyPath<SatBandSettings,Double>)->Binding<Double> {
        Binding(get:{satSettings.bandSettings[satBand][keyPath:key]},set:{v in
            editSat {s in var b=s.bandSettings;b[satBand][keyPath:key]=v;s.bands=b}
        })
    }
    private func modulationBinding(_ effect:RackEffect,_ key:WritableKeyPath<ModulationSettings,Double>) -> Binding<Double> {
        let flange=effect == .flanger
        return Binding(get:{ (flange ? rack.flangerSettings ?? .flange : rack.chorusSettings ?? ModulationSettings())[keyPath:key] },set:{ value in
            var next=rack, s=flange ? rack.flangerSettings ?? .flange : rack.chorusSettings ?? ModulationSettings()
            s[keyPath:key]=value
            if flange {next.flangerSettings=s} else {next.chorusSettings=s}
            setRack(next)
        })
    }
    private func filterBinding(_ key:WritableKeyPath<DualFilterSettings,Double>)->Binding<Double>{
        Binding(get:{filterSettings[keyPath:key]},set:{v in var next=rack,s=filterSettings;s[keyPath:key]=v;next.dualFilter=s;setRack(next)})
    }
    private var filterSettings:DualFilterSettings {
        if let dual=rack.dualFilter{return dual}
        var s=DualFilterSettings()
        s.highOn=rack.filterHighPass==true;s.lowOn = !s.highOn
        if s.highOn{s.highHz=rack.cutoff;s.highRes=rack.resonance;s.highSlope=rack.filterSlope ?? 12}
        else{s.lowHz=rack.cutoff;s.lowRes=rack.resonance;s.lowSlope=rack.filterSlope ?? 12}
        return s
    }
    private func editFilter(_ change:(inout DualFilterSettings)->Void) {
        var next=rack,s=filterSettings;change(&s);next.dualFilter=s;setRack(next)
    }
    private func phaseBinding(_ key:WritableKeyPath<PhaserSettings,Double>)->Binding<Double>{
        Binding(get:{(rack.phaserSettings ?? PhaserSettings())[keyPath:key]},set:{v in
            var next=rack,s=rack.phaserSettings ?? PhaserSettings();s[keyPath:key]=v;next.phaserSettings=s;setRack(next)
        })
    }
    private func shapeBinding(_ key:WritableKeyPath<ShapeSettings,Double>)->Binding<Double>{
        Binding(get:{(rack.shapeSettings ?? ShapeSettings())[keyPath:key]},set:{v in
            var next=rack,s=rack.shapeSettings ?? ShapeSettings();s[keyPath:key]=v;next.shapeSettings=s;setRack(next)
        })
    }
    private var shapeEditor:some View {
        let settings=rack.shapeSettings ?? ShapeSettings()
        return VStack(alignment:.leading,spacing:3){
            ShapeCycleWaveform(studio:studio,target:scopeTarget,settings:settings,bpm:studio.session.tempo,
                              inBeats:timeInBeats){index,value in
                var next=rack,s=next.shapeSettings ?? ShapeSettings()
                s.curve[index]=value;next.shapeSettings=s;setRack(next)
            }
            HStack{
                Button("Pump"){var n=rack,s=n.shapeSettings ?? ShapeSettings();s.curve=ShapeSettings().curve;n.shapeSettings=s;setRack(n)}
                Button("Gate"){var n=rack,s=n.shapeSettings ?? ShapeSettings();s.curve=(0..<16).map{$0<8 ? 1:0};n.shapeSettings=s;setRack(n)}
                Button("Sine"){var n=rack,s=n.shapeSettings ?? ShapeSettings();s.curve=(0..<16).map{0.5-0.5*cos(Double($0)*Double.pi/8)};n.shapeSettings=s;setRack(n)}
            }.buttonStyle(FXButtonStyle())
        }.padding(4)
    }
    private var echo:DelaySettings {rack.echo ?? DelaySettings()}
    private func editEcho(_ change:(inout DelaySettings)->Void) {
        var next=rack,settings=echo;change(&settings);next.echo=settings;setRack(next)
    }
    private func echoBinding(_ key:WritableKeyPath<DelaySettings,Double>)->Binding<Double> {
        Binding(get:{echo[keyPath:key]},set:{v in editEcho{$0[keyPath:key]=v}})
    }
    @ViewBuilder private func controls(_ effect: RackEffect) -> some View {
        if effect == .graphic {
            eqInspector
        } else if effect == .compression {
            knob("Threshold", compressorBinding(\.threshold), -60...0, "%.1f dB")
            knob("Ratio", compressorBinding(\.ratio), 1...20, "%.1f:1", log: true)
            timeKnob("Attack",compressorBinding(\.attack),0.1...200,log:true)
            timeKnob("Release",compressorBinding(\.release),10...2000,log:true)
            knob("Knee", compressorBinding(\.knee), 0...24, "%.1f dB")
            knob("Makeup", compressorBinding(\.makeup), -12...24, "%+.1f dB")
            wetKnob(effect)
        } else if effect == .drive {
            Button(satSettings.multiband == true ? "3 bands ON" : "3 bands OFF") {
                editSat { $0.multiband = $0.multiband != true }
            }.buttonStyle(FXButtonStyle(active: satSettings.multiband == true))
            if satSettings.multiband == true {
                fxChoice("Band", selection: $satBand, values: [0,1,2]) { ["Low","Mid","High"][$0] }
                knob("Low split",Binding(get:{satSettings.low},set:{v in editSat{$0.lowCrossover=min(v,$0.high/2)}}),40...2000,"%.0f Hz",log:true)
                knob("High split",Binding(get:{satSettings.high},set:{v in editSat{$0.highCrossover=max(v,$0.low*2)}}),80...16000,"%.0f Hz",log:true)
                fxChoice("Character", selection: Binding(get:{satSettings.bandSettings[satBand].model},set:{v in editSat{s in var b=s.bandSettings;b[satBand].model=v;s.bands=b}}), values: Array(SaturationModel.allCases)) { $0.title }
                knob("Drive",bandBinding(\.driveDB),0...36,"%+.1f dB")
                knob("Tone",bandBinding(\.tone),-1...1,"%+.2f")
                knob("Level",bandBinding(\.outputDB),-24...12,"%+.1f dB")
                knob("Band mix",bandBinding(\.mix),0...1,"%.2f")
                wetKnob(effect)
            } else {
            FXMenu(title: "Saturation character", value: rack.saturation?.model.title ?? "Legacy",
                   options: SaturationModel.allCases.map { model in
                FXMenuOption(title: model.title, selected: rack.saturation?.model == model) {
                    var next=rack, s=rack.saturation ?? SaturationSettings();s.model=model;next.saturation=s;setRack(next)
                }
            } + [FXMenuOption(title: "Legacy drive", selected: rack.saturation == nil) {
                var next=rack;next.saturation=nil;setRack(next)
            }])
            knob("Drive",satBinding(\.driveDB),0...36,"%+.1f dB")
            knob("Tone",satBinding(\.tone),-1...1,"%+.2f")
            knob("Output",satBinding(\.outputDB),-24...12,"%+.1f dB")
            wetKnob(effect)
            }
        } else if effect == .chorus || effect == .flanger {
            let flange=effect == .flanger
            timeKnob("Rate",modulationBinding(effect,\.rate),0.01...10,.hertz,log:true)
            timeKnob("Depth",modulationBinding(effect,\.depth),0...(flange ? 8.0 : 10.0))
            timeKnob("Delay",modulationBinding(effect,\.delayMS),(flange ? 0.5 : 5.0)...(flange ? 8.0 : 30.0))
            knob("Feedback",modulationBinding(effect,\.feedback),-0.85...0.85,"%+.2f")
            knob("Spread",modulationBinding(effect,\.width),0...1,"%.2f")
            wetKnob(effect)
        } else if effect == .phaser {
            timeKnob("Rate",phaseBinding(\.rate),0.01...10,.hertz,log:true)
            knob("Depth",phaseBinding(\.depth),0...1,"%.2f")
            knob("Centre",phaseBinding(\.centre),80...6000,"%.0f Hz",log:true)
            knob("Feedback",phaseBinding(\.feedback),-0.8...0.8,"%+.2f")
            knob("Spread",phaseBinding(\.width),0...1,"%.2f")
            wetKnob(effect)
        } else if effect == .shape {
            timeKnob("Cycle",shapeBinding(\.beats),0.0625...16,.beats,log:true)
            fxChoice("Cycle preset",selection:shapeBinding(\.beats),values:[0.0625,0.125,0.25,0.5,1,2,3,4,5,6,8,12,16]){b in
                FXTiming.beats.text(b,bpm:studio.session.tempo,inBeats:timeInBeats)
            }
            knob("Phase",shapeBinding(\.phase),0...1,"%.2f")
            wetKnob(effect)
        } else if effect == .crush {
            knob("Bit depth", crusherBinding(\.bits), 2...24, "%.1f bit")
            knob("Sample rate", crusherBinding(\.rate), 200...44100, "%.0f Hz", log: true)
            knob("Drive", crusherBinding(\.drive), 0...24, "+%.1f dB")
            knob("Low-pass", crusherBinding(\.cutoff), 200...20000, "%.0f Hz", log: true)
            wetKnob(effect)
        } else if effect == .delay {
            Button(echo.sync ? "SYNC":"FREE"){
                let beatMS=FXTiming.beatMS(studio.session.tempo)
                let wasSynced=echo.sync
                editEcho{d in
                    if d.sync {d.time=min(12000,max(1,d.beats*beatMS))}
                    else{d.beats=min(8,max(0.125,d.time/beatMS))}
                    d.sync.toggle()
                }
                timeInBeats = !wasSynced
            }.buttonStyle(FXButtonStyle(active:echo.sync))
            if echo.sync {
                timeKnob("Time",echoBinding(\.beats),DelaySettings.beatRange,.beats,log:true)
                fxChoice("Beat preset",selection:echoBinding(\.beats),
                         values:[0.125,0.25,1.0/3,0.375,0.5,2.0/3,0.75,1,1.5,2,3,4,5,6,7,8],width:90){b in
                    FXTiming.beats.text(b,bpm:studio.session.tempo,inBeats:timeInBeats)
                }
            }else{timeKnob("Time",echoBinding(\.time),DelaySettings.timeRange,log:true)}
            Button(echo.pingPong ? "PING PONG":"STEREO"){editEcho{$0.pingPong.toggle()}}.buttonStyle(FXButtonStyle(active:echo.pingPong))
            knob("Feedback",echoBinding(\.feedback),0...0.95,"%.2f")
            knob("Low cut",echoBinding(\.lowCut),20...2000,"%.0f Hz",log:true)
            knob("High cut",echoBinding(\.highCut),200...20000,"%.0f Hz",log:true)
            if !echo.pingPong{timeKnob("Spread",echoBinding(\.spread),0...40)}
            knob("Colour",echoBinding(\.drive),0...1,"%.2f")
            wetKnob(effect)
        } else if effect == .reverb {
            timeKnob("Decay",roomBinding(\.decay),0.2...12,.seconds,log:true)
            timeKnob("Pre-delay",roomBinding(\.preDelay),0...200)
            knob("Size", roomBinding(\.size), 0.5...1.4, "%.2f×")
            knob("Damping", roomBinding(\.damping), 500...18000, "%.0f Hz", log: true)
            knob("Low-cut", roomBinding(\.lowCut), 20...1000, "%.0f Hz", log: true)
            knob("Width", roomBinding(\.width), 0...1, "%.2f")
            wetKnob(effect)
        } else if effect == .cutoff {
            fxChoice("Character", selection: Binding(get:{filterSettings.model},set:{v in editFilter{$0.model=v}}), values: Array(FilterCharacter.allCases)) { $0.title }
            knob("Drive",filterBinding(\.driveDB),0...18,"%.1f dB")
            Button(filterSettings.highOn ? "HP ON":"HP OFF"){editFilter{$0.highOn.toggle()}}
                .buttonStyle(FXButtonStyle(active: filterSettings.highOn))
                .accessibilityValue(filterSettings.highOn ? "On" : "Off")
            knob("HP cutoff",filterBinding(\.highHz),20...20000,"%.0f Hz",log:true)
            knob("HP res",filterBinding(\.highRes),0...1,"%.2f")
            if filterSettings.model == .digital {
                fxChoice("HP slope", selection: Binding(get:{filterSettings.highSlope},set:{v in editFilter{$0.highSlope=v}}), values: EQSettings.slopes) { "\($0) dB/oct" }
            }
            Button(filterSettings.lowOn ? "LP ON":"LP OFF"){editFilter{$0.lowOn.toggle()}}
                .buttonStyle(FXButtonStyle(active: filterSettings.lowOn))
                .accessibilityValue(filterSettings.lowOn ? "On" : "Off")
            knob("LP cutoff",filterBinding(\.lowHz),20...20000,"%.0f Hz",log:true)
            knob("LP res",filterBinding(\.lowRes),0...1,"%.2f")
            if filterSettings.model == .digital {
                fxChoice("LP slope", selection: Binding(get:{filterSettings.lowSlope},set:{v in editFilter{$0.lowSlope=v}}), values: EQSettings.slopes) { "\($0) dB/oct" }
            }
        } else {
            knob("Amount", Binding(get: { rack[keyPath:effect.key]*100 }, set: { change(effect.key, $0/100) }), 0...100, "%.0f%%")
        }
    }
    private func wetKnob(_ effect: RackEffect) -> some View {
        let mix = mixBinding(effect)
        return knob("Dry / wet", Binding(get: { mix.wrappedValue*100 }, set: { mix.wrappedValue = $0/100 }), 0...100, "%.0f%%")
    }
    private func moveEffect(_ effect: RackEffect, by offset: Int) {
        var effects = rack.activeEffects
        guard let i = effects.firstIndex(of: effect), effects.indices.contains(i + offset) else { return }
        effects.swapAt(i, i + offset)
        var next = rack; next.reorderActiveEffects(effects); setRack(next)
    }
    private var orderButton: some View {
        Button { editingOrder = true } label: {
            Image(systemName:"arrow.up.arrow.down").frame(minWidth:16)
        }.buttonStyle(FXButtonStyle())
            .disabled(rack.activeEffects.count < 2)
            .accessibilityLabel("Change effect order")
    }
    private var orderSheet: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(rack.activeEffects, id: \.self) { effect in
                        HStack {
                            Text(effect.title).font(.system(size:13,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                            Spacer()
                            if rack.isBypassed(effect.rawValue) {
                                Text("Bypassed").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }.onMove { source, destination in
                        var ordered = rack.activeEffects
                        ordered.move(fromOffsets: source, toOffset: destination)
                        var next = rack; next.reorderActiveEffects(ordered); setRack(next)
                    }
                } header: { Text("Drag to change signal flow · top to bottom") }
                if let insert {
                    Label(insert.name + " · AUv3 insert", systemImage: "lock").foregroundStyle(.secondary)
                }
                if pad == nil && busID == nil {
                    Label("Master output fader", systemImage: "lock").foregroundStyle(.secondary)
                    if studio.session.limiter != nil {
                        Label("Master limiter · final output", systemImage: "lock").foregroundStyle(.secondary)
                    }
                } else {
                    Label("Channel fader · post FX", systemImage: "lock").foregroundStyle(.secondary)
                }
            }.environment(\.editMode, .constant(.active))
                .navigationTitle(pad != nil ? "Track FX order" : (busID != nil ? "Bus FX order" : "Master FX order"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { editingOrder = false } } }
        }
    }
    private func effectOptions(_ effect: RackEffect) -> [FXMenuOption] {
        let effects = rack.activeEffects
        var options: [FXMenuOption] = []
        if let i = effects.firstIndex(of: effect) {
            if i > 0 { options.append(FXMenuOption(title: "Move earlier") { moveEffect(effect, by: -1) }) }
            if i + 1 < effects.count { options.append(FXMenuOption(title: "Move later") { moveEffect(effect, by: 1) }) }
        }
        options.append(FXMenuOption(title: "Remove "+effect.title, destructive: true) { removeEffect(effect) })
        return options
    }
    private func effectTitle(_ effect: RackEffect) -> some View {
        HStack {
            if let position = rack.activeEffects.firstIndex(of: effect) {
                Text(String(format: "%02d", position+1)).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
            }
            Text(effect.title).font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 4)
            if effect == .graphic {
                Button(rack.eqSlotB == true ? "B ⇄ A" : "A ⇄ B") { var next = rack; next.compareEQ(); setEQ(next) }
                    .buttonStyle(FXButtonStyle())
                    .accessibilityLabel("Compare EQ settings, slot " + (rack.eqSlotB == true ? "B" : "A"))
            } else if FXDisplayMode.choices(for:effect).count>1 {
                FXMenu(title:"Display",value:(effect == .shape ? shapeMode:displayMode).rawValue,width:75,showTitle:false,
                       options:FXDisplayMode.choices(for:effect).map{mode in
                           FXMenuOption(title:mode.rawValue,selected:(effect == .shape ? shapeMode:displayMode)==mode){if effect == .shape{shapeMode=mode}else{displayMode=mode}}
                       })
            }
            if effect.active(rack) {
                power(effect,compact:true)
                FXMenu(title: "Options for "+effect.title, value: "", width: 32, icon: "ellipsis", showTitle: false,
                       options: effectOptions(effect))
            } else {
                Button("Add") { enable(effect, true) }.buttonStyle(FXButtonStyle())
            }
        }
    }
    private func effectDisplay(_ effect:RackEffect,height:CGFloat)->some View {
        let mode=FXDisplayMode.choices(for:effect).contains(displayMode) ? displayMode:.spectrum
        return Group {
            if effect == .shape && shapeMode == .waveform {shapeEditor}
            else if mode == .waveform {
                EffectWaveforms(studio:studio,target:scopeTarget,stage:effect.scopeStage,height:height)
            }else if mode == .curve {
                response(effect,height:max(32,height-20))
            }else{
                TimelineView(.animation(minimumInterval:0.08,paused:!studio.playing || studio.session.automation?.isEmpty != false)){_ in
                    MasteringSpectrum(studio:studio,target:scopeTarget,stage:effect.scopeStage,
                        rack:busID != nil ? rack:studio.displayRack(rack,target:pad ?? 64),
                        node:$eqNode,move:moveEQ)
                }
            }
        }.frame(height:height)
    }
    private func parameterCount(_ effect:RackEffect)->Int {
        switch effect {
        case .graphic:return 7
        case .compression,.reverb:return 7
        case .drive:return satSettings.multiband == true ? 10:6
        case .chorus,.flanger,.phaser:return 6
        case .shape:return 4
        case .crush:return 5
        case .delay:return 10
        case .cutoff:return 10
        }
    }
    private func selectedEditor(height:CGFloat,width:CGFloat)->some View {
        VStack(alignment:.leading,spacing:4) {
            if isMaster && showLimiter {
                if let settings=studio.session.limiter {
                    LimiterPanel(studio:studio,settings:settings,compact:true,
                                 displayHeight:min(180,max(32,height-12-40-8-FXParameterGrid.height(width,14))),inBeats:timeInBeats)
                }else{
                    VStack(spacing:8){
                        Text("Master limiter").font(.headline)
                        Text("Final true-peak and loudness control").font(.caption).foregroundStyle(.secondary)
                        Button("Add master limiter",systemImage:"plus"){studio.setLimiter(MasterLimit())}
                            .buttonStyle(FXButtonStyle())
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            }else{
                effectTitle(selectedEffect)
                let controlHeight=FXParameterGrid.height(width,parameterCount(selectedEffect))
                effectDisplay(selectedEffect,height:min(290,max(36,height-12-32-8-controlHeight)))
                Group {
                    if selectedEffect == .graphic {eqInspector}
                    else {
                        FXParameterGrid {controls(selectedEffect)}
                            .disabled(!selectedEffect.active(rack))
                    }
                }.environment(\.compactFX,true)
                Spacer(minLength:0)
            }
        }.padding(6).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .background(Paint.panel)
    }
    private var rackWorkspace:some View {
        GeometryReader{geo in
            let chainWidth:CGFloat=geo.size.width<700 ? 104:geo.size.width<950 ? 120:144
            let meterWidth:CGFloat=isMaster ? (geo.size.width<700 ? 112:geo.size.width<1000 ? 140:205):0
            let editorWidth=max(1,geo.size.width-chainWidth-meterWidth-(isMaster ? 10:5)-12)
            HStack(alignment:.top,spacing:5){
                if isMaster && showAutoMaster {
                    AutoMasterDesk(studio:studio,close:{showAutoMaster=false})
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                }else{
                    chain.frame(width:chainWidth)
                    selectedEditor(height:geo.size.height,width:editorWidth)
                }
                if isMaster && (!showAutoMaster || geo.size.width>=700) {
                    // Preserve the larger mastering meters; channel faders
                    // remain on Mix, not duplicated inside the effect editor.
                    outputPanel.frame(width:meterWidth)
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        }
    }
    private var chain:some View {
        VStack(alignment:.leading,spacing:3){
            VStack(alignment:.leading,spacing:1){
                DeskCaption("FX CHAIN")
                Text(targetTitle).font(.system(size:12,weight:.semibold))
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            HStack(spacing:3){addMenu;orderButton}
            if isMaster {Button("Auto Master",systemImage:"sparkles"){showAutoMaster=true}.buttonStyle(FXButtonStyle())}
            Button(timeInBeats ? "Units: beats":"Units: time"){
                timeInBeats.toggle()
            }.buttonStyle(FXButtonStyle(active:timeInBeats))
                .accessibilityLabel("Effect time units").accessibilityValue(timeInBeats ? "Beats":"Milliseconds, seconds or hertz")
            ScrollView(.vertical){
                LazyVStack(alignment:.leading,spacing:3){
                    ForEach(chainEffects,id:\.self){effect in
                        let active=effect.active(rack)
                        HStack(spacing:2){
                            if active{power(effect,compact:true)}
                            Button{selectEffect(effect)}label:{
                                chainLabel(effect == .reverb ? "Reverb":effect.title,
                                           enabled:active && !rack.isBypassed(effect.rawValue),
                                           selected:!showLimiter && selectedEffect==effect)
                            }.buttonStyle(.plain)
                                .accessibilityLabel("Select "+effect.title)
                                .contextMenu{
                                    if active {
                                        Button(rack.isBypassed(effect.rawValue) ? "Enable":"Bypass",systemImage:"power"){toggleBypass(effect)}
                                        ForEach(effectOptions(effect).indices,id:\.self){i in
                                            let option=effectOptions(effect)[i]
                                            Button(role:option.destructive ? .destructive:nil,action:option.action){Text(option.title)}
                                        }
                                    }else{Button("Add "+effect.title){enable(effect,true);selectEffect(effect)}}
                                }
                        }
                    }
                    if let insert{
                        Button{plugins=true}label:{
                            chainLabel(insert.name,enabled:true,selected:false)
                        }.buttonStyle(.plain).accessibilityLabel("Open AUv3 effect "+insert.name)
                    }
                    if isMaster{
                        Button{showLimiter=true}label:{
                            chainLabel("Limiter · last",enabled:studio.session.limiter != nil && studio.session.limiter?.bypassed != true,selected:showLimiter)
                        }.buttonStyle(.plain).accessibilityLabel("Master limiter, fixed final position")
                    }
                }
            }.frame(maxHeight:.infinity)
            if busID==nil {
                HStack(spacing:3){
                    Button{studio.writeAutomation.toggle()}label:{
                        Text(studio.writeAutomation ? "AUTO ON":"AUTO OFF").frame(maxWidth:.infinity)
                    }.buttonStyle(FXButtonStyle(active:studio.writeAutomation))
                        .accessibilityLabel("Write automation").accessibilityValue(studio.writeAutomation ? "On":"Off")
                    if isMaster {
                        Button{Task{if studio.session.trackSong != nil{await studio.exportTrackSong()}else{await studio.bounce(resample:false)}}}label:{
                            Image(systemName:"square.and.arrow.up")
                        }.buttonStyle(FXButtonStyle()).accessibilityLabel("Bounce WAV")
                    }
                }
            }
        }.padding(4).frame(maxHeight:.infinity,alignment:.topLeading).background(Paint.panel)
    }
    private func chainLabel(_ title: String, enabled: Bool, selected: Bool) -> some View {
        HStack(spacing: 5) {
            Circle().fill(enabled ? Paint.mint : Color.secondary.opacity(0.4)).frame(width: 6, height: 6)
            Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.65)
            Spacer()
        }.padding(.horizontal,5).frame(minHeight:30).background(selected ? Paint.accent.opacity(0.12) : Paint.raised, in: RoundedRectangle(cornerRadius: 2))
            .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(selected ? Paint.accent : Paint.line) }
            .accessibilityValue(enabled ? "Processing" : "Inactive").accessibilityAddTraits(selected ? .isSelected : [])
    }
    private var outputPanel: some View {
        VStack(alignment:.leading,spacing:5) {
            HStack(spacing:4) {
                Text("MASTER OUT").font(.system(size:12,weight:.semibold)).lineLimit(1)
                Spacer(minLength:0)
                Text("STEREO").font(.system(size:8,weight:.medium)).foregroundStyle(.secondary)
            }
            HStack(alignment:.top,spacing:5) {
                MasterOutputMeter(studio:studio)
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
                VStack(spacing:2) {
                    Text("GAIN").font(.system(size:9,weight:.medium)).foregroundStyle(.secondary)
                    VerticalMixFader(value:Binding(get:{studio.session.outputLevel ?? 1},set:studio.setOutputLevel),
                                     color:Paint.accent,label:"Master output",largeCap:true)
                        .frame(minHeight:55,maxHeight:.infinity)
                    Text(gainReadout(studio.session.outputLevel ?? 1))
                        .font(.system(size:13,weight:.semibold,design:.monospaced)).lineLimit(1).minimumScaleFactor(0.7)
                }.frame(width:48)
            }.frame(maxHeight:.infinity).layoutPriority(1)
            if studio.session.limiter != nil {
                TimelineView(.periodic(from:.now,by:0.15)) { _ in
                    let levels=cr_levels(studio.sound.core)
                    VStack(spacing:3) {
                        meterValue("LUFS-I",levels.integrated,"")
                        meterValue("TRUE PEAK",levels.truePeak,"dBTP")
                        meterValue("GR",levels.reduction,"dB")
                    }
                }
                Button("Reset meters"){_ = cr_reset_meter(studio.sound.core)}
                    .font(.system(size:10,weight:.medium)).buttonStyle(.plain)
            }
        }.padding(7).frame(maxHeight:.infinity,alignment:.top)
            .background(Paint.panel).overlay{Rectangle().strokeBorder(Paint.line).allowsHitTesting(false)}
    }
    private func meterValue(_ title:String,_ reading:Float,_ unit:String)->some View {
        HStack(spacing:3) {
            Text(title).font(.system(size:9,weight:.medium)).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength:0)
            Text(reading <= -199 ? "—" : String(format:"%.1f",reading)+(unit.isEmpty ? "":" "+unit))
                .font(.system(size:12,weight:.semibold,design:.monospaced)).lineLimit(1).minimumScaleFactor(0.75)
        }
    }

}

struct CompressorCurve: View {
    let rack: Rack
    private var settings: CompressorSettings {
        rack.compressor ?? CompressorSettings(threshold: -6 - 24*rack.compression,
            ratio: 1 / (1 - 0.75*rack.compression), attack: 4.52, release: 64.8, knee: 0, makeup: 0)
    }
    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 3) {
                Text(String(format: "THR %.0f", settings.threshold))
                Spacer(minLength: 0)
                Text(String(format: "KNEE %.0f dB", settings.knee))
            }.font(.system(size: 8, weight: .medium)).foregroundStyle(Paint.gold).lineLimit(1)
            Canvas { ctx, size in
                let plot = CGRect(x: 19, y: 4, width: max(1, size.width - 23), height: max(1, size.height - 17))
                func x(_ db: Double) -> CGFloat { plot.minX + plot.width * (db + 60) / 84 }
                func y(_ db: Double) -> CGFloat { plot.maxY - plot.height * min(1, max(0, (db + 60) / 84)) }
                func output(_ db: Double) -> Double {
                    let sample = Float(pow(10, db / 20))
                    return 20 * log10(max(1e-10, Double(cr_transfer(rack.native, 0, sample))))
                }
                var grid = Path()
                for db in [-60.0, -36, -12, 12, 24] {
                    grid.move(to: CGPoint(x: x(db), y: plot.minY)); grid.addLine(to: CGPoint(x: x(db), y: plot.maxY))
                    grid.move(to: CGPoint(x: plot.minX, y: y(db))); grid.addLine(to: CGPoint(x: plot.maxX, y: y(db)))
                }
                ctx.stroke(grid, with: .color(.white.opacity(0.1)), lineWidth: 0.5)
                let low = max(-60, settings.threshold - settings.knee/2)
                let high = min(24, settings.threshold + settings.knee/2)
                ctx.fill(Path(CGRect(x: x(low), y: plot.minY, width: x(high)-x(low), height: plot.height)), with: .color(Paint.gold.opacity(0.13)))
                var unity = Path()
                unity.move(to: CGPoint(x: plot.minX, y: plot.maxY)); unity.addLine(to: CGPoint(x: plot.maxX, y: plot.minY))
                ctx.stroke(unity, with: .color(.white.opacity(0.3)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                var threshold = Path()
                threshold.move(to: CGPoint(x: x(settings.threshold), y: plot.minY))
                threshold.addLine(to: CGPoint(x: x(settings.threshold), y: plot.maxY))
                threshold.move(to: CGPoint(x: plot.minX, y: y(settings.threshold)))
                threshold.addLine(to: CGPoint(x: plot.maxX, y: y(settings.threshold)))
                ctx.stroke(threshold, with: .color(Paint.gold.opacity(0.65)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                var curve = Path()
                for i in 0...180 {
                    let db = -60 + 84 * Double(i)/180
                    let point = CGPoint(x: x(db), y: y(output(db)))
                    if i == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
                }
                ctx.stroke(curve, with: .color(Paint.accent), lineWidth: 2)
                let point = CGPoint(x: x(settings.threshold), y: y(output(settings.threshold)))
                ctx.fill(Path(ellipseIn: CGRect(x: point.x-2.5, y: point.y-2.5, width: 5, height: 5)), with: .color(Paint.gold))
                for db in [-60.0, 0, 24] {
                    let label = Text(String(format: "%.0f", db)).font(.system(size: 7)).foregroundColor(.secondary)
                    ctx.draw(label, at: CGPoint(x: plot.minX-3, y: y(db)), anchor: .trailing)
                    ctx.draw(label, at: CGPoint(x: x(db), y: plot.maxY+3), anchor: .top)
                }
            }
            Text(String(format: "IN →  OUT ↑ · %.1f:1", settings.ratio))
                .font(.system(size: 8, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
        }.padding(6).frame(maxWidth: .infinity, maxHeight: .infinity).background(Paint.ground)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Compressor input/output curve with threshold and shaded knee")
            .accessibilityValue(String(format: "Threshold %.1f decibels, knee %.1f decibels, ratio %.1f to one, makeup %.1f decibels", settings.threshold, settings.knee, settings.ratio, settings.makeup))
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
                            let extent=effect == .crush ? 8/pow(2,(rack.crusher?.bits ?? (16-11*rack.crush))-1) : 1
                            v=(Double(cr_transfer(m,effect == .drive ? 1 : 2,Float((t*2-1)*extent)))/extent+1)/2
                        case .reverb:
                            let peak=Double(Self.room[min(159,Int(t*160))])*rack.reverb
                            v=(20*log10(max(0.0001,peak))+80)/80
                        case .delay,.chorus,.flanger,.phaser,.shape: v=0
                        }
                        let point=CGPoint(x:w*t,y:h*(1-min(1,max(0,v))))
                        if i==0 { line.move(to:point) } else { line.addLine(to:point) }
                    }
                }
                ctx.stroke(line,with:.color(Paint.accent),lineWidth:2)
                if effect == .graphic {
                    let frequencies=[100.0,400,1600,6400]
                    for (i,hz) in frequencies.enumerated() {
                        let x=w*log10(hz/20)/3, y=h*(0.5-cr_response(m,true,hz)/48)
                        ctx.fill(Path(ellipseIn:CGRect(x:x-3.5,y:y-3.5,width:7,height:7)),with:.color(Paint.banks[i]))
                    }
                }
            }.frame(height:height).padding(4).background(Paint.ground,in:RoundedRectangle(cornerRadius:2))
            Text(scale).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        }.accessibilityElement(children:.ignore).accessibilityLabel(effect.rawValue+" response. "+scale)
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
                EffectsView(studio:studio,busID:g.id).padding(5)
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
                                        .frame(maxWidth:.infinity,minHeight:100).background(Paint.panel,in:RoundedRectangle(cornerRadius:2))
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
                KnobExactReadout(label:c.name,readout:c.parameter.display(value),
                    scale:.automatic(c.parameter,limits:c.limits),fraction:t,
                    apply:{studio.turn(c,c.mapped($0))},font:.caption.monospacedDigit())
            } else {
                Image(systemName:active ? "button.horizontal.fill":"button.horizontal").font(.title2)
                Text(active ? "Held" : "Hold").font(.caption)
            }
            Text(c.name).font(.headline).lineLimit(1)
            Text((c.target==64 ? "Master" : padName(c.target))+" · "+c.parameter.title).font(.caption2)
        }.frame(maxWidth:.infinity,minHeight:115)
        .background(active ? Paint.coral : Paint.panel,in:RoundedRectangle(cornerRadius:2))
        .overlay {
            if c.hold != nil {
                PadTouch(label:c.name+", hold switch",press:{studio.hold(c)},release:{studio.lift(c)})
            }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance:5).onChanged{g in
            if start==nil{start=t}
            studio.turn(c,c.mapped((start ?? t)-g.translation.height/140))
        }.onEnded{_ in start=nil},including:c.hold==nil && c.fader != true ? .all:.none)
        .accessibilityElement(children:.contain).accessibilityLabel(c.name).accessibilityValue(c.parameter.display(value))
        .accessibilityAdjustableAction{direction in
            if c.hold==nil {studio.turn(c,c.mapped(t+(direction == .increment ? 0.025 : -0.025)))}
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
                .background(on ? color : Paint.raised,in:RoundedRectangle(cornerRadius:2))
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
                Group {
                    switch strip {
                    case .pad(let n):EffectsView(studio:studio,pad:n)
                    case .bus(let id):EffectsView(studio:studio,busID:id)
                    case .master:EffectsView(studio:studio)
                    }
                }.padding(5).navigationTitle("Effects").navigationBarTitleDisplayMode(.inline)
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

// Dedicated full-height, calibrated-in-dBFS sample peak display for Master.
struct MasterOutputMeter:View {
    let studio:Studio
    var body:some View {
        TimelineView(.periodic(from:.now,by:0.08)) { _ in
            let peak=cr_channel_peak(studio.sound.core,64)
            VStack(spacing:2) {
                HStack {
                    Text("L");Spacer(minLength:4);Text("R")
                }.font(.system(size:9,weight:.semibold,design:.monospaced))
                    .foregroundStyle(.secondary).padding(.leading,21).padding(.horizontal,2)
                Canvas{ctx,size in
                    let labelWidth:CGFloat=21
                    let gap:CGFloat=3
                    let width=max(1,(size.width-labelWidth-gap)/2)
                    let height=max(1,size.height-4)
                    func y(_ db:Double)->CGFloat {
                        2+height*CGFloat(1-min(1,max(0,(db+60)/60)))
                    }
                    let font=Font.system(size:8,design:.monospaced)
                    for db in [0,-6,-12,-24,-36,-48,-60] {
                        let yy=y(Double(db))
                        ctx.draw(Text(String(db)).font(font).foregroundStyle(.secondary),at:CGPoint(x:0,y:yy),anchor:.leading)
                        var tick=Path();tick.move(to:CGPoint(x:labelWidth-4,y:yy));tick.addLine(to:CGPoint(x:size.width,y:yy))
                        ctx.stroke(tick,with:.color(Paint.line),lineWidth:0.5)
                    }
                    for (i,raw) in [peak.left,peak.right].enumerated() {
                        let x=labelWidth+CGFloat(i)*(width+gap)
                        let db=20*log10(max(0.000001,Double(raw)))
                        let top=y(db)
                        let bottom=y(-60)
                        ctx.fill(Path(CGRect(x:x,y:2,width:width,height:height)),with:.color(Paint.ground))
                        if db > -60 {
                            let greenTop=max(top,y(-12))
                            ctx.fill(Path(CGRect(x:x,y:greenTop,width:width,height:max(0,bottom-greenTop))),with:.color(Paint.wave))
                            if db > -12 {
                                let amberTop=max(top,y(-1))
                                ctx.fill(Path(CGRect(x:x,y:amberTop,width:width,height:max(0,y(-12)-amberTop))),with:.color(.yellow.opacity(0.9)))
                            }
                            if db >= -1 {
                                ctx.fill(Path(CGRect(x:x,y:top,width:width,height:max(1,y(-1)-top))),with:.color(.red))
                            }
                        }
                    }
                }.frame(minHeight:55,maxHeight:.infinity)
                Text(peakText(max(peak.left,peak.right)))
                    .font(.system(size:10,weight:.medium,design:.monospaced)).lineLimit(1).minimumScaleFactor(0.75)
                    .foregroundStyle(max(peak.left,peak.right)>=1 ? Color.red:Color.secondary)
            }.accessibilityElement(children:.ignore)
                .accessibilityLabel("Master stereo sample peak")
                .accessibilityValue(peakText(max(peak.left,peak.right)))
        }
    }
    private func peakText(_ value:Float)->String {
        value>0 ? String(format:"%.1f dBFS",20*log10(Double(value))) : "−∞ dBFS"
    }
}

struct StereoPeakMeter: View {
    let studio: Studio
    let target: Int
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.08)) { _ in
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

struct VerticalMixFader:View {
    @Binding var value:Double
    let color:Color,label:String
    var largeCap = false
    var body:some View {
        GeometryReader {geo in
            let w=geo.size.width,h=geo.size.height
            let inset: CGFloat = largeCap ? 12 : 8
            let travel=max(1,h-2*inset)
            let y=inset+(1-min(1,max(0,value)))*travel
            ZStack {
                Canvas {ctx,size in
                    var ticks=Path()
                    for i in 0...10 {
                        let dy=inset+CGFloat(i)*travel/10
                        let length=w*(i%5==0 ? 0.64 : 0.4)
                        ticks.move(to:.init(x:(w-length)/2,y:dy));ticks.addLine(to:.init(x:(w+length)/2,y:dy))
                    }
                    ctx.stroke(ticks,with:.color(.white.opacity(0.22)),lineWidth:1)
                    ctx.fill(Path(roundedRect:CGRect(x:w/2-2,y:inset,width:4,height:travel),cornerRadius:2),with:.color(.black))
                }
                RoundedRectangle(cornerRadius:3).fill(Color(white:0.83)).overlay(Capsule().fill(Paint.ground).frame(width:min(19,w*0.5),height:2))
                    .frame(width:min(largeCap ? 44 : 30,w*0.8),height:largeCap ? 22 : 15).position(x:w/2,y:y)
            }.contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged {g in value=min(1,max(0,1-(g.location.y-inset)/travel))})
        }.accessibilityElement().accessibilityLabel(label+" volume").accessibilityValue(gainReadout(value))
        .accessibilityAdjustableAction {d in value=min(1,max(0,value+(d == .increment ? 0.025 : -0.025)))}
    }
}

private struct LimiterPanel: View {
    @ObservedObject var studio: Studio
    let settings: MasterLimit
    var compact = false
    var displayHeight: CGFloat = 130
    var inBeats=false
    @State private var monitor=0
    @State private var advanced=true
    @State private var loudnessMode=2
    private func bind(_ key: WritableKeyPath<MasterLimit, Double>) -> Binding<Double> {
        Binding(get: { settings[keyPath:key] }, set: { value in
            var next = settings; next[keyPath:key] = value; studio.setLimiter(next)
        })
    }
    private func reading(_ x: Float, _ unit: String) -> String {
        x <= -199 ? "—" : String(format: "%.1f %@", x, unit)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Master limiter").font(.system(size: 13, weight: .semibold))
                fxChoice("Style",selection:Binding(get:{settings.character},set:{v in var n=settings;n.character=v;studio.setLimiter(n)}),values:Array(LimiterStyle.allCases),width:86){$0.title}
                Spacer(minLength:0)
                Button {
                    var next=settings;next.bypassed=settings.bypassed != true;studio.setLimiter(next)
                } label: {
                    Label(settings.bypassed == true ? "BYPASSED" : "ON",systemImage:"power")
                        .font(.caption2.bold()).padding(6).background(Paint.raised)
                }.buttonStyle(.plain).accessibilityLabel(settings.bypassed == true ? "Enable master limiter" : "Bypass master limiter")
                FXMenu(title: "Master limiter options", value: "", width: 32, icon: "ellipsis", showTitle: false,
                       options: [FXMenuOption(title: "Remove master limiter", destructive: true) {studio.setLimiter(nil)}])
            }
            EffectWaveforms(studio:studio,target:64,stage:7,height:displayHeight,compact:true)
                .overlay(alignment:.topTrailing) {
                    TimelineView(.periodic(from:.now,by:0.15)){_ in
                        let m=cr_levels(studio.sound.core)
                        let value=loudnessMode==0 ? m.momentary:loudnessMode==1 ? m.shortTerm:m.integrated
                        Text(reading(value,"LUFS")+" / "+String(Int(settings.targetLoudness))+" · "+FXTiming.milliseconds.text(Double(settings.latencyFrames)*1000/44100,bpm:studio.session.tempo,inBeats:inBeats))
                            .font(.system(size:9,design:.monospaced)).lineLimit(1).minimumScaleFactor(0.65)
                            .padding(2).background(Paint.ground.opacity(0.9))
                    }.allowsHitTesting(false)
                }
                .overlay(alignment:.bottom){
                    TimelineView(.animation(minimumInterval:1.0/20)){_ in
                        Canvas {ctx,size in
                            var data=Array(repeating:Float(0),count:240)
                            let n=Int(cr_gr_read(studio.sound.core,&data,240))
                            guard n>1 else{return}
                            var p=Path()
                            for i in 0..<n {
                                let point=CGPoint(x:size.width*CGFloat(240-n+i)/239,
                                                  y:size.height*CGFloat(min(24,max(0,data[i])))/24)
                                if i==0{p.move(to:point)}else{p.addLine(to:point)}
                            }
                            ctx.stroke(p,with:.color(Color.white.opacity(0.9)),lineWidth:1.2)
                        }
                    }.frame(height:min(displayHeight*0.40,35)).background(Paint.ground.opacity(0.8))
                        .accessibilityLabel("Gain reduction history").allowsHitTesting(false)
                }
            FXParameterGrid {
                        ParameterKnob(label: "Input", readout: String(format: "%+.1f dB", settings.drive), value: bind(\.drive), range: -12...24)
                        ParameterKnob(label: "Ceiling", readout: String(format:settings.truePeak == true ? "%.1f dBTP":"%.1f dBFS",settings.ceiling), value: bind(\.ceiling), range: -12...0)
                        FXTimingKnob(label:"Release",value:bind(\.release),range:10...2000,timing:.milliseconds,bpm:studio.session.tempo,inBeats:inBeats,logarithmic:true)
                        Button("Advanced"){advanced.toggle()}.buttonStyle(FXButtonStyle(active:advanced))
                        fxChoice("Monitor",selection:Binding(get:{monitor},set:{v in monitor=v;_ = cr_limiter_monitor(studio.sound.core,Int32(v))}),values:[0,1,2],width:96){["Normal","Gain match","Delta"][min(2,max(0,$0))]}
                        fxChoice("Meter",selection:$loudnessMode,values:[0,1,2],width:86){["Momentary","Short term","Integrated"][$0]}
                    if advanced {
                            FXTimingKnob(label:"Hold",value:bind(\.hold),range:0...200,timing:.milliseconds,bpm:studio.session.tempo,inBeats:inBeats)
                            ParameterKnob(label:"Stereo link",readout:settings.truePeak == true ? "100% TP":String(format:"%.0f%%",settings.link*100),value:bind(\.link),range:0...1,entryScale:.linear(0...100,unit:"%"))
                                .disabled(settings.truePeak == true)
                            Button(settings.dcFilter == true ? "DC ON":"DC OFF"){var n=settings;n.dcFilter=settings.dcFilter != true;studio.setLimiter(n)}
                                .buttonStyle(FXButtonStyle(active:settings.dcFilter == true))
                    }
                        Button(settings.truePeak == true ? "TRUE PEAK ON" : "TRUE PEAK OFF") {
                            var n=settings;n.truePeak=settings.truePeak != true;studio.setLimiter(n)
                        }.buttonStyle(FXButtonStyle(active: settings.truePeak == true)).disabled(studio.playing)
                        if settings.truePeak == true {
                            fxChoice("Oversampling", selection: Binding(get:{settings.oversampling},set:{v in var n=settings;n.factor=v;studio.setLimiter(n)}), values: [4,8,16], width: 76) { "\($0)×" }
                                .disabled(studio.playing)
                            fxChoice("Lookahead", selection: Binding(get:{settings.lookaheadHop},set:{v in var n=settings;n.guardHop=v;studio.setLimiter(n)}), values: [128,192,256], width: 76) { FXTiming.milliseconds.text(Double($0)*1000/44100,bpm:studio.session.tempo,inBeats:inBeats) }
                                .disabled(studio.playing)
                        }
                        fxChoice("Reference", selection: Binding(get: { settings.reference }, set: { ref in
                            var next = settings; next.reference = ref; next.targetOverride=nil; next.ceiling = ref.ceiling; studio.setLimiter(next)
                        }), values: Array(DeliveryReference.allCases), width: 126) { $0.rawValue }
                    Button("Reset meters") { _ = cr_reset_meter(studio.sound.core) }.buttonStyle(FXButtonStyle())
            }.environment(\.compactFX,true)
        }.frame(maxWidth: .infinity, alignment: .topLeading)
            .onDisappear{_ = cr_limiter_monitor(studio.sound.core,0)}
    }
}

private struct EffectWaveforms: View {
    let studio: Studio, target: Int, stage: Int
    var height: CGFloat = 130
    var compact = false
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0/20)) { _ in
            var bins = Array(repeating: CRWaveBin(), count: 384)
            let count = Int(cr_scope_read(studio.sound.core, Int32(target), Int32(stage), &bins, 384))
            let scale = (0..<count).reduce(Float(1)) { m, i in
                let b = bins[i]
                return max(m, max(-b.inLow, b.inHigh), max(-b.outLow, b.outHigh))
            }
            VStack(spacing: 2) {
                HStack(spacing: 8) {
                    Text("BEFORE").foregroundStyle(Color(white: 0.65))
                    Text("AFTER").foregroundStyle(Paint.wave)
                    Spacer()
                    if !compact { Text("418 ms · same scale").foregroundStyle(.secondary) }
                }.font(.system(size: 9, weight: .medium))
                Canvas { ctx, size in
                    var grid = Path()
                    for i in 0...4 {
                        let y = size.height*CGFloat(i)/4
                        grid.move(to: .init(x: 0, y: y)); grid.addLine(to: .init(x: size.width, y: y))
                    }
                    for i in 0...8 {
                        let x = size.width*CGFloat(i)/8
                        grid.move(to: .init(x: x, y: 0)); grid.addLine(to: .init(x: x, y: size.height))
                    }
                    ctx.stroke(grid, with: .color(.white.opacity(0.08)), lineWidth: 0.5)
                    for row in 0..<2 {
                        guard count > 0 else { continue }
                        var wave = Path()
                        for i in 0..<count {
                            let b=bins[i], hi=row==0 ? b.inHigh:b.outHigh
                            let p=CGPoint(x:size.width*(CGFloat(384-count+i)+0.5)/384,y:size.height*(0.5-0.46*CGFloat(hi/scale)))
                            if i==0 {wave.move(to:p)} else {wave.addLine(to:p)}
                        }
                        for i in (0..<count).reversed() {
                            let b=bins[i], lo=row==0 ? b.inLow:b.outLow
                            wave.addLine(to:CGPoint(x:size.width*(CGFloat(384-count+i)+0.5)/384,y:size.height*(0.5-0.46*CGFloat(lo/scale))+0.5))
                        }
                        wave.closeSubpath()
                        let color=row==0 ? Color(white:0.65):Color(red:0.27,green:0.81,blue:0.89)
                        ctx.fill(wave,with:.color(color.opacity(row==0 ? 0.25:0.45)))
                        ctx.stroke(wave,with:.color(color.opacity(0.8)),lineWidth:0.7)
                    }
                }.overlay {
                    if count == 0 { Text("Play or preview a sound").font(.caption).foregroundStyle(.secondary) }
                }
            }.padding(6).frame(height: height).background(Paint.ground)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Live before and after waveforms overlaid on the same scale")
        }
    }
}


// Input and output share the shape processor's phase and one amplitude scale.
private struct ShapeCycleWaveform:View {
    let studio:Studio,target:Int,settings:ShapeSettings,bpm:Double,inBeats:Bool
    let edit:(Int,Double)->Void
    @State private var bins:[CRWaveBin]=[]
    @State private var displayPeak:Float=0.0001
    @State private var pre=true
    @State private var post=true
    @State private var frozen=false
    private let columns=256
    private let dry=Color(white:0.75)
    private let wet=Color(red:0.27,green:0.81,blue:0.89)
    private var frames:Double {Double(sampleRate)*60/min(240,max(40,bpm))*max(0.0625,settings.beats)}
    private var captureID:String {"\(target)-\(frames)-\(settings.phase)"}
    private func toggle(_ title:String,_ state:Binding<Bool>,_ color:Color)->some View {
        Button {state.wrappedValue.toggle()} label:{
            HStack(spacing:3){
                Circle().fill(state.wrappedValue ? color:.clear)
                    .overlay(Circle().strokeBorder(color)).frame(width:6,height:6)
                Text(title).foregroundStyle(state.wrappedValue ? Color.white:Color.gray)
            }
        }.accessibilityValue(state.wrappedValue ? "Visible":"Hidden")
    }
    var body:some View {
        VStack(spacing:0){
            HStack(spacing:9){
                toggle("Before",$pre,dry)
                toggle("After",$post,wet)
                Text("━ Curve").foregroundStyle(Paint.gold)
                Spacer(minLength:2)
                Text(FXTiming.beats.text(settings.beats,bpm:bpm,inBeats:inBeats)).monospacedDigit().foregroundStyle(.secondary)
                Button{frozen.toggle()}label:{Image(systemName:frozen ? "play.fill":"pause.fill").frame(width:24,height:20)}
                    .accessibilityLabel(frozen ? "Resume waveform":"Freeze waveform")
            }.font(.system(size:10,weight:.semibold)).buttonStyle(.plain).lineLimit(1).minimumScaleFactor(0.7)
            GeometryReader{geo in
                let p=CGRect(x:5,y:5,width:max(1,geo.size.width-10),height:max(1,geo.size.height-10))
                Canvas{ctx,_ in draw(ctx,p)}
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance:0).onChanged{g in
                        let x=max(0,min(1,(g.location.x-p.minX)/p.width))
                        let y=max(0,min(1,(p.maxY-g.location.y)/p.height))
                        edit(Int((x*16).rounded())%16,Double(y))
                    })
                    .accessibilityLabel("Light Shape, combined stereo before and after over one editable cycle")
            }
        }.padding(.horizontal,4).background(Paint.ground)
            .task(id:captureID){
                bins=[];frozen=false;displayPeak=0.0001
                var serial:UInt64=0
                var column:Int32 = -1
                var next=Array(repeating:CRWaveBin(),count:columns)
                while !Task.isCancelled {
                    if !frozen,cr_shape_wave_read(studio.sound.core,Int32(target),frames,&serial,&column,&next,Int32(columns)){
                        // A shared visual gain keeps attenuation honest. Rise immediately,
                        // relax over several frames and avoid magnifying near-silence.
                        var peak:Float=0.0001
                        for b in next {
                            peak=max(peak,max(abs(b.inLow),abs(b.inHigh)))
                            peak=max(peak,max(abs(b.outLow),abs(b.outHigh)))
                        }
                        displayPeak=max(peak,displayPeak*0.88)
                        bins=next
                    }
                    do{try await Task.sleep(for:.milliseconds(40))}catch{return}
                }
            }
    }
    private func draw(_ ctx:GraphicsContext,_ p:CGRect){
        var grid=Path()
        for i in 0...16{
            let x=p.minX+p.width*CGFloat(i)/16
            grid.move(to:CGPoint(x:x,y:p.minY));grid.addLine(to:CGPoint(x:x,y:p.maxY))
        }
        for i in 0...4{
            let y=p.minY+p.height*CGFloat(i)/4
            grid.move(to:CGPoint(x:p.minX,y:y));grid.addLine(to:CGPoint(x:p.maxX,y:y))
        }
        ctx.stroke(grid,with:.color(.white.opacity(0.13)),lineWidth:0.6)
        let scale=p.height*0.48/CGFloat(displayPeak)
        func trace(_ before:Bool,_ color:Color){
            guard bins.count>1 else{return}
            var path=Path()
            for (i,b) in bins.enumerated(){
                let x=p.minX+p.width*CGFloat(i)/CGFloat(bins.count-1)
                let y=p.midY-CGFloat(before ? b.inHigh:b.outHigh)*scale
                let point=CGPoint(x:x,y:y)
                if i==0{path.move(to:point)}else{path.addLine(to:point)}
            }
            for i in bins.indices.reversed(){
                let b=bins[i]
                let x=p.minX+p.width*CGFloat(i)/CGFloat(bins.count-1)
                let y=p.midY-CGFloat(before ? b.inLow:b.outLow)*scale
                path.addLine(to:CGPoint(x:x,y:y))
            }
            path.closeSubpath()
            ctx.fill(path,with:.color(color.opacity(0.15)))
            ctx.stroke(path,with:.color(color),style:StrokeStyle(lineWidth:1.2,lineJoin:.round,dash:before ? [3,2]:[]))
        }
        if pre{trace(true,dry)}
        if post{trace(false,wet)}
        func node(_ i:Int)->CGPoint{
            CGPoint(x:p.minX+p.width*CGFloat(i)/16,y:p.maxY-p.height*CGFloat(settings.curve[i%16]))
        }
        var curve=Path();curve.move(to:node(0))
        for i in 1...16{curve.addLine(to:node(i))}
        ctx.stroke(curve,with:.color(.black.opacity(0.75)),lineWidth:4)
        ctx.stroke(curve,with:.color(Paint.gold),lineWidth:2)
        for i in 0...16{
            let v=node(i)
            let dot=Path(ellipseIn:CGRect(x:v.x-3,y:v.y-3,width:6,height:6))
            ctx.fill(dot,with:.color(Paint.gold))
            ctx.stroke(dot,with:.color(.black.opacity(0.8)),lineWidth:1)
        }
        if bins.isEmpty{
            ctx.draw(Text("Play or preview audio").font(.caption2).foregroundColor(.gray),at:CGPoint(x:p.midX,y:p.midY))
        }
    }
}
