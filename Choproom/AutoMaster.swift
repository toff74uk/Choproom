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
    @Environment(\.dismiss) private var dismiss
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
    var body:some View {
        NavigationStack{
            Form{
                Section("Sound and delivery"){
                    Picker("Profile",selection:$profile){ForEach(AutoMasterProfile.allCases){Text($0.rawValue).tag($0)}}
                    Picker("Target",selection:$delivery){ForEach(DeliveryReference.allCases,id:\.self){Text($0.rawValue).tag($0)}}
                    Toggle("Custom loudness target",isOn:$custom)
                    if custom{Slider(value:$target,in:-24 ... -6,step:0.5);Text(String(format:"%.1f target",target))}
                    HStack{Text("Intensity");Slider(value:$strength,in:0...1);Text("\(Int(strength*100))%").monospacedDigit()}
                    if delivery == .vinyl{Text("Conservative digital premaster. Consult the cutting engineer; no disc-specific processing or mono bass conversion.").font(.caption)}
                }
                Section("Reference track (optional)"){
                    Button(referenceName.isEmpty ? "Load reference audio":"Change reference · "+referenceName,systemImage:"waveform.badge.plus"){importer=true}.disabled(analysing)
                    if let reference{
                        measurement(reference)
                        Toggle("Match reference loudness",isOn:$matchLoudness)
                        Button("Remove reference",role:.destructive){self.reference=nil;referenceName="";matchLoudness=false;recalculate()}
                    }
                }
                Section("Analyse your mix"){
                    Text("Renders Song, or the active Jam when it is playing, using the track and bus mix. Existing EQ, compressor, saturation and limiter are temporarily excluded from analysis. Nothing leaves this device.").font(.caption)
                    Button("Analyse audio and suggest master",systemImage:"sparkles"){Task{await analyse(preview:false)}}.disabled(analysing)
                    if analysing{ProgressView("Analysing audio…")}
                    if let source{measurement(source)}
                }
                if let p=proposal{
                    Section("Suggested master"){
                        HStack{Text("Target");Spacer();Text(String(format:"%.1f est. LUFS / %.1f dBTP",p.target,p.limit.ceiling))}
                        HStack{Text("EQ");Spacer();Text(p.gains.map{String(format:"%+.1f",$0)}.joined(separator:" / ")+" dB").monospacedDigit()}
                        HStack{Text("Compressor");Spacer();Text(String(format:"%.2f:1",p.rack.compressor?.ratio ?? 1))}
                        HStack{Text("Limiter input");Spacer();Text(String(format:"%+.1f dB",p.limit.drive))}
                        Button("Measure suggested master",systemImage:"waveform"){Task{await analyse(preview:true)}}.disabled(analysing)
                        if let measured{measurement(measured)}
                        Button("Apply master",systemImage:"checkmark.circle"){confirm=true}.disabled(analysing)
                    }
                }
                if studio.session.autoMasterBackup != nil{
                    Section("Compare"){
                        if let proposal {
                            Button(comparingOriginal ? "Listen to suggested master":"Listen to original",systemImage:"arrow.left.arrow.right"){if comparingOriginal{studio.applyAutoMaster(proposal)}else{studio.compareAutoMasterOriginal()};comparingOriginal.toggle()}.disabled(analysing)
                        }
                        Button("Restore previous master",systemImage:"arrow.uturn.backward"){restoreConfirm=true}.disabled(analysing)
                    }
                }
                if let error{Text(error).foregroundStyle(.red)}
                Section{
                    Text("Smart signal analysis, not a trained AI model. Estimated loudness and tonal matching are suggestions; verify final loudness using the existing master meters. Delivery targets guide processing, not export format or a guarantee of platform compliance.").font(.caption)
                }
            }.navigationTitle("Light Auto Master")
                .toolbar{Button("Done"){dismiss()}.disabled(analysing)}
                .interactiveDismissDisabled(analysing)
                .fileImporter(isPresented:$importer,allowedContentTypes:[.audio]){result in
                    switch result{case .failure(let e):error=e.localizedDescription;case .success(let url):Task{await loadReference(url)}}
                }
                .onChange(of:profile){_,_ in recalculate()}
                .onChange(of:delivery){_,_ in recalculate()}
                .onChange(of:strength){_,_ in recalculate()}
                .onChange(of:custom){_,_ in recalculate()}
                .onChange(of:target){_,_ in recalculate()}
                .onChange(of:matchLoudness){_,_ in recalculate()}
                .confirmationDialog("Replace the master EQ, compressor, saturation and limiter?",isPresented:$confirm,titleVisibility:.visible){
                    Button("Apply"){if let proposal{studio.applyAutoMaster(proposal);comparingOriginal=false}}
                }message:{Text("Creative effects and track mix stay intact. Your previous master can be restored.")}
                .confirmationDialog("Restore the previous master?",isPresented:$restoreConfirm,titleVisibility:.visible){
                    Button("Restore",role:.destructive){studio.restoreAutoMaster()}
                }
        }
    }
    private func measurement(_ m:AutoMasterMeasurement)->some View{
        VStack(alignment:.leading,spacing:5){
            Text(String(format:"%.1f est. LUFS · %.1f dBFS peak · %.1f dB crest",m.loudness,m.peak,m.crest)).font(.caption.monospacedDigit())
            HStack(alignment:.bottom,spacing:6){
                ForEach(0..<4,id:\.self){i in
                    VStack(spacing:3){
                        RoundedRectangle(cornerRadius:3).fill(Paint.wave).frame(height:max(3,min(48,CGFloat(48+m.bands[i]*1.5))))
                        Text(["Bass","Low mid","High mid","High"][i]).font(.system(size:9))
                        Text(String(format:"%.1f",m.bands[i])).font(.system(size:9,design:.monospaced))
                    }.frame(maxWidth:.infinity,alignment:.bottom)
                }
            }
        }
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
            if preview,let p=proposal{measured=try await studio.analyseMaster(rack:p.rack,limiter:p.limit)}
            else{source=try await studio.analyseMaster();recalculate()}
        }catch{self.error=error.localizedDescription}
    }
}
