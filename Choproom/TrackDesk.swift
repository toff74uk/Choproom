import SwiftUI
import UniformTypeIdentifiers
import AVFoundation
import UIKit
import UIKit.UIGestureRecognizerSubclass

struct TrackProjectEntry:Codable,Identifiable {
    let id:String
    var name:String
}
private enum SongPage:String,CaseIterable {case arrange="Song",clips="Jam",edit="Edit",mix="Mix",master="Master",perform="Perform"}
enum SongEdit:String,CaseIterable {
    case source="Sound",notes="Piano Roll",steps="Sequencer",effects="FX"
    static func preferred(for kind:SongTrackKind)->Self {
        switch kind {
        case .drumRack:return .steps
        case .audio:return .source
        case .instrument,.oneShot,.chops:return .notes
        }
    }
    var icon:String {
        switch self {
        case .source:return "waveform"
        case .notes:return "pianokeys"
        case .steps:return "square.grid.3x3.fill"
        case .effects:return "slider.horizontal.3"
        }
    }
    var hint:String? {
        switch self {
        case .notes:return "Draw & resize"
        case .steps:return "Tap steps"
        default:return nil
        }
    }
}

// These are row indices only. Pad strips, note keys and input banks always
// keep their original ascending order, including in the rhythm generator.
enum DrumLaneOrder:String,CaseIterable {
    case bottomFirst,topFirst
    static let preference="lightStudio.drumLaneOrder"
    var keys:[Int]{self == .bottomFirst ? Array((0..<16).reversed()):Array(0..<16)}
    var title:String{self == .bottomFirst ? "Bottom to top":"Top to bottom"}
}
struct DrumLanePicker:View {
    @AppStorage(DrumLaneOrder.preference) private var order:DrumLaneOrder = .bottomFirst
    var body:some View {
        Picker("Drum lane order",selection:$order) {
            ForEach(DrumLaneOrder.allCases,id:\.self){value in
                Label(value.title,systemImage:value == .bottomFirst ? "arrow.up":"arrow.down").tag(value)
            }
        }
    }
}

// Owned by the selected part, independently of which editor is on screen.
// No navigation action writes to the song, starts a preview or moves the transport.
final class PatternFocus:ObservableObject {
    let clipID:UUID?
    @Published var selected=Set<UUID>()
    @Published var tick=0
    @Published var lane:Int
    @Published var octave=4
    @Published var follow=true
    init(clipID:UUID?=nil,kind:SongTrackKind = .instrument) {
        self.clipID=clipID
        lane=kind == .instrument ? 60:0
    }
    func reconcile(_ part:SongClip) {
        selected.formIntersection(part.notes.map(\.id))
        tick=min(max(0,part.length-1),max(0,tick))
    }
    func revealSelection(in part:SongClip) {
        guard let note=part.notes.filter({selected.contains($0.id)}).min(by:{$0.tick<$1.tick}) else{return}
        lane=note.key;tick=note.tick;follow=false
    }
    func visibleTick(length:Int,playhead:Double?)->Int {
        let target=follow ? (playhead.map{Int($0)} ?? tick):tick
        return min(max(0,length-1),max(0,target))
    }
}

private struct EditorGuide:View {
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            List {
                Section("Two views of the same part") {
                    Label("Piano Roll",systemImage:SongEdit.notes.icon).font(.headline)
                    Text("Tap an empty space to draw a note. Drag its end to resize it, or box-select several notes to adjust their timing together. Direct edits update the part immediately.")
                    Label("Sequencer",systemImage:SongEdit.steps.icon).font(.headline)
                    Text("Tap steps to add or remove hits. Try a rhythm, arpeggio or lane cycle. Your first change creates a draft.")
                }
                Section("When Draft is shown") {
                    Text("Both views edit the draft. Preview it, then tap Commit to keep it or Discard to restore the saved part. Commit before recording, exporting, changing songs or quitting.")
                }
                Section("Drum lane order") {
                    DrumLanePicker().pickerStyle(.inline).labelsHidden()
                    Text("Pad 1 starts at the bottom by default. Reversing the rows changes both editors and leaves the kit and MIDI notes in place.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.navigationTitle("Editing a part").navigationBarTitleDisplayMode(.inline)
                .toolbar{Button("Done"){dismiss()}}
        }
    }
}

// Keep the same single control row on smaller phones and iPad.
struct PatternToolbar<Content:View>:View {
    @ViewBuilder let content:()->Content
    var body:some View {
        GeometryReader{geo in
            ScrollView(.horizontal,showsIndicators:false){
                HStack(spacing:4){content()}.frame(minWidth:geo.size.width,minHeight:34)
            }.scrollBounceBehavior(.basedOnSize,axes:.horizontal)
        }.frame(height:34)
    }
}

struct DraftPreviewButton:View {
    @ObservedObject var studio:Studio
    let clipID:UUID
    var body:some View {
        if studio.isInPlayback(clipID) && (studio.stepPreviewID==clipID || studio.stepDraft(clipID)==nil){
            Button("Stop",systemImage:"stop.fill"){studio.stopTrackSong()}
                .buttonStyle(FXButtonStyle(active:true)).accessibilityLabel("Stop playback")
        }else{
            Button("Preview",systemImage:"play.fill"){studio.previewSteps(clipID)}
                .buttonStyle(FXButtonStyle()).disabled(!studio.canEditSteps)
        }
    }
}

struct PatternDraftControls:View {
    @ObservedObject var studio:Studio
    let clipID:UUID
    let resolved:()->Void
    @State private var confirmDiscard=false
    var body:some View {
        HStack(spacing:4) {
            Text("DRAFT").font(.system(size:10,weight:.bold)).foregroundStyle(Paint.wave)
                .accessibilityLabel("Uncommitted draft shared by both editors")
            Button("Commit",systemImage:"checkmark"){
                if studio.commitSteps(clipID){resolved()}
            }.buttonStyle(FXButtonStyle(active:true))
            Button("Discard"){confirmDiscard=true}.buttonStyle(FXButtonStyle())
                .confirmationDialog("Discard edits from both views of this part?",isPresented:$confirmDiscard,titleVisibility:.visible){
                    Button("Discard draft",role:.destructive){studio.discardSteps(clipID);resolved()}
                    Button("Cancel",role:.cancel){}
                }
        }.fixedSize(horizontal:true,vertical:false).disabled(!studio.canEditSteps)
    }
}
private struct BusChoice:Identifiable{let id:UUID}
private struct RackPadChoice:Identifiable{let id:Int}

struct TrackDesk:View {
    @ObservedObject var studio:Studio
    var projectName="Untitled"
    var projects:[TrackProjectEntry]=[]
    var currentProject="main"
    var switchProject:(String)->Void={_ in}
    var newProject:(String)->Void={_ in}
    @State private var page=SongPage.arrange
    @State private var editor=SongEdit.source
    @State private var editOrigin=SongPage.arrange
    @State private var rackPad=0
    @State private var rackMixer=false
    @State private var rackSampleEditing=false
    @State private var factoryRackChoice:FactorySoundPack?
    @State private var confirmFactoryRack=false
    @State private var rackFX:RackPadChoice?
    @State private var importPad=0
    @State private var selectedTrack:UUID?
    @State private var focus=PatternFocus()
    @State private var showEditorGuide=false
    private var selectedClip:UUID? {
        get{focus.clipID}
        nonmutating set{
            guard newValue != focus.clipID else{return}
            focus=PatternFocus(clipID:newValue,kind:track?.kind ?? .instrument)
        }
    }
    @State private var cursor=0
    @State private var barWidth=88.0
    @State private var launcher:[UUID:UUID]=[:]
    @State private var copied:UUID?
    @State private var addTrack=false
    @State private var liveKeys=false
    @State private var importer=false
    @State private var importTrack:UUID?
    @State private var library=false
    @State private var share=false
    @State private var midi=false
    @State private var newSong=false
    @State private var newName=""
    @State private var rename=false
    @State private var trackName=""
    @State private var deleteTrack=false
    @State private var deleteClip=false
    @State private var deleteClipID:UUID?
    @State private var busBuilder=false
    @State private var busName="Drums"
    @State private var busMembers:Set<Int>=[]
    @State private var busFX:BusChoice?
    @State private var splitPoint=8
    @State private var splitDialog=false
    private var song:TrackSong{studio.song}
    private var track:SongTrack?{selectedTrack.flatMap{song.track($0)}}
    private var clip:SongClip?{selectedClip.flatMap{song.clip($0)}}
    private var launchIDs:[UUID]{song.tracks.compactMap{launcher[$0.id]}.filter{song.clip($0) != nil}}
    var body:some View {
        dialogs
    }
    private var workspace: some View {
        VStack(spacing:0) {
            transport.padding(.horizontal,8).frame(height:42).background(Paint.panel)
            Divider()
            Group {
                switch page {
                case .arrange:arrangement
                case .clips:clipsPage
                case .edit:editPage
                case .mix:mixer
                case .master:EffectsView(studio:studio)
                case .perform:PerformDesk(studio:studio,selectTrack:{select($0)})
                }
            }.padding(5).frame(maxWidth:.infinity,maxHeight:.infinity)
            Divider()
            HStack(spacing:1){
                ForEach(SongPage.allCases,id:\.self){p in
                    Button{
                        if p == .edit && page != .edit,let tr=track {openEditor(tr)}
                        else{page=p}
                    }label:{
                        Text(p.rawValue.uppercased()).font(.system(size:11,weight:.semibold))
                            .frame(maxWidth:.infinity,maxHeight:.infinity)
                            .background(page==p ? Paint.raised:Paint.panel)
                            .overlay(alignment:.top){Rectangle().fill(page==p ? Color.white:Color.clear).frame(height:2)}
                    }.buttonStyle(.plain).accessibilityAddTraits(page==p ? .isSelected:[])
                }
            }.frame(height:32)
        }.background(Paint.ground.ignoresSafeArea())
        .tint(.gray).buttonBorderShape(.roundedRectangle(radius:3))
        .disabled(!studio.ready || studio.busy)
        .overlay{if studio.busy{ProgressView("Preparing audio…").padding(16).background(.regularMaterial,in:RoundedRectangle(cornerRadius:6))}}
        .task{
            while !Task.isCancelled {
                studio.refreshTrackPosition()
                if studio.ready && selectedTrack==nil,let first=song.tracks.first {select(first.id)}
                try? await Task.sleep(for:.milliseconds(100))
            }
        }
        .onChange(of:rackMixer){_,active in if !active{studio.midiLearning=false}}
        .onChange(of:page){old,p in
            if p == .edit && old != .edit {editOrigin=old}
            studio.midiLearning=false
            cr_monitor_peaks(studio.sound.core,p == .mix || p == .master || p == .edit)
        }
        .onDisappear{cr_monitor_peaks(studio.sound.core,false)}
        .onChange(of:studio.exportURL) { _, url in
            if url != nil { share = true }
        }
    }
    private var transportRecordTarget:UUID? {
        guard let tr=track,tr.kind != .audio else{return nil}
        if studio.playing{return studio.recordablePart(track:tr.id,preferred:selectedClip)}
        if page == .clips {
            return studio.recordablePart(track:tr.id,preferred:selectedClip,jam:launchIDs) ?? clip?.id
        }
        return studio.recordablePart(track:tr.id,preferred:selectedClip)
    }
    private func toggleTransportRecord() {
        if studio.trackRecording != nil{studio.finishLiveRecording();return}
        guard let target=transportRecordTarget else{return}
        if studio.playing{studio.armLiveRecording(target)}
        else if page == .clips {
            var ids=launchIDs.filter{song.clip($0)?.track != track?.id}
            ids.append(target);studio.playTrackSong(launch:ids,record:target)
        }else{studio.playTrackSong(record:target)}
    }
    private var liveKeyboardSheet:some View {
        VStack(spacing:8){
            HStack{
                Text(track?.name ?? "Keys").font(.headline)
                Spacer()
                Button(studio.trackRecording == nil ? "Record":"Keep take",systemImage:"record.circle"){toggleTransportRecord()}
                    .buttonStyle(FXButtonStyle(active:studio.trackRecording != nil))
                    .disabled(studio.trackRecording == nil && transportRecordTarget == nil)
                Button("Done"){liveKeys=false}.buttonStyle(FXButtonStyle())
            }
            if let tr=track,tr.kind == .instrument {
                SynthPerformanceKeyboard(studio:studio,track:tr,settings:studio.session.pads[tr.strip].synth ?? SynthSettings.productionInit,height:112)
                Text(studio.trackRecording == nil ? "Play along with the song" : "Recording · new notes kept in the active parts")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(12).presentationDetents([.medium,.large])
    }
    private var sheetWorkspace: some View {
        workspace
        .sheet(isPresented:$share,onDismiss:{
            if let url=studio.exportURL{try? FileManager.default.removeItem(at:url.deletingLastPathComponent())};studio.exportURL=nil
        }){if let url=studio.exportURL{ShareFile(url:url)}}
        .sheet(isPresented:$midi){MIDISettings(studio:studio)}
        .sheet(isPresented:$showEditorGuide){EditorGuide()}
        .sheet(isPresented:$liveKeys){liveKeyboardSheet}
        .sheet(isPresented:$addTrack){trackPicker}
        .sheet(isPresented:$library){sampleLibrary}
        .sheet(isPresented:$busBuilder){busPicker}
        .sheet(item:$busFX){choice in
            busEffectsSheet(choice)
        }
        .sheet(item:$rackFX){choice in
            NavigationStack {
                EffectsView(studio:studio,pad:choice.id).padding(5)
                    .navigationTitle(studio.padTitle(choice.id)).navigationBarTitleDisplayMode(.inline)
                    .toolbar{Button("Done"){rackFX=nil}}
            }
        }
    }
    private func busEffectsSheet(_ choice: BusChoice) -> some View {
        let name = studio.session.groups?.first(where: { $0.id == choice.id })?.name ?? "Bus effects"
        return NavigationStack {
            EffectsView(studio:studio,busID:choice.id).padding(5)
            .navigationTitle(name)
            .toolbar { Button("Done") { busFX = nil } }
        }
    }
    private var importWorkspace: some View {
        sheetWorkspace.sheet(isPresented:$importer) {
            SampleImportBrowser { staged in
                let target=importTrack,key=importPad
                importer=false
                guard let target else{try? FileManager.default.removeItem(at:staged.deletingLastPathComponent());return}
                Task {
                    defer{try? FileManager.default.removeItem(at:staged.deletingLastPathComponent())}
                    await studio.importSongSample(staged,to:target,padKey:key)
                    select(target)
                    if song.track(target)?.kind == .audio,let last=song.clips(for:target).last{selectedClip=last.id}
                }
            }
        }
    }
    private var alertWorkspace: some View {
        importWorkspace
        .alert("Light Studio",isPresented:Binding(get:{studio.message != nil},set:{if !$0{studio.message=nil}})){
            Button("OK"){studio.message=nil}
        }message:{Text(studio.message ?? "")}
        .alert("New song",isPresented:$newSong){
            TextField("Song name",text:$newName)
            Button("Create"){studio.suspend();newProject(newName)}
            Button("Cancel",role:.cancel){}
        }
        .alert("Rename track",isPresented:$rename){
            TextField("Name",text:$trackName)
            Button("Save"){if let id=selectedTrack{studio.renameSongTrack(id,trackName)}}
            Button("Cancel",role:.cancel){}
        }
    }
    private var dialogs: some View {
        alertWorkspace
        .confirmationDialog("Delete this track and its parts?",isPresented:$deleteTrack,titleVisibility:.visible){
            Button("Delete track",role:.destructive){if let id=selectedTrack{studio.deleteSongTrack(id);selectedTrack=nil;selectedClip=nil}}
        }
        .confirmationDialog("Delete part?",isPresented:$deleteClip,titleVisibility:.visible,presenting:deleteClipID.flatMap{song.clip($0)}){target in
            Button(target.position == nil ? "Delete part":"Delete from Jam and Song",role:.destructive){
                if studio.deleteSongClip(target.id) {
                    if selectedClip==target.id {selectedClip=nil}
                    if copied==target.id {copied=nil}
                    launcher=launcher.filter{$0.value != target.id}
                }
                deleteClipID=nil
            }
            Button("Cancel",role:.cancel){deleteClipID=nil}
        }message:{target in
            Text(target.position == nil ?
                 "Delete “"+target.name+"” and its notes? The track and its samples will remain." :
                 "“"+target.name+"” is shared by Jam and Song. Deleting it removes it from both views. The track and its samples will remain.")
        }
        .sheet(isPresented:$splitDialog){
            NavigationStack{
                if let c=clip,c.length>1 {
                    Form{
                        Stepper("Split at tick "+String(splitPoint+1),value:$splitPoint,in:1...max(1,c.length-1))
                        Button("Split"){if let new=studio.splitSongClip(c.id,at:splitPoint){selectedClip=new};splitDialog=false}
                    }.navigationTitle("Split part").toolbar{Button("Cancel"){splitDialog=false}}
                }
            }.presentationDetents([.medium])
        }
    }
    private func select(_ id:UUID,clip:UUID?=nil){
        if selectedTrack != id{selectedClip=nil;rackPad=0;rackMixer=false;rackSampleEditing=false}
        selectedTrack=id;studio.selectSongTrack(id)
        if let clip{selectedClip=clip;if let at=song.clip(clip)?.position{cursor=at}}
    }
    private func requestClipDeletion(_ id:UUID) {
        guard !studio.playing,song.clip(id) != nil else{return}
        deleteClipID=id;deleteClip=true
    }
    private func clipDeleteButton(_ target:SongClip?)->some View {
        Button {
            if let target{requestClipDeletion(target.id)}
        } label: {
            Label("Delete part",systemImage:"trash").foregroundStyle(target != nil ? Color.red:Color.secondary)
        }.buttonStyle(FXButtonStyle())
            .disabled(target==nil || studio.playing)
            .accessibilityLabel("Delete selected part")
    }
    private func open(_ c:SongClip){
        guard let tr=song.track(c.track) else{return}
        select(c.track,clip:c.id)
        editor=SongEdit.preferred(for:tr.kind)
        page = .edit
    }
    private func openEditor(_ tr:SongTrack) {
        let parts=song.clips(for:tr.id)
        if let c=clip,c.track==tr.id {open(c);return}
        if let playing=parts.first(where:{studio.stepPlayhead($0.id) != nil}){open(playing);return}
        if let only=parts.first,parts.count==1 {open(only);return}
        select(tr.id)
        editor=parts.isEmpty ? .source:SongEdit.preferred(for:tr.kind)
        page = .edit
    }
    private func openChops(_ c:SongClip) {
        select(c.track,clip:c.id);editor = .source;page = .edit
    }
    private func makeClip(_ id:UUID,length:Int=16,at:Int?=nil,library:Bool=false,jamSlot:Int?=nil){
        if let result=studio.createSongClip(track:id,length:length,position:at,library:library,jamSlot:jamSlot){
            select(id,clip:result)
            if let t=song.track(id),t.kind != .audio{editor=SongEdit.preferred(for:t.kind);page = .edit}
        }
    }
    private var cycleLabel:String {
        guard let range=studio.cycleRange else{return "Cycle off"}
        return "Cycle · \(range.lowerBound+1)–\(range.upperBound)"
    }
    private var cycleMenu:some View {
        Menu {
            Button("Off"){studio.setCycle(nil)}
            Button("Whole song"){studio.setCycle(0..<song.endTick)}.disabled(song.endTick==0)
            if let c=clip,let start=c.position{
                Button("Across selected part"){studio.setCycle(start..<(start+c.length))}
            }
            ForEach([1,2,4,8,16],id:\.self){bars in
                Button("\(bars) bar\(bars==1 ? "":"s") from cursor"){
                    if cursor<song.endTick {studio.setCycle(cursor..<min(song.endTick,cursor+bars*16))}
                }.disabled(cursor>=song.endTick)
            }
        }label:{Label(cycleLabel,systemImage:"repeat")}
        .disabled(studio.playing || studio.preparingStretch)
    }
    private var captureMenu:some View {
        Menu {
            ForEach(song.clips.filter{studio.recentMIDICount(for:$0.id)>0}){part in
                Button((song.track(part.track)?.name ?? "Track")+" · "+part.name+" (\(studio.recentMIDICount(for:part.id)))"){
                    if studio.captureRecentMIDI(part.id){select(part.track,clip:part.id)}
                }
            }
            Divider()
            Button("Clear recent notes",role:.destructive){studio.clearRecentMIDI()}
        }label:{Label("Capture MIDI (\(studio.recentMIDICount))",systemImage:"clock.arrow.circlepath")}
        .disabled(studio.recentMIDICount==0 || studio.trackRecording != nil)
    }
    private var transportOptions:some View {
        Menu {
            cycleMenu
            Toggle("Metronome",isOn:Binding(get:{studio.clickEnabled},set:{studio.setClick($0)}))
            Menu("Click level · \(Int(studio.clickVolume*100))%"){
                ForEach([10,25,50,75,100],id:\.self){v in Button("\(v)%"){studio.setClick(true,volume:Double(v)/100)}}
            }
            Toggle("One-bar count-in",isOn:$studio.countIn)
            Picker("Record grid",selection:$studio.recordGrid){
                ForEach([StepRate.sixteenth,.eighth,.quarter]){grid in Text(grid.title).tag(grid)}
            }
            Toggle("Keep timing ±60 ms",isOn:$studio.preserveRecordTiming)
            captureMenu
        }label:{
            HStack(spacing:3){
                Image(systemName:"metronome").foregroundStyle(studio.clickEnabled ? Paint.gold:Color.secondary)
                if studio.cycleRange != nil {Image(systemName:"repeat").foregroundStyle(Paint.wave)}
                Image(systemName:"chevron.down").font(.system(size:8))
            }.frame(minWidth:36,minHeight:34)
        }.buttonStyle(.plain).accessibilityLabel("Cycle, metronome, recording and MIDI capture")
    }
    private var transport:some View {
        HStack(spacing:6){
            Menu{
                Button("New song",systemImage:"plus"){newName="";newSong=true}.disabled(studio.playing)
                ForEach(projects){p in
                    Button{studio.suspend();switchProject(p.id)}label:{Label(p.name,systemImage:p.id==currentProject ? "checkmark":"folder")}.disabled(studio.playing)
                }
                Divider()
                Menu("Settings",systemImage:"gearshape"){
                    DrumLanePicker().pickerStyle(.menu)
                    Button("Editor guide",systemImage:"questionmark.circle"){showEditorGuide=true}
                }
                Button("MIDI settings",systemImage:"pianokeys"){midi=true}
                Button("Export song WAV",systemImage:"square.and.arrow.up"){Task{await studio.exportTrackSong()}}.disabled(song.endTick==0)
            }label:{HStack(spacing:5){Image(systemName:"line.3.horizontal");Text(projectName).font(.system(size:12,weight:.semibold)).lineLimit(1)}.frame(minHeight:36)}
                .disabled(studio.preparingStretch)
            Spacer(minLength:4)
            Button{
                studio.stopTrackSong()
            }label:{
                Image(systemName:"stop.fill").font(.system(size:18,weight:.semibold))
                    .foregroundStyle(studio.playing || studio.preparingStretch ? Color.red:Color.secondary)
                    .frame(width:48,height:38).background(Paint.raised,in:RoundedRectangle(cornerRadius:4))
            }.buttonStyle(.plain).accessibilityLabel("Stop song")
            Button{
                if !studio.playing {
                    if page == .clips {if !launchIDs.isEmpty {studio.playTrackSong(launch:launchIDs)}}
                    else if page == .edit,let c=clip,studio.stepDraft(c.id) != nil {studio.previewSteps(c.id)}
                    else if studio.cycleRange != nil {studio.playTrackSong()}
                    else if page == .edit,let c=clip {
                        if editor == .steps{studio.previewSteps(c.id)}else{studio.playTrackSong(launch:[c.id])}
                    }
                    else {studio.playTrackSong()}
                }
            }label:{Image(systemName:"play.fill").foregroundStyle(studio.playing ? Color.white:Color.secondary)}
                .buttonStyle(ConsoleKey()).accessibilityLabel(page == .clips ? "Play selected parts" : page == .edit && clip != nil ? "Preview part" : "Play song")
                .disabled(studio.preparingStretch || (page == .clips && launchIDs.isEmpty))
            Button(action:toggleTransportRecord){
                Image(systemName:studio.trackRecording == nil ? "record.circle":"record.circle.fill")
                    .font(.system(size:21)).foregroundStyle(studio.trackRecording == nil ? Color.secondary:Color.red)
                    .frame(width:34,height:34)
            }.buttonStyle(.plain).accessibilityLabel(studio.trackRecording == nil ? "Record notes":"Keep recorded notes")
                .disabled(studio.preparingStretch || (studio.trackRecording == nil && transportRecordTarget == nil))
            if track?.kind == .instrument {
                Button{liveKeys=true}label:{Image(systemName:"pianokeys").frame(width:34,height:34)}
                    .buttonStyle(.plain).accessibilityLabel("Play keys")
            }
            transportOptions
            Text(studio.preparingStretch ? "HQ…" : studio.previewingDraft ? "DRAFT" : studio.playing ? (studio.jamPlayback ? "JAM":"SONG") : page == .clips ? "JAM" : page == .edit && clip != nil ? "PART" : "SONG")
                .font(.system(size:9,weight:.semibold)).foregroundStyle(.secondary)
            TimelineView(.periodic(from:.now,by:0.08)){_ in
                let tick=Int(studio.trackPlayhead)
                Text(studio.beatsBeforeRecording.map{"IN  "+String($0)} ?? String(format:"%03d.%d.%d",tick/16+1,tick/4%4+1,tick%4+1))
                    .font(.system(size:12,weight:.medium,design:.monospaced)).frame(minWidth:72)
            }
            Menu{
                Stepper("Tempo "+String(Int(studio.session.tempo)),value:Binding(get:{studio.session.tempo},set:{studio.clock(tempo:$0)}),in:40...240,step:1)
                ForEach([90,100,110,120,124,128,140],id:\.self){b in Button("\(b) BPM"){studio.clock(tempo:Double(b))}}
            }label:{Text("\(Int(studio.session.tempo)) BPM").font(.caption.monospacedDigit()).frame(minHeight:36)}.disabled(studio.preparingStretch || studio.trackRecording != nil)
            Spacer(minLength:4)
            Button{addTrack=true}label:{Label("Track",systemImage:"plus").font(.caption.bold()).padding(7).background(Paint.raised)}
                .buttonStyle(.plain).disabled(studio.playing).accessibilityLabel("Add track")
        }
    }
    private var empty:some View{
        VStack(spacing:9){
            Image(systemName:"plus.square.on.square").font(.system(size:32,weight:.light)).foregroundStyle(.secondary)
            Text("Your song starts here").font(.headline)
            Text("Add an instrument, one shot, chops or audio track.").font(.caption).foregroundStyle(.secondary)
            Button("Add track",systemImage:"plus"){addTrack=true}.buttonStyle(.borderedProminent).tint(Paint.raised)
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    private var arrangement:some View {
        VStack(spacing:4){
            HStack{
                DeskCaption("Song · timeline")
                Text("\(song.tracks.count) tracks · \((song.endTick+15)/16) bars").font(.caption2).foregroundStyle(.secondary)
                Spacer(minLength:3)
                Text("Hold to move · drag edge to resize").font(.system(size:10)).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength:3)
                Button{barWidth=max(40,barWidth/1.5)}label:{Image(systemName:"minus.magnifyingglass")}
                Button{barWidth=min(240,barWidth*1.5)}label:{Image(systemName:"plus.magnifyingglass")}
                Button("Export",systemImage:"square.and.arrow.up"){Task{await studio.exportTrackSong()}}.disabled(song.endTick==0 || studio.playing)
            }.font(.caption).buttonStyle(.bordered).frame(minHeight:30)
            if song.tracks.isEmpty{empty}
            else{
                GeometryReader{geo in
                    let labelWidth=118.0,rowHeight=54.0
                    let bars=max(8,max((song.endTick+15)/16+4,Int(ceil(max(1,geo.size.width-labelWidth)/barWidth))))
                    let width=Double(bars)*barWidth
                    ScrollView([.horizontal,.vertical]){
                        VStack(alignment:.leading,spacing:2){
                            HStack(spacing:2){
                                Text("TRACK").font(.caption2.bold()).foregroundStyle(.secondary).frame(width:labelWidth,height:24,alignment:.leading)
                                Canvas{ctx,size in
                                    let font=Font.system(size:10,design:.monospaced)
                                    for bar in 0..<bars {
                                        ctx.draw(Text(String(bar+1)).font(font).foregroundStyle(.secondary),at:CGPoint(x:Double(bar)*barWidth+4,y:12),anchor:.leading)
                                    }
                                }.frame(width:width,height:24).background(Paint.panel)
                            }
                            ForEach(song.tracks){tr in
                                HStack(spacing:2){
                                    trackHeader(tr).frame(width:labelWidth,height:rowHeight)
                                    ZStack(alignment:.topLeading){
                                        Canvas{ctx,size in
                                            ctx.fill(Path(CGRect(origin:.zero,size:size)),with:.color(Paint.panel.opacity(0.6)))
                                            var grid=Path()
                                            for tick in 0...bars*4{
                                                let x=Double(tick)*barWidth/4
                                                grid.move(to:CGPoint(x:x,y:0));grid.addLine(to:CGPoint(x:x,y:rowHeight))
                                            }
                                            ctx.stroke(grid,with:.color(Paint.line),lineWidth:0.7)
                                        }.contentShape(Rectangle())
                                         .gesture(SpatialTapGesture().onEnded{g in
                                             select(tr.id);selectedClip=nil;cursor=max(0,Int(g.location.x/barWidth)*16)
                                         })
                                         .simultaneousGesture(SpatialTapGesture(count:2).onEnded{g in
                                             guard !studio.playing else{return}
                                             select(tr.id);cursor=max(0,Int(g.location.x/barWidth)*16)
                                             makeClip(tr.id,at:cursor)
                                         })
                                        ForEach(song.clips(for:tr.id).filter{$0.position != nil}){c in
                                            TimelineClipTile(clip:c,track:tr,project:studio.session,song:song,
                                                tickWidth:barWidth/16,height:rowHeight,selected:selectedClip==c.id,
                                                locked:studio.playing || studio.preparingStretch,select:{select(tr.id,clip:c.id)},open:{open(c)},
                                                move:{at in
                                                    studio.changeSong{try $0.move(c.id,to:at)}
                                                    if let actual=studio.song.clip(c.id)?.position{cursor=actual}
                                                },resize:{length in studio.resizeSongClip(c.id,length:length)},
                                                delete:{requestClipDeletion(c.id)})
                                                .offset(x:Double(c.position ?? 0)*barWidth/16)
                                                .zIndex(selectedClip==c.id ? 2:0)
                                        }
                                        if studio.playing && page == .arrange {
                                            TimelineView(.periodic(from:.now,by:0.05)){_ in
                                                Rectangle().fill(Color.white).frame(width:1,height:rowHeight)
                                                    .offset(x:studio.trackPlayhead*barWidth/16)
                                            }.frame(width:1,height:rowHeight).allowsHitTesting(false)
                                        }else if selectedTrack==tr.id{
                                            Rectangle().fill(Color.white.opacity(0.5)).frame(width:1,height:rowHeight)
                                                .offset(x:Double(cursor)*barWidth/16).allowsHitTesting(false)
                                        }
                                    }.frame(width:width,height:rowHeight).clipped()
                                }
                            }
                            Button{addTrack=true}label:{Label("Add track",systemImage:"plus").frame(width:labelWidth,height:34,alignment:.leading)}.buttonStyle(.plain).disabled(studio.playing)
                        }
                    }
                }
                clipTools
            }
        }
    }
    private func trackHeader(_ tr:SongTrack)->some View {
        let p=studio.session.pads[tr.strip]
        return VStack(alignment:.leading,spacing:3){
            Button{select(tr.id)}label:{
                HStack(spacing:4){Image(systemName:tr.kind.icon).font(.caption2);Text(tr.name).font(.caption.bold()).lineLimit(1);Spacer(minLength:0)}
            }.buttonStyle(.plain)
            HStack(spacing:5){
                if let bus=tr.rackBus,let group=studio.session.groups?.first(where:{$0.id==bus}) {
                    Button("M"){var g=group;g.mute.toggle();studio.setGroup(g)}.foregroundStyle(group.mute ? Color.white:Color.secondary)
                    Button("S"){var g=group;g.solo.toggle();studio.setGroup(g)}.foregroundStyle(group.solo ? Color.white:Color.secondary)
                } else {
                    Button("M"){studio.mixPad(tr.strip,\.mute,!p.mute)}.foregroundStyle(p.mute ? Color.white:Color.secondary)
                    Button("S"){studio.mixPad(tr.strip,\.solo,p.solo != true)}.foregroundStyle(p.solo == true ? Color.white:Color.secondary)
                }
                Spacer(minLength:0)
                Button("FX"){select(tr.id);editor = .effects;page = .edit}
            }.font(.system(size:10,weight:.semibold)).buttonStyle(.plain)
        }.padding(6).background(selectedTrack==tr.id ? Paint.raised:Paint.panel)
            .contextMenu{
                Button("Edit sound"){select(tr.id);editor = .source;page = .edit}
                Button("Rename"){select(tr.id);trackName=tr.name;rename=true}
                Button("Delete track",role:.destructive){select(tr.id);deleteTrack=true}
            }
    }
    private var clipTools:some View {
        HStack(spacing:4) {
            clipDeleteButton(clip)
            ScrollView(.horizontal,showsIndicators:false){
            HStack(spacing:5){
                cycleMenu
                Menu("Part",systemImage:"plus"){
                    ForEach([1,2,4,8,16],id:\.self){bars in
                        Button("\(bars) bar"+(bars==1 ? "":"s")){if let id=selectedTrack{makeClip(id,length:bars*16,at:cursor)}}
                    }
                }.disabled(track==nil || studio.playing)
                Button("Edit",systemImage:"pencil"){if let tr=track{openEditor(tr)}}.disabled(track==nil)
                Button("Copy",systemImage:"document.on.document"){copied=selectedClip}.disabled(clip==nil || studio.playing)
                Button("Paste",systemImage:"clipboard"){
                    if let id=copied,let c=song.clip(id){
                        studio.changeSong{draft in let new=try draft.duplicate(id,at:cursor);selectedClip=new}
                        select(c.track,clip:selectedClip)
                    }
                }.disabled(studio.playing || copied==nil || song.clip(copied ?? UUID())?.track != selectedTrack)
                Button("Duplicate",systemImage:"plus.square.on.square"){if let id=selectedClip,let new=studio.duplicateSongClip(id){selectedClip=new}}.disabled(clip==nil || studio.playing)
                Button("Split",systemImage:"scissors"){if let c=clip,c.length>1{splitPoint=c.length/2;splitDialog=true}}.disabled(studio.playing || (clip?.length ?? 0)<2)
                Menu("Length"){
                    ForEach([1,2,4,8,16,32],id:\.self){b in Button("\(b) bars"){if let id=selectedClip{studio.resizeSongClip(id,length:b*16)}}}
                }.disabled(clip==nil || studio.playing)
            }.font(.caption).buttonStyle(.bordered)
            }.frame(maxWidth:.infinity)
        }.frame(height:34)
    }
    private var clipsPage:some View {
        VStack(spacing:4) {
            HStack(spacing:5) {
                DeskCaption("Jam · live performance")
                Text(studio.playing ? "Tap to switch parts":"Tap to select · hold to move").font(.system(size:10)).foregroundStyle(.secondary)
                Spacer(minLength:0)
                Button(studio.playing || studio.preparingStretch ? "Stop":"Play",systemImage:studio.playing || studio.preparingStretch ? "stop.fill":"play.fill") {
                    if studio.playing || studio.preparingStretch {studio.stopTrackSong()} else {studio.playTrackSong(launch:launchIDs)}
                }.buttonStyle(FXButtonStyle()).disabled(!studio.playing && !studio.preparingStretch && launchIDs.isEmpty)
                Button(clip?.position == nil ? "Add to Song":"Show in Song",systemImage:"arrow.right") {
                    if let c=clip {
                        if c.position==nil {studio.placeSongClip(c.id)}
                        if let placed=song.clip(c.id),let at=placed.position {select(placed.track,clip:placed.id);cursor=at;page = .arrange}
                    }
                }.buttonStyle(FXButtonStyle()).disabled(clip==nil || studio.playing)
            }
            if song.tracks.isEmpty {empty}
            else {
                let slots=Dictionary(uniqueKeysWithValues:song.tracks.map{($0.id,song.jamSlots(for:$0.id))})
                let lastRow=slots.values.compactMap{$0.keys.max()}.max() ?? -1
                let rows=min(TrackSong.maxClips,max(4,lastRow+2))
                ScrollView([.horizontal,.vertical]) {
                    LazyVStack(alignment:.leading,spacing:3) {
                        HStack(spacing:4) {
                            Text("SET").font(.caption2.bold()).frame(width:60)
                            ForEach(song.tracks) {tr in
                                Button{select(tr.id)}label:{
                                    Label(tr.name,systemImage:tr.kind.icon).font(.system(size:11,weight:.semibold))
                                        .lineLimit(1).frame(width:122,height:26).background(Paint.raised)
                                }.buttonStyle(.plain)
                            }
                        }
                        ForEach(0..<rows,id:\.self) {row in
                            HStack(spacing:4) {
                                Button {
                                    guard studio.trackRecording==nil else{return}
                                    launcher=[:]
                                    for tr in song.tracks {
                                        if let c=slots[tr.id]?[row] {launcher[tr.id]=c.id}
                                    }
                                    if !launchIDs.isEmpty {studio.launchJam(launchIDs)}
                                } label: {
                                    Label(String(row+1),systemImage:"play.fill").font(.caption2.bold())
                                        .frame(width:60,height:49).background(Paint.raised)
                                }.buttonStyle(.plain).accessibilityLabel("Play set \(row+1)").disabled(studio.trackRecording != nil || !song.tracks.contains{slots[$0.id]?[row] != nil})
                                ForEach(song.tracks) {tr in
                                    if let c=slots[tr.id]?[row] {
                                        jamTile(c,tr,row:row,rows:rows,slots:slots[tr.id] ?? [:])
                                            .zIndex(selectedClip==c.id ? 2:0)
                                    }
                                    else {
                                        Button{select(tr.id);makeClip(tr.id,library:true,jamSlot:row)}label:{
                                            Image(systemName:"plus").font(.system(size:16,weight:.medium))
                                                .foregroundStyle(.secondary).frame(width:122,height:49)
                                                .background(Paint.panel)
                                                .overlay{Rectangle().strokeBorder(Paint.line)}
                                        }.buttonStyle(.plain)
                                            .disabled(studio.playing || song.clips.count>=TrackSong.maxClips)
                                            .accessibilityLabel("New \(tr.name) part, set \(row+1)")
                                    }
                                }
                            }.zIndex(clip.map{c in slots[c.track]?[row]?.id == c.id ? 2.0:0.0} ?? 0)
                        }
                    }
                }
                HStack(spacing:5) {
                    Button("Edit selected",systemImage:"pencil"){if let c=clip{open(c)}}.buttonStyle(FXButtonStyle()).disabled(clip==nil)
                    if let c=clip,song.track(c.track)?.kind == .chops {
                        Button("Edit chops",systemImage:"scissors"){openChops(c)}.buttonStyle(FXButtonStyle())
                    }
                    if let c=clip {
                        Menu("Part",systemImage:"ellipsis.circle"){
                            Button("Duplicate part"){if let id=studio.duplicateSongClip(c.id){select(c.track,clip:id)}}.disabled(studio.playing)
                            if let row=song.jamSlots(for:c.track).first(where:{$0.value.id==c.id})?.key {
                                Button("Move up"){moveJam(c,to:row-1)}.disabled(studio.playing || row==0)
                                Button("Move down"){moveJam(c,to:row+1)}.disabled(studio.playing || row>=TrackSong.maxClips-1)
                            }
                        }.buttonStyle(FXButtonStyle())
                    }
                    clipDeleteButton(clip)
                    if let c=clip,c.position != nil {
                        Text("In Song · bar "+String((c.position ?? 0)/16+1)).font(.caption2).foregroundStyle(.secondary)
                    } else {Text("Shared parts · no duplicate needed").font(.caption2).foregroundStyle(.secondary)}
                    Spacer(minLength:0)
                    TimelineView(.periodic(from:.now,by:0.2)){_ in
                        Text(studio.preparingStretch ? "Preparing HQ audio" : cr_timeline_pending(studio.sound.core) ? "Queued · next bar" : studio.playing ? "Tap parts to switch":"Parts loop in Jam")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
    private func moveJam(_ c:SongClip,to row:Int) {
        guard !studio.playing,!studio.preparingStretch else{return}
        studio.changeSong{try $0.moveJamPart(c.id,to:row)}
        select(c.track,clip:c.id)
    }
    private func jamTile(_ c:SongClip,_ tr:SongTrack,row:Int,rows:Int,slots:[Int:SongClip])->some View {
        let active=launcher[tr.id]==c.id
        return JamPartTile(clip:c,track:tr,project:studio.session,row:row,rows:rows,
                           occupied:Set(slots.keys),active:active,selected:selectedClip==c.id,
                           locked:studio.playing || studio.preparingStretch || studio.trackRecording != nil,
                           tap:{
                               guard studio.trackRecording==nil else{return}
                               select(tr.id,clip:c.id);launcher[tr.id]=active ? nil:c.id
                               if studio.playing || studio.preparingStretch{studio.launchJam(launchIDs)}
                           },select:{select(tr.id,clip:c.id)},move:{moveJam(c,to:$0)},open:{open(c)})
    }
    private func editorTab(_ item:SongEdit)->some View {
        let active=editor==item
        return Button{editor=item}label:{
            HStack(spacing:5) {
                Image(systemName:item.icon).font(.system(size:13))
                VStack(alignment:.leading,spacing:0) {
                    Text(item.rawValue).font(.system(size:12,weight:.semibold))
                    if let hint=item.hint {
                        Text(hint).font(.system(size:10)).foregroundStyle(active ? Paint.wave:Color.secondary)
                    }
                }
            }.lineLimit(1).padding(.horizontal,7).frame(height:33)
                .background(active ? Paint.raised:Paint.panel)
                .overlay(alignment:.bottom){if active{Rectangle().fill(Paint.wave).frame(height:2)}}
        }.buttonStyle(.plain).fixedSize().accessibilityLabel(item.rawValue)
            .accessibilityHint(item.hint ?? "").accessibilityAddTraits(active ? .isSelected:[])
    }
    private func editorHeader(_ tr:SongTrack)->some View {
        HStack(spacing:4) {
            Button {page=editOrigin} label:{Image(systemName:"chevron.left").frame(width:19)}
                .buttonStyle(FXButtonStyle()).accessibilityLabel("Back to "+editOrigin.rawValue)
            Menu {
                ForEach(song.tracks){t in Button(t.name){openEditor(t)}}
            }label:{
                HStack(spacing:4) {
                    Image(systemName:tr.kind.icon)
                    Text(tr.name).font(.caption.bold()).lineLimit(1)
                    Image(systemName:"chevron.down").font(.caption2)
                }.frame(maxWidth:.infinity,minHeight:32,alignment:.leading)
            }.buttonStyle(.plain).accessibilityLabel("Track, "+tr.name)
            ForEach(SongEdit.allCases.filter{tr.kind != .audio || $0 == .source || $0 == .effects},id:\.self){item in
                editorTab(item)
            }
            if tr.kind != .audio {
                Button{showEditorGuide=true}label:{Image(systemName:"questionmark.circle").frame(width:21)}
                    .buttonStyle(FXButtonStyle()).accessibilityLabel("Editor guide and drum lane order")
            }
            if let c=clip,c.track==tr.id {clipDeleteButton(c)}
        }.font(.caption).frame(height:33)
    }
    private var editPage:some View {
        VStack(spacing:4){
            if let tr=track {
                editorHeader(tr)
                switch editor{
                case .effects:
                    if tr.kind == .drumRack,let bus=tr.rackBus {
                        EffectsView(studio:studio,busID:bus).id(tr.id)
                    } else {EffectsView(studio:studio,pad:tr.strip).id(tr.id)}
                case .source:
                    if tr.kind == .drumRack {rackDesk(tr).id(tr.id)}
                    else if tr.kind == .instrument{SongInstrumentDesk(studio:studio,track:tr).id(tr.id)}
                    else{
                        SongSampleDesk(studio:studio,track:tr,clip:clip,importFile:{
                            importTrack=tr.id;importPad=0;importer=true
                        },library:{importTrack=tr.id;importPad=0;library=true}).id(tr.id)
                    }
                case .notes,.steps:
                    if tr.kind == .audio {
                        SongSampleDesk(studio:studio,track:tr,clip:clip,importFile:{importTrack=tr.id;importPad=0;importer=true},library:{importTrack=tr.id;importPad=0;library=true}).id(tr.id)
                    }else if let c=clip,c.track==tr.id{
                        PatternEditor(studio:studio,track:tr,clip:c,focus:focus,editor:editor).id(c.id)
                    }else{
                        VStack{Text("Create or choose a part on this track").font(.caption)
                            Button(editOrigin == .clips ? "New Jam part":"New Song part",systemImage:"plus"){let previous=editor;makeClip(tr.id,library:editOrigin == .clips);editor=previous}.buttonStyle(.bordered).disabled(studio.playing || studio.preparingStretch)
                            ForEach(song.clips(for:tr.id)){c in
                                HStack(spacing:6){
                                    Button(c.name){select(tr.id,clip:c.id)}
                                    Button{requestClipDeletion(c.id)}label:{Image(systemName:"trash").foregroundStyle(Color.red)}
                                        .buttonStyle(FXButtonStyle()).disabled(studio.playing)
                                        .accessibilityLabel("Delete "+c.name)
                                }.contextMenu{
                                    Button("Delete part",systemImage:"trash",role:.destructive){requestClipDeletion(c.id)}.disabled(studio.playing)
                                }
                            }
                        }.frame(maxWidth:.infinity,maxHeight:.infinity)
                    }
                }
            }else{empty}
        }
    }
    private func rackDesk(_ tr:SongTrack)->some View {
        let preview=clip.flatMap{$0.track==tr.id ? $0:nil} ?? song.clips(for:tr.id).first
        return VStack(spacing:4) {
            HStack(spacing:4) {
                Button("Pads"){rackMixer=false;rackSampleEditing=false}.buttonStyle(FXButtonStyle(active: !rackMixer && !rackSampleEditing))
                Menu("Kit",systemImage:"square.grid.2x2"){
                    ForEach(FactorySoundPack.allCases){pack in
                        Button{
                            if tr.renderStrips.contains(where:{studio.session.pads[$0].sample != nil}){
                                factoryRackChoice=pack;confirmFactoryRack=true
                            }else{Task{await studio.loadFactoryRack(pack,track:tr.id)}}
                        }label:{Label(pack.title+" · "+pack.detail,systemImage:pack.isDrumKit ? "circle.grid.3x3.fill":"waveform")}
                    }
                }.buttonStyle(FXButtonStyle()).disabled(studio.playing || studio.busy || studio.preparingStretch)
                Button("Sample"){rackSampleEditing=true;rackMixer=false}.buttonStyle(FXButtonStyle(active:rackSampleEditing))
                Button("Rack Mix"){rackMixer=true;rackSampleEditing=false}.buttonStyle(FXButtonStyle(active:rackMixer))
                if rackMixer{MIDILearnButton(studio:studio).buttonStyle(FXButtonStyle(active:studio.midiLearning))}
                if studio.session.hasMixerSolo {
                    Button("Clear solos"){studio.clearMixerSolos()}.buttonStyle(FXButtonStyle(active:true))
                }
                Button("Rack FX"){if let id=tr.rackBus{busFX=BusChoice(id:id)}}.buttonStyle(FXButtonStyle())
                Button("Sequencer") {
                    if let c=preview {select(tr.id,clip:c.id);editor = .steps}
                    else {makeClip(tr.id,library:editOrigin == .clips);editor = .steps}
                }.buttonStyle(FXButtonStyle()).disabled(preview==nil && (studio.playing || studio.preparingStretch))
                Button(studio.playing ? "Stop":"Play rack",systemImage:studio.playing ? "stop.fill":"play.fill") {
                    if studio.playing{studio.stopTrackSong()}
                    else if let c=preview{studio.previewRack(track:tr.id,clip:c.id)}
                }.buttonStyle(FXButtonStyle(active:studio.playing)).disabled(!studio.playing && preview==nil)
                Spacer(minLength:0)
                Text(preview?.name ?? "No pattern").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            if rackMixer {
                GeometryReader{geo in
                    ScrollView(.horizontal) {
                        HStack(spacing:4) {
                            ForEach(Array(tr.renderStrips.enumerated()),id:\.offset){item in
                                DrumPadChannel(studio:studio,trackID:tr.id,slot:item.element,key:item.offset,openFX:{rackFX=RackPadChoice(id:item.element)})
                            }
                        }.frame(height:geo.size.height)
                    }
                }
            } else if rackSampleEditing {
                SongSampleDesk(studio:studio,track:tr,clip:nil,importFile:{
                    importTrack=tr.id;importPad=rackPad;importer=true
                },library:{importTrack=tr.id;importPad=rackPad;library=true},rackKey:rackPad).id(rackPad)
            } else if let slot=tr.renderStrip(rackPad) {
                HStack(spacing:6) {
                    GeometryReader{geo in
                        VStack(spacing:3) {
                            ForEach([3,2,1,0],id:\.self){row in
                                HStack(spacing:3) {
                                    ForEach(0..<4,id:\.self){col in
                                        let k=row*4+col
                                        if let n=tr.renderStrip(k) {
                                            RackHitPad(number:k+1,title:studio.padTitle(n),
                                                       filled:studio.session.pads[n].sample != nil,
                                                       muted:studio.rackPadIssue(track:tr.id,key:k) != nil && studio.session.pads[n].sample != nil,
                                                       selected:rackPad==k) {
                                                rackPad=k
                                                if studio.session.pads[n].sample != nil {
                                                    _=studio.auditionSongNote(track:tr.id,key:k,velocity:1)
                                                }
                                            }
                                        }
                                    }
                                }.frame(height:max(22,(geo.size.height-9)/4))
                            }
                        }
                    }.frame(maxWidth:.infinity)
                    ScrollView {
                        let p=studio.session.pads[slot]
                        VStack(alignment:.leading,spacing:4) {
                            Text("PAD "+String(rackPad+1)+" · "+studio.padTitle(slot)).font(.caption.bold()).lineLimit(1)
                            HStack(spacing:4) {
                                Button("Play pad",systemImage:"speaker.wave.2") {
                                    _=studio.auditionSongNote(track:tr.id,key:rackPad,velocity:1)
                                }.buttonStyle(FXButtonStyle()).disabled(p.sample==nil)
                                Text(studio.rackPadIssue(track:tr.id,key:rackPad) ?? "Sample loaded · routed to rack")
                                    .font(.system(size:10)).foregroundStyle(.secondary).lineLimit(2)
                            }
                            HStack(spacing:4) {
                                Button("Import"){importTrack=tr.id;importPad=rackPad;importer=true}.disabled(studio.playing)
                                Button("Library"){importTrack=tr.id;importPad=rackPad;library=true}.disabled(studio.playing)
                                Button("Pad FX"){rackFX=RackPadChoice(id:slot)}
                            }.buttonStyle(FXButtonStyle())
                            LazyVGrid(columns:[GridItem(.adaptive(minimum:70),spacing:3)],spacing:3) {
                                ParameterKnob(label:"Level",readout:mixerDB(p.level),value:Binding(get:{studio.session.pads[slot].level},set:{studio.mixPad(slot,\.level,$0)}),range:0...1,entryScale:.gain)
                                ParameterKnob(label:"Pan",readout:AutoControl.pan.display(p.pan),value:Binding(get:{studio.session.pads[slot].pan},set:{studio.mixPad(slot,\.pan,$0)}),range:-1...1,entryScale:.pan)
                                ParameterKnob(label:"Pitch",readout:String(format:"%+d st",p.semitones),value:Binding(get:{Double(studio.session.pads[slot].semitones)},set:{studio.mixPad(slot,\.semitones,Int($0.rounded()))}),range:-24...24)
                                ParameterKnob(label:"Choke",readout:p.choke==0 ? "Off":String(p.choke),value:Binding(get:{Double(studio.session.pads[slot].choke)},set:{studio.mixPad(slot,\.choke,Int($0.rounded()))}),range:0...8)
                                ParameterKnob(label:"Rack swing",readout:String(format:"%.0f%%",tr.rackSwing ?? 50),value:Binding(get:{studio.song.track(tr.id)?.rackSwing ?? 50},set:{v in studio.setRackSwing(tr.id,value:v)}),range:50...75)
                                ParameterKnob(label:"Pad swing",readout:String(format:"%.0f%%",tr.padSwing?[rackPad] ?? tr.rackSwing ?? 50),value:Binding(get:{let current=studio.song.track(tr.id);return current?.padSwing?[rackPad] ?? current?.rackSwing ?? 50},set:{v in studio.setRackSwing(tr.id,key:rackPad,value:v)}),range:50...75)
                            }
                            HStack(spacing:4) {
                                Button(p.reverse ? "Reverse ON":"Reverse OFF"){studio.mixPad(slot,\.reverse,!p.reverse)}
                                Button("Use rack swing"){studio.setRackSwing(tr.id,key:rackPad,value:nil)}
                            }.buttonStyle(FXButtonStyle()).disabled(!studio.canEditSteps)
                        }.padding(4)
                    }.frame(maxWidth:340).background(Paint.panel)
                }
            }
        }.confirmationDialog("Replace the rack's 16 sounds?",isPresented:$confirmFactoryRack,titleVisibility:.visible,presenting:factoryRackChoice){pack in
            Button("Load "+pack.title,role:.destructive){Task{await studio.loadFactoryRack(pack,track:tr.id)}}
            Button("Cancel",role:.cancel){}
        }message:{_ in Text("Your patterns, mixer levels, effects and routing are kept. Existing hits will use the new sounds.")}
    }
    private var mixer:some View {
        GeometryReader { geo in
            VStack(spacing: 3) {
                HStack(spacing: 5) {
                    DeskCaption("Mixer")
                    MIDILearnButton(studio:studio).buttonStyle(FXButtonStyle(active:studio.midiLearning))
                    if studio.session.hasMixerSolo {
                        Button("Clear solos",systemImage:"speaker.wave.2"){studio.clearMixerSolos()}
                            .buttonStyle(FXButtonStyle(active:true))
                            .accessibilityLabel("Clear all solos including drum pads")
                    }
                    Spacer()
                    Button("Create bus", systemImage: "plus") {
                        busName="Bus";busMembers=[];busBuilder=true
                    }.buttonStyle(FXButtonStyle()).disabled(studio.playing || song.tracks.isEmpty)
                }.frame(height: 32)
                HStack(spacing: 5) {
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 4) {
                            ForEach(song.tracks) { tr in
                                if tr.kind == .drumRack,let id=tr.rackBus,let g=studio.session.groups?.first(where:{$0.id==id}) {
                                    SongRackChannel(studio:studio,track:tr,group:g,openRack:{
                                        select(tr.id);rackMixer=true;editor = .source;page = .edit
                                    },openFX:{busFX=BusChoice(id:id)})
                                } else {
                                    SongChannel(studio:studio,track:tr,openFX:{select(tr.id);editor = .effects;page = .edit})
                                }
                            }
                            ForEach((studio.session.groups ?? []).filter{g in !song.tracks.contains{$0.rackBus==g.id}}) { g in
                                SongBusChannel(studio:studio,group:g,openFX:{busFX=BusChoice(id:g.id)})
                            }
                        }.frame(height: max(80, geo.size.height - 35))
                    }
                    SongMasterChannel(studio: studio, openFX: { page = .master })
                        .frame(height: max(80, geo.size.height - 35))
                }.frame(maxHeight: .infinity)
            }
        }
    }
    private var trackPicker:some View {
        NavigationStack{
            ScrollView{
                VStack(spacing:6){
                    ForEach(SongTrackKind.allCases){kind in
                        Button{
                            if let id=studio.addSongTrack(kind){select(id);editor = .source;page = .edit;addTrack=false}
                        }label:{
                            HStack(spacing:12){
                                Image(systemName:kind.icon).font(.title2).frame(width:38)
                                VStack(alignment:.leading,spacing:3){Text(kind.rawValue).font(.subheadline.bold());Text(kind.detail).font(.caption).foregroundStyle(.secondary)}
                                Spacer();Image(systemName:"chevron.right").foregroundStyle(.secondary)
                            }.padding(12).background(Paint.panel)
                        }.buttonStyle(.plain)
                    }
                    Button{addTrack=false;busMembers=[];busName="Bus";busBuilder=true}label:{
                        HStack{Image(systemName:"arrow.triangle.branch");Text("Bus");Spacer();Text("Group existing tracks").font(.caption).foregroundStyle(.secondary)}.padding(12).background(Paint.panel)
                    }.buttonStyle(.plain).disabled(song.tracks.isEmpty)
                }.padding(10)
            }.navigationTitle("Add track").navigationBarTitleDisplayMode(.inline)
            .toolbar{Button("Cancel"){addTrack=false}}
        }.presentationDetents([.large])
    }
    private func loadLibrarySound(_ sample:Sample,slice:Int?=nil){
        guard let id=importTrack else{return}
        studio.assignSongSample(sample.id,to:id,padKey:importPad,slice:slice)
        if song.track(id)?.kind == .audio{selectedClip=studio.createSongClip(track:id)}
        library=false
    }
    private func factorySoundRow(_ s:Sample,_ index:Int)->some View{
        HStack(spacing:10){
            Button{studio.previewChop(s,part:index)}label:{Image(systemName:"play.circle").font(.title2)}
                .buttonStyle(.borderless).accessibilityLabel("Preview "+s.title(index))
            VStack(alignment:.leading,spacing:2){
                Text(s.title(index)).font(.subheadline)
                Text(String(format:"%.2f s",Double(s.cuts[index+1]-s.cuts[index])/Double(sampleRate)))
                    .font(.caption2).foregroundStyle(.secondary)
            }.frame(maxWidth:.infinity,alignment:.leading)
            Button("Load"){loadLibrarySound(s,slice:index)}.buttonStyle(FXButtonStyle()).disabled(studio.playing || studio.busy)
        }
    }
    // Keep previous renders accessible after a factory voice or its duration changes.
    private var priorPacks:[Sample] {
        studio.session.samples.filter { sample in
            guard let pack=sample.factoryPack else{return false}
            return sample.cuts != pack.cuts
        }
    }
    private var sampleLibrary:some View {
        NavigationStack{
            List{
                Section("Factory sounds · original synthesis"){
                    ForEach(FactorySoundPack.allCases){pack in
                        if let asset=studio.factoryAsset(pack){
                            DisclosureGroup{
                                ForEach(0..<asset.count,id:\.self){index in factorySoundRow(asset,index)}
                            }label:{
                                VStack(alignment:.leading,spacing:2){
                                    Text(pack.title).font(.subheadline.bold())
                                    Text(pack.detail+" · 16 sounds").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }else{
                            Button{
                                Task{await studio.prepareFactoryPack(pack)}
                            }label:{
                                HStack{
                                    VStack(alignment:.leading,spacing:2){
                                        Text(pack.title).font(.subheadline.bold()).foregroundStyle(.primary)
                                        Text(pack.detail+" · 16 sounds").font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if studio.busy{ProgressView().controlSize(.small)}
                                    else{Label("Prepare",systemImage:"arrow.down.circle").font(.caption)}
                                }
                            }.buttonStyle(.plain).disabled(studio.playing || studio.busy || studio.preparingStretch)
                        }
                    }
                }
                if !priorPacks.isEmpty {
                    Section("Earlier sounds saved in this song") {
                        ForEach(priorPacks) { asset in
                            DisclosureGroup(asset.name) {
                                ForEach(0..<asset.count,id:\.self){index in factorySoundRow(asset,index)}
                            }
                        }
                    }
                }
                Section("Project samples"){
                    if studio.session.samples.filter({$0.factoryPack==nil}).isEmpty{Text("Import your own samples from Files.").foregroundStyle(.secondary)}
                    ForEach(studio.session.samples.filter{$0.factoryPack==nil}){s in
                        HStack(spacing:8){
                            Button{studio.previewChop(s,part:0,whole:true)}label:{Image(systemName:"play.circle").font(.title2)}
                                .buttonStyle(.borderless).accessibilityLabel("Preview "+s.name)
                            VStack(alignment:.leading){Text(s.name);Text(String(format:"%.2f s",Double(s.frames)/Double(sampleRate))).font(.caption2).foregroundStyle(.secondary)}
                                .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                                .onLongPressGesture(minimumDuration:0.35){studio.previewChop(s,part:0,whole:true)}
                            Button("Load"){loadLibrarySound(s)}.buttonStyle(FXButtonStyle()).disabled(studio.playing || studio.busy)
                        }
                    }
                }
            }.navigationTitle("Sound library").toolbar{
                Button("Stop preview"){studio.stopChopPreview()}
                Button("Done"){library=false}
            }
        }.onDisappear{studio.stopChopPreview()}
    }
    private var busPicker:some View {
        NavigationStack{
            Form{
                TextField("Bus name",text:$busName)
                Section("Route tracks to bus"){
                    ForEach(song.tracks.filter{$0.kind != .drumRack}){tr in
                        Toggle(tr.name,isOn:Binding(get:{busMembers.contains(tr.strip)},set:{v in
                            if v{busMembers.insert(tr.strip)}else{busMembers.remove(tr.strip)}
                        }))
                    }
                }
            }.navigationTitle("Create bus").toolbar{
                ToolbarItem(placement:.cancellationAction){Button("Cancel"){busBuilder=false}}
                ToolbarItem(placement:.confirmationAction){Button("Create"){studio.makeSongBus(name:busName,members:busMembers);busBuilder=false;page = .mix}.disabled(busMembers.isEmpty)}
            }
        }
    }
}

// UIKit recognizers arbitrate with the enclosing two-axis ScrollView. A
// normal swipe remains a scroll; a stationary hold captures a part move.
// The resize handle captures horizontal pans independently. No context-menu
// recognizer competes for the same long press.
private struct PartTouchSurface:UIViewRepresentable {
    var locked:Bool
    var resizeWidth:CGFloat=0
    var tap:()->Void
    var doubleTap:(()->Void)?=nil
    var begin:(Bool)->Void
    var change:(Bool,CGPoint)->Void
    var end:(Bool,CGPoint,Bool)->Void
    func makeUIView(context:Context)->PartGestureView{PartGestureView(frame:.zero)}
    func updateUIView(_ view:PartGestureView,context:Context) {
        view.configure(locked:locked,resizeWidth:resizeWidth,tap:tap,doubleTap:doubleTap,
                       begin:begin,change:change,end:end)
    }
}
private final class PartGestureView:UIView,UIGestureRecognizerDelegate {
    private var locked=false,resizeWidth:CGFloat=0
    private var tapAction:()->Void={}
    private var doubleAction:(()->Void)?
    private var beginAction:(Bool)->Void={_ in}
    private var changeAction:(Bool,CGPoint)->Void={_,_ in}
    private var endAction:(Bool,CGPoint,Bool)->Void={_,_,_ in}
    private var origin:CGPoint?
    private lazy var hold=UILongPressGestureRecognizer(target:self,action:#selector(held(_:)))
    private lazy var edge=UIPanGestureRecognizer(target:self,action:#selector(resized(_:)))
    private lazy var single=UITapGestureRecognizer(target:self,action:#selector(tapped(_:)))
    private lazy var twice=UITapGestureRecognizer(target:self,action:#selector(tapped(_:)))
    override init(frame:CGRect) {
        super.init(frame:frame)
        backgroundColor = .clear;isAccessibilityElement=false
        hold.minimumPressDuration=0.32;hold.allowableMovement=10
        hold.numberOfTouchesRequired=1
        edge.maximumNumberOfTouches=1;twice.numberOfTapsRequired=2
        for g in [hold,edge,single,twice] as [UIGestureRecognizer] {g.delegate=self;addGestureRecognizer(g)}
        single.require(toFail:twice)
        twice.require(toFail:hold);single.require(toFail:hold)
    }
    required init?(coder:NSCoder){fatalError("init(coder:) is not supported")}
    func configure(locked:Bool,resizeWidth:CGFloat,tap:@escaping()->Void,doubleTap:(()->Void)?,
                   begin:@escaping(Bool)->Void,change:@escaping(Bool,CGPoint)->Void,end:@escaping(Bool,CGPoint,Bool)->Void) {
        self.locked=locked;self.resizeWidth=resizeWidth;tapAction=tap;doubleAction=doubleTap
        beginAction=begin;changeAction=change;endAction=end
        if twice.isEnabled != (doubleTap != nil){twice.isEnabled=doubleTap != nil}
    }
    private func onEdge(_ point:CGPoint)->Bool {resizeWidth>0 && point.x>=bounds.width-resizeWidth}
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldReceive touch:UITouch)->Bool {
        if gestureRecognizer===hold{return !locked && !onEdge(touch.location(in:self))}
        if gestureRecognizer===edge{return !locked && onEdge(touch.location(in:self))}
        return true
    }
    override func gestureRecognizerShouldBegin(_ gestureRecognizer:UIGestureRecognizer)->Bool {
        if gestureRecognizer===edge {
            let v=edge.velocity(in:self)
            return abs(v.x)>=abs(v.y)
        }
        return true
    }
    // The ancestor pan waits only for the relevant recognizer to fail. On an
    // ordinary swipe the hold fails after its small movement allowance.
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,
                           shouldBeRequiredToFailBy otherGestureRecognizer:UIGestureRecognizer)->Bool {
        guard gestureRecognizer===hold || gestureRecognizer===edge,
              let scroll=otherGestureRecognizer.view as? UIScrollView else{return false}
        return scroll.panGestureRecognizer===otherGestureRecognizer
    }
    @objc private func tapped(_ g:UITapGestureRecognizer){
        guard g.state == .ended else{return}
        if g===twice{doubleAction?()}else{tapAction()}
    }
    @objc private func held(_ g:UILongPressGestureRecognizer){
        let point=g.location(in:nil)
        switch g.state {
        case .began:
            guard !locked else{return}
            origin=point;UISelectionFeedbackGenerator().selectionChanged();beginAction(false)
        case .changed,.ended,.cancelled,.failed:
            guard let start=origin else{return}
            let delta=CGPoint(x:point.x-start.x,y:point.y-start.y)
            if g.state == .changed{changeAction(false,delta)}
            else{origin=nil;endAction(false,delta,g.state == .ended && !locked)}
        default:break
        }
    }
    @objc private func resized(_ g:UIPanGestureRecognizer){
        let delta=g.translation(in:nil)
        switch g.state {
        case .began:
            guard !locked else{return}
            beginAction(true);changeAction(true,delta)
        case .changed:changeAction(true,delta)
        case .ended,.cancelled,.failed:endAction(true,delta,g.state == .ended && !locked)
        default:break
        }
    }
}
private struct ArrangementPreview {
    let position:Int,length:Int,valid:Bool
    let resizing:Bool
}
private struct TimelineClipTile:View {
    let clip:SongClip,track:SongTrack,project:Session,song:TrackSong
    let tickWidth:Double,height:Double
    let selected:Bool,locked:Bool
    let select:()->Void,open:()->Void,move:(Int)->Void,resize:(Int)->Void,delete:()->Void
    @State private var preview:ArrangementPreview?
    private var start:Int{clip.position ?? 0}
    private var tileWidth:CGFloat{max(5,Double(clip.length)*tickWidth-1)}
    private var handleWidth:CGFloat{min(24,max(2,tileWidth*0.38))}
    private func target(_ resizing:Bool,_ delta:CGPoint)->ArrangementPreview {
        let ticks=TrackSong.snappedArrangementDelta(points:delta.x,tickWidth:tickWidth)
        if resizing{return ArrangementPreview(position:start,length:song.arrangementResize(clip,delta:ticks),valid:true,resizing:true)}
        let move=song.arrangementMove(clip,delta:ticks)
        return ArrangementPreview(position:move.position,length:clip.length,valid:move.valid,resizing:false)
    }
    private func face(length:Int,highlight:Bool,valid:Bool=true)->some View{
        var displayed=clip
        displayed.length=length
        return VStack(alignment:.leading,spacing:2){
            Text(clip.name).font(.system(size:10,weight:.semibold)).lineLimit(1)
            ClipThumbnail(clip:displayed,track:track,project:project)
        }.padding(4).frame(width:max(5,Double(length)*tickWidth-1),height:height-2,alignment:.leading)
            .background(Paint.clip(track.strip).opacity(highlight ? 0.48:0.27))
            .overlay(Rectangle().strokeBorder(!valid ? Color.red:highlight ? .white:Paint.clip(track.strip),lineWidth:highlight ? 1.5:0.6))
            .clipped()
    }
    private func locationText(_ p:ArrangementPreview)->String {
        if !p.valid{return "Occupied"}
        if p.resizing {
            let bars=p.length/16,beats=(p.length%16)/4,ticks=p.length%4
            return "\(bars)b \(beats) beat"+(ticks>0 ? " + \(ticks)/16":"")
        }
        return "Bar \(p.position/16+1) · beat \(p.position%16/4+1)"
    }
    var body:some View{
        face(length:clip.length,highlight:selected).opacity(preview==nil ? 1:0.3)
            .overlay(alignment:.trailing){
                if !locked{
                    ZStack{
                        Rectangle().fill(Color.white.opacity(selected ? 0.16:0.05))
                        Capsule().fill(Color.white.opacity(selected ? 0.9:0.5)).frame(width:3,height:22)
                    }.frame(width:handleWidth).allowsHitTesting(false)
                }
            }
            .overlay{
                PartTouchSurface(locked:locked,resizeWidth:locked ? 0:handleWidth,tap:select,doubleTap:open,
                    begin:{resizing in select();preview=target(resizing,.zero)},
                    change:{resizing,delta in preview=target(resizing,delta)},
                    end:{resizing,delta,commit in
                        let result=target(resizing,delta);preview=nil
                        guard commit,!locked,result.valid else{return}
                        if resizing && result.length != clip.length{resize(result.length)}
                        if !resizing && result.position != start{move(result.position)}
                    })
            }
            .overlay(alignment:.topLeading){
                if let p=preview{
                    face(length:p.length,highlight:true,valid:p.valid)
                        .overlay(alignment:.bottomLeading){
                            Text(locationText(p)).font(.system(size:9,weight:.semibold,design:.monospaced))
                                .lineLimit(1).padding(3).background(Paint.ground)
                                .foregroundStyle(p.valid ? Color.white:Color.red)
                        }
                        .offset(x:Double(p.position-start)*tickWidth)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityElement(children:.ignore).accessibilityLabel(clip.name+", bar "+String(start/16+1))
            .accessibilityHint("Hold and drag to move. Drag the right edge to resize.")
            .accessibilityAction{select()}
            .accessibilityAction(named:Text("Edit part")){open()}
            .accessibilityAction(named:Text("Delete part")){if !locked{delete()}}
            .accessibilityAction(named:Text("Move one beat later")){if !locked{let p=song.arrangementMove(clip,delta:4);if p.valid{move(p.position)}}}
            .accessibilityAction(named:Text("Move one beat earlier")){if !locked{let p=song.arrangementMove(clip,delta:-4);if p.valid{move(p.position)}}}
            .accessibilityAdjustableAction{direction in
                if !locked{resize(song.arrangementResize(clip,delta:direction == .increment ? 4:-4))}
            }
            .onChange(of:locked){_,new in if new{preview=nil}}
    }
}
private struct JamPartTile:View {
    let clip:SongClip,track:SongTrack,project:Session
    let row:Int,rows:Int,occupied:Set<Int>
    let active:Bool,selected:Bool,locked:Bool
    let tap:()->Void,select:()->Void,move:(Int)->Void,open:()->Void
    @State private var destination:Int?
    private let rowStride:CGFloat=52
    private func target(_ delta:CGPoint)->Int{
        min(rows-1,max(0,row+Int((delta.y/rowStride).rounded())))
    }
    private func face(holding:Bool)->some View{
        VStack(alignment:.leading,spacing:2){
            HStack(spacing:3){
                Image(systemName:active ? "checkmark.circle.fill":"play.fill")
                Text(clip.name).lineLimit(1);Spacer(minLength:0)
                Text("\(max(1,(clip.length+15)/16))b").font(.system(size:9,design:.monospaced)).foregroundStyle(.secondary)
                if clip.position != nil{Image(systemName:"link")}
            }.font(.system(size:10,weight:.medium))
            ClipThumbnail(clip:clip,track:track,project:project)
        }.padding(4).frame(width:122,height:49)
            .background(Paint.clip(track.strip).opacity(holding || active ? 0.5:0.20))
            .overlay(Rectangle().strokeBorder(holding || selected ? Color.white:active ? Paint.wave:Paint.clip(track.strip),lineWidth:holding || selected || active ? 2:0.7))
    }
    var body:some View{
        face(holding:false).opacity(destination==nil ? 1:0.25)
            .overlay{
                PartTouchSurface(locked:locked,tap:tap,begin:{_ in select();destination=row},
                    change:{_,delta in destination=target(delta)},
                    end:{_,delta,commit in
                        let next=target(delta);destination=nil
                        if commit && !locked && next != row{move(next)}
                    })
            }
            .overlay(alignment:.topLeading){
                if let next=destination {
                    face(holding:true)
                        .overlay(alignment:.bottomLeading){
                            Text(next==row ? "Move part":occupied.contains(next) ? "Swap · set \(next+1)":"Set \(next+1)")
                                .font(.system(size:9,weight:.semibold)).padding(3).background(Paint.ground)
                        }
                        .offset(y:CGFloat(next-row)*rowStride).allowsHitTesting(false)
                }
            }
            .accessibilityElement(children:.ignore)
            .accessibilityLabel(clip.name+(clip.position != nil ? ", in Song":", Jam only")+", set "+String(row+1))
            .accessibilityValue(active ? "Selected for launch":"Not selected for launch")
            .accessibilityHint("Tap to toggle playback selection. Hold and drag vertically to move.")
            .accessibilityAction{tap()}
            .accessibilityAction(named:Text("Edit part")){open()}
            .accessibilityAction(named:Text("Move up")){if !locked && row>0{move(row-1)}}
            .accessibilityAction(named:Text("Move down")){if !locked && row<rows-1{move(row+1)}}
            .onChange(of:locked){_,new in if new{destination=nil}}
    }
}
private struct ClipThumbnail:View {
    let clip:SongClip,track:SongTrack,project:Session
    var body:some View {
        Canvas{ctx,size in
            guard clip.length>0 else{return}
            let color=Paint.clip(track.strip),width=size.width,height=size.height
            if track.kind == .audio,let r=clip.notes.first?.region,let source=project.samples.first(where:{$0.id==r.asset}),!source.peaks.isEmpty {
                var p=Path()
                let lo=min(source.peaks.count-1,max(0,r.start*source.peaks.count/source.frames))
                let hi=max(lo+1,min(source.peaks.count,r.end*source.peaks.count/source.frames))
                let bins=min(hi-lo,max(2,Int(width)))
                for i in 0..<bins {
                    let j=lo+i*(hi-lo)/bins
                    let k=r.reverse ? hi-1-(j-lo):j
                    let a=max(0,min(1,CGFloat(source.peaks[k])))*height*0.47,x=CGFloat(i)*width/CGFloat(bins)
                    p.move(to:CGPoint(x:x,y:height/2-a));p.addLine(to:CGPoint(x:x,y:height/2+a))
                }
                ctx.stroke(p,with:.color(color),lineWidth:1)
            }else{
                let minKey=clip.notes.map(\.key).min() ?? 0,maxKey=clip.notes.map(\.key).max() ?? 0
                for n in clip.notes{
                    let x=Double(n.tick)*width/Double(clip.length),w=max(1,Double(n.length)*width/Double(clip.length))
                    let y=height-2-Double(n.key-minKey)*max(0,height-4)/Double(max(1,maxKey-minKey))
                    ctx.fill(Path(CGRect(x:x,y:y,width:w,height:2)),with:.color(color))
                }
            }
        }
    }
}
private struct RackHitPad:View {
    let number:Int,title:String,filled:Bool,muted:Bool,selected:Bool
    let hit:()->Void
    @State private var held=false
    var body:some View {
        ZStack(alignment:.topLeading) {
            Rectangle().fill(held ? Paint.clip(number-1) : selected ? Paint.clip(number-1).opacity(0.5) : filled ? Paint.raised : Paint.panel)
            VStack(alignment:.leading,spacing:3) {
                HStack {
                    Text(String(format:"%02d",number)).font(.system(size:9,design:.monospaced))
                    Spacer(minLength:0)
                    Image(systemName:muted ? "speaker.slash.fill":filled ? "waveform":"plus").font(.system(size:10))
                }.foregroundStyle(.secondary)
                Text(filled ? title:"Empty").font(.system(size:12,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength:0)
            }.padding(5).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                .opacity(muted ? 0.5:1).allowsHitTesting(false)
            Rectangle().strokeBorder(held || selected ? Color.white:Paint.line,lineWidth:held ? 2:1).allowsHitTesting(false)
            PadTouch(label:"Pad "+String(number)+", "+(filled ? title:"empty")+(muted ? ", muted":""),press:{
                held=true;hit()
            },release:{held=false})
        }.frame(maxWidth:.infinity,maxHeight:.infinity).clipped()
    }
}
private struct SongPerformanceKey:View {
    @ObservedObject var studio:Studio
    let track:SongTrack,key:Int,label:String
    var clipID:UUID?=nil
    @State private var token:Int?
    var body:some View {
        Text(label).font(.caption2.bold()).lineLimit(1).frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(token == nil ? Paint.panel:Paint.raised)
            .overlay(Rectangle().strokeBorder(token==nil ? Paint.line:.white,lineWidth:1))
            .overlay{PadTouch(label:label,press:{token=studio.auditionSongNote(track:track.id,key:key,clipID:clipID,performance:true)},release:{
                if let token{studio.releaseSongNote(track:track.id,key:key,token:token)};token=nil
            })}
            .onDisappear{if let token{studio.releaseSongNote(track:track.id,key:key,token:token)}}
    }
}
// Compact inspector: edits the selected event, rather than a global velocity lane.
struct SongEventControls: View {
    let title:String
    let length:Int,maxLength:Int,velocity:Double,probability:Int
    var lengthLocked=false
    var sampleGate:Bool?=nil
    let setLength:(Int)->Void
    let setVelocity:(Double)->Void
    let setProbability:(Int)->Void
    var setGate:((Bool)->Void)?=nil
    private var lengthLabel:String {"\(length) step"+(length==1 ? "":"s")}
    private var lengthPresets:[Int]{[1,2,3,4,6,8,12,16,24,32,64,128].filter{$0<=maxLength}}
    var body:some View {
        HStack(spacing:8){
            Text(title).font(.system(size:10,weight:.semibold)).lineLimit(1)
                .frame(minWidth:66,alignment:.leading)
            lengthControl.disabled(lengthLocked)
            if let gate=sampleGate,let setGate {
                Button(gate ? "Gate":"Full tail"){setGate(!gate)}
                    .accessibilityLabel(gate ? "Sample gate enabled":"Play full sample tail")
                    .buttonStyle(.bordered).font(.caption2)
            }
            DeskDial(label:"Velocity",valueText:"\(Int((velocity*127).rounded()))",
                     value:Binding(get:{max(0,min(1,(velocity*127-1)/126))},set:{setVelocity(max(0.01,(1+126*$0).rounded()/127))}),compact:true,entryScale:.linear(1...127))
                .frame(width:83)
            DeskDial(label:"Chance",valueText:"\(probability)%",
                     value:Binding(get:{Double(probability)/100},set:{setProbability(Int(($0*100).rounded()))}),compact:true,entryScale:.linear(0...100,unit:"%"))
                .frame(width:83)
            Menu {
                ForEach([0,10,25,50,75,90,100],id:\.self){p in Button("\(p)%"){setProbability(p)}}
            }label:{Image(systemName:"dice").frame(minWidth:28,minHeight:32)}
                .accessibilityLabel("Probability presets")
        }.padding(.horizontal,6)
    }
    private var lengthControl:some View {
        DeskDial(label:"Length",valueText:lengthLabel,
                 value:Binding(get:{Double(length-1)/Double(max(1,maxLength-1))},
                               set:{setLength(min(maxLength,1+Int(($0*Double(max(1,maxLength-1))).rounded())))}),compact:true,entryScale:.linear(1...Double(max(1,maxLength)),unit:"steps"))
            .frame(width:90)
    }
}

struct PatternEditor:View {
    @ObservedObject var studio:Studio
    let track:SongTrack,clip:SongClip
    let focus:PatternFocus
    let editor:SongEdit
    var body:some View {
        if editor == .steps {
            LightSequenceDesk(studio:studio,track:track,clip:clip,focus:focus)
        }else{
            SongNoteDesk(studio:studio,track:track,clip:clip,focus:focus)
        }
    }
}

struct SongNoteDesk:View {
    @ObservedObject var studio:Studio
    let track:SongTrack,clip:SongClip
    @ObservedObject var focus:PatternFocus
    @AppStorage(DrumLaneOrder.preference) private var drumOrder:DrumLaneOrder = .bottomFirst
    private var octave:Int{get{focus.octave} nonmutating set{focus.octave=newValue}}
    @State private var noteLength=2
    @State private var velocity=0.8
    @State private var probability=100
    @State private var sampleLength=1
    @State private var gateNewSamples=false
    private var selectedNotes:Set<UUID>{get{focus.selected} nonmutating set{focus.selected=newValue}}
    @State private var selecting=false
    @State private var relative=true
    @State private var boxRect:CGRect?
    private var anchorTick:Int{get{focus.tick} nonmutating set{focus.tick=newValue}}
    private var anchorKey:Int{get{focus.lane} nonmutating set{focus.lane=newValue}}
    @State private var clipboard:[SongNote]=[]
    @State private var undoStack:[[SongNote]]=[]
    @State private var redoStack:[[SongNote]]=[]
    @State private var knobEditing=false
    @State private var preciseParameter:String?
    @State private var preciseText=""
    private var current:SongClip{studio.editorPart(clip.id) ?? clip}
    private var hasDraft:Bool{studio.stepDraft(clip.id) != nil}
    private var selected:[SongNote]{current.notes.filter{selectedNotes.contains($0.id)}}
    private var selection:SongNote?{selected.count == 1 ? selected.first:nil}
    private var isSample:Bool{track.kind == .oneShot || track.kind == .chops || track.kind == .drumRack}
    private var keys:[Int]{
        if track.kind == .drumRack{return drumOrder.keys}
        if track.kind == .instrument{return Array((octave*12+12)...min(127,octave*12+35)).reversed()}
        if track.kind == .chops{
            let source=studio.session.samples.first{$0.id==studio.session.pads[track.strip].sample}
            // Retain access to pinned events even if the source has subsequently been re-chopped.
            let count=max(source?.count ?? 1,(current.notes.map(\.key).max() ?? 0)+1,(current.chopOverrides?.keys.max() ?? 0)+1)
            return Array(0..<min(128,count)).reversed()
        }
        return [0]
    }
    private func name(_ key:Int)->String {
        if track.kind == .drumRack,let slot=track.renderStrip(key) {return String(key+1)+" "+studio.padTitle(slot)}
        return track.kind == .instrument ? Studio.noteName(key):track.kind == .chops ? String(format:"Chop %02d",key+1):"Hit"
    }
    var body:some View{
        VStack(spacing:4){
            toolbar
            inspector
            if studio.trackRecording==clip.id{
                Text("Recording notes · hold keys for length · keep take when ready").font(.caption2).foregroundStyle(.secondary)
            }
            grid
            keyboard
        }.onAppear{focus.reconcile(current)}
        .onChange(of:current.notes.map(\.id)){_,ids in
            selectedNotes.formIntersection(ids)
        }.alert("Set "+(preciseParameter ?? "value"),isPresented:Binding(get:{preciseParameter != nil},set:{if !$0{preciseParameter=nil}})) {
            TextField("Value",text:$preciseText).keyboardType(.numbersAndPunctuation)
            Button("Apply"){applyPrecise();preciseParameter=nil}
            Button("Cancel",role:.cancel){preciseParameter=nil}
        }message:{Text(relative ? "Relative: enter a change to apply to each selected hit.":"Absolute: enter the exact value for every selected hit.")}
    }
    private var toolbar:some View {
        PatternToolbar {
            if hasDraft {
                PatternDraftControls(studio:studio,clipID:clip.id){
                    undoStack=[];redoStack=[];focus.reconcile(current)
                }
            }else{
                Text("DIRECT").font(.system(size:10,weight:.bold)).foregroundStyle(Paint.wave)
                    .accessibilityLabel("Direct edits update this part immediately")
                Text(current.name).font(.caption.bold()).lineLimit(1).frame(maxWidth:110)
                Text("\(current.length) steps").font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength:0)
            Button(selecting ? "Select ON":"Box select",systemImage:"selection.pin.in.out") {
                selecting.toggle();boxRect=nil
            }.buttonStyle(FXButtonStyle(active:selecting)).disabled(!studio.canEditSteps)
            Menu {
                Button("Select all"){selectedNotes=Set(current.notes.map(\.id))}
                Button("Select lane"){selectedNotes=Set(current.notes.filter{$0.key==anchorKey}.map(\.id))}
                Button("Select bar"){selectedNotes=Set(current.notes.filter{$0.tick/16==anchorTick/16}.map(\.id))}
                Button("Invert selection"){selectedNotes=Set(current.notes.map(\.id)).subtracting(selectedNotes)}
                Button("Clear selection"){selectedNotes=[]}
            }label:{Image(systemName:"checkmark.rectangle").accessibilityLabel("Selection commands")}
                .disabled(!studio.canEditSteps)
            if track.kind == .instrument{
                Button("Oct −"){octave=max(0,octave-1)}
                Button("Oct +"){octave=min(8,octave+1)}
            }
            if hasDraft {
                DraftPreviewButton(studio:studio,clipID:clip.id)
            }else{
                Button(studio.playing ? "Stop":"Loop",systemImage:studio.playing ? "stop.fill":"play.fill"){
                    if studio.playing{studio.stopTrackSong()}
                    else if track.kind == .drumRack {studio.previewRack(track:track.id,clip:clip.id)}
                    else {studio.playTrackSong(launch:[clip.id])}
                }
                Button(studio.trackRecording==clip.id ? "Keep take":"Record",systemImage:"record.circle"){
                    if studio.trackRecording==clip.id{studio.finishLiveRecording()}
                    else if studio.playing{studio.armLiveRecording(clip.id)}
                    else{studio.playTrackSong(launch:[clip.id],record:clip.id)}
                }.disabled(studio.trackRecording != nil && studio.trackRecording != clip.id)
            }
        }.font(.caption).buttonStyle(FXButtonStyle())
    }
    private var inspector:some View {
        HStack(spacing:4) {
            Button(action:deleteSelectedNotes) {
                Label(selected.count>1 ? "Delete "+String(selected.count) : "Delete note",systemImage:"trash")
                    .foregroundStyle(selected.isEmpty ? Color.secondary:Color.red)
            }.buttonStyle(FXButtonStyle()).disabled(selected.isEmpty || !studio.canEditSteps)
                .accessibilityLabel(selected.count>1 ? "Delete selected notes":"Delete selected note")
            ScrollView(.horizontal,showsIndicators:false){
            HStack(spacing:5){
                if !selected.isEmpty {
                    Text("\(selected.count) selected").font(.system(size:10,weight:.semibold)).foregroundStyle(.white)
                    Button(relative ? "REL":"ABS") {relative.toggle()}
                        .buttonStyle(FXButtonStyle(active:relative))
                        .accessibilityLabel(relative ? "Relative adjustment" : "Absolute adjustment")
                    groupDial("Velocity",key:\.velocity,range:0.01...1,format:{String(Int(($0*127).rounded()))})
                    groupDial("Chance",key:\.chancePercent,range:0...100,format:{String(Int($0.rounded()))+"%"})
                    groupDial("Shift",key:\.shiftMS,range:-60...60,format:{String(format:"%+.0f ms",$0)})
                    groupDial("Length",key:\.length,range:1...Double(max(2,current.length)),format:{String(Int($0.rounded()))+" steps"})
                    groupDial("Ratchets",key:\.repeatCount,range:1...8,format:{String(Int($0.rounded()))+"×"})
                    if isSample {
                        Button(selected.allSatisfy{$0.gateSample==true} ? "Gate":"Full tail"){
                            let gate = !selected.allSatisfy{$0.gateSample==true};editSelected{$0.gateSample=gate}
                        }.buttonStyle(FXButtonStyle())
                    }
                    Menu {
                        Button("Move earlier 1 step"){moveSelected(-1)}
                        Button("Move later 1 step"){moveSelected(1)}
                        if track.kind == .instrument {
                            Button("Transpose +1"){transposeSelected(1)}
                            Button("Transpose −1"){transposeSelected(-1)}
                        }
                        Button("Quantise micro timing"){editSelected{$0.microShiftMS=0}}
                        Button("Humanise ±8 ms / ±6%"){editSelected{n in
                            n.microShiftMS=min(60,max(-60,n.shiftMS+Double.random(in:-8...8)))
                            n.velocity=min(1,max(0.01,n.velocity+Double.random(in:-0.06...0.06)))
                        }}
                        Menu("Enter exact value") {
                            ForEach(["Velocity","Chance","Shift","Length","Ratchets"],id:\.self){parameter in
                                Button(parameter){preciseText="";preciseParameter=parameter}
                            }
                        }
                        Button("Reset timing, chance and ratchets"){editSelected{n in n.microShiftMS=0;n.probability=100;n.ratchets=1}}
                        Button("Copy"){clipboard=selected}
                        Button("Duplicate"){clipboard=selected;paste(at:(selected.map{$0.tick+$0.length}.max() ?? anchorTick))}
                        Button("Delete selected",role:.destructive,action:deleteSelectedNotes)
                    } label: {Label("Edit",systemImage:"ellipsis.circle")}.buttonStyle(FXButtonStyle())
                    Button("Clear"){selectedNotes=[]}.buttonStyle(FXButtonStyle())
                }else{
                    newControls
                    Text(selecting ? "Drag a box or tap notes to select":"Tap a note to edit · tap empty cell to draw")
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Button("Paste",systemImage:"clipboard"){paste(at:anchorTick)}.buttonStyle(FXButtonStyle()).disabled(clipboard.isEmpty)
            }.padding(.horizontal,4)
            }.frame(maxWidth:.infinity)
            Button{recall(redo:false)}label:{Image(systemName:"arrow.uturn.backward")}.buttonStyle(FXButtonStyle()).disabled(undoStack.isEmpty).accessibilityLabel("Undo note edits")
            Button{recall(redo:true)}label:{Image(systemName:"arrow.uturn.forward")}.buttonStyle(FXButtonStyle()).disabled(redoStack.isEmpty).accessibilityLabel("Redo note edits")
        }.padding(.horizontal,4).frame(height:42).background(Paint.panel).disabled(!studio.canEditSteps)
    }
    private func deleteSelectedNotes() {
        guard studio.canEditSteps,!selected.isEmpty else{return}
        let ids=selectedNotes
        changeNotes{$0.removeAll{ids.contains($0.id)}}
        selectedNotes=[]
    }

    private func snapshot() {
        undoStack.append(current.notes)
        if undoStack.count>30{undoStack.removeFirst()}
        redoStack=[]
    }
    private func changeNotes(_ edit:(inout [SongNote])->Void) {
        guard studio.canEditSteps else{return}
        if !knobEditing{snapshot()}
        studio.changeNotesLive(clip.id,edit)
    }
    private func recall(redo:Bool) {
        guard studio.canEditSteps else{return}
        let notes:[SongNote]
        if redo {
            guard let last=redoStack.popLast() else{return}
            notes=last;undoStack.append(current.notes)
        } else {
            guard let last=undoStack.popLast() else{return}
            notes=last;redoStack.append(current.notes)
        }
        studio.changeNotesLive(clip.id){$0=notes}
        selectedNotes.formIntersection(notes.map(\.id))
    }
    private func editSelected(_ edit:(inout SongNote)->Void) {
        let ids=selectedNotes
        changeNotes{notes in for i in notes.indices where ids.contains(notes[i].id){edit(&notes[i])}}
    }
    private func dialValue<T:BinaryInteger>(_ key:KeyPath<SongNote,T>)->Double {
        selected.reduce(0.0){$0+Double($1[keyPath:key])}/Double(max(1,selected.count))
    }
    private func dialValue(_ key:KeyPath<SongNote,Double>)->Double {
        selected.reduce(0.0){$0+$1[keyPath:key]}/Double(max(1,selected.count))
    }
    private func editKnob(_ active:Bool) {
        if active && !knobEditing{snapshot()}
        knobEditing=active
    }
    private func groupDial(_ label:String,key:KeyPath<SongNote,Double>,range:ClosedRange<Double>,format:@escaping(Double)->String)->some View {
        let span=range.upperBound-range.lowerBound
        let velocity=label=="Velocity"
        return DeskDial(label:label,valueText:format(dialValue(key)),value:Binding(get:{
            velocity ? min(1,max(0,(dialValue(key)*127-1)/126)):(dialValue(key)-range.lowerBound)/span
        },set:{fraction in
            let target=velocity ? max(range.lowerBound,(1+126*fraction).rounded()/127):range.lowerBound+fraction*span
            let delta=target-dialValue(key)
            editSelected{note in
                let value=min(range.upperBound,max(range.lowerBound,relative ? note[keyPath:key]+delta:target))
                if label=="Shift"{note.microShiftMS=value.rounded()}else{note.velocity=value}
            }
        }),compact:true,onEditingChanged:editKnob,resetValue:(velocity ? 99.0/126:(0-range.lowerBound)/span),
           entryScale:velocity ? .linear(1...127):.linear(range,unit:"ms")).frame(width:88)
    }
    private func groupDial(_ label:String,key:KeyPath<SongNote,Int>,range:ClosedRange<Double>,format:@escaping(Double)->String)->some View {
        let span=range.upperBound-range.lowerBound
        return DeskDial(label:label,valueText:format(dialValue(key)),value:Binding(get:{(dialValue(key)-range.lowerBound)/span},set:{fraction in
            let target=range.lowerBound+fraction*span
            let delta=target-dialValue(key)
            editSelected{note in
                let value=Int(min(range.upperBound,max(range.lowerBound,relative ? Double(note[keyPath:key])+delta:target)).rounded())
                if label=="Chance"{note.probability=value}
                else if label=="Ratchets"{note.ratchets=value}
                else {note.length=min(current.length-note.tick,value);if isSample{note.gateSample=true};if note.region?.timing.fitted==true{note.region?.fit = .note}}
            }
        }),compact:true,onEditingChanged:editKnob,resetValue:label=="Chance" ? 1:0,
           entryScale:.linear(range,unit:label=="Chance" ? "%":label=="Length" ? "steps":"×")).frame(width:88)
    }
    private func applyPrecise() {
        guard let parameter=preciseParameter,let value=Double(preciseText.replacingOccurrences(of:",",with:".")),value.isFinite else{return}
        editSelected{n in
            switch parameter {
            case "Velocity":n.velocity=min(1,max(0.01,relative ? n.velocity+value/127:value/127))
            case "Chance":n.probability=Int(min(100,max(0,relative ? Double(n.chancePercent)+value:value)).rounded())
            case "Shift":n.microShiftMS=min(60,max(-60,relative ? n.shiftMS+value:value))
            case "Length":
                n.length=Int(min(Double(current.length-n.tick),max(1,relative ? Double(n.length)+value:value)).rounded())
                if isSample{n.gateSample=true}
                if n.region?.timing.fitted==true{n.region?.fit = .note}
            case "Ratchets":n.ratchets=Int(min(8,max(1,relative ? Double(n.repeatCount)+value:value)).rounded())
            default:break
            }
        }
    }
    private func moveSelected(_ offset:Int) {
        guard selected.allSatisfy({$0.tick+offset>=0 && $0.tick+$0.length+offset<=current.length}) else{return}
        editSelected{note in note.tick+=offset;TrackSong.applyTiming(&note,clipLength:current.length)};anchorTick=max(0,min(current.length-1,anchorTick+offset))
    }
    private func transposeSelected(_ offset:Int) {
        guard selected.allSatisfy({(0...127).contains($0.key+offset)}) else{return}
        editSelected{$0.key+=offset}
    }
    private func paste(at:Int) {
        guard let first=clipboard.map(\.tick).min() else{return}
        var inserted=Set<UUID>()
        changeNotes{notes in
            for source in clipboard {
                var n=source;n.id=UUID();n.tick=at+source.tick-first
                guard (0..<current.length).contains(n.tick),notes.count<8192,
                      !notes.contains(where:{$0.tick==n.tick && $0.key==n.key}) else{continue}
                n.length=min(n.length,current.length-n.tick);TrackSong.applyTiming(&n,clipLength:current.length);notes.append(n);inserted.insert(n.id)
            }
        }
        selectedNotes=inserted
    }
    private var newControls:some View {
        SongEventControls(title:"NEW EVENTS",length:isSample ? sampleLength:noteLength,
                          maxLength:max(1,current.length),velocity:velocity,probability:probability,
                          sampleGate:isSample ? gateNewSamples:nil,
                          setLength:{n in
                              if isSample{sampleLength=n;gateNewSamples=true}else{noteLength=n}
                          },setVelocity:{velocity=$0},setProbability:{probability=$0},
                          setGate:{gateNewSamples=$0})
    }
    private var grid:some View {
        GeometryReader{geo in
            let labelWidth:CGFloat=track.kind == .drumRack ? 92:62,rowHeight:CGFloat=track.kind == .oneShot ? max(40,geo.size.height-25):26
            let stepWidth=max(24,(geo.size.width-labelWidth)/CGFloat(max(16,min(current.length,32))))
            let height=CGFloat(keys.count)*rowHeight+24
            let width=CGFloat(current.length)*stepWidth+labelWidth
            ScrollViewReader{scroll in
            ScrollView([.horizontal,.vertical]){
                ZStack(alignment:.topLeading){
                    noteCanvas(labelWidth:labelWidth,rowHeight:rowHeight,stepWidth:stepWidth,width:width,height:height)
                        .frame(width:width,height:height).contentShape(Rectangle())
                        .gesture(SpatialTapGesture().onEnded{g in
                            selectAt(g.location,labelWidth:labelWidth,rowHeight:rowHeight,stepWidth:stepWidth)
                        })
                        .simultaneousGesture(DragGesture(minimumDistance:6,coordinateSpace:.local).onChanged{g in
                            guard selecting,studio.canEditSteps else{return}
                            boxRect=CGRect(x:min(g.startLocation.x,g.location.x),y:min(g.startLocation.y,g.location.y),
                                           width:abs(g.location.x-g.startLocation.x),height:abs(g.location.y-g.startLocation.y))
                            if let box=boxRect {
                                selectedNotes=Set(current.notes.filter{note in
                                    guard let row=keys.firstIndex(of:note.key) else{return false}
                                    let rect=CGRect(x:labelWidth+CGFloat(note.tick)*stepWidth,y:24+CGFloat(row)*rowHeight,
                                                    width:CGFloat(note.length)*stepWidth,height:rowHeight)
                                    return rect.intersects(box)
                                }.map(\.id))
                            }
                        }.onEnded{_ in
                            boxRect=nil;focus.revealSelection(in:current)
                        },including:selecting ? .all:.none)
                    if let box=boxRect {
                        Rectangle().fill(Color.white.opacity(0.09)).overlay{Rectangle().strokeBorder(.white,style:StrokeStyle(lineWidth:1,dash:[4,3]))}
                            .frame(width:box.width,height:box.height).position(x:box.midX,y:box.midY).allowsHitTesting(false)
                    }
                    if studio.canEditSteps,!selecting,let n=selection,let row=keys.firstIndex(of:n.key){
                        SongNoteEndHandle(length:n.length,maxLength:current.length-n.tick,stepWidth:stepWidth){
                            let newLength=$0
                            editSelected{note in note.length=newLength;if isSample{note.gateSample=true};if note.region?.timing.fitted==true{note.region?.fit = .note}}
                        }
                        .frame(width:18,height:max(20,rowHeight-3))
                        .position(x:labelWidth+CGFloat(n.tick+n.length)*stepWidth-9,y:24+CGFloat(row)*rowHeight+rowHeight/2)
                    }
                    // A single scroll target is enough even on very long parts.
                    let tick=focus.visibleTick(length:current.length,playhead:studio.stepPlayhead(clip.id))
                    let row=keys.firstIndex(of:anchorKey) ?? 0
                    Color.clear.frame(width:stepWidth,height:rowHeight).id("note-focus")
                        .position(x:labelWidth+(CGFloat(tick)+0.5)*stepWidth,y:24+(CGFloat(row)+0.5)*rowHeight)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }.frame(width:width,height:height,alignment:.topLeading)
            }.scrollDisabled(selecting)
            .defaultScrollAnchor(track.kind == .drumRack && drumOrder == .bottomFirst && height>geo.size.height ? .bottomLeading:.topLeading)
            .onAppear{scroll.scrollTo("note-focus",anchor:.center)}
            .onChange(of:drumOrder){_,_ in
                if track.kind == .drumRack {scroll.scrollTo("note-focus",anchor:.center)}
            }
            }
        }
    }
    private func selectAt(_ point:CGPoint,labelWidth:CGFloat,rowHeight:CGFloat,stepWidth:CGFloat){
        guard studio.canEditSteps,point.y>=24,point.x>=labelWidth else{return}
        let row=Int((point.y-24)/rowHeight),tick=Int((point.x-labelWidth)/stepWidth)
        guard keys.indices.contains(row),(0..<current.length).contains(tick) else{return}
        let key=keys[row];anchorTick=tick;anchorKey=key;focus.follow=false
        if let n=current.notes.filter({$0.key==key && tick >= $0.tick && tick<$0.tick+$0.length}).max(by:{$0.tick<$1.tick}){
            if selecting {
                if selectedNotes.contains(n.id){selectedNotes.remove(n.id)}else{selectedNotes.insert(n.id)}
            } else {selectedNotes=[n.id]}
        }else if !selecting{
            snapshot()
            if let id=studio.toggleSongNote(clip:clip.id,key:key,tick:tick,
                                            length:isSample ? sampleLength:noteLength,
                                            velocity:velocity,probability:probability,
                                            gateSample:isSample && gateNewSamples){selectedNotes=[id]}
            else{selectedNotes=[]}
        }
    }
    private func noteCanvas(labelWidth:CGFloat,rowHeight:CGFloat,stepWidth:CGFloat,width:CGFloat,height:CGFloat)->some View {
        Canvas{ctx,size in
            let font=Font.system(size:10,design:.monospaced)
            for i in keys.indices {
                let y=24+CGFloat(i)*rowHeight
                ctx.fill(Path(CGRect(x:0,y:y,width:width,height:rowHeight-1)),with:.color(i.isMultiple(of:2) ? Paint.panel:Paint.ground))
                ctx.draw(Text(name(keys[i])).font(font).foregroundStyle(Color.white),at:CGPoint(x:4,y:y+rowHeight/2),anchor:.leading)
            }
            var fine=Path(),beats=Path()
            for t in 0...current.length{
                let x=labelWidth+CGFloat(t)*stepWidth
                if t%4==0 {
                    if t<current.length{ctx.draw(Text(String(t/4+1)).font(font).foregroundStyle(.secondary),at:CGPoint(x:x+3,y:11),anchor:.leading)}
                    beats.move(to:CGPoint(x:x,y:24));beats.addLine(to:CGPoint(x:x,y:height))
                }else{
                    fine.move(to:CGPoint(x:x,y:24));fine.addLine(to:CGPoint(x:x,y:height))
                }
            }
            ctx.stroke(fine,with:.color(Paint.line),lineWidth:0.6)
            ctx.stroke(beats,with:.color(Color.white.opacity(0.23)),lineWidth:0.9)
            for n in current.notes{
                guard let row=keys.firstIndex(of:n.key) else{continue}
                let rect=CGRect(x:labelWidth+CGFloat(n.tick)*stepWidth+1,y:25+CGFloat(row)*rowHeight,
                                width:max(2,CGFloat(n.length)*stepWidth-2),height:rowHeight-3)
                let path=Path(roundedRect:rect,cornerRadius:2)
                let color=Paint.clip(track.strip)
                ctx.fill(path,with:.color(color.opacity(n.chancePercent==0 ? 0.15:0.24+n.velocity*0.5)))
                // Velocity is encoded on the event itself, not on a separate lane.
                let fillHeight=max(1,rect.height*CGFloat(n.velocity)*0.32)
                ctx.fill(Path(CGRect(x:rect.minX+1,y:rect.maxY-fillHeight-1,width:max(0,rect.width-2),height:fillHeight)),with:.color(color))
                if n.chancePercent<100 {
                    ctx.stroke(path,with:.color(.white.opacity(0.7)),style:StrokeStyle(lineWidth:0.9,dash:[3,2]))
                }
                if selectedNotes.contains(n.id){ctx.fill(path,with:.color(Paint.gold.opacity(0.28)));ctx.stroke(path,with:.color(.white),lineWidth:1.6)}
                if n.shiftMS != 0 {
                    let shift=CGFloat(n.shiftMS*studio.session.tempo*4/60000)*stepWidth
                    let x=rect.minX+shift
                    ctx.stroke(Path{p in p.move(to:CGPoint(x:rect.minX,y:rect.minY+2));p.addLine(to:CGPoint(x:x,y:rect.minY+2))},with:.color(.white),lineWidth:1.3)
                }
                let readout=rect.width>=70 ? "V\(Int((n.velocity*127).rounded())) · P\(n.chancePercent)" :
                            rect.width>=30 && n.chancePercent<100 ? "\(n.chancePercent)%" : ""
                if n.repeatCount>1 {
                    for r in 1..<n.repeatCount {
                        let x=rect.minX+rect.width*CGFloat(r)/CGFloat(n.repeatCount)
                        ctx.stroke(Path{p in p.move(to:CGPoint(x:x,y:rect.minY));p.addLine(to:CGPoint(x:x,y:rect.maxY))},with:.color(.white.opacity(0.6)),lineWidth:0.7)
                    }
                }
                if !readout.isEmpty {
                    ctx.draw(Text(readout).font(.system(size:9,weight:.semibold,design:.monospaced)).foregroundStyle(.white),
                             at:CGPoint(x:rect.minX+3,y:rect.minY+7),anchor:.leading)
                }
            }
        }.overlay(alignment:.topLeading) {
            if studio.playing {
                TimelineView(.periodic(from:.now,by:0.05)){_ in
                    if let tick=studio.stepPlayhead(clip.id){
                        Rectangle().fill(Color.white).frame(width:1,height:max(0,height-24))
                            .offset(x:labelWidth+CGFloat(tick)*stepWidth,y:24)
                    }
                }.frame(width:1,height:height).allowsHitTesting(false)
            }
        }
    }
    private var keyboard:some View {
        ScrollView(.horizontal,showsIndicators:false){
            HStack(spacing:3){
                ForEach(track.kind == .drumRack ? Array(0..<16):Array(keys.reversed()),id:\.self){key in
                    SongPerformanceKey(studio:studio,track:track,key:key,label:name(key),clipID:clip.id).frame(width:44,height:38)
                }
            }
        }.frame(height:40)
    }
}

private struct SongNoteEndHandle:View {
    let length:Int,maxLength:Int
    let stepWidth:CGFloat
    let resize:(Int)->Void
    @GestureState private var drag:CGFloat=0
    private func target(_ dx:CGFloat)->Int {
        min(max(1,maxLength),max(1,length+Int((dx/max(1,stepWidth)).rounded())))
    }
    var body:some View{
        ZStack{
            Color.white.opacity(0.08)
            Capsule().fill(Color.white).frame(width:3,height:12)
        }.contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance:2)
                .updating($drag){g,state,_ in state=CGFloat(target(g.translation.width)-length)*stepWidth}
                .onEnded{g in resize(target(g.translation.width))})
            .offset(x:drag)
            .accessibilityElement()
            .accessibilityLabel("Resize selected event")
            .accessibilityValue("\(length) steps")
            .accessibilityAdjustableAction{d in resize(min(max(1,maxLength),max(1,length+(d == .increment ? 1:-1))))}
    }
}

// Folder access is granted by the system picker; files are only copied to a
// temporary staging directory once the user explicitly chooses Load.
private struct SampleImportBrowser:View {
    let onLoad:(URL)->Void
    @Environment(\.dismiss) private var dismiss
    @State private var root:URL?
    @State private var directory:URL?
    @State private var entries:[URL]=[]
    @State private var folderPicker=true
    @State private var picking=false
    @State private var selected:URL?
    @State private var scopedFile:URL?
    @State private var rootAccess=false
    @State private var fileAccess=false
    @State private var player:AVAudioPlayer?
    @State private var failure:String?
    @State private var loading=false
    @State private var search=""
    private func isFolder(_ url:URL)->Bool {(try? url.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) == true}
    private func isAudio(_ url:URL)->Bool {
        if let type=UTType(filenameExtension:url.pathExtension),type.conforms(to:.audio){return true}
        return ["wav","wave","aif","aiff","aifc","m4a","mp3","caf","flac","aac","alac","mp4"].contains(url.pathExtension.lowercased())
    }
    private func browse(_ url:URL) {
        stop();selected=nil
        do {
            let list=try FileManager.default.contentsOfDirectory(at:url,includingPropertiesForKeys:[.isDirectoryKey],options:[.skipsHiddenFiles])
            entries=list.filter{isFolder($0) || isAudio($0)}.sorted{
                let a=isFolder($0),b=isFolder($1)
                return a != b ? a:$0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
            directory=url;search=""
        }catch{failure=error.localizedDescription}
    }
    private func releaseFile() {
        if fileAccess{scopedFile?.stopAccessingSecurityScopedResource()}
        scopedFile=nil;fileAccess=false
    }
    private func stop() {player?.stop();player=nil}
    private func resetAccess() {
        stop();releaseFile()
        if rootAccess{root?.stopAccessingSecurityScopedResource()}
        root=nil;rootAccess=false;directory=nil;entries=[]
    }
    private func audition(_ url:URL) {
        guard !loading else{return}
        stop();selected=url
        do{
            let audio=AVAudioSession.sharedInstance()
            if audio.category != .playAndRecord{try audio.setCategory(.playback,mode:.default)}
            try audio.setActive(true)
            let p=try AVAudioPlayer(contentsOf:url)
            p.volume=0.7;p.prepareToPlay()
            guard p.play() else{throw StudioError("This file could not be previewed.")}
            player=p
        }catch{failure=error.localizedDescription}
    }
    private func picked(_ result:Result<URL,Error>) {
        switch result{
        case .success(let url):
            stop();selected=nil
            if folderPicker{
                resetAccess();root=url;rootAccess=url.startAccessingSecurityScopedResource()
                browse(url)
            }else{
                releaseFile();scopedFile=url;fileAccess=url.startAccessingSecurityScopedResource()
                audition(url)
            }
        case .failure(let error):
            if (error as NSError).code != NSUserCancelledError{failure=error.localizedDescription}
        }
    }
    private func load() {
        guard let selected,!loading else{return}
        loading=true;stop()
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("LightSample-"+UUID().uuidString,isDirectory:true)
        Task {
            do{
                let staged=try await Task.detached(priority:.userInitiated){
                    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
                    let target=dir.appendingPathComponent(selected.lastPathComponent)
                    try FileManager.default.copyItem(at:selected,to:target)
                    return target
                }.value
                loading=false;onLoad(staged)
            }catch{
                try? FileManager.default.removeItem(at:dir)
                loading=false;failure=error.localizedDescription
            }
        }
    }
    var body:some View {
        VStack(spacing:5){
            HStack(spacing:7){
                Text("Sample browser").font(.headline)
                Spacer()
                Button("Folder",systemImage:"folder"){folderPicker=true;picking=true}.buttonStyle(FXButtonStyle())
                Button("File",systemImage:"doc"){folderPicker=false;picking=true}.buttonStyle(FXButtonStyle())
                Button("Cancel"){dismiss()}.buttonStyle(FXButtonStyle()).disabled(loading)
            }
            HStack(spacing:5){
                if let directory,let root,directory != root {
                    Button("Up",systemImage:"chevron.up"){browse(directory.deletingLastPathComponent())}.buttonStyle(FXButtonStyle())
                }
                Text(directory?.lastPathComponent ?? "Choose a sample folder in Files").font(.caption.bold()).lineLimit(1)
                Spacer(minLength:0)
                TextField("Filter samples",text:$search).textFieldStyle(.roundedBorder).frame(maxWidth:180)
            }
            if directory==nil {
                VStack(spacing:8){
                    Image(systemName:"waveform").font(.title)
                    Text("Choose a folder or individual audio file").font(.caption)
                    Text("Long-press a sample to audition. Nothing is added until you tap Load.").font(.caption2).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            }else{
                ScrollView{
                    LazyVStack(spacing:2){
                        ForEach(entries.filter{search.isEmpty || $0.lastPathComponent.localizedCaseInsensitiveContains(search)},id:\.self){url in
                            HStack(spacing:7){
                                Image(systemName:isFolder(url) ? "folder":"waveform")
                                Text(url.lastPathComponent).font(.caption).lineLimit(1)
                                    .frame(maxWidth:.infinity,alignment:.leading)
                                if !isFolder(url) {
                                    Button{audition(url)}label:{Image(systemName:"play.circle.fill").font(.title2)}
                                        .buttonStyle(.plain).accessibilityLabel("Preview "+url.lastPathComponent)
                                }else{Image(systemName:"chevron.right")}
                            }.padding(.horizontal,8).frame(minHeight:40)
                                .background(selected==url ? Paint.raised:Paint.panel)
                                .contentShape(Rectangle())
                                .onTapGesture{if isFolder(url){browse(url)}else{selected=url}}
                                .onLongPressGesture(minimumDuration:0.35){if !isFolder(url){audition(url)}}
                                .accessibilityLabel(url.lastPathComponent)
                        }
                    }
                }.frame(maxHeight:.infinity)
            }
            HStack(spacing:6){
                VStack(alignment:.leading,spacing:2){
                    Text(selected?.lastPathComponent ?? "No sample selected").font(.caption.bold()).lineLimit(1)
                    TimelineView(.periodic(from:.now,by:0.2)){_ in
                        if let player{
                            Text(String(format:"%.1f / %.1f s",player.currentTime,player.duration))
                                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength:0)
                Button("Preview",systemImage:"play.fill"){if let selected{audition(selected)}}.buttonStyle(FXButtonStyle()).disabled(selected==nil || loading)
                Button("Stop",systemImage:"stop.fill"){stop()}.buttonStyle(FXButtonStyle()).disabled(player==nil)
                Button(loading ? "Preparing…":"Load sample",systemImage:"arrow.down.circle.fill",action:load)
                    .buttonStyle(FXButtonStyle(active:selected != nil)).disabled(selected==nil || loading)
            }.padding(5).background(Paint.panel)
        }.padding(8).background(Paint.ground).preferredColorScheme(.dark)
            .fileImporter(isPresented:$picking,allowedContentTypes:folderPicker ? [.folder]:[.audio],onCompletion:picked)
            .interactiveDismissDisabled(loading)
            .alert("Sample preview",isPresented:Binding(get:{failure != nil},set:{if !$0{failure=nil}})){
                Button("OK"){failure=nil}
            }message:{Text(failure ?? "")}
            .onDisappear{resetAccess()}
    }
}
private struct SongSampleDesk:View{
    @ObservedObject var studio:Studio
    let track:SongTrack,clip:SongClip?
    let importFile:()->Void,library:()->Void
    var rackKey:Int?=nil
    private var slot:Int{track.renderStrip(rackKey ?? 0) ?? track.strip}
    @State private var span=1.0
    @State private var origin=0.0
    @State private var addMarker=false
    @State private var repeatPreview=false
    @State private var clipScope=false
    @State private var chopKey=0
    @State private var livePreview=false
    @State private var auditionWork:Task<Void,Never>?
    private var assists=ChopAssistPreferences()
    private var pad:Pad{studio.session.pads[slot]}
    private var currentClip:SongClip? {
        guard let id=clip?.id,let c=studio.song.clip(id),c.track==track.id else{return nil}
        return c
    }
    private var clipRegion:SongSampleRegion?{track.kind == .audio ? currentClip?.notes.first?.region:nil}
    private var baseSource:Sample?{studio.session.samples.first{$0.id==pad.sample}}
    private var editingClip:Bool {track.kind == .chops && clipScope && currentClip != nil}
    private var selectedChop:SongSampleRegion? {
        if editingClip,let r=currentClip?.region(for:chopKey){return r}
        return baseSource?.songRegion(editingClip ? chopKey:min(max(0,studio.slice),max(0,(baseSource?.count ?? 1)-1)))
    }
    private var source:Sample?{studio.session.samples.first{$0.id==(track.kind == .chops ? selectedChop?.asset ?? pad.sample:clipRegion?.asset ?? pad.sample)}}
    private var part:Int{editingClip ? chopKey:min(max(0,studio.slice),max(0,(source?.count ?? 1)-1))}
    private var chopKeys:[Int] {
        var keys=Set(0..<(baseSource?.count ?? 0))
        if editingClip,let c=currentClip {
            keys.formUnion(c.notes.map(\.key));keys.formUnion(c.chopOverrides?.keys.map{$0} ?? [])
        }
        return keys.sorted()
    }
    private var canEdit:Bool {editingClip ? studio.canEditClipChops:track.kind == .oneShot ? studio.canEditOneShot:track.kind == .chops ? !studio.playing:studio.canEditSteps}
    private func showSliceSource() {
        clipScope=false;auditionWork?.cancel();studio.stopChopPreview()
        if let asset=pad.sample{studio.selectSample(asset)}
    }
    private func addSliceMode(){showSliceSource();addMarker.toggle()}
    private func sliceSource(_ method:ChopMethod,count:Int?=nil){
        showSliceSource();addMarker=false
        studio.regenerateChops(method,assist:assists.settings,changing:{if let count{$0.equalCount=count}})
    }
    private var clipNote:SongNote? {editingClip ? currentClip?.notes.first(where:{$0.key==chopKey}):nil}
    private var remainingTicks:Int? {editingClip ? currentClip.map{max(1,$0.length-(clipNote?.tick ?? 0))}:nil}
    private func selectChop(_ key:Int,audition:Bool=false) {
        auditionWork?.cancel()
        studio.stopChopPreview()
        if editingClip{chopKey=key}
        else{studio.slice=key;chopKey=key}
        if audition {
            let r=editingClip ? currentClip?.region(for:key) ?? baseSource?.songRegion(key):baseSource?.songRegion(key)
            if let r {
                let n=editingClip ? currentClip?.notes.first(where:{$0.key==key}):nil
                studio.previewSongRegion(r,noteTicks:n?.length,clipTicks:editingClip ? currentClip.map{max(1,$0.length-(n?.tick ?? 0))}:nil,repeatPreview:repeatPreview)
            }
        }
    }
    private func previewSelected() {
        guard let r=selectedChop else{return}
        studio.previewSongRegion(r,noteTicks:clipNote?.length,clipTicks:remainingTicks,repeatPreview:repeatPreview)
    }
    private func snappedRegion(_ region:SongSampleRegion,original:SongSampleRegion,source:Sample,
                               limits:ClosedRange<Int>,assist:ChopAssistSettings)->SongSampleRegion {
        var r=region
        r.start=min(limits.upperBound-1,max(limits.lowerBound,r.start))
        r.end=min(limits.upperBound,max(r.start+1,r.end))
        if r.start != original.start{
            r.start=studio.snapChopBoundary(r.start,source:source,bounds:limits.lowerBound...(r.end-1),assist:assist)
        }
        if r.end != original.end{
            r.end=studio.snapChopBoundary(r.end,source:source,bounds:(r.start+1)...limits.upperBound,assist:assist)
        }
        return r
    }
    private func editSelectedChop(assist override:ChopAssistSettings?=nil,_ change:(inout SongSampleRegion)->Void) {
        guard canEdit,var region=selectedChop,let s=source else{return}
        let original=region
        change(&region)
        let key=part
        let limits:ClosedRange<Int>
        if !editingClip,(0..<s.count).contains(key){
            let lower=key==0 ? 0:s.cuts[key-1]+1
            let upper=key+1==s.count ? s.frames:s.cuts[key+2]-1
            limits=lower...upper
        }else{limits=0...s.frames}
        region=snappedRegion(region,original:original,source:s,limits:limits,assist:override ?? assists.settings)
        guard region != original else{return}
        if editingClip,let c=currentClip {
            studio.editClipChop(c.id,key:chopKey,region:region)
        }else{
            let key=part
            studio.editChops{map in
                guard map.options.voices.indices.contains(key) else{return}
                // Move the outer boundary first when the selection moves forward.
                if region.start>map.cuts[key] {
                    map.move(key+1,to:region.end,frames:s.frames)
                    map.move(key,to:region.start,frames:s.frames)
                }else{
                    map.move(key,to:region.start,frames:s.frames)
                    map.move(key+1,to:region.end,frames:s.frames)
                }
                map.options.voices[key].pitch=region.pitch
                map.options.voices[key].reverse=region.reverse
                map.options.voices[key].stretch=region.stretch
                map.options.voices[key].fit=region.fit
            }
        }
        if livePreview{
            auditionWork?.cancel()
            auditionWork=Task {
                do{try await Task.sleep(for:.milliseconds(120))}catch{return}
                guard !Task.isCancelled else{return}
                // Use the edited region rather than an outdated view snapshot.
                let updated=editingClip ? studio.song.clip(currentClip?.id ?? UUID())?.region(for:chopKey):studio.sample?.songRegion(part)
                if let updated{studio.previewSongRegion(updated,noteTicks:clipNote?.length,clipTicks:remainingTicks,repeatPreview:repeatPreview)}
            }
        }
    }
    private func updateRegion(_ change:(inout SongSampleRegion)->Void){
        guard canEdit,let source else{return}
        if track.kind == .oneShot,let old=studio.oneShotRegion(track.id) {
            var r=old;change(&r)
            r=snappedRegion(r,original:old,source:source,limits:0...source.frames,assist:assists.settings)
            if r != old{studio.editOneShot(track.id,region:r)}
        }else if let c=clip,track.kind == .audio,let old=clipRegion {
            var r=old;change(&r)
            let next=snappedRegion(r,original:old,source:source,limits:0...source.frames,assist:assists.settings)
            guard next != old else{return}
            studio.changeNotesLive(c.id){notes in if !notes.isEmpty{notes[0].region=next}}
        }else{
            let b=pad.region(in:source) ?? ChopRegion(start:0,end:source.frames)
            let old=SongSampleRegion(asset:source.id,start:b.start,end:b.end,pitch:pad.semitones,reverse:pad.reverse,stretch:pad.playbackMode == .stretch)
            var r=old;change(&r)
            r=snappedRegion(r,original:old,source:source,limits:0...source.frames,assist:assists.settings)
            if r.start != old.start || r.end != old.end{studio.mixPad(slot,\.chopRegion,ChopRegion(start:r.start,end:r.end))}
            if r.pitch != old.pitch{studio.mixPad(slot,\.semitones,r.pitch)}
            if r.reverse != old.reverse{studio.mixPad(slot,\.reverse,r.reverse)}
            if r.stretch != old.stretch{studio.mixPad(slot,\.sampleMode,r.stretch ? .stretch:.repitch)}
        }
    }
    var body:some View{
        VStack(spacing:4){
            HStack(spacing:4){
                Text(source.map{s in s.factoryPack != nil && track.kind != .chops ? s.name+" · "+s.title(pad.slice):s.name} ?? "No sample loaded").font(.caption.bold()).lineLimit(1)
                Spacer(minLength:0)
                if let s=source{
                    ChopAssistBar(preferences:assists,count:s.transients(threshold:assists.settings.thresholdDB).count,compact:true)
                        .fixedSize(horizontal:true,vertical:false)
                }
                Menu {
                    Button("Import",systemImage:"folder",action:importFile)
                    Button("Library",systemImage:"books.vertical",action:library)
                }label:{
                    Label("Sample",systemImage:"folder").font(.caption).lineLimit(1)
                }.disabled(studio.playing)
            }.frame(height:32)
            if let s=source{
                if track.kind == .chops{
                    HStack(spacing:5){
                        if currentClip != nil {
                            Button("Part edits"){clipScope=true;addMarker=false;auditionWork?.cancel();studio.stopChopPreview();chopKey=currentClip?.notes.first?.key ?? 0}
                                .buttonStyle(FXButtonStyle(active:editingClip))
                            Button("Slice source"){showSliceSource()}
                                .buttonStyle(FXButtonStyle(active:!editingClip)).disabled(studio.playing)
                        }
                        Text("\(baseSource?.count ?? 0) slices").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        Spacer(minLength:0)
                        Button(addMarker && !editingClip ? "Add slice ON":"Add slice",systemImage:"plus"){addSliceMode()}
                            .buttonStyle(FXButtonStyle(active:addMarker && !editingClip)).disabled(studio.playing || baseSource==nil || (baseSource?.count ?? 16)>=16)
                        Button("Auto slice",systemImage:"scissors"){sliceSource(.transient)}
                            .buttonStyle(FXButtonStyle()).disabled(studio.playing || baseSource==nil)
                        Menu("Equal slices"){ForEach([4,8,16],id:\.self){n in Button("\(n) slices"){sliceSource(.equal,count:n)}}}
                            .buttonStyle(FXButtonStyle()).disabled(studio.playing || baseSource==nil)
                        Button("Undo",systemImage:"arrow.uturn.backward"){showSliceSource();studio.recallChops(redo:false)}
                            .buttonStyle(FXButtonStyle()).disabled(studio.playing || studio.undoChops.isEmpty)
                        if editingClip,studio.playing {
                            TimelineView(.periodic(from:.now,by:0.25)){_ in
                                Text(studio.preparingStretch ? "Preparing HQ audio" : cr_timeline_pending(studio.sound.core) ? "Queued for next bar":"Live part edits")
                                    .font(.caption2).foregroundStyle(Paint.wave)
                            }
                        }
                        if editingClip,let c=currentClip,let r=selectedChop {
                            Button("Add at start",systemImage:"plus"){studio.editClipChop(c.id,key:chopKey,region:r,addAtStart:true)}
                                .buttonStyle(FXButtonStyle()).disabled(!canEdit || c.notes.contains{$0.key==chopKey && $0.tick==0})
                        }
                    }
                    ChopWave(studio:studio,source:s,span:$span,origin:$origin,touched:{frame in
                        if editingClip {previewSelected()}
                        else if addMarker && canEdit{studio.insertChop(at:frame,assist:assists.settings)}
                        else{
                            let key=min(s.count-1,max(0,s.cuts.lastIndex{$0<=frame} ?? 0))
                            studio.slice=key;chopKey=key
                            studio.previewChop(s,part:key,repeatPreview:repeatPreview)
                        }
                    },regionOverride:editingClip ? selectedChop.map{ChopRegion(start:$0.start,end:$0.end)}:nil,
                    moveOverride:editingClip ? {side,frame in
                        editSelectedChop{r in
                            if side==0{r.start=min(r.end-1,max(0,frame))}
                            else{r.end=max(r.start+1,min(s.frames,frame))}
                        }
                    }:nil,assist:assists.settings,handlesEnabled:canEdit).disabled(!canEdit && !editingClip)
                    chopControls(s)
                    ScrollView(.horizontal,showsIndicators:false){
                        HStack(spacing:3){
                            ForEach(chopKeys,id:\.self){key in
                                Button{selectChop(key,audition:true)}label:{
                                    VStack(spacing:1){
                                        Text(String(format:"%02d",key+1)).font(.caption.bold())
                                        Text((editingClip ? currentClip?.region(for:key):baseSource?.songRegion(key))?.timing.title ?? "Chop")
                                            .font(.system(size:8)).lineLimit(1)
                                    }.frame(width:48,height:34)
                                        .background(part==key ? Paint.raised:Paint.panel)
                                        .overlay{Rectangle().strokeBorder(part==key ? Paint.wave:Paint.line)}
                                }.buttonStyle(.plain).accessibilityLabel("Preview chop \(key+1)")
                            }
                        }
                    }.frame(height:34)

                }else{
                    let r=studio.oneShotRegion(track.id) ?? clipRegion ?? SongSampleRegion(asset:s.id,start:pad.region(in:s)?.start ?? 0,end:pad.region(in:s)?.end ?? s.frames,pitch:pad.semitones,reverse:pad.reverse,stretch:pad.playbackMode == .stretch)
                    ChopWave(studio:studio,source:s,span:$span,origin:$origin,touched:{_ in
                        var audition=r
                        if track.kind == .audio && audition.stretch && currentClip != nil{audition.fit = .note}
                        studio.previewSongRegion(audition,noteTicks:currentClip?.notes.first?.length,clipTicks:currentClip?.length)
                    },regionOverride:ChopRegion(start:r.start,end:r.end),moveOverride:{side,frame in
                        updateRegion{region in
                            if side==0{region.start=min(region.end-1,max(0,frame))}
                            else{region.end=min(s.frames,max(region.start+1,frame))}
                        }
                    },assist:assists.settings,handlesEnabled:canEdit)
                    HStack(spacing:5){
                        ParameterKnob(label:"Start",readout:String(format:"%.3fs",Double(r.start)/Double(sampleRate)),value:Binding(get:{Double(r.start)},set:{v in updateRegion{$0.start=min($0.end-1,max(0,Int(v.rounded())))}}),range:0...Double(max(1,s.frames-1)),entryScale:.seconds(0...Double(max(1,s.frames-1))))
                        ParameterKnob(label:"End",readout:String(format:"%.3fs",Double(r.end)/Double(sampleRate)),value:Binding(get:{Double(r.end)},set:{v in updateRegion{$0.end=min(s.frames,max($0.start+1,Int(v.rounded())))}}),range:1...Double(max(2,s.frames)),entryScale:.seconds(1...Double(max(2,s.frames))))
                        ParameterKnob(label:"Pitch",readout:String(format:"%+d st",r.pitch),value:Binding(get:{Double(r.pitch)},set:{v in updateRegion{$0.pitch=Int(v.rounded())}}),range:-24...24)
                        Button(r.reverse ? "Reverse ON":"Reverse"){updateRegion{$0.reverse.toggle()}}
                            .buttonStyle(FXButtonStyle(active:r.reverse))
                        Button(r.stretch ? "HQ Stretch":"Repitch"){updateRegion{$0.stretch.toggle()}}
                            .buttonStyle(FXButtonStyle(active:r.stretch))
                        if track.kind == .oneShot {
                            ParameterKnob(label:"Length",readout:"\(r.stretchPercent ?? 100)%",value:Binding(get:{Double(r.stretchPercent ?? 100)},set:{v in
                                updateRegion{$0.stretchPercent=Int(v.rounded());$0.stretch=true}
                            }),range:25...400)
                        }
                        Spacer(minLength:0)
                        Button("Preview",systemImage:"speaker.wave.2"){
                            var audition=r
                            if track.kind == .audio && audition.stretch && currentClip != nil {audition.fit = .note}
                            studio.previewSongRegion(audition,noteTicks:currentClip?.notes.first?.length,clipTicks:currentClip?.length)
                        }
                        Button("Stop",systemImage:"stop.fill"){studio.stopChopPreview()}
                    }.font(.caption).buttonStyle(.bordered).disabled(!canEdit)
                    if track.kind == .oneShot {
                        HStack{
                            Text("Track sound · all hits using this sample")
                            Spacer()
                            if studio.playing {
                                TimelineView(.periodic(from:.now,by:0.15)){_ in
                                    Text(studio.trackRecording != nil ? "Finish recording to edit" : studio.preparingStretch || cr_timeline_pending(studio.sound.core) ? "Waiting for part switch" : studio.preparingOneShot ? "Preparing HQ audio…" : cr_sound_edit_pending(studio.sound.core) ? "Applying…" : "Live · next hit")
                                        .foregroundStyle(Paint.wave)
                                }
                            }
                        }.font(.caption2).foregroundStyle(.secondary)
                    }
                    if track.kind == .audio,let c=clip,c.track==track.id,let n=c.notes.first {
                        audioEventControls(c,n)
                    }
                }
            }else{
                VStack(spacing:8){
                    Image(systemName:"waveform").font(.largeTitle).foregroundStyle(.secondary)
                    Text("Import a recording or sample").font(.headline)
                    Button("Choose audio file",systemImage:"folder",action:importFile).buttonStyle(.bordered)
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }.onAppear{
            if let s=source{studio.selectSample(s.id)}
            if let first=currentClip?.notes.first{chopKey=first.key}
            if studio.playing && track.kind == .chops && currentClip != nil{clipScope=true}
        }.onChange(of:studio.playing){_,running in
            if running && track.kind == .chops && currentClip != nil{clipScope=true;addMarker=false}
        }.onChange(of:source?.id){_,id in if let id{studio.selectSample(id);span=1;origin=0}}
        .onChange(of:currentClip?.id){_,_ in chopKey=currentClip?.notes.first?.key ?? 0}
        .onDisappear{auditionWork?.cancel();studio.stopChopPreview()}
    }
    private func audioEventControls(_ c:SongClip,_ n:SongNote)->some View {
        ScrollView(.horizontal,showsIndicators:false) {
            SongEventControls(title:"AUDIO PART",length:c.length,maxLength:TrackSong.maxTicks,
                              velocity:n.velocity,probability:n.chancePercent,lengthLocked:studio.playing,
                              setLength:{studio.resizeSongClip(c.id,length:$0)},
                              setVelocity:{studio.editSongNote(clip:c.id,note:n.id,velocity:$0)},
                              setProbability:{studio.editSongNote(clip:c.id,note:n.id,probability:$0)})
        }.frame(height:42).background(Paint.panel).disabled(!studio.canEditSteps)
    }
    private func cleanChopEdges() {
        guard canEdit,let s=source,let r=selectedChop else{return}
        let key=part
        let lower = !editingClip && key>0 && key<s.count ? s.cuts[key-1]+1:0
        let upper = !editingClip && key+1<s.count ? s.cuts[key+2]-1:s.frames
        let start=studio.zeroChopBoundary(r.start,source:s,bounds:lower...(r.end-1),enabled:true)
        let end=studio.zeroChopBoundary(r.end,source:s,bounds:(start+1)...upper,enabled:true)
        editSelectedChop(assist:.free){$0.start=start;$0.end=end}
    }
    private func nudgeChop(_ frames:Int) {
        guard let s=source,let r=selectedChop else{return}
        let length=r.end-r.start
        let start=min(s.frames-length,max(0,r.start+frames))
        // Exact nudges deliberately bypass snapping; they preserve the length.
        editSelectedChop(assist:.free){$0.start=start;$0.end=start+length}
    }
    private func chopControls(_ s:Sample)->some View{
        VStack(spacing:3){
            HStack(spacing:4){
                Button(studio.preparingPreview ? "Preparing…":"Preview",systemImage:"play.fill"){previewSelected()}.buttonStyle(FXButtonStyle())
                    .disabled(selectedChop==nil)
                Button("Stop",systemImage:"stop.fill"){auditionWork?.cancel();studio.stopChopPreview()}.buttonStyle(FXButtonStyle())
                Button(repeatPreview ? "Loop ON":"Loop"){repeatPreview.toggle();if repeatPreview{previewSelected()}else{studio.stopChopPreview()}}
                    .buttonStyle(FXButtonStyle(active:repeatPreview))
                Button(livePreview ? "Auto audition ON":"Auto audition"){livePreview.toggle()}.buttonStyle(FXButtonStyle(active:livePreview))
                Button("Zoom",systemImage:"plus.magnifyingglass"){
                    if let r=selectedChop{
                        span=max(0.001,min(1,Double(r.end-r.start)/Double(s.frames)*1.2))
                        origin=max(0,min(1-span,Double(r.start)/Double(s.frames)-span*0.08))
                    }
                }.buttonStyle(FXButtonStyle())
                Button("Fit"){span=1;origin=0}.buttonStyle(FXButtonStyle())
                Menu("Trim",systemImage:"scissors"){
                    Button("Clean both edges · zero crossing"){cleanChopEdges()}
                    Button("Snap start to transient"){
                        if let r=selectedChop,let nearest=s.transients(threshold:assists.settings.thresholdDB).filter({$0.frame<r.end}).min(by:{abs($0.frame-r.start)<abs($1.frame-r.start)}) {
                            var options=assists.settings;options.snapTransients=false
                            editSelectedChop(assist:options){$0.start=nearest.frame}
                        }
                    }
                    Button("Snap end to transient"){
                        if let r=selectedChop,let nearest=s.transients(threshold:assists.settings.thresholdDB).filter({$0.frame>r.start}).min(by:{abs($0.frame-r.end)<abs($1.frame-r.end)}) {
                            var options=assists.settings;options.snapTransients=false
                            editSelectedChop(assist:options){$0.end=nearest.frame}
                        }
                    }
                    Button("Nudge earlier 1 ms"){nudgeChop(-44)}
                    Button("Nudge later 1 ms"){nudgeChop(44)}
                }.disabled(!canEdit || selectedChop==nil)
                if !editingClip {
                    Button("Merge",systemImage:"arrow.left.and.right"){studio.editChops{$0.remove(boundary:part+1)}}
                        .buttonStyle(FXButtonStyle()).disabled(!canEdit || part+1>=s.count)
                }
                Spacer(minLength:0)
            }.font(.caption2)
            if let r=selectedChop {
                HStack(spacing:5){
                    DeskDial(label:"Start",valueText:String(format:"%.3f s",Double(r.start)/Double(sampleRate)),value:Binding(get:{Double(r.start)/Double(max(1,s.frames-1))},set:{v in editSelectedChop{$0.start=min($0.end-1,Int((v*Double(s.frames-1)).rounded()))}}),compact:true,entryScale:.seconds(0...Double(max(1,s.frames-1)))).frame(minWidth:80,maxWidth:115)
                    DeskDial(label:"End",valueText:String(format:"%.3f s",Double(r.end)/Double(sampleRate)),value:Binding(get:{Double(r.end)/Double(s.frames)},set:{v in editSelectedChop{$0.end=max($0.start+1,Int((v*Double(s.frames)).rounded()))}}),compact:true,entryScale:.seconds(0...Double(s.frames))).frame(minWidth:80,maxWidth:115)
                    DeskDial(label:"Pitch",valueText:String(format:"%+d st",r.pitch),value:Binding(get:{Double(r.pitch+24)/48},set:{v in editSelectedChop{$0.pitch=Int((v*48).rounded())-24}}),compact:true,entryScale:.linear(-24...24,unit:"st")).frame(minWidth:65,maxWidth:85)
                    FXMenu(title:"Chop length",value:r.timing.title,width:86,showTitle:false,
                           options:ChopFit.allCases.map{fit in
                               FXMenuOption(title:fit.title,selected:r.timing==fit){editSelectedChop{$0.fit=fit;if fit.fitted{$0.stretch=true}}}
                           })
                    Button(r.stretch || r.timing.fitted ? "HQ Stretch":"Repitch"){
                        editSelectedChop{$0.stretch = !($0.stretch || $0.timing.fitted);if !$0.stretch{$0.fit = .natural}}
                    }.buttonStyle(FXButtonStyle(active:r.stretch || r.timing.fitted))
                    Button(r.reverse ? "Reverse ON":"Reverse"){editSelectedChop{$0.reverse.toggle()}}
                        .buttonStyle(FXButtonStyle(active:r.reverse))
                    Spacer(minLength:0)
                    VStack(alignment:.trailing,spacing:2){
                        Text(String(format:"%.3f s",Double(r.end-r.start)/Double(sampleRate))).font(.caption2.monospacedDigit())
                        if let ticks=r.timing.previewTicks(note:clipNote?.length,clip:remainingTicks){
                            let seconds=Double(ticks)*60/(studio.session.tempo*4)
                            Text(String(format:"→ %.2f s",seconds)).font(.caption2.monospacedDigit()).foregroundStyle(Paint.wave)
                        }
                    }
                }.disabled(!canEdit)
            }
        }.font(.caption2).padding(3).background(Paint.panel)
    }

}
// Shared native synth desk, used by the track-first and legacy bank workspaces.
// A fixed, landscape-friendly synth desk. Every section occupies one control
// band; no scrolling or hidden rows of parameters.
struct SynthHardwareKnob:View {
    let label:String,readout:String
    @Binding var value:Double
    var height:CGFloat
    var step:Double?=nil
    var entryScale:KnobEntryScale
    var accent:Color=Paint.wave
    var panel:Color=Paint.raised
    @State private var origin:Double?
    private var diameter:CGFloat {min(47,max(18,height-34))}
    private var face:some View {
        ZStack{
            Circle().trim(from:0,to:0.75).stroke(Color(white:0.12),lineWidth:2.5).rotationEffect(.degrees(135))
            Circle().trim(from:0,to:0.75*max(0,min(1,value))).stroke(accent,lineWidth:2.5).rotationEffect(.degrees(135))
            Circle().fill(Paint.panel).padding(5)
            Capsule().fill(.white).frame(width:2,height:max(5,diameter*0.22))
                .offset(y:-diameter*0.24).rotationEffect(.degrees(-135+270*value))
        }.frame(width:diameter,height:diameter)
    }
    private func apply(_ raw:Double) {
        let bounded=min(1,max(0,raw))
        value=step.map{min(1,max(0,(bounded/$0).rounded()*$0))} ?? bounded
    }
    var body:some View {
        Group {
            if height<54 {
                HStack(spacing:4){
                    face
                    VStack(alignment:.leading,spacing:2){
                        Text(label).font(.system(size:10,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                        KnobExactReadout(label:label,readout:readout,scale:entryScale,fraction:value,apply:apply,
                            font:.system(size:10,weight:.medium,design:.monospaced))
                    }
                }
            } else {
                VStack(spacing:2){
                    Text(label).font(.system(size:11,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                    face
                    KnobExactReadout(label:label,readout:readout,scale:entryScale,fraction:value,apply:apply,
                        font:.system(size:11,weight:.medium,design:.monospaced))
                }
            }
        }.padding(.horizontal,3).frame(maxWidth:.infinity).frame(height:height)
        .background(panel,in:RoundedRectangle(cornerRadius:3))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance:5).onChanged{g in
            if origin==nil{origin=value};apply((origin ?? value)-g.translation.height/110)
        }.onEnded{_ in origin=nil})
        .accessibilityElement(children:.contain).accessibilityLabel(label).accessibilityValue(readout)
        .accessibilityAdjustableAction{d in apply(value+(d == .increment ? (step ?? 0.025):-(step ?? 0.025)))}
    }
}
private struct SynthCompactChoice:View {
    let title:String,value:String,options:[FXMenuOption]
    var width:CGFloat?=nil
    var body:some View {
        Menu {
            ForEach(options.indices,id:\.self){i in
                let option=options[i]
                Button(action:option.action){
                    if option.selected{Label(option.title,systemImage:"checkmark")}
                    else{Text(option.title)}
                }
            }
        } label:{
            HStack(spacing:3){
                Text(value).font(.system(size:11,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                Image(systemName:"chevron.down").font(.system(size:8,weight:.semibold))
            }.padding(.horizontal,5)
                .frame(maxWidth:.infinity).frame(height:25)
                .background(Paint.raised,in:RoundedRectangle(cornerRadius:3))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).frame(width:width)
            .accessibilityLabel(title).accessibilityValue(value).disabled(options.isEmpty)
    }
}
// Keep auditioning on the same instrument with the transport and keys in reach.
private struct SignatureBank: View {
    let current: String?
    let choose: (SynthSettings) -> Void
    @State private var category = "Keys"
    @State private var offset = 0

    private var voices: [SignaturePatch] {
        SignaturePatch.all.filter { $0.category == category }
    }
    private var picker: some View {
        Menu {
            ForEach(SignaturePatch.categories,id:\.self) { name in
                Button {
                    category = name
                    offset = 0
                } label: {
                    if name == category { Label(name,systemImage:"checkmark") }
                    else { Text(name) }
                }
            }
        } label: {
            HStack(spacing:3) {
                Text(category).font(.system(size:12,weight:.bold))
                Image(systemName:"chevron.down").font(.system(size:9))
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
                .background(Paint.raised,in:RoundedRectangle(cornerRadius:4))
        }.accessibilityLabel("Sound category").accessibilityValue(category)
    }
    private func patchKey(_ patch:SignaturePatch,detail:Bool) -> some View {
        let selected = current == patch.name
        let colour = patch.engine.panelAccent
        return Button { choose(patch.settings) } label: {
            VStack(alignment:.leading,spacing:1) {
                Text(patch.name).font(.system(size:12,weight:.semibold))
                if detail {
                    Text(patch.tags.prefix(2).joined(separator:" · "))
                        .font(.system(size:10)).opacity(0.8)
                }
            }.lineLimit(1).minimumScaleFactor(0.72)
                .padding(.horizontal,7)
                .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
                .foregroundStyle(selected ? Color.black : Color.white)
                .background(selected ? colour : Paint.raised)
                .overlay(alignment:.leading) { Rectangle().fill(colour).frame(width:3) }
                .clipShape(RoundedRectangle(cornerRadius:4))
        }.accessibilityLabel(patch.name+", "+patch.engine.title)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
    var body:some View {
        GeometryReader { geo in
            let rows = geo.size.height >= 68 ? 2 : 1
            let columns = geo.size.width >= 550 ? 4 : 3
            let count = rows * columns
            let bank = voices
            let start = (offset / count) * count
            let pages = max(1,(bank.count + count - 1) / count)
            HStack(spacing:4) {
                VStack(spacing:3) {
                    picker
                    if rows == 2 {
                        Text("\(start / count + 1) / \(pages)").font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary).frame(height:20)
                    }
                }.frame(width:76)
                Button { offset = ((start / count + pages - 1) % pages) * count } label: {
                    Image(systemName:"chevron.left").frame(width:28).frame(maxHeight:.infinity).contentShape(Rectangle())
                }.disabled(pages == 1).accessibilityLabel("Previous sounds")
                VStack(spacing:3) {
                    ForEach(0..<rows,id:\.self) { row in
                        HStack(spacing:3) {
                            ForEach(0..<columns,id:\.self) { column in
                                let i = start + row * columns + column
                                if bank.indices.contains(i) {
                                    patchKey(bank[i],detail:geo.size.height >= CGFloat(rows * 39))
                                } else {
                                    Color.clear.frame(maxWidth:.infinity,maxHeight:.infinity)
                                }
                            }
                        }.frame(maxHeight:.infinity)
                    }
                }
                Button { offset = ((start / count + 1) % pages) * count } label: {
                    Image(systemName:"chevron.right").frame(width:28).frame(maxHeight:.infinity).contentShape(Rectangle())
                }.disabled(pages == 1).accessibilityLabel("Next sounds")
            }.buttonStyle(.plain).frame(width:geo.size.width,height:geo.size.height)
        }.onAppear {
            if let active=SignaturePatch.all.first(where:{$0.name==current}) {
                category=active.category
                offset=SignaturePatch.all.filter{$0.category==active.category}.firstIndex(where:{$0.name==current}) ?? 0
            }
        }
    }
}

struct LightSynthDesk:View {
    let settings:SynthSettings
    let update:(SynthSettings)->Void
    var instrumentOptions:[FXMenuOption]=[]
    var instrumentSelectionLocked=false
    @State private var page:Int
    @State private var activeParameter=""
    @State private var patches:[SavedSynthPatch]=[]
    @State private var saveName=""
    @State private var showSave=false
    @State private var showPatchBank=false
    @State private var errorMessage:String?
    @State private var waveCycleSize=2048
    @State private var chooseCycle=false
    @State private var importingWave=false
    @State private var waveBusy=false
    private var accent:Color{settings.mode.panelAccent}
    private var panel:Color{settings.mode.panelBackground}
    init(settings:SynthSettings,update:@escaping(SynthSettings)->Void,
         instrumentOptions:[FXMenuOption]=[],instrumentSelectionLocked:Bool=false,initialPage:Int=0) {
        self.settings=settings;self.update=update;self.instrumentOptions=instrumentOptions
        self.instrumentSelectionLocked=instrumentSelectionLocked;_page=State(initialValue:initialPage)
    }
    private func edit(_ change:(inout SynthSettings)->Void) {
        var next=settings;change(&next);update(next)
    }
    private func changeEngine(_ mode:SynthMode){
        guard settings.mode != mode else{return}
        edit{$0.mode=mode;$0.patchName=nil}
        activeParameter="";page=0
    }
    private func recall(_ settings:SynthSettings){
        update(settings);activeParameter="";page=0
    }
    private func refreshPatches(){
        do{patches=try SynthPatchLibrary.load()}catch{errorMessage=error.localizedDescription}
    }
    private func savePatch(){
        let requested=String(saveName.trimmingCharacters(in:.whitespacesAndNewlines).prefix(64))
        guard !requested.isEmpty else{return}
        do{
            var bank=try SynthPatchLibrary.load(),name=requested,number=2
            // Save as a new patch; never silently overwrite an existing sound.
            while bank.contains(where:{$0.name==name && $0.settings.mode==settings.mode}){
                let suffix=" \(number)";name=String(requested.prefix(64-suffix.count))+suffix;number+=1
            }
            var patch=settings;patch.patchName=name
            bank.append(SavedSynthPatch(name:name,settings:patch))
            try SynthPatchLibrary.save(bank);patches=bank;update(patch)
        }catch{errorMessage=error.localizedDescription}
    }
    private func deletePatches(_ offsets:IndexSet){
        let ids=Set(offsets.compactMap{patches.indices.contains($0) ? patches[$0].id:nil})
        do{
            let bank=try SynthPatchLibrary.load().filter{!ids.contains($0.id)}
            try SynthPatchLibrary.save(bank);patches=bank
        }catch{errorMessage=error.localizedDescription}
    }
    private func importTable(_ result:Result<URL,Error>){
        do{
            let url=try result.get(),size=waveCycleSize
            waveBusy=true
            Task{
                defer{waveBusy=false}
                do{
                    let table=try await Task.detached(priority:.userInitiated){try SampleIO.readWavetable(url,cycleSize:size)}.value
                    edit{$0.wavetable=table;$0.mode = .wavetable;$0.patchName=nil}
                    activeParameter="Loaded "+table.name
                }catch{errorMessage=error.localizedDescription}
            }
        }catch{errorMessage=error.localizedDescription}
    }
    private func dial(_ label:String,_ key:WritableKeyPath<SynthSettings,Double>,_ limits:ClosedRange<Double>,_ format:String,height:CGFloat,log logarithmic:Bool=false)->some View{
        let value=settings[keyPath:key]
        let low=logarithmic ? log(limits.lowerBound):limits.lowerBound
        let high=logarithmic ? log(limits.upperBound):limits.upperBound
        return SynthHardwareKnob(label:label,readout:String(format:format,value),value:Binding(get:{
            let bounded=min(limits.upperBound,max(limits.lowerBound,settings[keyPath:key]))
            return ((logarithmic ? log(bounded):bounded)-low)/(high-low)
        },set:{fraction in
            let raw=low+fraction*(high-low),v=logarithmic ? exp(raw):raw
            activeParameter=label+"  "+String(format:format,v);edit{$0[keyPath:key]=v}
        }),height:height,entryScale:.actual(limits,logarithmic:logarithmic,unit:KnobEntryScale.unit(from:String(format:format,value))),accent:accent,panel:panel)
    }
    private func chooser<T:Hashable>(_ name:String,_ key:WritableKeyPath<SynthSettings,T>,_ choices:[T],_ title:@escaping(T)->String)->some View {
        SynthCompactChoice(title:name,value:title(settings[keyPath:key]),options:choices.map{choice in
            FXMenuOption(title:title(choice),selected:settings[keyPath:key]==choice){edit{$0[keyPath:key]=choice}}
        })
    }
    var body:some View {
        VStack(spacing:3) {
            HStack(spacing:3) {
                if !instrumentOptions.isEmpty {
                    SynthCompactChoice(title:"Instrument source",value:"Light Synth",options:instrumentOptions,width:75)
                        .disabled(instrumentSelectionLocked)
                }
                ForEach(SynthMode.displayOrder,id:\.self){mode in
                    Button{changeEngine(mode)}label:{
                        Text(mode.panelTitle).font(.system(size:10,weight:.bold,design:.monospaced))
                            .lineLimit(1).minimumScaleFactor(0.6)
                            .frame(maxWidth:.infinity).frame(height:26)
                            .foregroundStyle(settings.mode==mode ? Color.black:mode.panelAccent)
                            .background(settings.mode==mode ? mode.panelAccent:mode.panelBackground,in:RoundedRectangle(cornerRadius:3))
                    }.buttonStyle(.plain).accessibilityLabel(mode.title+" engine")
                        .accessibilityAddTraits(settings.mode==mode ? .isSelected:[])
                }
                SynthCompactChoice(title:"Voices",value:settings.voiceCount==1 ? "Mono":settings.voiceCount==0 ? "Poly auto":"Poly \(settings.voiceCount)",options:[1,4,8,16,0].map{count in
                    FXMenuOption(title:count==1 ? "Mono":count==0 ? "Poly shared":"\(count) voices",selected:settings.voiceCount==count){edit{$0.setVoices(count)}}
                },width:64)
                Menu {
                    Button("Browse sounds",systemImage:"square.grid.2x2"){page=5}
                    Section("Factory · "+settings.mode.title){
                        ForEach(LightSynthPreset.allCases.filter{$0.engine==settings.mode},id:\.self){preset in
                            Button(preset.rawValue){recall(preset.settings)}
                        }
                    }
                    if !patches.isEmpty{
                        Section("My patches · all engines"){
                            ForEach(patches){patch in Button(patch.name+" · "+patch.settings.mode.title){recall(patch.settings)}}
                        }
                    }
                    Button("Manage patches",systemImage:"folder"){refreshPatches();showPatchBank=true}
                    Button("Init "+settings.mode.title,systemImage:"arrow.counterclockwise"){recall(LightSynthPreset.initial(for:settings.mode).settings)}
                }label:{
                    HStack(spacing:3){
                        Text(settings.patchName ?? "Patch").lineLimit(1).minimumScaleFactor(0.6)
                        Image(systemName:"chevron.down").font(.system(size:8))
                    }.font(.system(size:10,weight:.semibold)).padding(.horizontal,4)
                        .frame(width:92,height:26).background(Paint.raised,in:RoundedRectangle(cornerRadius:3))
                }.buttonStyle(.plain).accessibilityLabel("Choose patch")
                Button{
                    saveName=settings.patchName ?? "My "+settings.mode.title;showSave=true
                }label:{Image(systemName:"square.and.arrow.down").font(.system(size:14,weight:.semibold)).frame(width:30,height:26).background(Paint.raised,in:RoundedRectangle(cornerRadius:3))}
                    .buttonStyle(.plain).accessibilityLabel("Save patch")
            }.frame(height:26)
            HStack(spacing:3) {
                let first=settings.mode == .analogue ? "OSCILLATORS":settings.mode == .wavetable ? "TABLE":settings.mode == .fm ? "OPERATORS":"PARTIALS"
                ForEach(Array([first,"MIXER","FILTER","ENVELOPES","MODULATION","BANK"].enumerated()),id:\.offset){item in
                    Button{page=item.offset}label:{
                        Text(item.element).font(.system(size:10,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                            .frame(maxWidth:.infinity).frame(height:23)
                            .background(page==item.offset ? panel:Paint.ground,in:RoundedRectangle(cornerRadius:3))
                            .overlay(alignment:.bottom){Rectangle().fill(page==item.offset ? accent:Color.clear).frame(height:1.5)}
                    }.buttonStyle(.plain).accessibilityAddTraits(page==item.offset ? .isSelected:[])
                }
            }.frame(height:23)
            GeometryReader{geo in
                let h=max(24,geo.size.height-6)
                let withHeader=max(24,min(112,h-25))
                let withoutHeader=max(24,min(125,h))
                Group {
                    switch page {
                    case 0:oscillatorPanel(withHeader:withHeader,full:withoutHeader)
                    case 1:mixerPanel(height:withoutHeader)
                    case 2:filterPanel(height:withHeader)
                    case 3:envelopePanel(height:withHeader)
                    case 5:SignatureBank(current:settings.patchName,choose:update)
                    default:modulationPanel(height:withHeader)
                    }
                }.padding(3).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            }.background(panel.opacity(0.45))
        }.controlSize(.small).disabled(waveBusy)
            .onAppear{refreshPatches()}
            .alert("Save synth patch",isPresented:$showSave){
                TextField("Patch name",text:$saveName)
                Button("Save as new",action:savePatch)
                Button("Cancel",role:.cancel){}
            }message:{Text("Saves the engine, parameters and any imported wavetable for use in other projects.")}
            .alert("Light Synth",isPresented:Binding(get:{errorMessage != nil},set:{if !$0{errorMessage=nil}})){
                Button("OK",role:.cancel){errorMessage=nil}
            }message:{Text(errorMessage ?? "")}
            .confirmationDialog("WAV/AIFF samples per cycle",isPresented:$chooseCycle,titleVisibility:.visible){
                ForEach([256,512,1024,2048,4096],id:\.self){size in
                    Button("\(size) samples"+(size==2048 ? " · common format":"")){waveCycleSize=size;importingWave=true}
                }
                Button("Cancel",role:.cancel){}
            }message:{Text("Select the frame size used by your wavetable. Long tables are condensed to 32 scan positions.")}
            .fileImporter(isPresented:$importingWave,allowedContentTypes:[.audio],onCompletion:importTable)
            .sheet(isPresented:$showPatchBank){
                NavigationStack{
                    List{
                        if patches.isEmpty{Text("Save a patch using the save button.").foregroundStyle(.secondary)}
                        ForEach(patches){patch in
                            Button{
                                recall(patch.settings);showPatchBank=false
                            }label:{
                                HStack{
                                    VStack(alignment:.leading){Text(patch.name).font(.subheadline.bold());Text(patch.settings.mode.title).font(.caption2).foregroundStyle(.secondary)}
                                    Spacer();if patch.settings.wavetable != nil{Image(systemName:"waveform")}
                                }
                            }.buttonStyle(.plain)
                        }.onDelete(perform:deletePatches)
                    }.navigationTitle("My synth patches").toolbar{
                        EditButton()
                        Button("Done"){showPatchBank=false}
                    }
                }
            }
    }
    private func oscillatorPanel(withHeader h:CGFloat,full:CGFloat)->some View {
        Group {
            if settings.mode == .analogue {
                if settings.wave == .legacy {
                    HStack(spacing:4){
                        VStack(alignment:.leading,spacing:4){
                            Text("Original morph").font(.caption2.bold())
                            Button("Enable 3 oscillators"){edit{$0.wave = .saw}}
                                .buttonStyle(FXButtonStyle())
                        }
                        dial("Morph",\.morph,0...1,"%.2f",height:full)
                    }
                } else {
                    HStack(alignment:.top,spacing:4) {
                        oscillatorCard("OSC 1",wave:\.wave){
                            HStack(spacing:3){
                                AnalogueWaveDisplay(wave:settings.wave,accent:accent,width:settings.width)
                                    .frame(height:h)
                                if [settings.wave,settings.secondWave,settings.thirdWave].contains(.pulse){
                                    dial("Pulse width",\.width,0.05...0.95,"%.2f",height:h)
                                }
                            }
                        }
                        oscillatorCard("OSC 2",wave:\.secondWave) {
                            HStack(spacing:3){
                                SynthHardwareKnob(label:"Octave",readout:String(format:"%+d",settings.oscillatorOctave ?? 0),
                                    value:Binding(get:{Double((settings.oscillatorOctave ?? 0)+2)/4},set:{v in
                                        let n=Int((v*4).rounded())-2;activeParameter="OSC 2 octave  \(n)";edit{$0.oscillatorOctave=n}
                                    }),height:h,step:0.25,entryScale:.linear(-2...2,unit:"octaves"),accent:accent,panel:panel)
                                dial("Fine tune",\.detune,-50...50,"%+.0f ct",height:h)
                            }
                        }
                        oscillatorCard("OSC 3",wave:\.thirdWave) {
                            HStack(spacing:3){
                                dial("Tune",\.tuneC,-24...24,"%+.1f st",height:h)
                            }
                        }
                    }
                }
            } else if settings.mode == .fm {
                HStack(spacing:5){
                    VStack(alignment:.leading,spacing:4){
                        Text("FM DIGITAL").font(.system(size:12,weight:.bold,design:.monospaced)).foregroundStyle(accent)
                        Text("2 OPERATORS").font(.system(size:9,weight:.semibold,design:.monospaced)).foregroundStyle(.secondary)
                        HStack(spacing:4){
                            Text("MOD").padding(5).background(panel,in:RoundedRectangle(cornerRadius:3))
                            Image(systemName:"arrow.right")
                            Text("CAR").padding(5).background(panel,in:RoundedRectangle(cornerRadius:3))
                            Image(systemName:"arrow.right")
                            Image(systemName:"speaker.wave.2")
                        }.font(.system(size:10,weight:.bold,design:.monospaced)).foregroundStyle(accent)
                        Text(String(format:"RATIO %.2f  INDEX %.2f",settings.ratio,settings.index))
                            .font(.system(size:10,weight:.medium,design:.monospaced)).foregroundStyle(accent).lineLimit(1).minimumScaleFactor(0.6)
                    }.padding(6).frame(maxWidth:.infinity,maxHeight:full,alignment:.leading)
                        .background(Color(red:0.07,green:0.14,blue:0.12),in:RoundedRectangle(cornerRadius:4))
                    dial("Mod ratio",\.ratio,0.25...16,"%.2f",height:full,log:true)
                    dial("Mod index",\.index,0...12,"%.2f",height:full)
                    dial("FM decay",\.indexDecay,0...5000,"%.0f ms",height:full)
                }
            } else if settings.mode == .additive {
                HStack(spacing:4) {
                    ForEach(0..<8,id:\.self){i in
                        HarmonicFader(index:i,value:settings.harmonics[i],height:full,accent:accent){value in
                            activeParameter="Partial \(i+1)  "+String(format:"%.2f",value);edit{$0.harmonics[i]=value}
                        }
                    }
                }
            } else {
                HStack(spacing:5){
                    VStack(alignment:.leading,spacing:3){
                        HStack(spacing:4){
                            Text(settings.wavetable?.name ?? "Classic morph").font(.system(size:11,weight:.bold,design:.monospaced)).foregroundStyle(accent).lineLimit(1)
                            Spacer(minLength:0)
                            if waveBusy{ProgressView().controlSize(.small)}
                            Button("Load",systemImage:"folder"){chooseCycle=true}.buttonStyle(FXButtonStyle())
                            if settings.wavetable != nil{Button("Reset"){edit{$0.wavetable=nil;$0.patchName=nil}}.buttonStyle(FXButtonStyle())}
                        }.frame(height:23)
                        SynthTableDisplay(settings:settings,accent:accent)
                        Text(settings.wavetable.map{"\($0.cycles) scan frames"+($0.sourceCycles>$0.cycles ? " · from \($0.sourceCycles)":"")} ?? "Triangle → Saw → Square")
                            .font(.system(size:9,design:.monospaced)).lineLimit(1).foregroundStyle(.secondary)
                    }.padding(4).frame(maxWidth:.infinity,maxHeight:full).background(Paint.ground,in:RoundedRectangle(cornerRadius:4))
                    dial("Table position",\.morph,0...1,"%.2f",height:full)
                        .frame(maxWidth:140)
                }
            }
        }
    }
    private func oscillatorCard<Content:View>(_ name:String,wave:WritableKeyPath<SynthSettings,SynthWave>,@ViewBuilder content:()->Content)->some View {
        VStack(alignment:.leading,spacing:3) {
            HStack(spacing:4){
                Text(name).font(.system(size:11,weight:.bold,design:.monospaced)).foregroundStyle(accent)
                Spacer(minLength:0)
                chooser("Wave · "+name,wave,SynthWave.oscillatorChoices){$0.title}
            }.frame(height:25)
            content()
        }.padding(.horizontal,3).frame(maxWidth:.infinity,alignment:.topLeading)
            .background(Paint.ground)
            .overlay(Rectangle().strokeBorder(accent.opacity(0.35),lineWidth:1))
    }
    private func mixerPanel(height h:CGFloat)->some View {
        HStack(spacing:4) {
            if settings.mode == .analogue && settings.wave != .legacy {
                dial("Osc 1 ↔ 2",\.mixB,0...1,"%.2f",height:h)
                dial("Osc 3 blend",\.mixC,0...1,"%.2f",height:h)
                dial("Sub",\.sub,0...1,"%.2f",height:h)
                dial("Noise",\.noise,0...1,"%.2f",height:h)
                dial("Drift",\.instability,0...1,"%.2f",height:h)
            }
            dial("Drive",\.colour,0...1,"%.2f",height:h)
            dial("Hammer",\.strike,0...1,"%.2f",height:h)
        }
    }
    private func filterPanel(height h:CGFloat)->some View {
        VStack(alignment:.leading,spacing:3){
            HStack(spacing:4){
                Text("CHARACTER").font(.system(size:10,weight:.semibold)).foregroundStyle(accent)
                chooser("Filter character",\.model,Array(SynthCharacter.allCases)){$0.title}.frame(width:150)
                if settings.model != .ladder {
                    chooser("Filter mode",\.filter,Array(SynthFilterMode.allCases)){$0.title}.frame(width:70)
                }else{Text("24 dB LP").font(.caption2)}
                Spacer(minLength:0)
            }.frame(height:25)
            HStack(spacing:4){
                dial("Cutoff",\.cutoff,20...18000,"%.0f Hz",height:h,log:true)
                dial("Resonance",\.resonance,0...1,"%.2f",height:h)
                dial("Drive",\.colour,0...1,"%.2f",height:h)
                dial("Key track",\.tracking,0...1,"%.2f",height:h)
                dial("Env amount",\.envelopeAmount,-4...4,"%+.1f oct",height:h)
            }
        }
    }
    private func envelopePanel(height h:CGFloat)->some View {
        HStack(alignment:.top,spacing:5){
            VStack(alignment:.leading,spacing:3){
                Text("AMP ADSR").font(.system(size:11,weight:.bold)).foregroundStyle(accent).frame(height:25,alignment:.leading)
                HStack(spacing:3){
                    dial("Attack",\.attack,0.5...5000,"%.0f ms",height:h,log:true)
                    dial("Decay",\.decay,1...5000,"%.0f ms",height:h,log:true)
                    dial("Sustain",\.sustain,0...1,"%.2f",height:h)
                    dial("Release",\.release,1...5000,"%.0f ms",height:h,log:true)
                }
            }
            Divider()
            VStack(alignment:.leading,spacing:3){
                Text("FILTER ADSR").font(.system(size:11,weight:.bold)).foregroundStyle(accent).frame(height:25,alignment:.leading)
                HStack(spacing:3){
                    dial("Attack",\.envAttack,0.5...5000,"%.0f ms",height:h,log:true)
                    dial("Decay",\.envDecay,1...5000,"%.0f ms",height:h,log:true)
                    dial("Sustain",\.envSustain,0...1,"%.2f",height:h)
                    dial("Release",\.envRelease,1...5000,"%.0f ms",height:h,log:true)
                }
            }
        }
    }
    private func modulationPanel(height h:CGFloat)->some View {
        HStack(alignment:.top,spacing:5){
            VStack(alignment:.leading,spacing:3){
                HStack(spacing:3){
                    Text("LFO").font(.system(size:11,weight:.bold)).foregroundStyle(accent)
                    chooser("LFO shape",\.lfoShape,Array(SynthLFOShape.allCases)){$0.title}
                    chooser("LFO target",\.lfoTarget,Array(SynthModTarget.allCases)){$0.title}
                }.frame(height:25)
                HStack(spacing:3){
                    dial("LFO rate",\.lfoRate,0.1...20,"%.2f Hz",height:h,log:true)
                    dial("LFO amount",\.lfoAmount,0...1,"%.2f",height:h)
                }
            }
            Divider()
            VStack(alignment:.leading,spacing:3){
                HStack(spacing:3){
                    Text("MOD").font(.system(size:11,weight:.bold)).foregroundStyle(accent)
                    chooser("Rocker target",\.rockerTarget,Array(SynthModTarget.allCases)){$0.title}
                    chooser("Bend range",\.bendRange,[2,5,7,12]){"±\($0) st"}
                }.frame(height:25)
                HStack(spacing:3){
                    dial("Rocker amount",\.rockerAmount,0...1,"%.2f",height:h)
                    dial("Sweep",\.sweep,-36...36,"%+.1f st",height:h)
                    dial("Filter attack",\.envAttack,0.5...5000,"%.0f ms",height:h,log:true)
                }
            }
        }
    }
}
private extension SynthMode {
    var panelAccent:Color {
        switch self {
        case .analogue:return Color(red:0.94,green:0.71,blue:0.37)
        case .wavetable:return Color(red:0.42,green:0.76,blue:0.97)
        case .fm:return Color(red:0.49,green:0.91,blue:0.65)
        case .additive:return Color(red:0.98,green:0.55,blue:0.37)
        }
    }
    var panelBackground:Color{
        switch self{
        case .analogue:return Color(red:0.23,green:0.19,blue:0.15)
        case .wavetable:return Color(red:0.13,green:0.21,blue:0.29)
        case .fm:return Color(red:0.12,green:0.22,blue:0.19)
        case .additive:return Color(red:0.28,green:0.17,blue:0.17)
        }
    }
}
private struct SynthTableDisplay:View {
    let settings:SynthSettings,accent:Color
    static func builtInWave(morph:Double)->[Float]{
        var result=[Float]()
        for i in 0..<128{
            let phase=2*Double.pi*Double(i)/128
            var sample=0.0
            for n in 1...16{
                let k=Double(n)
                let tri=n%2==0 ? 0.0:(n%4==1 ? 1.0:-1.0)/(k*k)
                let saw=(n%2==1 ? 1.0:-1.0)/k
                let pulse=n%2==1 ? 1.0/k:0.0
                let weight=morph<0.5 ? tri+(saw-tri)*2*morph:saw+(pulse-saw)*(2*morph-1)
                sample+=weight*sin(phase*k)
            }
            result.append(Float(sample*0.55))
        }
        return result
    }
    var body:some View{
        Canvas{ctx,size in
            for i in 1...3{
                var grid=Path();let y=size.height*CGFloat(i)/4
                grid.move(to:CGPoint(x:0,y:y));grid.addLine(to:CGPoint(x:size.width,y:y))
                ctx.stroke(grid,with:.color(accent.opacity(0.13)),lineWidth:0.6)
            }
            let wave:[Float]
            if let table=settings.wavetable{wave=table.preview(position:settings.morph)}
            else{wave=Self.builtInWave(morph:settings.morph)}
            guard wave.count>1 else{return}
            var line=Path()
            for (i,v) in wave.enumerated(){
                let point=CGPoint(x:size.width*CGFloat(i)/CGFloat(wave.count-1),
                                  y:size.height*(0.5-0.44*CGFloat(max(-1,min(1,v)))))
                if i==0{line.move(to:point)}else{line.addLine(to:point)}
            }
            ctx.stroke(line,with:.color(accent),lineWidth:1.6)
        }.accessibilityLabel("Wavetable waveform at current scan position")
    }
}
private struct AnalogueWaveDisplay:View {
    let wave:SynthWave,accent:Color,width:Double
    var body:some View{
        VStack(spacing:2){
            Text(wave.title.uppercased()).font(.system(size:10,weight:.semibold,design:.monospaced)).lineLimit(1)
            Canvas{ctx,size in
                var trace=Path(),axis=Path()
                axis.move(to:CGPoint(x:0,y:size.height/2));axis.addLine(to:CGPoint(x:size.width,y:size.height/2))
                ctx.stroke(axis,with:.color(accent.opacity(0.2)),lineWidth:0.5)
                for i in 0...128{
                    let t=Double(i%64)/64
                    let v:Double
                    switch wave{
                    case .legacy,.saw:v=2*t-1
                    case .sine:v=sin(2*Double.pi*t)
                    case .triangle:v=1-4*abs(t-0.5)
                    case .square:v=t<0.5 ? 1:-1
                    case .pulse:v=t<width ? 1:-1
                    }
                    let point=CGPoint(x:size.width*CGFloat(i)/128,y:size.height*(0.5-0.39*CGFloat(v)))
                    if i==0{trace.move(to:point)}else{trace.addLine(to:point)}
                }
                ctx.stroke(trace,with:.color(accent),lineWidth:1.6)
            }
        }.padding(5).frame(maxWidth:.infinity)
            .background(SynthMode.analogue.panelBackground,in:RoundedRectangle(cornerRadius:3))
            .accessibilityLabel(wave.title+" waveform")
    }
}
private struct HarmonicFader:View {
    let index:Int,value:Double,height:CGFloat,accent:Color
    let update:(Double)->Void
    var body:some View{
        VStack(spacing:2){
            Text("H\(index+1)").font(.system(size:10,weight:.semibold,design:.monospaced))
            GeometryReader{geo in
                let h=max(1,geo.size.height-8)
                ZStack(alignment:.top){
                    RoundedRectangle(cornerRadius:2).fill(Paint.ground).frame(width:12)
                    Rectangle().fill(accent.opacity(0.35)).frame(height:1).position(x:geo.size.width/2,y:geo.size.height/2)
                    RoundedRectangle(cornerRadius:2).fill(accent)
                        .frame(width:max(1,min(30,geo.size.width-4)),height:8)
                        .position(x:geo.size.width/2,y:4+(1-value)*h/2)
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
                    .contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged{g in
                        update(min(1,max(-1,1-2*Double((g.location.y-4)/h))))
                    })
            }
            KnobExactReadout(label:"Harmonic \(index+1)",readout:String(format:"%.2f",value),scale:.linear(-1...1),fraction:(value+1)/2,apply:{update(2*$0-1)},font:.system(size:9,design:.monospaced))
        }.padding(3).frame(maxWidth:.infinity).frame(height:height)
            .background(SynthMode.additive.panelBackground,in:RoundedRectangle(cornerRadius:3))
            .accessibilityLabel("Harmonic \(index+1)").accessibilityValue(String(format:"%.2f",value))
            .accessibilityAdjustableAction{d in update(min(1,max(-1,value+(d == .increment ? 0.05:-0.05))))}
    }
}
// One shared hit-test geometry for drawing and playing the entire keybed.
struct SynthPianoLayout {
    struct Key {
        let note:Int
        let rect:CGRect
        let black:Bool
    }
    let size:CGSize
    let octave:Int
    private let whites=[0,2,4,5,7,9,11]
    private let blacks=[(1,1),(3,2),(6,4),(8,5),(10,6)]
    var keys:[Key] {
        let width=size.width/14
        let base=(min(7,max(0,octave))+1)*12
        let white=(0..<14).map{i in
            Key(note:base+(i/7)*12+whites[i%7],
                rect:CGRect(x:CGFloat(i)*width,y:0,width:width,height:size.height),black:false)
        }
        let black=(0..<10).map{i in
            let item=blacks[i%5]
            return Key(note:base+(i/5)*12+item.0,
                       rect:CGRect(x:width*(CGFloat((i/5)*7+item.1)-0.31),y:0,
                                   width:width*0.62,height:size.height*0.64),black:true)
        }
        return white+black
    }
    func note(at point:CGPoint)->Int? {
        guard size.width>0,size.height>0,CGRect(origin:.zero,size:size).contains(point) else{return nil}
        // Black keys sit above white keys and must win overlapping hit tests.
        return keys.reversed().first{$0.rect.contains(point)}?.note
    }
}

// Track each finger independently, including two fingers sharing one key.
// Retain the engine token until the LAST finger leaves that note.
struct PianoTouchState<Contact:Hashable> {
    private struct Held {var count:Int;let token:Int}
    private var contacts:[Contact:Int]=[:]
    private var held:[Int:Held]=[:]
    var activeNotes:Set<Int>{Set(held.keys)}
    mutating func move(_ contact:Contact,to note:Int?,on:(Int)->Int?,off:(Int,Int)->Void) {
        if contacts[contact]==note{return}
        if let old=contacts.removeValue(forKey:contact),var voice=held[old] {
            voice.count-=1
            if voice.count==0{held.removeValue(forKey:old);off(old,voice.token)}
            else{held[old]=voice}
        }
        guard let note else{return}
        if var voice=held[note]{
            voice.count+=1;held[note]=voice;contacts[contact]=note
        }else if let token=on(note) {
            held[note]=Held(count:1,token:token);contacts[contact]=note
        }
    }
    mutating func releaseAll(off:(Int,Int)->Void) {
        let voices=held
        held.removeAll();contacts.removeAll()
        for (note,voice) in voices{off(note,voice.token)}
    }
}

private final class PianoAccessibleKey:UIAccessibilityElement {
    var play:()->Bool={false}
    override func accessibilityActivate()->Bool{play()}
}

// Recognise immediately instead of waiting for a UIScrollView to forward
// delayed content touches. Only the keybed owns these touches; the rest of
// the Perform canvas remains scrollable.
final class PianoKeyGestureRecognizer:UIGestureRecognizer {
    enum Phase {case began,moved,ended,cancelled}
    var handle:((Set<UITouch>,UIEvent,Phase)->Void)?
    var resetKeys:(()->Void)?
    private var fingers=Set<ObjectIdentifier>()
    override init(target:Any?,action:Selector?){
        super.init(target:target,action:action)
        delaysTouchesBegan=false;delaysTouchesEnded=false
        cancelsTouchesInView=true
        requiresExclusiveTouchType=false
    }
    override func canPrevent(_ preventedGestureRecognizer:UIGestureRecognizer)->Bool {
        if preventedGestureRecognizer is UIPanGestureRecognizer{return true}
        return super.canPrevent(preventedGestureRecognizer)
    }
    override func canBePrevented(by preventingGestureRecognizer:UIGestureRecognizer)->Bool {
        if preventingGestureRecognizer is UIPanGestureRecognizer{return false}
        return super.canBePrevented(by:preventingGestureRecognizer)
    }
    override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent){
        for touch in touches{fingers.insert(ObjectIdentifier(touch))}
        state=state == .possible ? .began:.changed
        handle?(touches,event,.began)
    }
    override func touchesMoved(_ touches:Set<UITouch>,with event:UIEvent){
        guard state == .began || state == .changed else{return}
        handle?(touches,event,.moved);state = .changed
    }
    override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent){
        handle?(touches,event,.ended)
        for touch in touches{fingers.remove(ObjectIdentifier(touch))}
        state=fingers.isEmpty ? .ended:.changed
    }
    override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent){
        handle?(touches,event,.cancelled)
        fingers.removeAll();state = .cancelled
    }
    override func reset(){
        super.reset();fingers.removeAll();resetKeys?()
    }
}

// Unlike a row of independent UIControls, this single surface continues to
// receive every finger's movement after it leaves the original piano key.
final class SynthPianoTouchView:UIView {
    private enum Contact:Hashable {
        case finger(ObjectIdentifier)
        case accessibility(UUID)
    }
    private var touchState=PianoTouchState<Contact>()
    private var target:UUID?
    private var octave=4
    private var noteOn:(Int)->Int?={_ in nil}
    private var noteOff:(Int,Int)->Void={_,_ in}
    private var started:[Int:TimeInterval]=[:]
    private var pending:[Int:PendingRelease]=[:]
    private struct PendingRelease {let note:Int;let callback:(Int,Int)->Void}
    private var pianoLayout:SynthPianoLayout{SynthPianoLayout(size:bounds.size,octave:octave)}
    override init(frame:CGRect){
        super.init(frame:frame)
        isMultipleTouchEnabled=true
        isExclusiveTouch=false
        isOpaque=true
        backgroundColor=UIColor(white:0.12,alpha:1)
        contentMode = .redraw
        isAccessibilityElement=false
        let input=PianoKeyGestureRecognizer(target:nil,action:nil)
        input.handle={ [weak self] touches,event,phase in self?.handleKeys(touches,event:event,phase:phase) }
        input.resetKeys={ [weak self] in self?.releaseContacts() }
        addGestureRecognizer(input)
    }
    required init?(coder:NSCoder){fatalError("init(coder:) has not been implemented")}
    func configure(target:UUID,octave:Int,on:@escaping(Int)->Int?,off:@escaping(Int,Int)->Void){
        let changed=self.target != target || self.octave != octave
        // Release through the old target before changing its callbacks.
        if changed{releaseAll()}
        self.target=target;self.octave=octave;noteOn=on;noteOff=off
        if changed{setNeedsDisplay();updateAccessibleKeys()}
    }
    override func layoutSubviews(){
        super.layoutSubviews()
        updateAccessibleKeys()
    }
    override func didMoveToWindow(){
        super.didMoveToWindow()
        if window==nil{releaseAll()}
    }
    private func change(_ contact:Contact,to note:Int?,minimumGate:Bool=false){
        let old=touchState.activeNotes
        // A very short tap must survive at least one audio render quantum.
        touchState.move(contact,to:note,on:{ [self] key in
            guard let token=noteOn(key) else{return nil}
            started[token]=ProcessInfo.processInfo.systemUptime
            return token
        },off:{ [self] key,token in
            finish(key,token:token,minimumGate:minimumGate)
        })
        if old != touchState.activeNotes{setNeedsDisplay()}
    }
    private func finish(_ note:Int,token:Int,minimumGate:Bool){
        let elapsed=ProcessInfo.processInfo.systemUptime-(started.removeValue(forKey:token) ?? 0)
        let delay=minimumGate ? max(0,0.035-elapsed):0
        guard delay>0 else{noteOff(note,token);return}
        pending[token]=PendingRelease(note:note,callback:noteOff)
        DispatchQueue.main.asyncAfter(deadline:.now()+delay){[weak self] in
            guard let release=self?.pending.removeValue(forKey:token) else{return}
            release.callback(release.note,token)
        }
    }
    private func releaseContacts(){
        touchState.releaseAll(off:{ [self] note,token in finish(note,token:token,minimumGate:false) })
        setNeedsDisplay()
    }
    func releaseAll(){
        releaseContacts()
        let releases=pending;pending.removeAll();started.removeAll()
        for (token,release) in releases{release.callback(release.note,token)}
    }
    private func handleKeys(_ touches:Set<UITouch>,event:UIEvent,phase:PianoKeyGestureRecognizer.Phase){
        let layout=pianoLayout
        for touch in touches{
            let contact=Contact.finger(ObjectIdentifier(touch))
            switch phase{
            case .began:
                change(contact,to:layout.note(at:touch.location(in:self)))
            case .moved:
                // Preserve every coalesced sample in a fast slide.
                for sample in event.coalescedTouches(for:touch) ?? [touch] {
                    change(contact,to:layout.note(at:sample.location(in:self)))
                }
            case .ended:change(contact,to:nil,minimumGate:true)
            case .cancelled:change(contact,to:nil)
            }
        }
        if case .cancelled=phase{releaseAll()}
    }
    private func updateAccessibleKeys(){
        accessibilityElements=pianoLayout.keys.sorted{$0.note<$1.note}.map{key in
            let element=PianoAccessibleKey(accessibilityContainer:self)
            element.accessibilityLabel=Studio.noteName(key.note)
            element.accessibilityTraits = .button
            element.accessibilityFrameInContainerSpace=key.rect
            element.play={ [weak self] in
                guard let self else{return false}
                let contact=Contact.accessibility(UUID())
                self.change(contact,to:key.note)
                DispatchQueue.main.asyncAfter(deadline:.now()+0.15){[weak self] in self?.change(contact,to:nil)}
                return true
            }
            return element
        }
    }
    override func draw(_ rect:CGRect){
        let active=touchState.activeNotes
        for key in pianoLayout.keys{
            let path=UIBezierPath(roundedRect:key.rect.insetBy(dx:0.45,dy:0.45),cornerRadius:3)
            let fill=active.contains(key.note) ? UIColor(Paint.wave):UIColor(white:key.black ? 0.09:0.86,alpha:1)
            fill.setFill();path.fill()
            UIColor(white:0.22,alpha:1).setStroke();path.lineWidth=0.8;path.stroke()
            if !key.black{
                let name=Studio.noteName(key.note) as NSString
                let attrs:[NSAttributedString.Key:Any]=[.font:UIFont.systemFont(ofSize:9,weight:.semibold),.foregroundColor:UIColor.black]
                let text=name.size(withAttributes:attrs)
                name.draw(at:CGPoint(x:key.rect.midX-text.width/2,y:max(0,key.rect.maxY-text.height-4)),withAttributes:attrs)
            }
        }
    }
}
private struct SynthPianoSurface:UIViewRepresentable {
    let studio:Studio,track:SongTrack,octave:Int
    var onNote:((Int)->Void)?=nil
    func makeUIView(context:Context)->SynthPianoTouchView{SynthPianoTouchView(frame:.zero)}
    func updateUIView(_ view:SynthPianoTouchView,context:Context){
        view.configure(target:track.id,octave:octave,on:{note in
            onNote?(note)
            return studio.auditionSongNote(track:track.id,key:note,performance:onNote==nil)
        },off:{note,token in
            studio.releaseSongNote(track:track.id,key:note,token:token)
        })
    }
    static func dismantleUIView(_ view:SynthPianoTouchView,coordinator:()){
        view.releaseAll()
    }
}
private struct SynthRocker:View {
    let title:String,valueText:String,spring:Bool,center:Double
    @Binding var value:Double
    var body:some View {
        VStack(spacing:2){
            Text(title).font(.system(size:9,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.75)
            GeometryReader{geo in
                let h=max(1,geo.size.height-10)
                ZStack{
                    RoundedRectangle(cornerRadius:4).fill(Paint.ground)
                    Rectangle().fill(Paint.line).frame(height:1).offset(y:(0.5-center)*h)
                    RoundedRectangle(cornerRadius:3).fill(Paint.raised)
                        .overlay{Rectangle().fill(Paint.wave).frame(height:2)}
                        .frame(width:max(10,geo.size.width-6),height:13)
                        .position(x:geo.size.width/2,y:5+(1-value)*h)
                }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged{g in
                    value=min(1,max(0,1-(g.location.y-5)/h))
                }.onEnded{_ in if spring{value=center}})
                .onTapGesture(count:2){value=center}
            }
            Text(valueText).font(.system(size:9,design:.monospaced)).lineLimit(1).minimumScaleFactor(0.7)
        }.frame(width:48).accessibilityElement(children:.ignore).accessibilityLabel(title).accessibilityValue(valueText)
            .accessibilityAdjustableAction{d in value=min(1,max(0,value+(d == .increment ? 0.05:-0.05)))}
    }
}
struct SynthPerformanceKeyboard:View {
    let studio:Studio,track:SongTrack,settings:SynthSettings
    var height:CGFloat=76
    var onNote:((Int)->Void)?=nil
    @State private var octave=4
    @State private var bend=0.5
    @State private var wheel=0.0
    private func send() {
        cr_synth_perform(studio.sound.core,Int32(track.strip),Float((bend-0.5)*2*Double(settings.bendRange)),Float(wheel))
    }
    var body:some View {
        HStack(spacing:4){
            VStack(spacing:2){
                octaveKey("+"){octave=min(7,octave+1)}
                Text("C\(octave)").font(.system(size:10,weight:.medium)).lineLimit(1)
                octaveKey("−"){octave=max(0,octave-1)}
            }.frame(width:42)
            if track.plugin == nil {
                SynthRocker(title:"PITCH",valueText:String(format:"%+.1f st",(bend-0.5)*2*Double(settings.bendRange)),spring:true,center:0.5,value:$bend)
                SynthRocker(title:settings.rockerTarget.title,valueText:String(format:"%.0f%%",wheel*100),spring:false,center:0,value:$wheel)
            }
            SynthPianoSurface(studio:studio,track:track,octave:octave,onNote:onNote)
                .frame(maxWidth:.infinity,maxHeight:.infinity)
        }.frame(height:height)
            .onChange(of:bend){_,_ in send()}
            .onChange(of:wheel){_,_ in send()}
            .onChange(of:settings.bendRange){_,_ in send()}
            .onDisappear{cr_synth_perform(studio.sound.core,Int32(track.strip),0,0)}
    }
    private func octaveKey(_ title:String,action:@escaping()->Void)->some View {
        Button(action:action){
            Text("Oct "+title).font(.system(size:10,weight:.semibold))
                .frame(maxWidth:.infinity).frame(height:max(16,(height-17)/2))
                .background(Paint.raised,in:RoundedRectangle(cornerRadius:3))
        }.buttonStyle(.plain)
    }
}
struct SongInstrumentDesk:View {
    @ObservedObject var studio:Studio
    let track:SongTrack
    @State private var editPlugin=false
    var initialPage:Int=0
    private var s:SynthSettings{studio.session.pads[track.strip].synth ?? SynthSettings.productionInit}
    private var sourceOptions:[FXMenuOption] {
        [FXMenuOption(title:"Light Synth",selected:track.plugin==nil){
            if track.plugin != nil {Task{await studio.chooseSongInstrument(track.id,nil)}}
        }]+PluginChoice.list(.instrument).map{p in
            FXMenuOption(title:p.name,selected:track.plugin?.name==p.name){Task{await studio.chooseSongInstrument(track.id,p)}}
        }
    }
    var body:some View {
        GeometryReader{geo in
            // Reserve more of the unused panel space for playing the keys.
            let keyHeight:CGFloat=min(116,max(62,geo.size.height*0.35))
            VStack(spacing:3) {
                if track.plugin != nil {
                    HStack(spacing:3) {
                        SynthCompactChoice(title:"Instrument source",value:track.plugin?.name ?? "Instrument",options:sourceOptions,width:150)
                            .disabled(studio.playing)
                        Spacer()
                        Button("Open instrument"){editPlugin=true}.buttonStyle(FXButtonStyle()).disabled(studio.sound.chain.padInstruments[track.strip]==nil)
                    }.frame(height:32)
                    VStack(spacing:6){Image(systemName:"pianokeys").font(.largeTitle);Text(track.plugin?.name ?? "Instrument");Button("Open instrument"){editPlugin=true}}
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                } else {
                    LightSynthDesk(settings:s,update:{studio.setSongSynth(track.id,$0)},instrumentOptions:sourceOptions,
                                   instrumentSelectionLocked:studio.playing,initialPage:initialPage)
                        .frame(maxHeight:.infinity)
                }
                SynthPerformanceKeyboard(studio:studio,track:track,settings:s,height:keyHeight)
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
        }.sheet(isPresented:$editPlugin,onDismiss:{studio.savePluginStates();studio.flush()}) {
            if let unit=studio.sound.chain.padInstruments[track.strip]{PluginEditor(unit:unit)}
        }
    }
}
private func mixerDB(_ gain: Double) -> String {
    gain > 0 ? String(format: "%.1f dB", 20 * log10(gain)) : "−∞ dB"
}

private struct MixerChannelTitle: View {
    let name: String
    var body: some View {
        Text(name).font(.system(size: 12, weight: .semibold))
            .lineLimit(1).minimumScaleFactor(0.7).frame(height: 16)
    }
}

private struct MixerLevelSection: View {
    @ObservedObject var studio: Studio
    let target: Int
    let name: String
    @Binding var value: Double
    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 3) {
                StereoPeakMeter(studio: studio, target: target).frame(width: 16)
                VerticalMixFader(value: $value, color: Paint.accent, label: name, largeCap: true)
            }.frame(minHeight: 38, maxHeight: .infinity)
            Text(mixerDB(value)).font(.system(size: 10, design: .monospaced))
                .lineLimit(1).frame(height: 13)
        }.layoutPriority(1)
    }
}

private struct SongChannel: View {
    @ObservedObject var studio: Studio
    let track: SongTrack, openFX: () -> Void
    private var p: Pad { studio.session.pads[track.strip] }
    var body: some View {
        VStack(spacing: 3) {
            MixerChannelTitle(name: track.name)
            HStack(spacing: 2) {
                Button("M") { studio.mixPad(track.strip,\.mute,!p.mute) }
                    .buttonStyle(FXButtonStyle(active: p.mute)).accessibilityLabel("Mute "+track.name).midiAssignment(studio,.track(track.id,.mute))
                Button("S") { studio.mixPad(track.strip,\.solo,p.solo != true) }
                    .buttonStyle(FXButtonStyle(active: p.solo == true)).accessibilityLabel("Solo "+track.name).midiAssignment(studio,.track(track.id,.solo))
                Button("FX",action:openFX).buttonStyle(FXButtonStyle())
                    .accessibilityLabel("Effects for "+track.name)
            }.fixedSize(horizontal: true, vertical: false)
            MixerLevelSection(studio: studio, target: track.strip, name: track.name,
                value: Binding(get: { p.level }, set: { studio.mixPad(track.strip,\.level,$0) })).midiAssignment(studio,.track(track.id,.volume))
            DeskDial(label:"Pan",valueText:AutoControl.pan.display(p.pan),
                     value:Binding(get:{(p.pan+1)/2},set:{studio.mixPad(track.strip,\.pan,2*$0-1)}),compact:true,entryScale:.pan)
                .frame(height:24).midiAssignment(studio,.track(track.id,.pan))
            Menu(studio.session.group(track.strip)?.name ?? "Master") {
                Button("Master") {
                    if var g=studio.session.group(track.strip) {g.members.remove(track.strip);studio.setGroup(g)}
                }
                ForEach((studio.session.groups ?? []).filter{g in !studio.song.tracks.contains{$0.rackBus==g.id}}) { g in
                    Button(g.name) {var next=g;next.members.insert(track.strip);studio.setGroup(next)}
                }
            }.font(.system(size: 10)).lineLimit(1).controlSize(.mini)
                .frame(height: 23).disabled(studio.playing)
        }.padding(4).frame(width: 108).frame(maxHeight: .infinity).background(Paint.panel)
    }
}
private struct SongBusChannel: View {
    @ObservedObject var studio: Studio
    let group: MixerGroup, openFX: () -> Void
    private var current: MixerGroup { studio.session.groups?.first(where: { $0.id == group.id }) ?? group }
    var body: some View {
        VStack(spacing: 3) {
            MixerChannelTitle(name: current.name)
            HStack(spacing: 2) {
                Button("M") {var g=current;g.mute.toggle();studio.setGroup(g)}
                    .buttonStyle(FXButtonStyle(active: current.mute)).accessibilityLabel("Mute "+current.name).midiAssignment(studio,.bus(current.id,.mute))
                Button("S") {var g=current;g.solo.toggle();studio.setGroup(g)}
                    .buttonStyle(FXButtonStyle(active: current.solo)).accessibilityLabel("Solo "+current.name).midiAssignment(studio,.bus(current.id,.solo))
                Button("FX",action:openFX).buttonStyle(FXButtonStyle())
                    .accessibilityLabel("Effects for "+current.name)
            }.fixedSize(horizontal: true, vertical: false)
            if let i=studio.session.groups?.firstIndex(where:{$0.id==group.id}) {
                MixerLevelSection(studio: studio, target: 65+i, name: current.name,
                    value: Binding(get: { current.volume }, set: { v in var g=current;g.volume=v;studio.setGroup(g) })).midiAssignment(studio,.bus(current.id,.volume))
            }
            Text("BUS").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).frame(height: 24)
            Menu("Routing") {
                ForEach(studio.song.tracks.filter{$0.kind != .drumRack}) { t in
                    Button((current.members.contains(t.strip) ? "Remove " : "Add ")+t.name) {
                        var g=current
                        if g.members.contains(t.strip) {g.members.remove(t.strip)} else {g.members.insert(t.strip)}
                        studio.setGroup(g)
                    }
                }
                Button("Delete bus",role:.destructive){studio.setGroup(current,remove:true)}
            }.font(.system(size: 10)).controlSize(.mini).frame(height: 23).disabled(studio.playing)
        }.padding(4).frame(width: 108).frame(maxHeight: .infinity).background(Paint.panel)
    }
}
private struct SongRackChannel: View {
    @ObservedObject var studio:Studio
    let track:SongTrack,group:MixerGroup,openRack:()->Void,openFX:()->Void
    private var current:MixerGroup {studio.session.groups?.first(where:{$0.id==group.id}) ?? group}
    var body:some View {
        VStack(spacing:3) {
            MixerChannelTitle(name:track.name)
            HStack(spacing:2) {
                Button("M"){var g=current;g.mute.toggle();studio.setGroup(g)}.buttonStyle(FXButtonStyle(active:current.mute)).midiAssignment(studio,.bus(current.id,.mute))
                Button("S"){var g=current;g.solo.toggle();studio.setGroup(g)}.buttonStyle(FXButtonStyle(active:current.solo)).midiAssignment(studio,.bus(current.id,.solo))
                Button("FX",action:openFX).buttonStyle(FXButtonStyle())
            }.fixedSize(horizontal:true,vertical:false)
            if let i=studio.session.groups?.firstIndex(where:{$0.id==group.id}) {
                MixerLevelSection(studio:studio,target:65+i,name:track.name,value:Binding(get:{current.volume},set:{v in var g=current;g.volume=v;studio.setGroup(g)})).midiAssignment(studio,.bus(current.id,.volume))
            }
            Button("Open Rack",systemImage:"square.grid.3x3",action:openRack).buttonStyle(FXButtonStyle())
            Text("16 PADS").font(.system(size:9)).foregroundStyle(.secondary).frame(height:15)
        }.padding(4).frame(width:108).frame(maxHeight:.infinity).background(Paint.panel)
    }
}
private struct DrumPadChannel:View {
    @ObservedObject var studio:Studio
    let trackID:UUID,slot:Int,key:Int,openFX:()->Void
    private var p:Pad {studio.session.pads[slot]}
    var body:some View {
        VStack(spacing:3) {
            MixerChannelTitle(name:String(key+1)+" "+studio.padTitle(slot))
            HStack(spacing:2){
                Button("M"){studio.mixPad(slot,\.mute,!p.mute)}.buttonStyle(FXButtonStyle(active:p.mute)).midiAssignment(studio,.rackPad(trackID,key,.mute))
                Button("S"){studio.mixPad(slot,\.solo,p.solo != true)}.buttonStyle(FXButtonStyle(active:p.solo == true)).midiAssignment(studio,.rackPad(trackID,key,.solo))
                Button("FX",action:openFX).buttonStyle(FXButtonStyle())
            }.fixedSize(horizontal:true,vertical:false)
            MixerLevelSection(studio:studio,target:slot,name:studio.padTitle(slot),value:Binding(get:{p.level},set:{studio.mixPad(slot,\.level,$0)})).midiAssignment(studio,.rackPad(trackID,key,.volume))
            DeskDial(label:"Pan",valueText:AutoControl.pan.display(p.pan),value:Binding(get:{(p.pan+1)/2},set:{studio.mixPad(slot,\.pan,2*$0-1)}),compact:true,entryScale:.pan).frame(height:24).midiAssignment(studio,.rackPad(trackID,key,.pan))
        }.padding(4).frame(width:104).frame(maxHeight:.infinity).background(Paint.panel)
    }
}
private struct SongMasterChannel: View {
    @ObservedObject var studio: Studio
    let openFX: () -> Void
    var body: some View {
        VStack(spacing: 3) {
            MixerChannelTitle(name: "MASTER")
            Button("Master FX", action: openFX).buttonStyle(FXButtonStyle())
            MixerLevelSection(studio: studio, target: 64, name: "Master",
                value: Binding(get: { studio.session.outputLevel ?? 1 }, set: studio.setOutputLevel)).midiAssignment(studio,.master)
            Text("STEREO").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).frame(height: 24)
            Text("OUTPUT").font(.system(size: 10)).foregroundStyle(.secondary).frame(height: 23)
        }.padding(4).frame(width: 100).frame(maxHeight: .infinity).background(Paint.panel)
            .overlay { Rectangle().strokeBorder(Paint.line, lineWidth: 1).allowsHitTesting(false) }
    }
}
