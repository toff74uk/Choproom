import SwiftUI

enum EQNode: Int, CaseIterable {
    case one, two, three, four, highPass, lowPass
    var band: Bool { rawValue < 4 }
    var title: String { band ? "Band \(rawValue + 1)" : (self == .highPass ? "High-pass" : "Low-pass") }
    var symbol: String { band ? "\(rawValue + 1)" : (self == .highPass ? "H" : "L") }
    func hz(_ rack: Rack) -> Double {
        if band { return rack.equalizer.bands[rawValue].hz }
        return self == .highPass ? rack.highPassHz ?? 80 : rack.lowPassHz ?? 12000
    }
    func enabled(_ rack: Rack) -> Bool {
        if band { return !rack.equalizer.bands[rawValue].bypass }
        return self == .highPass ? rack.highPassOn == true : rack.lowPassOn == true
    }
    func setEnabled(_ on: Bool, in rack: inout Rack) {
        if band {
            var eq = rack.equalizer; eq.bands[rawValue].bypass = !on; rack.eqSettings = eq
        } else if self == .highPass { rack.highPassOn = on } else { rack.lowPassOn = on }
    }
    func move(hz: Double, gain: Double?, in rack: inout Rack) {
        if band {
            var eq = rack.equalizer; eq.bands[rawValue].hz = hz; rack.eqSettings = eq
            if let gain, eq.bands[rawValue].shape != .notch {
                var gains = (0..<4).map { rack.band($0) }
                gains[rawValue] = max(-12, min(12, gain)); rack.bands = gains
            }
        } else if self == .highPass { rack.highPassHz = hz } else { rack.lowPassHz = hz }
        setEnabled(true, in: &rack)
    }
}

struct EQInspector: View {
    let rack: Rack
    @Binding var node: EQNode
    let update: (Rack) -> Void

    private func edit(_ change: (inout Rack) -> Void) {
        var next = rack; change(&next); update(next)
    }
    private func detail(_ change: (inout EQSettings) -> Void) {
        edit { next in
            var eq = next.equalizer; change(&eq); next.eqSettings = eq
        }
    }
    private func knob(_ name: String, _ value: Double, _ limits: ClosedRange<Double>, _ format: String,
                      log: Bool = false, set: @escaping (Double) -> Void) -> some View {
        ParameterKnob(label: name, readout: String(format: format, value),
                      value: Binding(get: { value }, set: set), range: limits, logarithmic: log)
    }
    var body: some View {
        let eq = rack.equalizer
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                Picker("Band", selection: $node) {
                    ForEach(EQNode.allCases, id: \.self) { Text($0.title).tag($0) }
                }.labelsHidden().fixedSize()
                if node.band {
                    Menu(eq.bands[node.rawValue].shape.title) {
                        ForEach(EQShape.allCases, id: \.self) { shape in
                            Button(shape.title) { detail { $0.bands[node.rawValue].shape = shape } }
                        }
                    }
                } else {
                    let slope = node == .highPass ? eq.highPassSlope : eq.lowPassSlope
                    Menu("\(slope) dB/oct") {
                        ForEach(EQSettings.slopes, id: \.self) { slope in
                            Button("\(slope) dB/oct") {
                                edit { next in
                                    var eq = next.equalizer
                                    if node == .highPass { eq.highPassSlope = slope } else { eq.lowPassSlope = slope }
                                    next.eqSettings = eq; node.setEnabled(true, in: &next)
                                }
                            }
                        }
                    }.accessibilityLabel("\(node.title) slope, \(slope) decibels per octave")
                }
                Button(node.enabled(rack) ? "Band on" : "Band off") {
                    edit { node.setEnabled(!node.enabled(rack), in: &$0) }
                }
                Spacer(minLength: 0)
            }.font(.caption).lineLimit(1).minimumScaleFactor(0.8)
            HStack(spacing: 5) {
                knob("Frequency", node.hz(rack), 20...20000, "%.0f Hz", log: true) { hz in
                    edit { node.move(hz: hz, gain: nil, in: &$0) }
                }
                if node.band {
                    if eq.bands[node.rawValue].shape != .notch {
                        knob("Gain", rack.band(node.rawValue), -12...12, "%+.1f dB") { gain in
                            edit { node.move(hz: node.hz(rack), gain: gain, in: &$0) }
                        }
                    }
                    knob("Q", eq.bands[node.rawValue].q, 0.1...18, "%.2f", log: true) { q in
                        detail { $0.bands[node.rawValue].q = q }
                    }
                }
                knob("EQ output", eq.trim, -12...12, "%+.1f dB") { trim in detail { $0.trim = trim } }
                Spacer(minLength: 0)
            }
        }
    }
}

struct MasteringSpectrum: View {
    let studio: Studio
    let target: Int, stage: Int
    let rack: Rack
    @Binding var node: EQNode
    var move: ((EQNode, Double, Double?) -> Void)?
    @State private var bins: [CRSpectrumBin] = []
    @State private var pre = true
    @State private var post = true
    @State private var frozen = false
    @State private var floorDB = 90
    @State private var rangeDB = 12
    @State private var dragNode: EQNode?
    @State private var heldInset = false
    private let columns = 240
    private var eq: Bool { stage == 4 }
    private var response: Bool { eq || stage == 3 }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                traceButton("Pre", enabled: $pre, color: .gray)
                traceButton("Post", enabled: $post, color: Color(red:0.27,green:0.81,blue:0.89))
                Text("dBFS").foregroundStyle(.secondary)
                if response { Text("━ EQ dB").foregroundStyle(Paint.gold) }
                Spacer(minLength: 2)
                if stage == 0 {
                    Button { heldInset.toggle() } label: { Image(systemName: "chart.xyaxis.line") }
                        .accessibilityLabel(heldInset ? "Show compressor curve" : "Hide compressor curve")
                }
                Button { frozen.toggle() } label: { Image(systemName: frozen ? "play.fill" : "pause.fill") }
                    .accessibilityLabel(frozen ? "Resume spectrum" : "Freeze spectrum")
                Menu {
                    Picker("Spectrum floor", selection: $floorDB) {
                        ForEach([60, 90, 120], id: \.self) { Text("−\($0) dBFS").tag($0) }
                    }
                    if response {
                        Picker("EQ gain scale", selection: $rangeDB) {
                            ForEach([6, 12, 24, 48, 96], id: \.self) { Text("±\($0) dB").tag($0) }
                        }
                    }
                } label: { Image(systemName: "slider.horizontal.3") }.accessibilityLabel("Analyzer scales")
            }.font(.system(size: 10, weight: .semibold)).buttonStyle(.plain).frame(minHeight: 24)
            GeometryReader { geo in
                let plot = CGRect(x: 27, y: 6, width: max(1, geo.size.width - (response ? 54 : 33)),
                                  height: max(1, geo.size.height - 21))
                ZStack(alignment: .topTrailing) {
                    Canvas { ctx, _ in draw(in: ctx, plot: plot) }
                        .contentShape(Rectangle())
                        .gesture(drag(in: plot), including: eq ? .all : .none)
                        .accessibilityLabel("Frequency spectrum, 20 hertz to 20 kilohertz")
                    if stage == 0 && !heldInset {
                        CompressorCurve(rack: rack)
                            .frame(width: min(152, max(98, plot.width * 0.32)), height: min(100, max(55, plot.height * 0.70)))
                            .overlay(Rectangle().strokeBorder(Paint.line))
                            .padding(.trailing, 4)
                    }
                }
            }
        }.padding(.horizontal, 5).background(Paint.ground)
            .task(id: target * 10 + stage) {
                bins = []; frozen = false
                var frame = Array(repeating: CRSpectrumBin(), count: columns)
                while !Task.isCancelled {
                    if !frozen, cr_spectrum_read(studio.sound.core, Int32(target), Int32(stage), &frame, Int32(columns)) {
                        if bins.count != frame.count { bins=frame }
                        else {
                            // Fast attack, measured peaks retained, gentler decay.
                            bins=zip(bins,frame).map { old,new in
                                CRSpectrumBin(before:new.before>=old.before ? new.before:old.before+(new.before-old.before)*0.45,
                                              after:new.after>=old.after ? new.after:old.after+(new.after-old.after)*0.45)
                            }
                        }
                    }
                    do { try await Task.sleep(for: .milliseconds(24)) } catch { return }
                }
            }
    }
    private func traceButton(_ text: String, enabled: Binding<Bool>, color: Color) -> some View {
        Button { enabled.wrappedValue.toggle() } label: {
            HStack(spacing: 3) {
                Circle().fill(enabled.wrappedValue ? color : .clear)
                    .overlay(Circle().strokeBorder(color)).frame(width: 6, height: 6)
                Text(text)
            }.foregroundStyle(enabled.wrappedValue ? Color.white : .gray)
        }.accessibilityValue(enabled.wrappedValue ? "Visible" : "Hidden")
    }
    private func x(_ hz: Double, _ p: CGRect) -> CGFloat { p.minX + p.width * log10(hz / 20) / 3 }
    private func y(_ fraction: Double, _ p: CGRect) -> CGFloat { p.maxY - p.height * max(0, min(1, fraction)) }
    private func gainY(_ db: Double, _ p: CGRect) -> CGFloat { y(0.5 + db / (2 * Double(rangeDB)), p) }
    private func position(_ n: EQNode, _ p: CGRect) -> CGPoint {
        var gain = -3.01
        if n.band { gain = rack.equalizer.bands[n.rawValue].shape == .notch ? 0 : rack.band(n.rawValue) }
        return CGPoint(x: x(n.hz(rack), p), y: gainY(gain, p))
    }
    private func drag(in p: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0).onChanged { touch in
            if dragNode == nil {
                let nearby = EQNode.allCases.map { n -> (EQNode, CGFloat) in
                    let pt = position(n, p)
                    return (n, hypot(pt.x - touch.startLocation.x, pt.y - touch.startLocation.y))
                }.min { $0.1 < $1.1 }
                guard let nearby, nearby.1 < 23 else { return }
                dragNode = nearby.0; node = nearby.0
            }
            guard let n = dragNode, hypot(touch.translation.width, touch.translation.height) > 2 else { return }
            let hz = 20 * pow(1000, max(0, min(1, (touch.location.x - p.minX) / p.width)))
            let gain = ((p.maxY - touch.location.y) / p.height * 2 - 1) * Double(rangeDB)
            move?(n, hz, n.band ? gain : nil)
        }.onEnded { _ in dragNode = nil }
    }
    private func draw(in ctx: GraphicsContext, plot p: CGRect) {
        let font = Font.system(size: 8, design: .monospaced)
        func label(_ str: String, at point: CGPoint, anchor: UnitPoint, color: Color = .gray) {
            ctx.draw(Text(str).font(font).foregroundColor(color), at: point, anchor: anchor)
        }
        var grid = Path()
        for hz in [20.0, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000] {
            let px = x(hz, p)
            grid.move(to: CGPoint(x: px, y: p.minY)); grid.addLine(to: CGPoint(x: px, y: p.maxY))
            if p.width > 370 || [20,100,1000,10000,20000].contains(hz) {
                label(hz < 1000 ? "\(Int(hz))" : "\(Int(hz / 1000))k", at: CGPoint(x: px, y: p.maxY + 2), anchor: .top)
            }
        }
        for i in 0...4 {
            let py = y(Double(i)/4, p)
            grid.move(to: CGPoint(x: p.minX, y: py)); grid.addLine(to: CGPoint(x: p.maxX, y: py))
            if i.isMultiple(of: 2) {
                label("\((i-4)*floorDB/4)", at: CGPoint(x: p.minX - 3, y: py), anchor: .trailing)
                if response {
                    label(String(format: "%+d", (i-2)*rangeDB/2), at: CGPoint(x: p.maxX + 3, y: py), anchor: .leading, color: Paint.gold)
                }
            }
        }
        ctx.stroke(grid, with: .color(.white.opacity(0.13)), lineWidth: 0.6)
        func line(_ values: [Float], responseCurve: Bool = false) -> Path {
            var path = Path()
            for (i, value) in values.enumerated() {
                let point = CGPoint(x: p.minX + p.width * CGFloat(i) / CGFloat(max(1, values.count-1)),
                                    y: responseCurve ? gainY(Double(value), p) : y(1 + Double(value)/Double(floorDB), p))
                if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            return path
        }
        func spectrum(_ values: [Float], color: Color, dashed: Bool) {
            guard !values.isEmpty else { return }
            let trace = line(values)
            var fill = trace; fill.addLine(to: CGPoint(x:p.maxX, y:p.maxY))
            fill.addLine(to: CGPoint(x:p.minX, y:p.maxY)); fill.closeSubpath()
            ctx.fill(fill, with: .color(color.opacity(0.15)))
            ctx.stroke(trace, with: .color(color), style: StrokeStyle(lineWidth: 1.2, dash: dashed ? [3,2] : []))
        }
        if pre { spectrum(bins.map(\.before), color: Color(white: 0.75), dashed: true) }
        if post { spectrum(bins.map(\.after), color: Color(red:0.27,green:0.81,blue:0.89), dashed: false) }
        guard response else { return }
        var gains = Array(repeating: Float(0), count: columns)
        cr_response_curve(rack.native, eq, &gains, Int32(columns))
        ctx.stroke(line(gains, responseCurve: true), with: .color(Paint.gold), lineWidth: 2)
        if eq {
            for n in EQNode.allCases {
                let pt = position(n, p), selected = n == node
                let circle = Path(ellipseIn: CGRect(x: pt.x-7, y: pt.y-7, width: 14, height: 14))
                ctx.fill(circle, with: .color(Paint.ground))
                let color = selected ? Paint.gold : (n.enabled(rack) ? Color.white : .gray)
                ctx.stroke(circle, with: .color(color), lineWidth: selected ? 2 : 1)
                label(n.symbol, at: pt, anchor: .center, color: color)
            }
        }
    }
}
