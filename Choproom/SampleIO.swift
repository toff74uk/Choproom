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

    static func output(_ url: URL) throws -> AVAudioFile {
        try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
    }
}
