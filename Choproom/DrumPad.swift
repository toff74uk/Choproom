import SwiftUI
import UIKit

struct DrumPad: View {
    var rowHeight: CGFloat? = nil
    let number: Int, title: String
    let filled: Bool, muted: Bool, selected: Bool
    let down: () -> Void, up: () -> Void
    @State private var held = false
    var body: some View {
        if let rowHeight {
            surface.frame(maxWidth:.infinity).frame(height:rowHeight).clipped()
        } else {
            surface.aspectRatio(1.15,contentMode:.fit)
        }
    }
    private var surface: some View {
        let compact = (rowHeight ?? 100) < 65
        let tint = Paint.pad(number)
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 2)
                .fill(held ? tint : filled ? Paint.raised : Paint.panel)
                .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(selected || held ? tint : Paint.line, lineWidth: selected ? 2 : 1) }
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(padName(number)).font(.system(.caption2, design: .monospaced))
                    Spacer()
                    Rectangle().fill(filled ? Color(white: 0.55) : Paint.line).frame(width: 5, height: 5)
                }.foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(title).font(.system(.caption, design: .default, weight: .semibold))
                    .lineLimit(compact ? 1 : 2).minimumScaleFactor(0.78)
                Rectangle().fill(selected || held ? tint : Paint.line).frame(height: 2)
            }.padding(compact ? 5 : 9).opacity(muted ? 0.5 : 1)
            PadTouch(label: padName(number) + ", " + title + (muted ? ", muted" : ""), press: { held = true; down() }, release: { held = false; up() })
        }
    }
}

final class TriggerControl: UIControl {
    var press: () -> Void = {}, lift: () -> Void = {}
    private var engaged = false
    override func didMoveToWindow() {
        super.didMoveToWindow()
        var ancestor = superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView { scroll.delaysContentTouches = false; break }
            ancestor = view.superview
        }
    }
    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        engaged = true; press(); return true
    }
    override func endTracking(_ touch: UITouch?, with event: UIEvent?) { finish() }
    override func cancelTracking(with event: UIEvent?) { finish() }
    private func finish() { if engaged { engaged = false; lift() } }
    override func accessibilityActivate() -> Bool {
        press()
        DispatchQueue.main.asyncAfter(deadline: .now()+0.15) { [weak self] in self?.lift() }
        return true
    }
}
struct PadTouch: UIViewRepresentable {
    let label: String, press: () -> Void, release: () -> Void
    func makeUIView(context: Context) -> TriggerControl {
        let view = TriggerControl(); view.isAccessibilityElement = true; view.accessibilityTraits = .button; view.isExclusiveTouch = false
        return view
    }
    func updateUIView(_ view: TriggerControl, context: Context) {
        view.accessibilityLabel = label; view.press = press; view.lift = release
    }
}

struct PadInspector: View {
    @ObservedObject var studio: Studio
    let edit: () -> Void, perform: () -> Void, steps: () -> Void
    @State private var expandXY = false

    private var pad: Pad { studio.session.pads[studio.pad] }
    private var hasStrip: Bool { pad.instrumentNote == nil || pad.hasInstrumentStrip }

    var body: some View {
        GeometryReader { size in
            ScrollView {
                VStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(padName(studio.pad)).foregroundStyle(Paint.pad(studio.pad)).monospaced()
                            Text(studio.padTitle(studio.pad)).bold().lineLimit(1)
                            Spacer()
                            Button(action: edit) { Image(systemName: "slider.horizontal.3") }.accessibilityLabel("Edit selected pad")
                        }.font(.subheadline)
                        if let sample = studio.session.samples.first(where: { $0.id == pad.sample }) {
                            TrackWave(studio: studio, s: sample, slice: pad.slice, region: pad.chopRegion, tint: Paint.wave)
                                .frame(height: size.size.height < 350 ? 22 : 38)
                        } else {
                            DeskCaption(pad.synth != nil ? "Light Synth":pad.instrumentNote == nil ? "Empty pad" : "AUv3 instrument")
                        }
                    }.deskPanel()
                    if hasStrip {
                        VStack(alignment: .leading, spacing: 4) {
                            DeskCaption("Pad parameters")
                            HStack(spacing: 4) {
                                DeskDial(label: "Tune", valueText: "\(pad.semitones) st",
                                         value: Binding(get: { Double(pad.semitones + 24) / 48 }, set: { value in
                                    if pad.sampleMode == nil { studio.editPad(\.sampleMode, pad.playbackMode) }
                                    studio.editPad(\.semitones, Int((value * 48).rounded()) - 24)
                                }),entryScale:.linear(-24...24,unit:"st")).disabled(pad.instrumentNote != nil)
                                dial(.pan)
                                dial(.cutoff)
                                dial(.volume)
                            }
                        }.deskPanel()
                    } else {
                        Button("Enable instrument strip") { Task { await studio.prepareInstrumentStrip(studio.pad) } }
                    }
                    if size.size.height >= 350 && hasStrip { xyPanel }
                    quickSteps
                    HStack {
                        Button("Perform", systemImage: "dial.medium", action: perform)
                        Spacer()
                        if size.size.height < 350 && hasStrip {
                            Button("Pad XY", systemImage: "move.3d") { expandXY.toggle() }
                                .accessibilityValue(expandXY ? "Expanded" : "Collapsed")
                        }
                    }.font(.caption.bold()).buttonStyle(.bordered)
                    if size.size.height < 350 && expandXY && hasStrip { xyPanel }
                }
            }
        }
    }
    private func binding(_ parameter: AutoControl) -> Binding<Double> {
        let control = PerformanceControl(parameter.title, parameter, target: studio.pad)
        return Binding(get: { parameter.normalised(studio.performanceValue(control)) },
                       set: { studio.turn(control, parameter.fromNormalised($0)) })
    }
    private func dial(_ parameter: AutoControl) -> some View {
        let value = binding(parameter)
        let label = parameter == .volume ? "Level" : parameter.title
        return DeskDial(label:label,valueText:parameter.display(parameter.fromNormalised(value.wrappedValue)),value:value,
                        entryScale:.automatic(parameter))
    }
    private var xyPanel: some View {
        VStack(alignment: .leading, spacing: 4) {
            DeskCaption("Pad XY · Cutoff / Resonance")
            GeometryReader { area in
                let w = max(1, area.size.width), h = max(1, area.size.height)
                let x = binding(.cutoff), y = binding(.resonance)
                ZStack {
                    Canvas { ctx, size in
                        var grid = Path()
                        for i in 1..<4 {
                            let f = CGFloat(i) / 4
                            grid.move(to: .init(x: size.width*f, y: 0)); grid.addLine(to: .init(x: size.width*f, y: size.height))
                            grid.move(to: .init(x: 0, y: size.height*f)); grid.addLine(to: .init(x: size.width, y: size.height*f))
                        }
                        ctx.stroke(grid, with: .color(Paint.line), lineWidth: 1)
                    }
                    Circle().fill(Paint.accent).frame(width: 12, height: 12)
                        .position(x: min(w-6, max(6, w*x.wrappedValue)), y: min(h-6, max(6, h*(1-y.wrappedValue))))
                }.background(Paint.ground).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                        x.wrappedValue = min(1, max(0, g.location.x / w))
                        y.wrappedValue = min(1, max(0, 1 - g.location.y / h))
                    })
            }.frame(height: 65)
            .accessibilityRepresentation {
                VStack { Slider(value: binding(.cutoff)) { Text("Filter cutoff") }
                    Slider(value: binding(.resonance)) { Text("Filter resonance") } }
            }
        }.deskPanel()
    }
    private var quickSteps: some View {
        let count = studio.session.laneSteps(studio.pattern, studio.pad)
        let lane = studio.session.patterns[studio.pattern][studio.pad]
        return TimelineView(.animation(minimumInterval: 0.08, paused: !studio.playing)) { _ in
            let head = studio.playing ? (max(0, studio.head) % studio.session.laneTicks(studio.pattern, studio.pad)) / lane.interval : -1
            let first = max(0, head) / 16 * 16
            VStack(alignment: .leading, spacing: 4) {
                Button(action: steps) {
                    HStack { DeskCaption("Step sequencer · " + padName(studio.pad)); Spacer()
                        Image(systemName: "arrow.up.right.square").font(.caption) }
                }.accessibilityLabel("Open step sequencer")
                HStack(spacing: 2) {
                    ForEach(0..<16, id: \.self) { i in
                        let n = first + i, active = n < count && lane.on(n)
                        Button { studio.toggleStep(n) } label: {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(active ? Paint.accent : (i/4)%2 == 0 ? Paint.raised : Paint.ground)
                                .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(head == n ? Color.white : Paint.line) }
                                .frame(maxWidth: .infinity).frame(height: 27)
                        }.buttonStyle(.plain).disabled(n >= count).opacity(n < count ? 1 : 0.25)
                        .accessibilityLabel("Step \(n+1)").accessibilityValue(active ? "On" : "Off")
                    }
                }
            }.deskPanel()
        }
    }
}

// Double-tapping a readout uses the same normalized binding as the rotary
// gesture, but accepts the musical/engineering value rather than 0...1.
struct KnobEntryScale {
    enum Mapping {case linear,logarithmic,gainDB}
    let range:ClosedRange<Double>
    var unit=""
    var mapping=Mapping.linear
    static func linear(_ range:ClosedRange<Double>,unit:String="")->Self {
        Self(range:range,unit:unit)
    }
    static func actual(_ range:ClosedRange<Double>,logarithmic:Bool=false,unit:String="")->Self {
        Self(range:range,unit:unit,mapping:logarithmic ? .logarithmic:.linear)
    }
    static let gain=Self(range:-100...0,unit:"dB (−100 = mute)",mapping:.gainDB)
    static let pan=Self.linear(-100...100,unit:"% (negative L, positive R)")
    static func seconds(_ frames:ClosedRange<Double>)->Self {
        .linear((frames.lowerBound/Double(sampleRate))...(frames.upperBound/Double(sampleRate)),unit:"s")
    }
    static func automatic(_ parameter:AutoControl,limits:ClosedRange<Double>?=nil)->Self {
        let r=limits ?? parameter.range
        switch parameter {
        case .pan:return .linear((r.lowerBound*100)...(r.upperBound*100),unit:"% (negative L, positive R)")
        case .cutoff,.eqHighPass,.eqLowPass:return .actual(r,logarithmic:true,unit:"Hz")
        case .low,.lowMid,.highMid,.high:return .linear(r,unit:"dB")
        default:return .linear((r.lowerBound*100)...(r.upperBound*100),unit:"%")
        }
    }
    func value(at fraction:Double)->Double {
        let f=min(1,max(0,fraction))
        switch mapping {
        case .linear:return range.lowerBound+f*(range.upperBound-range.lowerBound)
        case .logarithmic:
            guard range.lowerBound>0 else{return range.lowerBound}
            return range.lowerBound*pow(range.upperBound/range.lowerBound,f)
        case .gainDB:return f<=0 ? range.lowerBound:max(range.lowerBound,20*log10(f))
        }
    }
    func fraction(for entered:Double)->Double? {
        guard entered.isFinite else{return nil}
        let tolerance=5.000001e-9
        guard entered>=range.lowerBound-tolerance,entered<=range.upperBound+tolerance else{return nil}
        let endpointTolerance=min(tolerance,(range.upperBound-range.lowerBound)/2)
        let value=abs(entered-range.upperBound)<=endpointTolerance ? range.upperBound:
            abs(entered-range.lowerBound)<=endpointTolerance ? range.lowerBound:min(range.upperBound,max(range.lowerBound,entered))
        switch mapping {
        case .linear:
            let span=range.upperBound-range.lowerBound
            return span>0 ? (value-range.lowerBound)/span:0
        case .logarithmic:
            guard range.lowerBound>0,range.upperBound>range.lowerBound else{return 0}
            return log(value/range.lowerBound)/log(range.upperBound/range.lowerBound)
        case .gainDB:return value==range.lowerBound ? 0:pow(10,value/20)
        }
    }
    func fraction(for text:String)->Double? {
        var clean=text.trimmingCharacters(in:.whitespacesAndNewlines)
            .replacingOccurrences(of:"−",with:"-")
            .replacingOccurrences(of:",",with:".")
        // Permit pasted readouts containing simple unit suffixes, as well as
        // plain numeric input. Do not strip ambiguous punctuation/signs.
        if mapping == .gainDB,["-inf","-infinity","-∞","-∞ db"].contains(clean.lowercased()){return 0}
        let suffix=unit.split(separator:" ").first.map(String.init) ?? ""
        if !suffix.isEmpty,clean.lowercased().hasSuffix(suffix.lowercased()) {
            clean=String(clean.dropLast(suffix.count)).trimmingCharacters(in:.whitespacesAndNewlines)
        }
        guard let value=Double(clean) else{return nil}
        return fraction(for:value)
    }
    static func number(_ value:Double)->String {
        // Keep frame-level precision when entering sample positions in seconds.
        var text=String(format:"%.8f",locale:Locale(identifier:"en_US_POSIX"),value)
        while text.last=="0"{text.removeLast()}
        if text.last=="."{text.removeLast()}
        return text=="-0" ? "0":text
    }
    var hint:String {
        "Range: \(Self.number(range.lowerBound)) to \(Self.number(range.upperBound))"+(unit.isEmpty ? "":" "+unit)
    }
    static func unit(from readout:String)->String {
        // ParameterKnob values are in the displayed units except for the
        // explicitly supplied mappings for pan, gain, seconds and stereo link.
        for suffix in ["dBTP","dBFS","dB","Hz","ms","bit","st","ct","oct","s","%","×",":1"] {
            if readout.hasSuffix(suffix){return suffix}
        }
        return ""
    }
}

struct KnobExactReadout:View {
    let label:String,readout:String,scale:KnobEntryScale,fraction:Double
    let apply:(Double)->Void
    var font:Font = .caption2.monospacedDigit()
    @State private var showing=false
    @State private var input=""
    @State private var initial=""
    @Environment(\.isEnabled) private var enabled
    private func open() {
        guard enabled else{return}
        let value=scale.value(at:fraction)
        guard value.isFinite else{return}
        initial=KnobEntryScale.number(value);input=initial;showing=true
    }
    var body:some View {
        Text(readout).font(font).lineLimit(1).minimumScaleFactor(0.75)
            .padding(.horizontal,2).contentShape(Rectangle())
            .onTapGesture(count:2,perform:open)
            .accessibilityLabel("Edit "+label+" value")
            .accessibilityValue(readout)
            .accessibilityHint("Enter an exact value")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction{open()}
            .alert("Set "+label,isPresented:$showing) {
                TextField("Value",text:$input).keyboardType(.numbersAndPunctuation)
                Button("Apply") {
                    if input != initial,let next=scale.fraction(for:input){apply(next)}
                }.disabled(scale.fraction(for:input)==nil)
                Button("Cancel",role:.cancel){}
            } message:{Text(scale.hint)}
    }
}

struct DeskDial: View {
    let label: String, valueText: String
    @Binding var value: Double
    var compact = false
    var onEditingChanged: (Bool) -> Void = { _ in }
    var resetValue:Double?=nil
    var entryScale:KnobEntryScale
    @State private var origin: Double?
    private var face: some View {
        ZStack {
            Circle().trim(from: 0, to: 0.75).stroke(Paint.line, lineWidth: 2)
            Circle().trim(from: 0, to: 0.75*max(0,min(1,value))).stroke(Paint.accent, lineWidth: 2)
            Capsule().fill(.white).frame(width: 2, height: 7).offset(y: -7)
                .rotationEffect(.degrees(90 + 270*value))
        }.rotationEffect(.degrees(135)).frame(width: compact ? 23 : 28, height: compact ? 23 : 28)
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture(count:2).onEnded {
                if let resetValue {
                    onEditingChanged(true);value=min(1,max(0,resetValue));onEditingChanged(false)
                }
            },including:resetValue == nil ? .none:.all)
    }
    private var readout: some View {
        KnobExactReadout(label:label,readout:valueText,scale:entryScale,fraction:value,apply:{next in
            onEditingChanged(true);value=next;onEditingChanged(false)
        })
    }
    var body: some View {
        Group {
            if compact {
                HStack(spacing: 5) {
                    face
                    VStack(alignment: .leading, spacing: 1) { DeskCaption(label).minimumScaleFactor(0.65); readout }
                }
            } else {
                VStack(spacing: 2) { face; readout; DeskCaption(label) }
            }
        }.frame(maxWidth: .infinity).contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 5).onChanged { g in
            if origin == nil { origin = value; onEditingChanged(true) }
            value = min(1, max(0, (origin ?? value) - g.translation.height / 100))
        }.onEnded { _ in origin = nil; onEditingChanged(false) })
        .onDisappear { if origin != nil { origin = nil; onEditingChanged(false) } }
        .accessibilityElement(children:.contain).accessibilityLabel(label).accessibilityValue(valueText)
        .accessibilityAdjustableAction { d in value = min(1, max(0, value + (d == .increment ? 0.025 : -0.025))) }
    }
}
