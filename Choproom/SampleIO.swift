import AVFoundation
import AudioToolbox

struct Decoded {
    let data: [Float]
    let peaks: [Float]
    let attacks: [Int]
    let attackOrder: [Int]
    let transients:[SampleTransient]
    var frames: Int { data.count / 2 }
}

enum SampleIO {
    static let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 2)!
    static let maxFrames = sampleRate * maxSampleSeconds

    // Decode in chunks. Core Audio handles codec and rate conversion; mono is explicitly duplicated.
    static func read(_ url: URL, budget: Int) throws -> Decoded {
        var ref: ExtAudioFileRef?
        guard ExtAudioFileOpenURL(url as CFURL, &ref) == noErr, let file = ref else {
            throw StudioError("This audio file could not be opened. Try a WAV, AIFF or M4A file.")
        }
        defer { ExtAudioFileDispose(file) }
        var original = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: original))
        guard ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &size, &original) == noErr,
              (1...2).contains(original.mChannelsPerFrame), original.mSampleRate > 0 else {
            throw StudioError("Choose a mono or stereo audio file.")
        }
        let channels = original.mChannelsPerFrame
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: channels)!
        var client = format.streamDescription.pointee
        guard ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, UInt32(MemoryLayout.size(ofValue: client)), &client) == noErr,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096),
              let audio = buffer.floatChannelData else { throw StudioError("The file format could not be converted.") }
        let limit = min(maxFrames, budget)
        var data: [Float] = []
        while true {
            var n: UInt32 = 4096
            buffer.frameLength = n
            guard ExtAudioFileRead(file, &n, buffer.mutableAudioBufferList) == noErr else { throw StudioError("Audio decoding failed.") }
            if n == 0 { break }
            guard data.count / 2 + Int(n) <= limit else {
                throw StudioError(limit == maxFrames ? "Use a sample of ten minutes or less." : "This session has reached its audio memory limit.")
            }
            let right = audio[channels == 2 ? 1 : 0]
            for i in 0..<Int(n) { data.append(audio[0][i]); data.append(right[i]) }
        }
        let frames = data.count / 2
        guard frames > 0 else { throw StudioError("This audio file is empty.") }
        let bins = min(640, frames)
        var peaks = Array(repeating: Float.zero, count: bins)
        var accents: [(Int, Float)] = []
        var previous: Float = 0
        for start in stride(from: 0, to: frames, by: 220) {
            let end = min(frames, start + 220)
            var power: Float = 0
            for i in start..<end {
                let a = max(abs(data[i * 2]), abs(data[i * 2 + 1]))
                let b = i * bins / frames
                peaks[b] = max(peaks[b], a); power += a * a
            }
            let rms = sqrt(power / Float(end - start))
            let rise = rms - previous
            if rise > 0.014 { accents.append((start, rise)) }
            previous = rms
        }
        var attacks = [0]
        for (i, _) in accents.sorted(by: { $0.1 > $1.1 }) {
            if frames-i > 440 && attacks.allSatisfy({ abs($0-i) > 1800 }) { attacks.append(i) }
            if attacks.count == 16 { break }
        }
        return Decoded(data: data, peaks: peaks, attacks: attacks.sorted() + [frames],
                       attackOrder: Array(attacks.dropFirst()),transients:detectTransients(data))
    }
    static func detectTransients(_ data:[Float])->[SampleTransient] {
        let frames=data.count/2
        guard frames>1 else{return []}
        let capacity=min(24000,max(1,frames/1323+2))
        var result=Array(repeating:CRTransient(),count:capacity)
        let count=data.withUnsafeBufferPointer{pcm in
            result.withUnsafeMutableBufferPointer{markers in
                cr_detect_transients(pcm.baseAddress,Int32(frames),markers.baseAddress,Int32(capacity))
            }
        }
        return result.prefix(max(0,Int(count))).map{SampleTransient(frame:Int($0.frame),strengthDB:Double($0.strengthDB))}
    }

    static func analysisOutput(_ url:URL) throws -> AVAudioFile {
        try AVAudioFile(forWriting:url,settings:[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:sampleRate,AVNumberOfChannelsKey:2,AVLinearPCMBitDepthKey:32,AVLinearPCMIsFloatKey:true,AVLinearPCMIsBigEndianKey:false,AVLinearPCMIsNonInterleaved:false],commonFormat:.pcmFormatFloat32,interleaved:false)
    }
    static func output(_ url: URL) throws -> AVAudioFile {
        try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
    }
}

// Wavetable PCM must retain its original cycle boundaries: do NOT use the
// sample library's 44.1 kHz sample-rate converter.
extension SampleIO {
    static func readWavetable(_ url:URL,cycleSize:Int)throws->SynthWaveTable {
        let scoped=url.startAccessingSecurityScopedResource()
        defer{if scoped{url.stopAccessingSecurityScopedResource()}}
        guard ["wav","wave","aif","aiff","aifc"].contains(url.pathExtension.lowercased()) else{throw StudioError("Import an uncompressed WAV or AIFF wavetable.")}
        guard [256,512,1024,2048,4096].contains(cycleSize) else{throw StudioError("Choose a supported cycle size.")}
        let file=try AVAudioFile(forReading:url,commonFormat:.pcmFormatFloat32,interleaved:false)
        let format=file.processingFormat,n=Int(file.length)
        guard (1...2).contains(format.channelCount),n>=16,n<=4096*256 else{
            throw StudioError("Choose a mono or stereo WAV/AIFF wavetable of up to 1,048,576 samples.")
        }
        let size=n<cycleSize && n.nonzeroBitCount==1 ? n:cycleSize
        guard n%size==0 else{throw StudioError("The file has \(n) samples. Choose a cycle size that divides it exactly.")}
        let count=n/size,kept=min(count,SynthWaveTable.maxCycles)
        guard let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(n)) else{throw StudioError("Could not allocate the wavetable buffer.")}
        try file.read(into:buffer)
        guard Int(buffer.frameLength)==n,let channels=buffer.floatChannelData else{throw StudioError("Could not decode the complete wavetable.")}
        var data=[Float]();data.reserveCapacity(kept*SynthWaveTable.cycleSize)
        for c in 0..<kept {
            let source=kept==1 ? 0:Int((Double(c)*Double(count-1)/Double(kept-1)).rounded())
            let base=source*size,output=SynthWaveTable.cycleSize
            var cycle=[Float](repeating:0,count:output)
            func input(_ i:Int)->Float {
                let j=base+i%size
                // Left channel retains phase when the source is stereo.
                return channels[0][j]
            }
            for i in 0..<output {
                let x=Double(i)*Double(size)/Double(output),a=Int(x),f=Float(x-Double(a))
                if size>output {
                    let stride=size/output
                    cycle[i]=(0..<stride).reduce(Float(0)){$0+input(a+$1)}/Float(stride)
                }else{cycle[i]=input(a)+(input(a+1)-input(a))*f}
            }
            guard cycle.allSatisfy(\.isFinite) else{throw StudioError("The wavetable contains invalid PCM.")}
            let mean=cycle.reduce(0,+)/Float(output)
            data+=cycle.map{$0-mean}
        }
        let peak=data.reduce(Float(0)){max($0,abs($1))}
        guard peak>0.00001 else{throw StudioError("The wavetable contains no usable waveform.")}
        data=data.map{$0/peak*0.95}
        return SynthWaveTable(name:url.deletingPathExtension().lastPathComponent,cycles:kept,sourceCycles:count,samples:data)
    }
}


// Deterministic, original synthesis at 44.1 kHz. Each voice has its own
// bounded region and is normalized with a short edge taper; no shared ROM.
extension SampleIO {
    static func writeFactoryPack(_ pack:FactorySoundPack,to url:URL)throws {
        let file=try output(url),cuts=pack.cuts
        for voice in 0..<16{
            let n=cuts[voice+1]-cuts[voice]
            guard let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(n)),
                  let out=buffer.floatChannelData else{throw StudioError("Could not generate the factory sound.")}
            buffer.frameLength=AVAudioFrameCount(n)
            var seed=UInt32(0x8F234A11) &+ UInt32(voice+1) &* 7919 &+ UInt32(FactorySoundPack.allCases.firstIndex(of:pack) ?? 0)*11939
            var phase=0.0,low=0.0,slow=0.0,digital=0.0
            var wave=[Float](repeating:0,count:n)
            let tau=2*Double.pi,duration=Double(n)/Double(sampleRate)
            let vintage=pack == .digital
            let circuit=pack == .circuit
            func sine(_ f:Double,_ t:Double)->Double{sin(tau*f*t)}
            func expEnv(_ t:Double,_ seconds:Double)->Double{exp(-t/max(0.001,seconds))}
            for i in 0..<n{
                let t=Double(i)/Double(sampleRate),u=t/duration
                seed ^= seed<<13;seed ^= seed>>17;seed ^= seed<<5
                let noise=Double(seed)/Double(UInt32.max)*2-1
                low += 0.19*(noise-low);slow += 0.018*(noise-slow)
                let high=noise-low,band=low-slow
                var x=0.0
                if pack.isDrumKit {
                    switch voice{
                    case 0,1:
                        let base=pack == .voltage ? (voice==0 ? 47.0:56):(circuit ? 53:61)
                        let depth=pack == .voltage ? 105.0:(circuit ? 210:150)
                        phase += tau*(base+depth*expEnv(t,circuit ? 0.021:0.032))/Double(sampleRate)
                        let body=sin(phase)*expEnv(t,voice==0 ? (pack == .voltage ? 0.29:0.135):0.064)
                        x=body+(circuit ? 0.34:0.13)*(high+0.4*sin(phase*2))*expEnv(t,0.012)
                        if circuit{x=tanh(x*1.65)}
                    case 2:
                        let body=(sine(circuit ? 185:168,t)+0.42*sine(330,t))*expEnv(t,0.046)
                        x=0.62*body+(circuit ? 0.92:0.78)*(0.7*band+high)*expEnv(t,circuit ? 0.105:0.085)
                    case 3:
                        let burst=[0.0,0.011,0.022,0.033].reduce(0.0){sum,at in sum+(t>=at ? expEnv(t-at,0.009):0)}
                        x=(0.75*band+0.6*high)*(burst+0.65*expEnv(t,0.085))
                    case 4,5,12:
                        let metal=[301.0,419,563,733,997,1327].reduce(0.0){sum,f in sum+(sine(f,t)>0 ? 1:-1)}/6
                        let decay=voice==4 ? 0.028:voice==5 ? 0.16:0.38
                        x=(high*0.75+metal*0.4+0.25*band)*expEnv(t,decay)
                    case 6,7,8:
                        let f=[96.0,139,196][voice-6]
                        phase += tau*f*(1+0.38*expEnv(t,0.04))/Double(sampleRate)
                        x=(sin(phase)+0.19*sin(phase*1.53))*expEnv(t,0.105)+0.12*high*expEnv(t,0.016)
                    case 9:
                        x=(sine(730,t)+0.5*sine(1180,t))*expEnv(t,0.014)+0.4*high*expEnv(t,0.008)
                    case 10:
                        if circuit {
                            x=(high*0.55+0.22*sine(3109,t)+0.2*sine(4427,t))*expEnv(t,0.16)
                        }else{x=(sine(540,t)+0.8*sine(845,t)+0.25*sine(1690,t))*expEnv(t,0.14)}
                    case 11,13:
                        x=(high*0.8+0.4*band)*(0.7+0.3*sine(38,t))*expEnv(t,0.055)
                    default:
                        let f=voice==14 ? (pack == .voltage ? 65.406:145):250
                        x=(sine(f,t)+0.35*sine(f*1.63,t))*expEnv(t,0.12)+0.1*band*expEnv(t,0.028)
                    }
                    if vintage {
                        // Original digital character: held lower-rate samples
                        // with 12-bit rounding, not a sampled hardware ROM.
                        if i%2==0{digital=(min(1,max(-1,x))*2047).rounded()/2047}
                        x=digital
                    }
                }else if pack == .motion{
                    switch voice{
                    case 0,1:
                        let rise=voice==0 ? u:1-u
                        x=(band*(1-rise)+high*rise)*(0.1+rise*0.9)*sin(Double.pi*u)
                    case 2:
                        phase+=tau*(40+90*expEnv(t,0.07))/Double(sampleRate)
                        x=0.9*sin(phase)*expEnv(t,0.4)+0.35*band*expEnv(t,0.12)
                    case 3:x=(0.5*band+0.5*high)*pow(u,2.5)
                    case 4,5,7:
                        let f=voice==4 ? 100+2200*u*u:voice==5 ? 120+2100*(1-u)*(1-u):280+1800*expEnv(t,0.025)
                        phase+=tau*f/Double(sampleRate);x=(sin(phase)+0.25*sin(phase*2))*expEnv(t,voice==7 ? 0.09:0.3)
                    case 6,8,13:x=(band+0.4*high)*expEnv(t,0.075)*(0.75+0.25*sine(12,t))
                    case 9:
                        phase+=tau*(70+650*pow(1-u,3))/Double(sampleRate)
                        x=(sin(phase)+0.33*sin(phase*2)+0.12*noise)*(1-u)
                    case 10,11:
                        x=(sine(414,t)+0.55*sine(997,t)+0.38*sine(1601,t))*expEnv(t,voice==10 ? 0.19:0.42)
                    case 12:x=high*expEnv(t,0.013)*(0.4+0.6*abs(sine(121,t)))
                    case 14:x=noise*0.7*sin(Double.pi*u)
                    default:
                        phase+=tau*(150+950*u*u)/Double(sampleRate)
                        x=0.45*sin(phase)*sin(Double.pi*u)+0.55*high*pow(u,1.7)
                    }
                }else{
                    let chords:[[Int]]=[[36],[36],[36],[36],[60,63,67],[60,64,67],[60,63,67,70],[60,64,67,71],[60],[60],[60],[60],[60],[60,63,67],[60],[60,63,67,70]]
                    let notes=chords[voice]
                    for midi in notes{
                        let f=440*pow(2,Double(midi-69)/12),a=tau*f*t
                        let base:Double
                        switch voice{
                        case 0:base=sin(a)
                        case 1,2:
                            var harmonic=0.0
                            let fall:Double=voice==2 ? 5:1.7
                            for partial in 1...12{
                                let k=Double(partial)
                                harmonic+=sin(a*k)/k*exp(-t*k*fall)
                            }
                            base=harmonic
                        case 3,9:base=sin(a+(voice==3 ? 3:2)*expEnv(t,0.2)*sin(a*2))
                        case 8:base=sin(a)+0.55*sin(a*2)*expEnv(t,0.15)+0.25*sin(a*3.01)
                        case 10:base=sin(a)+0.6*sin(a*2)+0.4*sin(a*3)+0.2*sin(a*4)
                        case 13:base=(sin(a*0.997)+sin(a*1.003)+0.33*sin(a*2))/2
                        case 14:base=sin(a)+0.45*sin(a*2.71)+0.25*sin(a*4.13)
                        default:base=sin(a)+0.45*sin(a*2)+0.2*sin(a*3)+0.1*sin(a*4)
                        }
                        x+=base/Double(notes.count)
                    }
                    let attack=voice==13 ? 0.15:voice==11 ? 0.035:0.004
                    x *= min(1,t/attack)*expEnv(t,voice==10 || voice==13 ? 0.9:voice==8 || voice==14 ? 0.38:0.19)
                    if voice==15{x+=0.2*band*expEnv(t,0.025)}
                }
                // Edge taper avoids DC clicks even on very short hits.
                let taper=min(1,Double(i)/32)*min(1,Double(n-1-i)/min(256,Double(n)/4))
                wave[i]=Float(x*taper)
            }
            let peak=wave.reduce(Float(0)){max($0,abs($1))}
            let target:Float=pack.isDrumKit && voice<4 ? 0.89:pack.isDrumKit ? 0.66:0.79
            let gain=target/max(0.0001,peak)
            for i in 0..<n{out[0][i]=wave[i]*gain;out[1][i]=wave[i]*gain}
            try file.write(from:buffer)
        }
    }
}
