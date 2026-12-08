import SwiftUI
import UniformTypeIdentifiers

enum Paint {
    static let ground = Color(white: 0.075)
    static let panel = Color(white: 0.145)
    static let raised = Color(white: 0.19)
    static let line = Color.white.opacity(0.12)
    static let accent = Color(red: 0.15, green: 0.60, blue: 0.74)
    static let coral = Color(red: 1, green: 0.39, blue: 0.26)
    static let mint = Color(red: 0.27, green: 0.85, blue: 0.63)
    static let gold = Color(red: 1, green: 0.78, blue: 0.25)
    static let lilac = Color(red: 0.66, green: 0.55, blue: 0.98)
    static let cyan = Color(red: 0.27, green: 0.81, blue: 0.89)
    static let pink = Color(red: 0.94, green: 0.48, blue: 0.71)
    static let banks = [accent, accent, accent, accent]
    static func pad(_ index: Int) -> Color { accent }
    static func track(_ index: Int) -> Color {
        [accent, Color(red: 0.45, green: 0.65, blue: 0.67),
         Color(red: 0.48, green: 0.55, blue: 0.69), Color(red: 0.56, green: 0.65, blue: 0.58)][index % 4]
    }
}
enum Page: String {
    case pads = "Pads", chop = "Sample", steps = "Seq", mixer = "Mix", fx = "Master"
    var icon: String {
        switch self {
        case .pads: return "square.grid.2x2"
        case .chop: return "waveform"
        case .steps: return "square.grid.3x3"
        case .mixer: return "slider.vertical.3"
        case .fx: return "dial.medium"
        }
    }
}

extension View {
    func deskPanel(_ inset: CGFloat = 8) -> some View {
        padding(inset)
            .background(Paint.panel, in: RoundedRectangle(cornerRadius: 2))
            .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(Paint.line, lineWidth: 0.7).allowsHitTesting(false) }
    }
}
struct DeskCaption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased()).font(.system(size: 10, weight: .medium))
            .tracking(0.3).foregroundStyle(.secondary).lineLimit(1)
    }
}

struct Console: View {
    @ObservedObject var studio: Studio
    @State private var page: Page
    init(studio: Studio, initialPage: Page = .pads) {
        self.studio = studio
        _page = State(initialValue: initialPage)
    }
    @State private var library = false
    @State private var chooser = false
    @State private var padEdit = false
    @State private var share = false
    @State private var plugins = false
    @State private var midiSettings=false
    @State private var perform = false
    @State private var tempoEditor = false
    @AppStorage("leftHandLayout") private var leftHand = false
    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            VStack(spacing: 0) {
                header.padding(.horizontal, 8).background(Paint.panel)
                Divider()
                Group {
                    if landscape && page == .pads {
                        landscapeWorkspace
                    } else if page == .steps {
                        StepEditor(studio: studio, landscape: landscape)
                    } else if page == .mixer {
                        StripMixer(studio: studio, landscape: landscape)
                    } else if page == .fx {
                        EffectsView(studio: studio, masteringDesk: true)
                    } else {
                        ScrollView {
                            if page == .pads { padBoard } else { editor(page, landscape: landscape) }
                        }
                    }
                }
                .padding(.vertical, 6)
                .padding(.horizontal, landscape && page == .pads ? 8 : 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                HStack(spacing: 0) {
                    ForEach([Page.pads, .steps, .chop, .mixer, .fx], id: \.self) { destination in
                        let current = page == destination
                        Button { page = destination } label: {
                            Text(destination.rawValue.uppercased())
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(current ? Color.white : Color(white: 0.8))
                                .frame(maxWidth: .infinity).frame(height: 30)
                                .background(current ? Paint.accent : Paint.panel)
                                .overlay(alignment: .trailing) { Rectangle().fill(Paint.line).frame(width: 1) }
                        }.buttonStyle(.plain).accessibilityAddTraits(current ? .isSelected : [])
                    }
                }.frame(height: 30).background(Paint.panel)
            }.background(Paint.ground.ignoresSafeArea())
        }
        .onAppear { cr_monitor_peaks(studio.sound.core, page == .mixer || page == .fx) }
        .onChange(of: page) { _, next in cr_monitor_peaks(studio.sound.core, next == .mixer || next == .fx) }
        .onDisappear { cr_monitor_peaks(studio.sound.core, false) }
        .tint(Paint.accent)
        .buttonBorderShape(.roundedRectangle(radius: 2))
        .overlay(alignment: .bottom) {
            if studio.busy { ProgressView("Preparing audio…").padding(12).background(.regularMaterial, in: Capsule()).allowsHitTesting(false) }
        }
        .disabled(!studio.ready || studio.busy)
        .sheet(isPresented: $plugins, onDismiss: { studio.savePluginStates(); studio.flush() }) { PluginDesk(studio:studio) }
        .sheet(isPresented:$midiSettings) {MIDISettings(studio:studio)}
        .sheet(isPresented:$perform) { PerformanceSheet(studio:studio) }
        .sheet(isPresented: $tempoEditor) {
            TempoEditor(studio:studio).presentationDetents([.medium,.large])
        }
        .sheet(isPresented: $library) { sampleLibrary.presentationDetents([.medium, .large]) }
        .sheet(isPresented: $padEdit) {
            NavigationStack { PadSettings(studio: studio).navigationTitle(padName(studio.pad)).toolbar { Button("Done") { padEdit = false } } }
                .presentationDetents([.medium,.large])
        }
        .sheet(isPresented: $share, onDismiss: {
            if let url = studio.exportURL { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }; studio.exportURL = nil
        }) { if let url = studio.exportURL { ShareFile(url: url) } }
        .onChange(of: studio.exportURL) { if $0 != nil { share = true } }
        .fileImporter(isPresented: $chooser, allowedContentTypes: [.audio]) { result in
            switch result {
            case .success(let url):
                Task { await studio.load(url); page = .chop }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { studio.message = error.localizedDescription }
            }
        }
        .alert("Light Studio", isPresented: Binding(get: { studio.message != nil }, set: { if !$0 { studio.message = nil } })) {
            Button("OK") { studio.message = nil }
        } message: { Text(studio.message ?? "") }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "square.grid.2x2.fill").foregroundStyle(Paint.accent)
            VStack(alignment: .leading, spacing: 0) {
                Text("Light Studio").font(.headline)
                DeskCaption("SEQ " + bankLetters[studio.pattern] + " · BANK " + bankLetters[studio.bank])
            }.fixedSize()
            Spacer(minLength: 2)
            Button {
                studio.overdub.toggle()
                if studio.overdub && !studio.playing { studio.transport() }
            } label: {
                Image(systemName: studio.overdub ? "record.circle.fill" : "circle.fill")
                    .foregroundStyle(studio.overdub ? .white : .red)
                    .frame(width: 38, height: 36).background(studio.overdub ? Color.red : Paint.raised, in: RoundedRectangle(cornerRadius: 2))
            }.buttonStyle(.plain).accessibilityLabel(studio.overdub ? "Disarm overdub" : "Record pad hits into pattern")
            Button { if studio.playing { studio.transport() } } label: {
                Image(systemName: "stop.fill").foregroundStyle(.white)
            }.buttonStyle(ConsoleKey()).accessibilityLabel("Stop pattern")
            Button { if !studio.playing { studio.transport() } } label: {
                Image(systemName: "play.fill").foregroundStyle(.white).frame(width: 38, height: 36)
                    .background(studio.playing ? Paint.accent : Paint.raised, in: RoundedRectangle(cornerRadius: 2))
            }.buttonStyle(.plain).accessibilityLabel("Play pattern").accessibilityValue(studio.playing ? "Playing" : "Stopped")
            TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                let step = studio.playing ? max(0, studio.head) : 0
                transportValue("Position", String(format: "%02d.%d.%d", step / 16 + 1, step / 4 % 4 + 1, step % 4 + 1))
            }
            Button { tempoEditor = true } label: {
                transportValue("BPM", String(Int(studio.session.tempo.rounded()))).foregroundStyle(Paint.accent)
            }.buttonStyle(.plain).accessibilityLabel("Set tempo").accessibilityValue("\(Int(studio.session.tempo)) BPM")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    transportValue("Swing", "\(Int((50 + studio.session.swing * 50).rounded()))%")
                    transportValue("Beats", String(studio.session.beats(studio.pattern)))
                }.fixedSize()
                Color.clear.frame(width: 0)
            }
            Spacer(minLength: 2)
            Menu {
                Button("Step sequencer", systemImage: "square.grid.3x3") { page = .steps }
                Button("Perform",systemImage:"dial.medium") {perform=true}
                Button("Import audio", systemImage: "folder") { chooser = true }.disabled(studio.recording)
                Button("Add disco-house demo", systemImage: "music.note.list") { Task { await studio.addDiscoDemo() } }.disabled(studio.recording)
                Button("Sample library", systemImage: "waveform") { library = true }
                Button("MIDI",systemImage:"pianokeys") {midiSettings=true}
                Button("Plug-ins", systemImage: "puzzlepiece.extension") { plugins = true }
                Toggle("Swap landscape pad sides", isOn: $leftHand)
            } label: { Image(systemName: "ellipsis.circle").frame(width: 36, height: 42) }.accessibilityLabel("Studio menu")
        }
    }
    private func transportValue(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            DeskCaption(label)
            Text(value).font(.system(.subheadline, design: .monospaced, weight: .semibold)).monospacedDigit()
        }.padding(.horizontal, 3)
    }

    private var landscapeWorkspace: some View {
        GeometryReader { space in
            let columnGap: CGFloat = 12
            let gridWidth = max(0, (space.size.width - columnGap) / 2)
            HStack(spacing: columnGap) {
                if leftHand { padInspector }
                HStack(spacing: 5) {
                    if !leftHand { bankRail }
                    padGrid(rowHeight: max(1, (space.size.height - 15) / 4))
                        .frame(width: gridWidth)
                    if leftHand { bankRail }
                }
                if !leftHand { padInspector }
            }
        }
    }
    private var bankRail: some View {
        VStack(spacing: 5) {
            ForEach(bankLetters.indices, id: \.self) { bank in
                Button { studio.selectBank(bank) } label: {
                    Text(bankLetters[bank]).font(.subheadline.bold())
                        .foregroundStyle(studio.bank == bank ? Paint.ground : Color.secondary)
                        .frame(width: 36).frame(maxHeight: .infinity)
                        .background(studio.bank == bank ? Paint.accent : Paint.panel, in: RoundedRectangle(cornerRadius: 2))
                }.buttonStyle(.plain).accessibilityLabel("Bank " + bankLetters[bank])
                    .accessibilityAddTraits(studio.bank == bank ? .isSelected : [])
            }
        }
    }
    private var padInspector: some View {
        PadInspector(studio: studio, edit: { padEdit = true }, perform: { perform = true }, steps: { page = .steps })
    }

    private var sampleStrip: some View {
        HStack(spacing: 10) {
            Button { library = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "waveform").foregroundStyle(Paint.coral)
                    Text(studio.sample?.name ?? "Samples").lineLimit(1).font(.headline)
                    Image(systemName: "chevron.down").font(.caption2)
                }
            }.buttonStyle(.plain)
            Spacer()
            Button { chooser = true } label: { Image(systemName: "folder.badge.plus").frame(width: 38, height: 42) }.accessibilityLabel("Import audio").disabled(studio.recording)
            Button {
                Task { await studio.toggleMic(); page = .chop }
            } label: {
                Image(systemName: studio.recording ? "stop.circle.fill" : "mic.fill").foregroundStyle(studio.recording ? Color.red : Paint.coral).frame(width: 38,height: 42)
            }.accessibilityLabel(studio.recording ? "Finish microphone recording" : "Record microphone")
        }.padding(.horizontal, 12).background(Paint.panel, in: RoundedRectangle(cornerRadius: 2))
    }
    private var padBoard: some View {
        VStack(alignment: .leading, spacing: 12) {
            sampleStrip
            if let s = studio.sample { WaveView(sample: s, selected: nil).frame(height: 44).accessibilityHidden(true) }
            HStack {
                Text("Pad bank").font(.headline)
                Spacer()
                BankSelector(selected: studio.bank, select: studio.selectBank)
            }
            padGrid()
            HStack {
                Text(padName(studio.pad)).font(.system(.subheadline,design:.monospaced,weight:.bold)).foregroundStyle(Paint.banks[studio.bank])
                Text(studio.padTitle(studio.pad)).font(.subheadline).lineLimit(1)
                Spacer()
                Button("Perform",systemImage:"dial.medium") {perform=true}
                Button("Edit pad", systemImage: "slider.horizontal.3") { padEdit = true }.font(.subheadline)
            }.padding(.horizontal, 5).frame(minHeight: 40)
        }
    }
    private func padGrid(rowHeight: CGFloat? = nil) -> some View {
        VStack(spacing: rowHeight == nil ? 7 : 5) {
            ForEach((0..<4).reversed(), id: \.self) { row in
                HStack(spacing: rowHeight == nil ? 7 : 5) {
                    ForEach(0..<4, id: \.self) { col in
                        let n = studio.bank*16 + row*4 + col
                        DrumPad(rowHeight:rowHeight, number: n, title: studio.padTitle(n), filled: studio.session.pads[n].sample != nil || studio.session.pads[n].instrumentNote != nil, muted: !studio.session.audible(n),
                                selected: studio.pad == n, down: { studio.hit(n) }, up: { studio.release(n) })
                    }
                }
            }
        }
    }
    @ViewBuilder private func editor(_ p: Page, landscape:Bool, showSource: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            switch p {
            case .chop: if showSource { sampleStrip }; ChopEditor(studio: studio)
            case .steps: StepEditor(studio:studio,landscape:landscape)
            case .mixer: EmptyView()
            case .fx: EffectsView(studio: studio, masteringDesk: true)
            case .pads: EmptyView()
            }
        }
    }
    private var sampleLibrary: some View {
        NavigationStack {
            List(studio.session.samples) { s in
                Button { studio.selectSample(s.id); library = false } label: {
                    HStack { VStack(alignment: .leading) {
                        Text(s.name)
                        Text(String(format: "%.2f s  ·  %d chops", Double(s.frames)/Double(sampleRate), s.count)).font(.caption).foregroundStyle(.secondary)
                    }; Spacer(); if s.id == studio.selectedSample { Image(systemName: "checkmark") } }
                }.foregroundStyle(.primary)
            }.navigationTitle("Samples").toolbar { Button("Done") { library = false } }
        }
    }
}
private struct TempoEditor: View {
    @ObservedObject var studio: Studio
    @Environment(\.dismiss) private var dismiss
    @State private var entry: String

    init(studio: Studio) {
        self.studio = studio
        _entry = State(initialValue:String(Int(studio.session.tempo.rounded())))
    }
    private var bpm: Int? {
        guard let value = Int(entry), (40...240).contains(value) else { return nil }
        return value
    }
    private func apply() {
        guard let bpm else { return }
        studio.clock(tempo:Double(bpm))
        dismiss()
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("BPM")
                        TextField("40–240",text:$entry).keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing).accessibilityLabel("Beats per minute")
                            .onSubmit { apply() }
                    }
                    Stepper("Adjust by 1 BPM",value:Binding(
                        get:{bpm ?? Int(studio.session.tempo.rounded())},
                        set:{entry = String($0)}),in:40...240)
                } footer: { Text("40–240 beats per minute") }
            }.navigationTitle("Tempo").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement:.confirmationAction) { Button("Set") { apply() }.disabled(bpm == nil) }
                }
        }
    }
}

struct ConsoleKey: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.frame(width: 38, height: 36)
            .background(configuration.isPressed ? Paint.line : Paint.raised, in: RoundedRectangle(cornerRadius: 2))
    }
}
struct BankSelector: View {
    let selected: Int
    let select: (Int) -> Void
    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<4, id: \.self) { i in
                Button { select(i) } label: {
                    Text(bankLetters[i]).font(.system(.subheadline, design: .monospaced, weight: .bold))
                        .frame(minWidth: 31, minHeight: 36).foregroundStyle(selected == i ? Paint.ground : Color.secondary)
                        .background(selected == i ? Paint.banks[i] : Paint.panel, in: RoundedRectangle(cornerRadius: 2))
                }.buttonStyle(.plain).accessibilityLabel(bankLetters[i]).accessibilityAddTraits(selected == i ? .isSelected : [])
            }
        }
    }
}
struct ShareFile: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
