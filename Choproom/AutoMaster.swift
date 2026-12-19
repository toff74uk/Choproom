import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

enum AutoMasterProfile:String,CaseIterable,Identifiable,Codable {
    case balanced="High balance",hot="Hot",maxed="Max out",bright="High frequency range",pop="Pop",hiphop="Hip Hop",jazz="Jazz",house="House / Dance",electronic="Electronic",rock="Rock",acoustic="Acoustic",wide="High dynamic range"
    var id:Self{self}
    // Relative spectral preferences, not learned genre fingerprints.
    var tone:[Double] {
        switch self {
        case .balanced:return [0,0,0,0]
        case .hot:return [0.5,-0.5,0.5,0.5]
        case .maxed:return [0,-1,0.5,0.5]
        case .bright:return [-0.5,-0.5,0.5,2]
        case .pop:return [0.5,-1,1,1]
        case .hiphop:return [2,-0.5,-0.5,0.3]
        case .jazz:return [0,0.5,0,0.5]
        case .house:return [1.5,-1,0,1.2]
        case .electronic:return [1,-0.5,0,1.5]
        case .rock:return [0,-0.5,1.2,0.5]
        case .acoustic:return [-0.5,0.5,0,0.5]
        case .wide:return [0,0,0,0]
        }
    }
    var loudnessOffset:Double {
        switch self{case .hot:return 2;case .maxed:return 4;case .jazz,.wide,.acoustic:return -3;case .house,.hiphop,.rock:return 1;default:return 0}
    }
    var ratio:Double {
        switch self{case .maxed:return 3.5;case .hot:return 2.7;case .jazz,.wide,.acoustic:return 1.25;case .house,.rock,.hiphop:return 2;default:return 1.6}
    }
    var saturation:Double {
        switch self{case .hot,.maxed:return 2.5;case .house,.rock,.hiphop:return 1.2;default:return 0}
    }
}
struct AutoMasterBackup:Codable {
    var rack: Rack
    var limiter: MasterLimit?
}
struct AutoMasterMeasurement:Sendable {
    let loudness:Double,peak:Double,rms:Double,crest:Double
    let bands:[Double]
    let seconds:Double
}
struct AutoMasterProposal {
    let rack:Rack,limit:MasterLimit,gains:[Double]
    let target:Double
}
enum AutoMasterAnalyzer {
    static func db(_ power:Double)->Double {10*log10(max(1e-12,power))}
    static func clamp(_ x:Double,_ low:Double,_ high:Double)->Double {max(low,min(high,x))}
    // A streaming four-band energy analysis. Both channels are measured individually;
    // this avoids cancelling anti-phase material. The gated, frequency-weighted
    // loudness is an estimate, not an ITU-certified integrated LUFS meter.
    static func measure(_ url:URL)throws->AutoMasterMeasurement {
        let access=url.startAccessingSecurityScopedResource()
        defer{if access{url.stopAccessingSecurityScopedResource()}}
        let file=try AVAudioFile(forReading:url,commonFormat:.pcmFormatFloat32,interleaved:false)
        let f=file.processingFormat,rate=f.sampleRate,channels=Int(f.channelCount)
        guard (1...2).contains(channels),rate>=22050,rate<=192000,file.length>0,
              let buffer=AVAudioPCMBuffer(pcmFormat:f,frameCapacity:8192) else{throw StudioError("Choose a mono or stereo audio file at 22.05–192 kHz.")}
        guard Double(file.length)/rate<=20*60 else{throw StudioError("Choose a reference or mix no longer than 20 minutes.")}
        let alpha=[150.0,650,3500].map{1-exp(-2*Double.pi*$0/rate)}
        var lp=Array(repeating:0.0,count:channels*3)
        var bands=Array(repeating:0.0,count:4)
        var total=0.0,peak=0.0,frames=0,weighted=0.0
        let blockSize=max(1,Int(rate*0.4))
        var blockFrames=0,blocks=[Double]()
        while file.framePosition<file.length {
            if Task.isCancelled{throw CancellationError()}
            try file.read(into:buffer,frameCount:8192)
            let length=Int(buffer.frameLength)
            guard length>0,let data=buffer.floatChannelData else{break}
            for i in 0..<length{
                for c in 0..<channels{
                    let x=Double(data[c][i])
                    guard x.isFinite else{continue}
                    let n=c*3
                    lp[n] += alpha[0]*(x-lp[n])
                    lp[n+1] += alpha[1]*(x-lp[n+1])
                    lp[n+2] += alpha[2]*(x-lp[n+2])
                    let a=lp[n], b=lp[n+1]-a, d=lp[n+2]-lp[n+1], h=x-lp[n+2]
                    bands[0] += a*a;bands[1] += b*b;bands[2] += d*d;bands[3] += h*h
                    weighted += a*a*0.45+b*b+d*d*1.4+h*h*2.0
                    total += x*x;peak=max(peak,abs(x))
                }
                blockFrames+=1;frames+=1
                if blockFrames==blockSize{
                    blocks.append(weighted/Double(blockFrames*channels));weighted=0;blockFrames=0
                }
            }
        }
        if blockFrames>0{blocks.append(weighted/Double(blockFrames*channels))}
        guard frames>0,peak>0.0001 else{throw StudioError("No audible signal was found.")}
        let active=blocks.filter{db($0) > -70}
        let avg=active.reduce(0,+)/Double(max(1,active.count))
        let gated=active.filter{$0>=avg/10}
        let loudness=db(gated.reduce(0,+)/Double(max(1,gated.count))) - 0.69
        let rms=db(total/Double(frames*channels))
        let normal=bands.reduce(0,+)
        return AutoMasterMeasurement(loudness:loudness,peak:20*log10(peak),rms:rms,crest:max(0,20*log10(peak)-rms),
            bands:bands.map{db($0/max(1e-12,normal))},seconds:Double(frames)/rate)
    }
    static func proposal(source:AutoMasterMeasurement,reference:AutoMasterMeasurement?,profile:AutoMasterProfile,delivery:DeliveryReference,strength:Double,matchLoudness:Bool,base:Rack,customTarget:Double?)->AutoMasterProposal {
        let amount=clamp(strength,0,1)
        // Broad, conservative corrections with no assumption that a genre must
        // have a particular spectrum. Reference matching uses measured bands.
        let neutral=[-5.5,-6.0,-8.0,-13.0]
        let desired=reference?.bands ?? zip(neutral,profile.tone).map{$0.0+$0.1}
        let delta=zip(desired,source.bands).map{$0.0-$0.1}
        let center=delta.reduce(0,+)/Double(delta.count)
        let gains=delta.map{clamp(($0-center)*0.55*amount,-4,4)}
        var rack=base
        rack.enabledEffects=Array(Set(base.activeEffects.map(\.rawValue)+[RackEffect.graphic.rawValue,RackEffect.compression.rawValue])).sorted()
        var eq=EQSettings()
        eq.bands=[EQBand(hz:110,q:0.7,shape:.lowShelf),EQBand(hz:430,q:0.8),EQBand(hz:1900,q:0.8),EQBand(hz:6000,q:0.7,shape:.highShelf)]
        rack.eqSettings=eq;rack.bands=gains
        rack.highPassHz=delivery == .vinyl ? 30:22;rack.highPassOn=true
        rack.lowPassOn=false
        rack.setBypass(RackEffect.graphic.rawValue,false)
        let ratio=delivery == .vinyl ? min(1.5,profile.ratio):profile.ratio
        let comp=CompressorSettings(threshold:clamp(source.rms+5,-36,-4),ratio:1+(ratio-1)*amount,attack:profile == .maxed ? 12:30,release:profile == .jazz ? 180:120,knee:8,makeup:0)
        rack.compressor=comp;rack.compression=1;rack.setBypass(RackEffect.compression.rawValue,false)
        let sat=delivery == .vinyl ? 0:profile.saturation*amount
        if sat>0{
            rack.saturation=SaturationSettings(model:.gentle,driveDB:sat,tone:0,outputDB:-sat*0.4)
            rack.drive=0.2
            if !(rack.enabledEffects ?? []).contains(RackEffect.drive.rawValue){rack.enabledEffects?.append(RackEffect.drive.rawValue)}
            rack.setBypass(RackEffect.drive.rawValue,false)
        }else{rack.setBypass(RackEffect.drive.rawValue,true)}
        // Keep creative effects in place ahead of the replacement mastering stages.
        let stages=[RackEffect.graphic,.compression,.drive]
        rack.effectOrder=(base.orderedEffects.filter{!stages.contains($0)}+stages).map(\.rawValue)
        let wanted=customTarget ?? (matchLoudness ? reference?.loudness: nil) ?? delivery.target+profile.loudnessOffset
        let target=clamp(wanted,-24,delivery == .vinyl ? -14:-6)
        var limit=MasterLimit();limit.reference=delivery;limit.targetOverride=target;limit.ceiling=delivery.ceiling
        limit.character=profile == .maxed ? .dense:delivery == .vinyl ? .transparent:.punch
        limit.truePeak=true;limit.factor=4;limit.dcFilter=true;limit.release=profile == .maxed ? 80:130
        let gain=clamp((target-source.loudness)*amount,-12,12)
        // Avoid heavy limiting as a side effect of matching a much louder file.
        let reductionBudget=delivery == .vinyl ? 1.0:profile == .maxed ? 6:profile == .hot ? 4:2.5
        let allowedGain=limit.ceiling-source.peak+reductionBudget
        limit.drive=clamp(min(gain,allowedGain),-12,12)
        return AutoMasterProposal(rack:rack,limit:limit,gains:gains,target:target)
    }
}

struct AutoMasterDesk:View {
    @ObservedObject var studio:Studio
    let close:()->Void
    @State private var profile=AutoMasterProfile.balanced
    @State private var delivery=DeliveryReference.stream
    @State private var strength=0.75
    @State private var custom=false
    @State private var target = -14.0
    @State private var matchLoudness=false
    @State private var importer=false
    @State private var analysing=false
    @State private var reference:AutoMasterMeasurement?
    @State private var referenceName=""
    @State private var source:AutoMasterMeasurement?
    @State private var measured:AutoMasterMeasurement?
    @State private var proposal:AutoMasterProposal?
    @State private var error:String?
    @State private var confirm=false
    @State private var restoreConfirm=false
    @State private var comparingOriginal=false
    private enum Page:String,CaseIterable {case profile="Profile",target="Target",reference="Reference",proposal="Suggested",meters="Meters"}
    @State private var page=Page.profile
    @State private var showInfo=false
    @State private var applied:AutoMasterProposal?
    private var canUpdate:Bool {studio.trackRecording==nil && !studio.recording && !studio.busy && !analysing}
    private var activeTarget:Double {
        let requested=custom ? target:((matchLoudness ? reference?.loudness:nil) ?? (delivery.target+profile.loudnessOffset))
        return max(-24,min(delivery == .vinyl ? -14:-6,requested))
    }
    private var workspace:some View {
        VStack(spacing:5){
            HStack(spacing:4){
                Button{showInfo=true}label:{Image(systemName:"info.circle").frame(width:26,height:28)}
                    .buttonStyle(.plain).accessibilityLabel("About Auto Master")
                ForEach(Page.allCases,id:\.self){item in
                    choice(item.rawValue,selected:page==item){page=item}
                }
                Button("Done"){finishCompare();close()}.buttonStyle(FXButtonStyle())
            }.frame(height:32)
            GeometryReader{geo in
                Group{
                    switch page{
                    case .profile:profileBank
                    case .target:targetBank(height:geo.size.height)
                    case .reference:referenceBank
                    case .proposal:proposalBank
                    case .meters:meters
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            actions
        }.padding(5).background(Paint.panel).disabled(analysing)
            .overlay{if analysing{ProgressView("Analysing audio…").padding(12).background(.regularMaterial,in:RoundedRectangle(cornerRadius:6))}}
    }
    var body:some View {
        workspace
            .fileImporter(isPresented:$importer,allowedContentTypes:[.audio]){result in
                switch result{case .failure(let e):error=e.localizedDescription;case .success(let url):Task{await loadReference(url)}}
            }
            .onChange(of:profile){_,_ in recalculate()}
            .onChange(of:delivery){_,_ in recalculate()}
            .onChange(of:strength){_,_ in recalculate()}
            .onChange(of:custom){_,_ in recalculate()}
            .onChange(of:target){_,_ in recalculate()}
            .onChange(of:matchLoudness){_,_ in recalculate()}
            .onDisappear{finishCompare()}
            .alert("Auto Master",isPresented:Binding(get:{error != nil},set:{if !$0{error=nil}})){
                Button("OK"){error=nil}
            }message:{Text(error ?? "")}
            .alert("Auto Master",isPresented:$showInfo){
                Button("OK"){}
            }message:{
                Text("Choose a profile and target, then analyse the Song or active Jam. Analysis runs on this device and bypasses the master EQ, compressor, saturation and limiter. These are estimates from audio measurements. Verify the final loudness with the master meters. Targets guide processing only and do not change export format.")
            }
            .confirmationDialog("Replace master EQ, compression, saturation and limiting?",isPresented:$confirm,titleVisibility:.visible){
                Button("Apply"){if let p=proposal{studio.applyAutoMaster(p);applied=p;comparingOriginal=false}}
            }message:{Text("Creative effects and track mix stay intact. Restore returns to your original master.")}
            .confirmationDialog("Restore the original master?",isPresented:$restoreConfirm,titleVisibility:.visible){
                Button("Restore",role:.destructive){studio.restoreAutoMaster();comparingOriginal=false;applied=nil}
            }
    }
    private func choice(_ label:String,selected:Bool,action:@escaping ()->Void)->some View {
        Button(action:action){
            Text(label).font(.system(size:11,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.72)
                .foregroundStyle(selected ? Paint.wave:Color.white)
                .padding(.horizontal,3).frame(maxWidth:.infinity,maxHeight:.infinity)
                .background(selected ? Paint.wave.opacity(0.12):Paint.raised,in:RoundedRectangle(cornerRadius:3))
                .overlay{RoundedRectangle(cornerRadius:3).strokeBorder(selected ? Paint.wave:Paint.line)}
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected:[])
    }
    private var profileBank:some View {
        let profiles=AutoMasterProfile.allCases
        return VStack(spacing:4){
            ForEach(0..<3,id:\.self){row in
                HStack(spacing:4){
                    ForEach(Array(profiles.dropFirst(row*4).prefix(4))){item in
                        choice(item.rawValue,selected:profile==item){profile=item}
                    }
                }
            }
        }
    }
    private func targetBank(height:CGFloat)->some View {
        let knobHeight=max(36,min(86,height-56))
        return VStack(spacing:5){
            HStack(spacing:4){
                ForEach(DeliveryReference.allCases,id:\.self){item in
                    choice(item.rawValue,selected:item==delivery){delivery=item}
                }
            }.frame(height:min(36,max(22,height*0.24)))
            HStack(spacing:5){
                SynthHardwareKnob(label:"Intensity",readout:String(format:"%.0f%%",strength*100),
                    value:$strength,height:knobHeight,step:0.01,entryScale:.linear(0...100,unit:"%"))
                choice(custom ? "Custom LUFS":"Auto LUFS",selected:custom){
                    if !custom{target=activeTarget;matchLoudness=false}
                    custom.toggle()
                }.frame(height:knobHeight)
                if custom{
                    SynthHardwareKnob(label:"Target",readout:String(format:"%.1f LUFS",target),
                        value:Binding(get:{(target+24)/18},set:{target=$0*18-24}),
                        height:knobHeight,step:1.0/36.0,entryScale:.linear(-24 ... -6,unit:"LUFS"))
                }else{
                    valueCell("Target",String(format:"%.1f LUFS",activeTarget))
                }
                valueCell("Ceiling",String(format:"%.1f dBTP",delivery.ceiling))
            }.frame(height:knobHeight)
            Text(delivery == .vinyl ? "Vinyl premaster · −14 LUFS maximum. Confirm bass and cutting requirements with the engineer.":"Delivery sets processing goals only. Verify loudness with the master meters.")
                .font(.system(size:10)).minimumScaleFactor(0.75).lineLimit(2).foregroundStyle(.secondary)
        }
    }
    private var referenceBank:some View {
        VStack(spacing:5){
            HStack(spacing:5){
                Button(reference == nil ? "Load reference":"Change file"){importer=true}.buttonStyle(FXButtonStyle())
                Text(referenceName.isEmpty ? "Choose a local mono or stereo track":referenceName)
                    .font(.system(size:11,weight:.semibold)).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth:.infinity,alignment:.leading)
                if reference != nil{
                    Button("Remove"){reference=nil;referenceName="";matchLoudness=false;recalculate()}.buttonStyle(FXButtonStyle())
                }
            }
            if let m=reference{
                HStack(spacing:4){
                    valueCell("Est. LUFS",String(format:"%.1f",m.loudness))
                    valueCell("Peak dBFS",String(format:"%.1f",m.peak))
                    valueCell("Crest dB",String(format:"%.1f",m.crest))
                    Button(matchLoudness ? "Match level ON":"Match level OFF"){
                        matchLoudness.toggle();if matchLoudness{custom=false}
                    }.buttonStyle(FXButtonStyle(active:matchLoudness))
                }
                Text("The reference guides EQ. Match level also uses its estimated loudness.")
                    .font(.system(size:10)).lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(.secondary)
            }else{
                Text("Load a track to match its tonal balance and optionally its loudness.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private func valueCell(_ title:String,_ value:String)->some View {
        VStack(spacing:2){
            Text(title).font(.system(size:10)).foregroundStyle(.secondary)
            Text(value).font(.system(size:12,weight:.semibold,design:.monospaced)).foregroundStyle(Paint.wave)
        }.lineLimit(1).minimumScaleFactor(0.72).frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(Paint.ground,in:RoundedRectangle(cornerRadius:3))
    }
    @ViewBuilder private var proposalBank:some View {
        if let p=proposal{
            VStack(spacing:4){
                HStack(spacing:4){
                    valueCell("Target LUFS",String(format:"%.1f",p.target))
                    valueCell("Ceiling dBTP",String(format:"%.1f",p.limit.ceiling))
                    valueCell("Compression",String(format:"%.2f:1",p.rack.compressor?.ratio ?? 1))
                    valueCell("Limiter input",String(format:"%+.1f dB",p.limit.drive))
                }
                HStack(spacing:4){
                    ForEach(0..<4,id:\.self){i in
                        valueCell(["110 Hz","430 Hz","1.9 kHz","6 kHz"][i],String(format:"%+.1f dB",p.gains[i]))
                    }
                }
            }
        }else{Text("Analyse your mix to see suggested master settings.").font(.caption).foregroundStyle(.secondary)}
    }
    private func meterRow(_ name:String,_ m:AutoMasterMeasurement?)->some View {
        let numbers=m.map{[$0.loudness,$0.peak,$0.crest]+$0.bands} ?? []
        return HStack(spacing:3){
            Text(name).font(.system(size:10,weight:.semibold)).frame(width:60,alignment:.leading)
            ForEach(0..<7,id:\.self){i in
                let value=numbers.indices.contains(i) ? numbers[i]:nil
                Text(value.map{String(format:"%.1f",$0)} ?? "—")
                    .font(.system(size:11,weight:.medium,design:.monospaced))
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
                    .background{
                        GeometryReader{geo in
                            if let value,i>=3{
                                Rectangle().fill(Paint.wave.opacity(0.24))
                                    .frame(width:geo.size.width*CGFloat(max(0,min(1,1+value/40))))
                            }
                        }.background(Paint.ground)
                    }
            }
        }
    }
    private var meters:some View {
        VStack(spacing:3){
            HStack(spacing:3){
                Text("Signal").frame(width:60,alignment:.leading)
                ForEach(["Est. LUFS","Peak dBFS","Crest dB","Bass","Low mid","High mid","High"],id:\.self){item in
                    Text(item).frame(maxWidth:.infinity)
                }
            }.font(.system(size:10,weight:.medium)).foregroundStyle(.secondary)
            meterRow("Mix",source)
            meterRow("Reference",reference)
            meterRow("Master",measured)
        }.lineLimit(1).minimumScaleFactor(0.75)
    }
    private var actions:some View {
        HStack(spacing:4){
            Button("Analyse mix"){Task{await analyse(preview:false)}}.buttonStyle(FXButtonStyle(active:source==nil))
            Button("Measure"){Task{await analyse(preview:true)}}.buttonStyle(FXButtonStyle()).disabled(proposal==nil)
            Button("Apply"){confirm=true}.buttonStyle(FXButtonStyle(active:proposal != nil)).disabled(proposal==nil)
            Spacer(minLength:1)
            if studio.session.autoMasterBackup != nil{
                Button(comparingOriginal ? "B · Master":"A · Original"){
                    if comparingOriginal{finishCompare()}
                    else if let current=studio.session.limiter{
                        applied=AutoMasterProposal(rack:studio.session.rack,limit:current,gains:[],target:current.targetLoudness)
                        studio.compareAutoMasterOriginal();comparingOriginal=true
                    }
                }.buttonStyle(FXButtonStyle(active:comparingOriginal)).disabled(!comparingOriginal && studio.session.limiter==nil)
                Button("Restore"){restoreConfirm=true}.buttonStyle(FXButtonStyle())
            }
        }.disabled(!canUpdate).frame(height:32)
    }
    private func finishCompare(){
        if comparingOriginal,let applied{studio.applyAutoMaster(applied);comparingOriginal=false}
    }
    private func recalculate(){
        guard let source else{return}
        measured=nil
        proposal=AutoMasterAnalyzer.proposal(source:source,reference:reference,profile:profile,delivery:delivery,strength:strength,matchLoudness:matchLoudness,base:studio.session.rack,customTarget:custom ? target:nil)
    }
    @MainActor private func loadReference(_ url:URL) async{
        analysing=true;error=nil;defer{analysing=false}
        do{
            reference=try await Task.detached(priority:.userInitiated){try AutoMasterAnalyzer.measure(url)}.value
            referenceName=url.lastPathComponent;recalculate()
        }catch{self.error=error.localizedDescription}
    }
    @MainActor private func analyse(preview:Bool) async{
        analysing=true;error=nil;defer{analysing=false}
        do{
            if preview,let p=proposal{measured=try await studio.analyseMaster(rack:p.rack,limiter:p.limit);page = .meters}
            else{source=try await studio.analyseMaster();recalculate();page = .proposal}
        }catch{self.error=error.localizedDescription}
    }
}
