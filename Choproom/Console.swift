import SwiftUI
import UniformTypeIdentifiers

enum Paint {
    static let ground = Color(white: 0.075)
    static let panel = Color(white: 0.145)
    static let raised = Color(white: 0.19)
    static let line = Color.white.opacity(0.12)
    static let accent = Color(white:0.48)
    static let coral = Color(white:0.78)
    static let mint = Color(white:0.82)
    static let gold = Color(white:0.85)
    static let lilac = Color(white:0.68)
    static let cyan = Color(white:0.75)
    static let pink = Color(white:0.65)
    static let wave = Color(red:0.27,green:0.81,blue:0.89)
    static let banks = [accent,accent,accent,accent]
    static func pad(_ index:Int)->Color {Color(white:0.55)}
    static func track(_ index:Int)->Color {Color(white:0.55)}
    static func clip(_ index:Int)->Color {
        [Color(red:0.72,green:0.59,blue:0.36),Color(red:0.31,green:0.69,blue:0.65),
         Color(red:0.60,green:0.48,blue:0.76),Color(red:0.39,green:0.56,blue:0.78)][index%4]
    }
}
enum Page: String {
    case clips="Clips", arrange="Arrange", pads = "Pads", chop = "Sample", steps = "Seq", synth="Synth", mixer = "Mix", fx = "Master"
    var icon: String {
        switch self {
        case .clips:return "rectangle.grid.2x2"
        case .arrange:return "timeline.selection"
        case .synth:return "waveform.path"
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
    var projectAction:(()->Void)?
    var projectLabel="Open Disco Circuit demo"
    init(studio: Studio, initialPage: Page = .clips,projectAction:(()->Void)?=nil,projectLabel:String="Open Disco Circuit demo") {
        self.studio = studio
        self.projectAction=projectAction;self.projectLabel=projectLabel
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
                    if page == .clips {
                        ClipWorkspace(studio:studio,edit:{page = $0},importFile:{chooser=true})
                    } else if page == .arrange {
                        SongWorkspace(studio:studio)
                    } else if page == .synth {
                        SynthWorkspace(studio:studio)
                    } else if landscape && page == .pads {
                        landscapeWorkspace
                    } else if page == .chop {
                        ChopEditor(studio: studio, library: { library = true }, importFile: { chooser = true },
                                   record: { Task { await studio.toggleMic() } })
                    } else if page == .steps {
                        StepEditor(studio: studio, landscape: landscape)
                    } else if page == .mixer {
                        StripMixer(studio: studio, landscape: landscape)
                    } else if page == .fx {
                        EffectsView(studio: studio, masteringDesk: true)
                    } else {
                        ScrollView {
                            padBoard
                        }
                    }
                }
                .padding(.vertical, page == .chop ? 3 : 6)
                .padding(.horizontal, landscape && page == .pads ? 8 : 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                HStack(spacing: 0) {
                    ForEach([Page.clips,.arrange,.pads,.steps,.chop,.synth,.mixer,.fx], id: \.self) { destination in
                        let current = page == destination
                        Button { page = destination } label: {
                            Text(destination.rawValue.uppercased())
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(current ? Color.white : Color(white: 0.8))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                                .background { Rectangle().fill(current ? Paint.accent : Paint.panel) }
                                .overlay(alignment: .trailing) { Rectangle().fill(Paint.line).frame(width: 1) }
                        }.buttonStyle(.plain).accessibilityAddTraits(current ? .isSelected : [])
                    }
                }.frame(height: 30)
            }
            .padding(.bottom, min(geo.safeAreaInsets.bottom, 13))
            .background(Paint.ground.ignoresSafeArea())
            .ignoresSafeArea(.container, edges: .bottom)
        }
        .task { while !Task.isCancelled {studio.refreshSongPosition();try? await Task.sleep(for:.milliseconds(80))} }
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
                guard !studio.songPlaying else {return}
                studio.overdub.toggle()
                if studio.overdub && !studio.playing { studio.transport() }
            } label: {
                Image(systemName: studio.overdub ? "record.circle.fill" : "circle.fill")
                    .foregroundStyle(studio.overdub ? .white : .gray)
                    .frame(width: 38, height: 36).background(studio.overdub ? Color(white:0.35) : Paint.raised, in: RoundedRectangle(cornerRadius: 2))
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
                if let action=projectAction {Button(projectLabel,systemImage:"music.note.list",action:action).disabled(studio.recording || studio.busy)}
                Button("Add disco-house groove", systemImage: "music.note.list") { Task { await studio.addDiscoDemo() } }.disabled(studio.recording)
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
                Image(systemName: studio.recording ? "stop.circle.fill" : "mic.fill").foregroundStyle(studio.recording ? Color.white : Paint.coral).frame(width: 38,height: 42)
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
                        DrumPad(rowHeight:rowHeight, number: n, title: studio.padTitle(n), filled: studio.session.pads[n].hasSound, muted: !studio.session.audible(n),
                                selected: studio.pad == n, down: { studio.hit(n) }, up: { studio.release(n) })
                    }
                }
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

private struct ClipWorkspace:View {
    @ObservedObject var studio:Studio
    let edit:(Page)->Void
    let importFile:()->Void
    @State private var selectedBank=0
    @State private var selectedScene=0
    @State private var trackBuilder=false
    @State private var trackName=""
    @State private var trackSource=TrackSource.drums
    var body:some View {
        VStack(spacing:5) {
            HStack {
                DeskCaption("Tracks / clips")
                Spacer()
                Button("Import",systemImage:"folder",action:importFile)
                Button("Track builder",systemImage:"plus") {
                    trackName=studio.session.track(selectedBank).name
                    trackSource=studio.session.track(selectedBank).source;trackBuilder=true
                }
                Button("Arrange",systemImage:"arrow.right"){edit(.arrange)}
            }.font(.caption).buttonStyle(.bordered)
            GeometryReader {geo in
                let rowHeight=max(37,(geo.size.height-38)/4)
                VStack(spacing:4) {
                    HStack(spacing:4) {
                        Text("TRACK").font(.caption2).frame(width:108,alignment:.leading)
                        ForEach(0..<4,id:\.self){scene in
                            Button {
                                guard !studio.playing else{return}
                                selectedScene=scene;studio.clock(pattern:scene)
                            } label:{
                                HStack(spacing:4){
                                    Image(systemName:"play.fill").font(.system(size:9))
                                    Text(studio.session.sceneName(scene)).lineLimit(1)
                                }.frame(maxWidth:.infinity,minHeight:30)
                                    .background(studio.pattern==scene ? Paint.raised:Paint.panel)
                            }.buttonStyle(.plain).accessibilityLabel("Select "+studio.session.sceneName(scene))
                        }
                    }
                    ForEach(0..<4,id:\.self){bank in
                        HStack(spacing:4){
                            Button {selectedBank=bank;studio.selectBank(bank)} label:{
                                VStack(alignment:.leading,spacing:3){
                                    Text(studio.session.track(bank).name).font(.caption.bold()).lineLimit(1)
                                    DeskCaption(studio.session.track(bank).source.rawValue)
                                }.frame(width:100,height:rowHeight,alignment:.leading).padding(.leading,8)
                                    .background(selectedBank==bank ? Paint.raised:Paint.panel)
                            }.buttonStyle(.plain)
                            ForEach(0..<4,id:\.self){scene in clip(bank,scene,height:rowHeight)}
                        }
                    }
                }
            }
            HStack(spacing:8){
                Button("Pads",systemImage:"square.grid.2x2"){edit(.pads)}
                Button(studio.session.track(selectedBank).source == .synth ? "Instrument":"Edit sample",systemImage:"waveform"){
                    studio.selectBank(selectedBank)
                    if studio.session.track(selectedBank).source == .synth {edit(.synth)}
                    else {studio.selectTrackSample(selectedBank);edit(.chop)}
                }
                Button("Sequence",systemImage:"square.grid.3x3"){edit(.steps)}
                Spacer()
                Menu("Copy / move") {
                    ForEach(0..<4,id:\.self){scene in
                        if scene != selectedScene {
                            Button("Copy to "+studio.session.sceneName(scene)){studio.copyClip(bank:selectedBank,from:selectedScene,to:scene,move:false)}
                            Button("Move to "+studio.session.sceneName(scene)){studio.copyClip(bank:selectedBank,from:selectedScene,to:scene,move:true)}
                        }
                    }
                    Button("Clear selected clip",role:.destructive){studio.clearClip(bank:selectedBank,scene:selectedScene)}
                }.disabled(studio.playing || !studio.session.clipExists(bank:selectedBank,scene:selectedScene))
                Button(studio.playing ? "Stop" : "Play scene",systemImage:studio.playing ? "stop.fill":"play.fill"){
                    if !studio.playing {studio.clock(pattern:selectedScene)}
                    studio.transport()
                }
            }.font(.caption).buttonStyle(.bordered)
        }.padding(4)
        .onAppear { selectedBank=studio.bank;selectedScene=studio.pattern }
        .sheet(isPresented:$trackBuilder){
            NavigationStack {
                Form {
                    Picker("Bank",selection:$selectedBank){
                        ForEach(0..<4,id:\.self){Text("Bank "+bankLetters[$0]).tag($0)}
                    }.onChange(of:selectedBank){_,b in trackName=studio.session.track(b).name;trackSource=studio.session.track(b).source}
                    TextField("Track name",text:$trackName)
                    Picker("Source workflow",selection:$trackSource){ForEach(TrackSource.allCases,id:\.self){Text($0.rawValue).tag($0)}}
                    Text("Four bank-backed tracks. Choose an empty bank to create Light Synth. Audio and sampler clips use the sample voices.").font(.caption).foregroundStyle(.secondary)
                }.navigationTitle("Track builder").toolbar {
                    ToolbarItem(placement:.cancellationAction){Button("Cancel"){trackBuilder=false}}
                    ToolbarItem(placement:.confirmationAction){Button("Save"){
                        if trackSource == .synth {
                            studio.configureSynth(bank:selectedBank,settings:studio.session.pads[selectedBank*16].synth ?? SynthSettings())
                            guard studio.session.pads[selectedBank*16].synth != nil else{trackBuilder=false;return}
                        }
                        studio.nameTrack(selectedBank,name:trackName,source:trackSource);studio.selectBank(selectedBank);trackBuilder=false
                        if trackSource == .synth {edit(.synth)}
                    }}
                }
            }.presentationDetents([.medium,.large])
        }
    }
    private func clip(_ bank:Int,_ scene:Int,height:CGFloat)->some View {
        let filled=studio.session.clipExists(bank:bank,scene:scene)
        let selected=selectedBank==bank && selectedScene==scene
        return Button {
            guard !studio.songPlaying else{return}
            selectedBank=bank;selectedScene=scene;studio.selectBank(bank);studio.clock(pattern:scene)
        } label:{
            VStack(alignment:.leading,spacing:3){
                Text(filled ? studio.session.sceneName(scene):"Empty").font(.caption2.bold()).lineLimit(1)
                if filled {
                    Canvas {ctx,size in
                        var p=Path()
                        for i in 0..<16 {
                            let tick=i*studio.session.beats(scene)*4/16
                            for n in 0..<16 {
                                if let step=studio.session.sequencerStep(pattern:scene,pad:bank*16+n,tick:tick),
                                   studio.session.patterns[scene][bank*16+n].on(step) {
                                    p.addRect(CGRect(x:CGFloat(i)*size.width/16,y:CGFloat(n)*size.height/16,width:max(1,size.width/16-1),height:max(1,size.height/16)))
                                }
                            }
                        }
                        ctx.fill(p,with:.color(Paint.clip(bank)))
                    }
                } else {Spacer(minLength:0)}
            }.padding(5).frame(maxWidth:.infinity).frame(height:height)
                .background(filled ? Paint.clip(bank).opacity(0.16):Paint.panel)
                .overlay(Rectangle().strokeBorder(selected ? Color.white:Paint.line,lineWidth:selected ? 1.5:0.7))
        }.buttonStyle(.plain)
    }
}
private struct SongWorkspace:View {
    @ObservedObject var studio:Studio
    @State private var selected=0
    private var scenes:[Int]{studio.session.arrangement ?? []}
    private var seconds:Double{Double(scenes.reduce(0){$0+studio.session.beats($1)})*60/studio.session.tempo}
    var body:some View {
        VStack(spacing:6){
            HStack {
                DeskCaption("Song arrangement")
                Text(String(format:"%d sections · %d:%02d",scenes.count,Int(seconds)/60,Int(seconds)%60)).font(.caption.monospacedDigit())
                Spacer()
                Button(studio.playing ? "Stop":"Play song",systemImage:studio.playing ? "stop.fill":"play.fill"){
                    if studio.playing {studio.transport()} else {studio.playSong()}
                }.disabled(!studio.playing && scenes.isEmpty)
                Button("Export WAV",systemImage:"square.and.arrow.up"){Task{await studio.bounce(resample:false,fullSong:true)}}.disabled(scenes.isEmpty || studio.busy)
            }.buttonStyle(.bordered).font(.caption)
            GeometryReader {geo in
                let h=max(32,(geo.size.height-33)/4)
                HStack(spacing:4){
                    VStack(alignment:.leading,spacing:4){
                        DeskCaption("Track").frame(height:28)
                        ForEach(0..<4,id:\.self){bank in
                            Text(studio.session.track(bank).name).font(.caption.bold()).lineLimit(1).frame(width:96,height:h,alignment:.leading).padding(.leading,6).background(Paint.panel)
                        }
                    }
                    ScrollView(.horizontal){
                        HStack(spacing:3){
                            ForEach(scenes.indices,id:\.self){i in
                                let scene=scenes[i]
                                let active=studio.songPosition==i
                                Button {selected=i} label:{
                                    VStack(spacing:4){
                                        Text("\(i+1) · "+studio.session.sceneName(scene)).font(.caption2.bold()).lineLimit(1).frame(height:28)
                                        ForEach(0..<4,id:\.self){bank in
                                            let filled=studio.session.clipExists(bank:bank,scene:scene)
                                            VStack(alignment:.leading,spacing:3){
                                                Text(filled ? studio.session.sceneName(scene):"").font(.caption2).lineLimit(1)
                                                if filled {
                                                    Canvas {ctx,size in
                                                        var p=Path()
                                                        for step in 0..<32 {
                                                            let tick=step*studio.session.beats(scene)*4/32
                                                            let hits=(0..<16).filter{n in
                                                                guard let x=studio.session.sequencerStep(pattern:scene,pad:bank*16+n,tick:tick) else{return false}
                                                                return studio.session.patterns[scene][bank*16+n].on(x)
                                                            }.count
                                                            if hits>0 {p.addRect(CGRect(x:CGFloat(step)*size.width/32,y:0,width:1.5,height:min(size.height,CGFloat(hits+1)*3)))}
                                                        }
                                                        ctx.fill(p,with:.color(Paint.clip(bank)))
                                                    }
                                                } else {Spacer(minLength:0)}
                                            }.padding(4).frame(height:h).frame(maxWidth:.infinity).background(filled ? Paint.clip(bank).opacity(0.20):Paint.panel)
                                        }
                                    }.frame(width:max(80,min(180,CGFloat(studio.session.beats(scene))*4)))
                                        .overlay(Rectangle().strokeBorder(active ? Color.white:selected==i ? Color.gray:Paint.line,lineWidth:active ? 2:1))
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            HStack{
                Menu("Add scene",systemImage:"plus"){
                    ForEach(0..<4,id:\.self){s in Button(studio.session.sceneName(s)){studio.editArrangement(scenes+[s]);selected=max(0,scenes.count)}}
                }
                Button("Earlier",systemImage:"arrow.left"){shift(-1)}.disabled(selected<=0 || !scenes.indices.contains(selected))
                Button("Later",systemImage:"arrow.right"){shift(1)}.disabled(selected+1>=scenes.count)
                Button("Duplicate",systemImage:"plus.square.on.square"){guard scenes.indices.contains(selected) else{return};var a=scenes;a.insert(a[selected],at:selected+1);studio.editArrangement(a);selected+=1}.disabled(!scenes.indices.contains(selected))
                Button("Delete",systemImage:"trash"){guard scenes.indices.contains(selected) else{return};var a=scenes;a.remove(at:selected);studio.editArrangement(a);selected=max(0,min(selected,a.count-1))}.disabled(!scenes.indices.contains(selected))
                Spacer(minLength:0)
            }.font(.caption).buttonStyle(.bordered).disabled(studio.playing)
        }.padding(4)
    }
    private func shift(_ offset:Int){
        let next=selected+offset
        guard scenes.indices.contains(selected),scenes.indices.contains(next) else{return}
        var a=scenes;a.swapAt(selected,next);studio.editArrangement(a);selected=next
    }
}

private struct SynthWorkspace:View {
    @ObservedObject var studio:Studio
    private var settings:SynthSettings{studio.session.pads[studio.bank*16].synth ?? SynthSettings()}
    private var loaded:Bool{studio.session.pads[studio.bank*16].synth != nil}
    private func edit(_ change:(inout SynthSettings)->Void) {
        var s=settings;change(&s);studio.configureSynth(bank:studio.bank,settings:s)
    }
    private func knob(_ label:String,_ key:WritableKeyPath<SynthSettings,Double>,_ range:ClosedRange<Double>,_ format:String,log:Bool=false)->some View {
        ParameterKnob(label:label,readout:String(format:format,settings[keyPath:key]),
                      value:Binding(get:{settings[keyPath:key]},set:{v in edit{$0[keyPath:key]=v}}),range:range,logarithmic:log)
    }
    var body:some View {
        VStack(spacing:4) {
            HStack {
                DeskCaption("Light Synth · "+bankLetters[studio.bank])
                Spacer()
                Picker("Bank",selection:Binding(get:{studio.bank},set:studio.selectBank)){
                    ForEach(0..<4,id:\.self){Text(bankLetters[$0]).tag($0)}
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth:180)
                if !loaded {Button("Create synth"){studio.configureSynth(bank:studio.bank)}.buttonStyle(.bordered)}
                else {
                    Picker("Engine",selection:Binding(get:{settings.mode},set:{v in edit{$0.mode=v}})){
                        ForEach(SynthMode.allCases,id:\.self){Text($0.title).tag($0)}
                    }.pickerStyle(.menu).labelsHidden()
                    Toggle("Mono",isOn:Binding(get:{settings.mono},set:{v in edit{$0.mono=v}})).toggleStyle(.button)
                }
            }.font(.caption).disabled(studio.playing)
            if loaded {
                GeometryReader {geo in
                    HStack(spacing:6) {
                        VStack(spacing:3) {
                            Canvas {ctx,size in
                                var path=Path()
                                for i in 0...256 {
                                    let phase=Double(i)/256*2*Double.pi
                                    var x=0.0
                                    if settings.mode == .fm {x=sin(phase+settings.index*sin(settings.ratio*phase))}
                                    else {
                                        for n in 1...8 {
                                            let h=settings.mode == .additive ? settings.harmonics[n-1] :
                                                ((n%2==1 ? 1.0 : -1.0)/Double(n))*(1-settings.morph)+(n%2==1 ? settings.morph/Double(n):0)
                                            x+=h*sin(Double(n)*phase)
                                        }
                                        x/=max(1,settings.mode == .additive ? settings.harmonics.reduce(0){$0+abs($1)}:2)
                                    }
                                    let p=CGPoint(x:CGFloat(i)*size.width/256,y:size.height*(0.5-0.42*x))
                                    if i==0{path.move(to:p)}else{path.addLine(to:p)}
                                }
                                ctx.stroke(path,with:.color(Paint.wave),lineWidth:1.5)
                            }.background(Paint.ground)
                            if settings.mode == .additive {
                                HStack(spacing:4){ForEach(0..<8,id:\.self){i in
                                    VStack(spacing:2){
                                        GeometryReader{g in
                                            ZStack(alignment:.bottom){
                                                Rectangle().fill(Paint.panel)
                                                Rectangle().fill(Color(white:0.65)).frame(height:g.size.height*max(0,settings.harmonics[i]))
                                            }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged{v in
                                                edit{$0.harmonics[i]=min(1,max(0,1-v.location.y/max(1,g.size.height)))}
                                            })
                                        }
                                        Text(String(i+1)).font(.caption2)
                                    }
                                }}.frame(height:min(60,geo.size.height*0.33)).disabled(studio.playing)
                            }
                        }.frame(width:geo.size.width*0.46)
                        ScrollView {
                            LazyVGrid(columns:[GridItem(.adaptive(minimum:66),spacing:4)],spacing:4){
                                if settings.mode == .fm {
                                    knob("Ratio",\.ratio,0.25...16,"%.2f",log:true)
                                    knob("Index",\.index,0...12,"%.2f")
                                } else if settings.mode != .additive {knob("Morph",\.morph,0...1,"%.2f")}
                                knob("Attack",\.attack,0.5...5000,"%.1f ms",log:true)
                                knob("Decay",\.decay,1...5000,"%.0f ms",log:true)
                                knob("Sustain",\.sustain,0...1,"%.2f")
                                knob("Release",\.release,1...5000,"%.0f ms",log:true)
                                knob("Cutoff",\.cutoff,20...18000,"%.0f Hz",log:true)
                                knob("Res",\.resonance,0...1,"%.2f")
                            }
                        }.disabled(studio.playing)
                    }
                }
                HStack(spacing:3) {
                    ForEach(0..<16,id:\.self){i in
                        let n=studio.bank*16+i
                        DrumPad(rowHeight:43,number:n,title:studio.padTitle(n),filled:true,muted:!studio.session.audible(n),selected:studio.pad==n,down:{studio.hit(n)},up:{studio.release(n)})
                    }
                }
            } else {
                Spacer()
                Text("Select an empty bank and create Light Synth.").foregroundStyle(.secondary).font(.caption)
                Spacer()
            }
        }.padding(4)
    }
}
