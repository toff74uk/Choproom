import SwiftUI
import UniformTypeIdentifiers

enum Paint {
    static let ground = Color(red: 0.055, green: 0.060, blue: 0.074)
    static let panel = Color(red: 0.096, green: 0.104, blue: 0.123)
    static let raised = Color(red: 0.145, green: 0.151, blue: 0.172)
    static let line = Color.white.opacity(0.12)
    static let coral = Color(red: 1, green: 0.46, blue: 0.32)
    static let mint = Color(red: 0.51, green: 0.85, blue: 0.72)
    static let gold = Color(red: 0.94, green: 0.74, blue: 0.45)
    static let lilac = Color(red: 0.72, green: 0.66, blue: 0.92)
    static let banks = [coral, gold, mint, lilac]
}
enum Page: String, CaseIterable { case pads = "Pads", chop = "Choproom", steps = "Steps", mixer = "Mixer", fx = "Master" }

struct Console: View {
    @ObservedObject var studio: Studio
    @State private var page = Page.pads
    @State private var inspector = Page.chop
    @State private var library = false
    @State private var chooser = false
    @State private var padEdit = false
    @State private var share = false
    @State private var plugins = false
    @State private var tempoEditor = false
    @AppStorage("leftHandLayout") private var leftHand = false
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 740 && !typeSize.isAccessibilitySize
            Group {
                if geo.size.width > geo.size.height {
                    landscapeWorkspace
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        header
                        Divider()
                        if wide {
                            HStack(alignment: .top, spacing: 20) {
                                if leftHand { editorColumn(showSource:false); Divider(); padColumn } else { padColumn; Divider(); editorColumn(showSource:false) }
                            }
                        } else {
                            Picker("Workspace", selection: $page) {
                                ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }.pickerStyle(.segmented)
                            ScrollView {
                                VStack(alignment: .leading, spacing: 14) {
                                    if page == .pads { padBoard } else { editor(page) }
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom)
                            }
                        }
                    }
                    .padding(.horizontal, wide ? 24 : 14).padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Paint.ground.ignoresSafeArea())
        }
        .tint(Paint.coral)
        .overlay(alignment: .bottom) {
            if studio.busy { ProgressView("Preparing audio…").padding(12).background(.regularMaterial, in: Capsule()).allowsHitTesting(false) }
        }
        .disabled(!studio.ready || studio.busy)
        .sheet(isPresented: $plugins, onDismiss: { studio.savePluginStates(); studio.flush() }) { PluginDesk(studio:studio) }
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
                Task { await studio.load(url); page = .chop; inspector = .chop }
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
            ViewThatFits(in:.horizontal) {
                HStack(spacing:6) {
                    Image(systemName:"square.grid.2x2.fill").foregroundStyle(Paint.coral)
                    Text("Light Studio").font(.system(.title2,design:.rounded,weight:.bold)).tracking(-1)
                }.fixedSize()
                Image(systemName:"square.grid.2x2.fill").foregroundStyle(Paint.coral)
            }.accessibilityLabel("Light Studio")
            Spacer(minLength: 0)
            Button { studio.overdub.toggle(); if studio.overdub && !studio.playing { studio.transport() } } label: {
                Image(systemName: studio.overdub ? "record.circle.fill" : "record.circle").foregroundStyle(studio.overdub ? Paint.coral : Color.secondary)
            }.buttonStyle(ConsoleKey()).accessibilityLabel(studio.overdub ? "Disarm overdub" : "Record pad hits into pattern")
            Button { tempoEditor = true } label: {
                VStack(spacing:0) {
                    Text("\(Int(studio.session.tempo.rounded()))").font(.headline.monospacedDigit())
                    Text("BPM").font(.caption2.bold())
                }.frame(minWidth:48,minHeight:44).background(Paint.panel,in:RoundedRectangle(cornerRadius:9))
            }.buttonStyle(.plain).fixedSize().accessibilityLabel("Set tempo")
                .accessibilityValue("\(Int(studio.session.tempo.rounded())) beats per minute")
            Button { studio.transport() } label: {
                Image(systemName: studio.playing ? "stop.fill" : "play.fill").foregroundStyle(Paint.mint)
            }.buttonStyle(ConsoleKey()).accessibilityLabel(studio.playing ? "Stop pattern" : "Play pattern")
            Menu {
                Button("Import audio", systemImage: "folder") { chooser = true }.disabled(studio.recording)
                Button("Add disco-house demo", systemImage: "music.note.list") { Task { await studio.addDiscoDemo() } }.disabled(studio.recording)
                Button("Sample library", systemImage: "waveform") { library = true }
                Button("Plug-ins", systemImage: "puzzlepiece.extension") { plugins = true }
                Toggle("Swap pad and editor sides", isOn: $leftHand)
            } label: { Image(systemName: "ellipsis.circle").frame(width: 36, height: 42) }.accessibilityLabel("Studio menu")
        }
    }
    private var padColumn: some View { ScrollView { padBoard.padding(.bottom) }.frame(maxWidth: .infinity) }
    private var landscapeWorkspace: some View {
        GeometryReader { space in
            let gutter: CGFloat = 12
            let half = max(0,(space.size.width-gutter)/2)
            HStack(spacing:gutter) {
                if leftHand { landscapeEditor.frame(width:half) }
                VStack(spacing:5) {
                    HStack {
                        BankSelector(selected:studio.bank,select:studio.selectBank)
                        Spacer()
                        Button("Edit pad",systemImage:"slider.horizontal.3") { padEdit = true }
                            .labelStyle(.iconOnly)
                    }
                    GeometryReader { grid in
                        let rowHeight = max(0,(grid.size.height - 15)/4)
                        padGrid(rowHeight:rowHeight)
                    }
                }.frame(width:half)
                if !leftHand { landscapeEditor.frame(width:half) }
            }
        }
        .padding(.horizontal,8).padding(.vertical,4)
    }

    private var landscapeEditor: some View {
        VStack(spacing:4) {
            header
            editorColumn(showSource:true)
        }
    }

    private func editorColumn(showSource: Bool) -> some View {
        VStack {
            Picker("Editor", selection: $inspector) {
                ForEach([Page.chop,.steps,.mixer,.fx], id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            ScrollView { editor(inspector, showSource: showSource).padding(.top, 8).padding(.bottom) }
        }.frame(maxWidth: .infinity)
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
                Task { await studio.toggleMic(); page = .chop; inspector = .chop }
            } label: {
                Image(systemName: studio.recording ? "stop.circle.fill" : "mic.fill").foregroundStyle(studio.recording ? Color.red : Paint.coral).frame(width: 38,height: 42)
            }.accessibilityLabel(studio.recording ? "Finish microphone recording" : "Record microphone")
        }.padding(.horizontal, 12).background(Paint.panel, in: RoundedRectangle(cornerRadius: 10))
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
    @ViewBuilder private func editor(_ p: Page, showSource: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            switch p {
            case .chop: if showSource { sampleStrip }; ChopEditor(studio: studio)
            case .steps: StepEditor(studio: studio)
            case .mixer: PadMixer(studio: studio)
            case .fx: EffectsView(studio: studio)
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
        configuration.label.frame(width: 42, height: 39)
            .background(configuration.isPressed ? Paint.raised : Paint.panel, in: RoundedRectangle(cornerRadius: 9))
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
                        .background(selected == i ? Paint.banks[i] : Paint.panel, in: RoundedRectangle(cornerRadius: 6))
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
