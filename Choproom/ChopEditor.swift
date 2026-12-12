import SwiftUI
import UIKit

// Shared, persistent editing preferences; they do not alter saved audio regions.
struct ChopAssistPreferences:DynamicProperty {
    @AppStorage("chop.assist.zeroCross") var zeroCross=true
    @AppStorage("chop.assist.showTransients") var showTransients=true
    @AppStorage("chop.assist.snapTransients") var snapTransients=false
    @AppStorage("chop.assist.thresholdDB") var thresholdDB=8.0
    var settings:ChopAssistSettings {
        ChopAssistSettings(zeroCross:zeroCross,showTransients:showTransients,
                           snapTransients:snapTransients,thresholdDB:min(30,max(3,thresholdDB)))
    }
}
struct ChopAssistBar:View {
    var preferences:ChopAssistPreferences
    let count:Int
    var compact=false
    var body:some View {
        HStack(spacing:4) {
            Button{preferences.zeroCross.toggle()}label:{
                Label(compact ? "Zero":"Zero crossing",systemImage:preferences.zeroCross ? "checkmark.circle.fill":"circle")
            }.buttonStyle(FXButtonStyle(active:preferences.zeroCross))
                .accessibilityLabel("Snap to zero crossings").accessibilityValue(preferences.zeroCross ? "On":"Off")
            Button{preferences.showTransients.toggle()}label:{
                Label("Transients",systemImage:preferences.showTransients ? "eye":"eye.slash")
            }.buttonStyle(FXButtonStyle(active:preferences.showTransients))
                .accessibilityLabel("Show transient markers").accessibilityValue(preferences.showTransients ? "On":"Off")
            Button{preferences.snapTransients.toggle()}label:{
                Label("Snap",systemImage:preferences.snapTransients ? "checkmark.circle.fill":"circle")
            }.buttonStyle(FXButtonStyle(active:preferences.snapTransients))
                .accessibilityLabel("Snap to transient markers").accessibilityValue(preferences.snapTransients ? "On":"Off")
            DeskDial(label:"Threshold",valueText:String(format:"%.0f dB",preferences.settings.thresholdDB),
                     value:Binding(get:{(preferences.settings.thresholdDB-3)/27},set:{preferences.thresholdDB=(3+27*$0).rounded()}),
                     compact:true,entryScale:.linear(3...30,unit:"dB")).frame(width:compact ? 92:102)
            if preferences.showTransients {
                Text(compact ? String(count):"\(count) attacks").font(.system(size:10,weight:.medium,design:.monospaced))
                    .foregroundStyle(Paint.gold).lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityLabel("\(count) detected transients")
            }
            if !compact{Spacer(minLength:0)}
        }.font(.system(size:10,weight:.medium)).frame(height:32).padding(.horizontal,3)
            .background(Paint.panel)
    }
}

struct ChopEditor: View {
    @ObservedObject var studio: Studio
    let library: () -> Void, importFile: () -> Void, record: () -> Void

    var body: some View {
        if let source = studio.sample {
            ChopDesk(studio: studio, source: source, library: library, importFile: importFile, record: record)
                .id(source.id)
        } else {
            VStack {
                ContentUnavailableView("Choose a sample", systemImage: "waveform")
                HStack {
                    Button("Samples", action: library)
                    Button("Import audio", action: importFile)
                    Button(studio.recording ? "Finish recording" : "Record microphone", action: record)
                }.buttonStyle(.bordered)
            }
        }
    }
}

private struct ChopDesk: View {
    @ObservedObject var studio: Studio
    let source: Sample
    let library: () -> Void, importFile: () -> Void, record: () -> Void
    @State private var inspector = true
    @State private var chopMode = false
    @State private var repeatPreview = false
    @State private var previewPad: Int?
    @State private var previewWhole = false
    @State private var confirmSend = false
    @State private var sendBank = true
    @State private var sendTarget = 0
    @State private var sendPart = 0
    @State private var sent: String?
    @State private var span = 1.0
    @State private var origin = 0.0
    @ScaledMetric private var controlHeight: CGFloat = 34

    private var assists=ChopAssistPreferences()
    private var options: ChopOptions { source.chopOptions ?? ChopOptions() }
    private var part: Int { min(max(0, studio.slice), source.count-1) }
    private var region: ChopRegion { source.region(part) }
    private var voice: ChopVoice { source.voice(part) }
    private var destination: String {
        sendBank ? padName(sendTarget) + "–" + padName(sendTarget+source.count-1) : padName(sendTarget)
    }

    var body: some View {
        GeometryReader {geo in
            VStack(spacing:4){
                sampleRow.frame(height:controlHeight)
                HStack(spacing:5){
                    tab("Select",active:!chopMode){chopMode=false}
                    tab("Chop",active:chopMode){chopMode=true}
                    methodMenu
                    modeTools
                    Spacer(minLength:0)
                    tab(inspector ? "Show pads":"Hide pads",active:!inspector){inspector.toggle()}
                    bankMenu
                }.frame(height:controlHeight)
                HStack(spacing:5){
                    ChopWave(studio:studio,source:source,span:$span,origin:$origin,touched:waveTap,assist:assists.settings)
                    if !inspector {padGrid.frame(width:min(230,max(140,geo.size.width*0.26)))}
                }
                HStack(spacing:5){
                    trimDial("Start",part)
                    trimDial("End",part+1)
                    DeskDial(label:"Pitch",valueText:String(format:"%+d st",options.pitch ?? 0),
                             value:Binding(get:{Double((options.pitch ?? 0)+24)/48},set:{fraction in
                        let pitch=Int((fraction*48).rounded())-24
                        if pitch != (options.pitch ?? 0) {studio.editChops{$0.options.pitch=pitch}}
                    }),compact:true,onEditingChanged:chopGesture,entryScale:.linear(-24...24,unit:"st")).frame(minWidth:65,maxWidth:85)
                    Menu(options.playbackMode == .stretch ? "Stretch":"Repitch"){
                        Button("Vinyl repitch"){studio.editChops{$0.options.playbackMode = .repitch}}
                        Button("Keep tempo"){studio.editChops{$0.options.playbackMode = .stretch}}
                    }.font(.caption2)
                    Spacer(minLength:0)
                    previewTools.fixedSize(horizontal:true,vertical:false)
                    ViewThatFits(in:.horizontal){editTools.fixedSize();editMenu}
                    sendButton.frame(maxWidth:112)
                }.frame(height:controlHeight)
            }
        }.font(.caption).buttonStyle(.plain)
            .onDisappear { studio.stopChopPreview(); studio.endChopGesture() }
            .task(id: sent) {
                guard sent != nil else { return }
                try? await Task.sleep(for: .seconds(1.5))
                if !Task.isCancelled { sent = nil }
            }
            .onChange(of: source.cuts) { _, _ in sent = nil }
            .onChange(of: source.chopOptions) { _, _ in sent = nil }
            .onChange(of: studio.bank) { _, _ in sent = nil }
            .confirmationDialog("Replace the sounds on " + destination + "?", isPresented: $confirmSend, titleVisibility: .visible) {
                Button("Send to " + destination) { send(all: sendBank, target: sendTarget, part: sendPart) }
                Button("Cancel", role: .cancel) {}
            }
    }

    private var sampleRow: some View {
        HStack(spacing: 5) {
            Menu {
                Button("Sample library", action: library)
                Button("Import audio", action: importFile).disabled(studio.recording)
                Button(studio.recording ? "Finish recording" : "Record microphone", action: record)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "waveform")
                    VStack(alignment: .leading, spacing: 1) {
                        Text(source.name).bold().lineLimit(1)
                        Text(String(format: "%.2f s · %.0f BPM", Double(source.frames)/Double(sampleRate), studio.session.tempo))
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.down").font(.caption2)
                }
            }.accessibilityLabel("Sample library, " + source.name)
            Spacer(minLength:2)
            ChopAssistBar(preferences:assists,count:source.transients(threshold:assists.settings.thresholdDB).count,compact:true)
                .fixedSize(horizontal:true,vertical:false)
            key("Undo", "arrow.uturn.backward", disabled: studio.undoChops.isEmpty) { studio.recallChops(redo: false) }
            key("Redo", "arrow.uturn.forward", disabled: studio.redoChops.isEmpty) { studio.recallChops(redo: true) }
        }
    }

    private var methodMenu: some View {
        Menu {
            Picker("Chop method", selection: Binding(get: { options.method }, set: { choose($0) })) {
                ForEach(ChopMethod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
        } label: {
            HStack(spacing: 3) { Text(options.method.rawValue).bold(); Image(systemName: "chevron.down") }
                .lineLimit(1).fixedSize().padding(.horizontal, 4)
        }.accessibilityLabel("Chop method, " + options.method.rawValue)
    }

    private var bankMenu: some View {
        Menu {
            ForEach(bankLetters.indices, id: \.self) { b in
                Button("Bank " + bankLetters[b]) { studio.selectBank(b) }
            }
        } label: { Text("Bank " + bankLetters[studio.bank]).lineLimit(1).padding(.horizontal, 4) }
    }

    private var sendButton: some View {
        Button { requestSend(all: true) } label: {
            Text(sent ?? "Send chops → " + bankLetters[studio.bank]).bold().lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Paint.accent, in: RoundedRectangle(cornerRadius: 4))
        }.accessibilityLabel(sent ?? "Send \(source.count) slices to bank " + bankLetters[studio.bank])
    }

    private func tab(_ title: String, active: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.caption.weight(.semibold)).lineLimit(1).fixedSize().padding(.horizontal, 6)
                .frame(maxHeight: .infinity)
                .background(active ? Paint.raised : Paint.panel, in: RoundedRectangle(cornerRadius: 4))
        }.accessibilityAddTraits(active ? .isSelected : [])
    }

    private func key(_ title: String, _ image: String, active: Bool = false, disabled: Bool = false,
                     _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: image).frame(minWidth: 30, maxHeight: .infinity)
                .background(active ? Paint.accent : Paint.panel, in: RoundedRectangle(cornerRadius: 4))
        }.accessibilityLabel(title).disabled(disabled).opacity(disabled ? 0.35 : 1)
    }

    private func choose(_ method: ChopMethod, changing: (inout ChopOptions) -> Void = { _ in }) {
        studio.regenerateChops(method,assist:assists.settings,changing:changing)
    }

    @ViewBuilder private var modeTools: some View {
        switch options.method {
        case .transient:
            Button("Auto chop",systemImage:"scissors"){choose(.transient)}
                .buttonStyle(FXButtonStyle())
        case .equal:
            HStack(spacing: 3) {
                key("Fewer slices", "minus", disabled: options.equalCount == 1) { choose(.equal) { $0.equalCount -= 1 } }
                Text("\(source.count)").monospacedDigit()
                key("More slices", "plus", disabled: options.equalCount >= min(16, source.cuts[source.count]-source.cuts[0])) { choose(.equal) { $0.equalCount += 1 } }
            }
        case .grid:
            ForEach([4, 2, 1], id: \.self) { beats in
                tab(beats == 4 ? "1 bar" : beats == 2 ? "1/2" : "1/4", active: options.gridBeats == beats) {
                    choose(.grid) { $0.gridBeats = beats }
                }
            }
        case .manual:
            tab("Snap 1/16", active: options.snap) { studio.editChops { $0.options.snap.toggle() } }

        }
    }

    private var previewTools: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            let active = cr_audition_frame(studio.sound.core) >= 0
            HStack(spacing: 3) {
                key("Play or stop whole sample", active && previewWhole ? "stop.fill" : "play.fill") {
                    if active && previewWhole { studio.stopChopPreview() } else { preview(part, whole: true) }
                }
                key("Audition or stop slice", "speaker.wave.2", active: active && !previewWhole) {
                    if active && !previewWhole { studio.stopChopPreview() } else { preview(part) }
                }
                key("Repeat preview", "repeat", active: repeatPreview) {
                    repeatPreview.toggle()
                    if active { preview(part, whole: previewWhole) }
                }
            }
        }
    }

    private func split() {
        studio.insertChop(at:(region.start+region.end)/2,assist:assists.settings)
    }
    private var cannotSplit: Bool { source.count == 16 || region.end - region.start < 2 }
    private var editTools: some View {
        HStack(spacing: 3) {
            key("Split selected slice", "scissors", disabled: cannotSplit, split)
            key("Zoom out", "minus.magnifyingglass", disabled: span >= 1) { zoom(span*2) }
            key("Zoom in", "plus.magnifyingglass", disabled: span <= 1/Double(source.frames)) { zoom(span/2) }
            editMenu
        }
    }
    private var editMenu: some View {
        Menu {
            Button(voice.reverse ? "Play forward":"Reverse slice"){studio.editChops{$0.options.voices[part].reverse.toggle()}}
            Menu("Trigger"){ForEach(ChopPlay.allCases,id:\.self){play in Button(play.rawValue){studio.editChops{$0.options.voices[part].play=play}}}}
            Button("Split selected slice", action: split).disabled(cannotSplit)
            Button("Merge with next slice") { studio.editChops { $0.remove(boundary: part+1) } }.disabled(part+1 >= source.count)
            Button("Remove selected chop marker") { studio.editChops { $0.remove(boundary: part) } }.disabled(part == 0)
            Divider()
            Button("Zoom in") { zoom(span/2) }.disabled(span <= 1/Double(source.frames))
            Button("Zoom out") { zoom(span*2) }.disabled(span >= 1)
            Button("Fit selected slice") { zoom(Double(region.end-region.start)/Double(source.frames)*1.12) }
            Button("Show whole sample") { zoom(1) }
        } label: {
            Image(systemName: "ellipsis.circle").frame(width: 30, height: controlHeight)
        }.accessibilityLabel("Slice edits and zoom")
    }

    private func zoom(_ proposed: Double) {
        let mid = Double(region.start+region.end)/(2*Double(source.frames))
        span = max(1/Double(source.frames), min(1, proposed))
        origin = max(0, min(1-span, mid-span/2))
    }

    private func waveTap(_ frame: Int) {
        if chopMode && options.method == .manual {
            let step = Double(sampleRate)*15/studio.session.tempo
            let start = source.cuts[0]
            let snapped = start + Int(((Double(frame-start)/step).rounded()*step).rounded())
            // Transient snapping takes priority over beat grid snapping.
            let cut = options.snap && !assists.settings.snapTransients ? snapped : frame
            if source.count < 16, cut > start, cut < source.cuts[source.count], !source.cuts.contains(cut) {
                studio.insertChop(at:cut,assist:assists.settings)
                return
            }
        }
        studio.slice = min(source.count-1, max(0, source.cuts.lastIndex { $0 <= frame } ?? 0))
        if !chopMode {preview(studio.slice)}
    }

    private func preview(_ index: Int, whole: Bool = false) {
        previewPad = whole ? nil : index
        previewWhole = whole
        studio.previewChop(source, part: index, whole: whole, repeatPreview: repeatPreview)
    }

    private var padGrid: some View {
        VStack(spacing: 4) {
            DeskCaption("Track pads · " + bankLetters[studio.bank])
            ForEach((0..<4).reversed(), id: \.self) { row in
                HStack(spacing: 4) {
                    ForEach(0..<4, id: \.self) { col in
                        pad(row*4+col)
                    }
                }
            }
        }
    }

    private func pad(_ index: Int) -> some View {
        let n = studio.bank*16+index
        let assigned = studio.session.pads[n]
        let filled = assigned.hasSound
        return VStack(alignment: .leading, spacing: 2) {
            Text(padName(n)).bold()
            Text(studio.padTitle(n)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.65)
        }.font(.caption2.monospacedDigit()).padding(.leading, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(filled ? Paint.raised : Paint.panel, in: RoundedRectangle(cornerRadius: 4))
            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(studio.pad == n ? Color.white : Paint.line, lineWidth: studio.pad == n ? 2 : 1) }
            .overlay {
                if filled {
                    PadTouch(label: padName(n) + ", " + studio.padTitle(n), press: {
                        studio.stopChopPreview()
                        if assigned.sample == source.id {
                            studio.slice = min(max(0, assigned.slice), source.count-1)
                        }
                        studio.hit(n)
                    }, release: { studio.release(n) })
                }
            }
    }

    private var sliceInspector: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Slice \(part+1) → " + padName(studio.bank*16+part)).font(.caption.bold())
            HStack {
                Picker("Trigger", selection: Binding(get: { voice.play }, set: { play in
                    studio.editChops { $0.options.voices[part].play = play }
                })) { ForEach(ChopPlay.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .labelsHidden().fixedSize()
                tab("Reverse", active: voice.reverse) { studio.editChops { $0.options.voices[part].reverse.toggle() } }
            }.frame(maxHeight: controlHeight)
            nudgeRow("Start", part)
            nudgeRow("End", part+1)
            Menu {
                ForEach(bankLetters.indices, id: \.self) { bank in
                    Menu("Bank " + bankLetters[bank]) {
                        ForEach(0..<16, id: \.self) { n in
                            Button(padName(bank*16+n)) { studio.pad = bank*16+n; requestSend(all: false) }
                        }
                    }
                }
            } label: { Label("Send slice…", systemImage: "square.and.arrow.up") }
        }.padding(.horizontal, 6).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(Paint.panel, in: RoundedRectangle(cornerRadius: 4))
    }

    private func chopGesture(_ active: Bool) {
        if active { studio.beginChopGesture() } else { studio.endChopGesture() }
    }

    private func trimDial(_ title: String, _ index: Int) -> some View {
        let bounds = source.bounds(for: index), frame = source.cuts[index]
        let travel = Double(bounds.upperBound - bounds.lowerBound)
        return DeskDial(label: title, valueText: String(format: "%.4f s", Double(frame)/Double(sampleRate)),
                        value: Binding(get: { Double(frame - bounds.lowerBound) / max(1, travel) }, set: { fraction in
                            studio.move(index,to:bounds.lowerBound+Int((fraction*travel).rounded()),assist:assists.settings)
                        }), compact:true,onEditingChanged:chopGesture,
                        entryScale:.seconds(Double(bounds.lowerBound)...Double(bounds.upperBound)))
            .frame(minWidth: 70, maxWidth: 100, maxHeight: .infinity).layoutPriority(1).disabled(travel == 0)
    }

    private func nudgeRow(_ title: String, _ index: Int) -> some View {
        let frame = source.cuts[index], bounds = source.bounds(for: index)
        return HStack(spacing: 4) {
            Text(title)
            Spacer()
            key("Nudge " + title + " one frame earlier", "minus", disabled: frame == bounds.lowerBound) { studio.move(index, to: frame-1) }
            key("Nudge " + title + " one frame later", "plus", disabled: frame == bounds.upperBound) { studio.move(index, to: frame+1) }
        }.frame(maxHeight: controlHeight)
    }

    private func requestSend(all: Bool) {
        let first = all ? studio.bank*16 : studio.pad
        sendBank = all; sendTarget = first; sendPart = part
        let count = all ? source.count : 1
        if studio.session.pads[first..<first+count].contains(where: { $0.hasSound }) {
            confirmSend = true
        } else { send(all: all, target: first, part: part) }
    }

    private func send(all: Bool, target: Int, part: Int) {
        studio.assign(all: all, to: target, selected: part)
        sent = "Sent"
        UIAccessibility.post(notification: .announcement, argument: "Sent to " + padName(target))
    }
}

struct ChopWave: View {
    @ObservedObject var studio: Studio
    let source: Sample
    @Binding var span: Double
    @Binding var origin: Double
    let touched: (Int) -> Void
    var regionOverride:ChopRegion?=nil
    var moveOverride:((Int,Int)->Void)?=nil
    var assist:ChopAssistSettings = .free
    var handlesEnabled=true
    private var s: Sample { source }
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
                    ctx.fill(Path(visible), with: .color(Paint.accent.opacity(0.15)))
                    ctx.stroke(Path(visible.insetBy(dx:0.5,dy:0)), with: .color(Paint.accent), lineWidth: 1)
                }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    origin = max(0, min(1-span, g.location.x/width - span/2))
                })
            }.frame(height: 12).background(Paint.ground).accessibilityHidden(true)
            GeometryReader { geo in
                let w=max(1,geo.size.width), h=geo.size.height
                let start=min(s.frames-1,max(0,Int(origin*Double(s.frames))))
                let end=min(s.frames,max(start+1,Int((origin+span)*Double(s.frames))))
                let slot=studio.session.samples.firstIndex { $0.id == s.id } ?? -1
                let core=studio.sound.core, part=min(max(0, studio.slice), s.count-1)
                let selected=regionOverride ?? s.region(part)
                ZStack(alignment:.topLeading) {
                    Canvas { ctx,size in
                        let count=max(2,Int(size.width))
                        var lo=Array(repeating:Float(0),count:count), hi=lo
                        guard cr_waveform(core,Int32(slot),Int32(start),Int32(end),Int32(count),&lo,&hi) else { return }
                        let x1=w*Double(selected.start-start)/Double(end-start)
                        let x2=w*Double(selected.end-start)/Double(end-start)
                        ctx.fill(Path(CGRect(x:x1,y:0,width:x2-x1,height:h)),with:.color(Paint.accent.opacity(0.16)))
                        var wave=Path(), selectedWave=Path()
                        for i in 0..<count {
                            let x=CGFloat(i)
                            let top = CGPoint(x:x, y:h*(0.5-0.47*Double(hi[i])))
                            let bottom = CGPoint(x:x, y:h*(0.5-0.47*Double(lo[i]))+0.8)
                            if x >= x1 && x < x2 {
                                selectedWave.move(to:top); selectedWave.addLine(to:bottom)
                            } else {
                                wave.move(to:top); wave.addLine(to:bottom)
                            }
                        }
                        ctx.stroke(wave,with:.color(.secondary),lineWidth:1)
                        ctx.stroke(selectedWave,with:.color(Paint.wave),lineWidth:1)
                        // The centre line represents the actual zero-amplitude axis.
                        var zero=Path();zero.move(to:CGPoint(x:0,y:h/2));zero.addLine(to:CGPoint(x:w,y:h/2))
                        ctx.stroke(zero,with:.color(Color.white.opacity(0.16)),lineWidth:0.6)
                        if assist.showTransients {
                            var markers=Path(),tips=Path()
                            for attack in s.transients(threshold:assist.thresholdDB) where attack.frame>=start && attack.frame<=end {
                                let x=w*Double(attack.frame-start)/Double(end-start)
                                markers.move(to:CGPoint(x:x,y:0));markers.addLine(to:CGPoint(x:x,y:h))
                                tips.move(to:CGPoint(x:x-2,y:0));tips.addLine(to:CGPoint(x:x+2,y:0));tips.addLine(to:CGPoint(x:x,y:6));tips.closeSubpath()
                            }
                            ctx.stroke(markers,with:.color(Paint.gold.opacity(0.58)),style:StrokeStyle(lineWidth:0.8,dash:[3,3]))
                            ctx.fill(tips,with:.color(Paint.gold))
                        }
                        for (index, cut) in s.cuts.enumerated() where cut>=start && cut<=end {
                            let x=w*Double(cut-start)/Double(end-start)
                            var line=Path();line.move(to:.init(x:x,y:0));line.addLine(to:.init(x:x,y:h))
                            let tint: Color = regionOverride == nil && index == part ? Paint.accent : .secondary
                            ctx.stroke(line, with:.color(tint), lineWidth:1)
                            if regionOverride == nil && index < s.count {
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
                            touched(min(s.frames, max(0, f)))
                        }
                        panStart=nil
                    }).simultaneousGesture(MagnifyGesture().onChanged { g in
                        let f=g.startAnchor.x
                        if pinchSpan==nil { pinchSpan=span; anchor=origin+f*span }
                        zoom((pinchSpan ?? span)/g.magnification,around:f,anchor:anchor)
                    }.onEnded { _ in pinchSpan=nil; panStart=nil })
                    TimelineView(.animation(minimumInterval:1.0/24)) { _ in
                        let f = Int(cr_audition_frame(core))
                        if f >= start && f < end {
                            Rectangle().fill(Color.white).frame(width: 1, height: h)
                                .offset(x: w*Double(f-start)/Double(end-start))
                        }
                    }.allowsHitTesting(false)
                    ForEach(0..<2,id:\.self) { side in
                        let boundary=part+side, frame=side==0 ? selected.start:selected.end
                        if frame>=start && frame<=end {
                            let px=w*Double(frame-start)/Double(end-start)
                            Text(side==0 ? "START" : "END").font(.caption2.bold()).padding(4)
                                .background(side==0 ? Paint.mint : Paint.gold,in:Capsule()).foregroundStyle(Paint.ground)
                                .frame(width:52,height:min(44,max(22,h/2))).contentShape(Rectangle())
                                .position(x:min(w-26,max(26,px)),y:side==0 ? min(22,h/4) : h-min(22,h/4))
                                .gesture(DragGesture(minimumDistance:0).onChanged { g in
                                    if dragFrame==nil {dragFrame=frame;if moveOverride==nil{studio.beginChopGesture()}}
                                    let next=(dragFrame ?? frame)+Int(g.translation.width/w*Double(end-start))
                                    if let moveOverride{moveOverride(side,next)}else{studio.move(boundary,to:next,assist:assist)}
                                }.onEnded { _ in dragFrame=nil;if moveOverride==nil{studio.endChopGesture()} },including:handlesEnabled ? .all:.none)
                        }
                    }
                }.background(Paint.panel).clipped()
            }
        }
    }
}
