import AVFoundation
import Foundation

// Everything is a normal song part. Each four-bar phrase occupies the same Jam
// row across the band, including intentional gaps where an instrument drops out.
enum StyleDemo: String, CaseIterable {
    case hipHop = "Night Bus"
    case rock = "Fault Line"

    var pack: FactorySoundPack { self == .hipHop ? .digital : .pulse }

    func arrange(in session: inout Session, kit: Sample) throws {
        guard kit.count == 16, kit.factoryPack == pack,
              session.samples.contains(where: { $0.id == kit.id }) else {
            throw StudioError("The demo drum kit is missing.")
        }
        var project = Session()
        project.samples = session.samples
        project.tempo = self == .hipHop ? 92 : 142
        project.swing = 0
        project.outputLevel = 1
        var limiter = MasterLimit()
        limiter.character = .punch
        limiter.drive = 1.5
        limiter.release = self == .hipHop ? 120 : 85
        project.limiter = limiter
        project.rack.compression = 0.55
        project.rack.compressor = CompressorSettings(threshold: -14, ratio: 1.8, attack: 24, release: 105, knee: 6)

        let drumTrack = drums(in: &project, kit: kit)
        switch self {
        case .hipHop:
            let song = Self.nightBus(in: &project, drums: drumTrack)
            project.trackSong = song
        case .rock:
            guard let i = project.samples.firstIndex(where: { $0.id != kit.id && $0.frames == Self.guitarCuts.last })
            else { throw StudioError("The guitar takes are missing.") }
            project.samples[i].cuts = Self.guitarCuts
            let guitar = project.samples[i]
            let song = Self.faultLine(in: &project, drums: drumTrack, guitar: guitar)
            project.trackSong = song
        }
        session = try project.validated()
    }

    private func drums(in project: inout Session, kit: Sample) -> SongTrack {
        let strips = Array(0..<16)
        let hip = self == .hipHop
        let levels = [0.64, 0.53, 0.51, 0.31, 0.32, 0.30, 0.50, 0.46,
                      0.44, 0.34, 0.22, 0.28, 0.37, 0.26, 0.39, 0.31]
        let pans = [0.0, 0, 0, 0.07, -0.24, -0.24, 0.48, 0.08,
                    -0.40, 0.15, 0.22, 0.36, -0.32, -0.38, 0.12, -0.21]
        for n in strips {
            project.pads[n] = Pad(customName: kit.title(n), sample: kit.id, slice: n,
                                  level: levels[n], pan: pans[n], sampleMode: .repitch,
                                  chopRegion: kit.region(n), choke: n == 4 || n == 5 ? 1 : 0)
        }
        var fx = Rack()
        fx.compression = 0.62
        fx.compressor = CompressorSettings(threshold: -17, ratio: 3, attack: 18, release: 85, knee: 5, makeup: 1)
        fx.drive = hip ? 0.28 : 0.19
        fx.saturation = SaturationSettings(model: hip ? .tape : .tube, driveDB: 4, tone: hip ? -0.15 : 0.15, outputDB: -2)
        fx.reverb = hip ? 0.04 : 0.13
        let group = MixerGroup(name: kit.name, members: Set(strips), fx: fx, volume: 0.9)
        project.groups = [group]
        var track = SongTrack(name: kit.name, kind: .drumRack, strip: 0)
        track.rackStrips = strips
        track.rackBus = group.id
        track.rackSwing = hip ? 55 : 50
        if hip { track.padSwing = [4: 58, 5: 58, 11: 59] }
        return track
    }

    private static func instrument(_ project: inout Session, _ strip: Int, _ name: String,
                                   _ patch: SynthSettings, _ level: Double, pan: Double = 0,
                                   fx: Rack? = nil) -> SongTrack {
        project.pads[strip] = Pad(synth: patch, synthNote: 60, level: level, pan: pan, gate: true, fx: fx)
        return SongTrack(name: name, kind: .instrument, strip: strip)
    }

    private static func space(_ highPass: Double, room: Double, chorus: Double = 0, delay: Double = 0) -> Rack {
        var fx = Rack()
        fx.highPassOn = true
        fx.highPassHz = highPass
        fx.reverb = room
        fx.chorus = chorus
        if delay > 0 {
            fx.delay = delay
            fx.echo = DelaySettings(sync: true, pingPong: true, beats: 0.75, feedback: 0.29,
                                    lowCut: 260, highCut: 4800)
        }
        return fx
    }

    // Sixteenth-note timestamps, with a separate articulation for each hit or string.
    private struct Phrase {
        var notes: [SongNote] = []
        mutating func play(_ key: Int, _ at: Int, _ length: Int, _ velocity: Double,
                           shift: Double = 0, gate: Int? = nil, repeats: Int? = nil,
                           region: SongSampleRegion? = nil) {
            notes.append(SongNote(tick: at, length: length, key: key, velocity: velocity,
                                  gateSample: region != nil || gate != nil ? true : nil, microShiftMS: shift,
                                  ratchets: repeats, gatePercent: gate, region: region))
        }

        mutating func chord(_ pitches: [Int], _ at: Int, _ length: Int, _ velocity: Double,
                            lag: Double = 0, roll: Double = 3) {
            for (finger, pitch) in pitches.enumerated() {
                let emphasis = finger == pitches.count - 1 ? 1.0 : 0.84
                play(pitch, at, length, velocity * emphasis, shift: lag + roll * Double(finger))
            }
        }

        mutating func stroke(_ source: Sample, _ slice: Int, _ at: Int, _ length: Int, _ velocity: Double,
                             pitch: Int = 0, shift: Double = 0) {
            let cut = source.region(slice)
            let region = SongSampleRegion(asset: source.id, start: cut.start, end: cut.end)
            play(slice, at, length, velocity, shift: shift, gate: length == 1 ? 78 : 97, region: region)
            if pitch != 0 { notes[notes.count - 1].pitchOffset = pitch }
        }

        mutating func soloNote(_ source: Sample, _ key: Int, _ at: Int, _ length: Int, _ velocity: Double) {
            let high = key >= 63
            stroke(source, high ? 15 : 7, at, length, velocity, pitch: key - (high ? 64 : 59), shift: 5)
        }

        func append(to song: inout TrackSong, _ track: SongTrack, _ row: Int, _ title: String) {
            guard !notes.isEmpty else { return }
            let clip = SongClip(track: track.id, name: title, position: row * 64, length: 64,
                                notes: notes.sorted { $0.tick < $1.tick }, jamSlot: row)
            song.clips.append(clip)
        }
    }
}

// MARK: - Night Bus, F-sharp minor

private extension StyleDemo {
    static func nightBus(in project: inout Session, drums: SongTrack) -> TrackSong {
        var sub = LightSynthPreset.sub.settings
        sub.patchName = "Night Bus sub"
        sub.sub = 0.07
        sub.mixB = 0.27
        sub.release = 82
        sub.colour = 0.23
        let bass = instrument(&project, 16, "Round sub", sub, 0.42)
        let keys = instrument(&project, 17, "Tine keys", SignaturePatch.tineKeys, 0.44, pan: -0.14,
                              fx: space(120, room: 0.14, chorus: 0.14))
        let pad = instrument(&project, 18, "Street lights", SignaturePatch.warmPad, 0.21, pan: 0.2,
                             fx: space(210, room: 0.24, chorus: 0.19))
        let lead = instrument(&project, 19, "Echo pluck", SignaturePatch.pluck, 0.46, pan: 0.12,
                              fx: space(210, room: 0.14, delay: 0.24))
        let swell = instrument(&project, 20, "Reverse bloom", SignaturePatch.swell, 0.29,
                               fx: space(190, room: 0.23))
        var song = TrackSong(tracks: [drums, bass, keys, pad, lead, swell])
        let sections = ["Street lights", "Verse", "Turnaround", "Hook", "Break", "Verse II", "Last hook", "Coda"]
        // F#m9, Dmaj9, Bm11 and C#7(b9). The bass carries the root.
        let voicings = [[57, 61, 64, 68], [54, 57, 61, 64], [54, 57, 62, 64], [53, 59, 62, 68]]
        let roots = [30, 38, 35, 37]
        let motif = [[73, 76, 78, 69], [76, 73, 69, 66], [71, 73, 74, 76], [73, 68, 65, 68]]
        for (row, name) in sections.enumerated() {
            let hook = row == 3 || row == 6
            let sparse = row == 0 || row == 4 || row == 7
            var beat = Phrase(), low = Phrase(), tines = Phrase(), bed = Phrase(), melody = Phrase(), air = Phrase()
            for bar in 0..<4 {
                let t = bar * 16
                let last = row == 7 && bar == 3
                let h = last ? 0 : bar
                let root = roots[h]
                let tones = voicings[h]
                if last {
                    beat.play(0, t, 1, 0.75)
                    low.play(root, t, 8, 0.78)
                    tines.chord([54, 57, 61, 64, 68], t, 10, 0.75, roll: 10)
                    melody.play(78, t, 4, 0.52)
                    continue
                }
                let pocket = !sparse || (row == 0 && bar >= 2) || (row == 7 && bar == 0)
                if pocket {
                    let kicks = [[0, 6, 10], [0, 3, 7, 10, 14], [0, 6, 8, 11], [0, 3, 6, 10]]
                    for step in kicks[(bar + (row == 5 ? 2 : 0)) % 4] {
                        beat.play(step == 3 ? 1 : 0, t + step, 1, step == 0 ? 0.99 : (step % 2 == 0 ? 0.88 : 0.70))
                    }
                    for step in [4, 12] {
                        beat.play(2, t + step, 1, 0.93, shift: 12)
                        if hook || step == 12 { beat.play(3, t + step, 1, hook ? 0.71 : 0.44, shift: 24) }
                    }
                    if bar % 2 == 1 { beat.play(2, t + 9, 1, 0.25, shift: 9, gate: 68) }
                    if row == 2 || row == 5 {
                        beat.play(14, t + 5, 1, 0.38)
                        beat.play(15, t + 7, 1, 0.48)
                    }
                    if bar == 3 && !hook {
                        beat.play(2, t + 14, 1, 0.50)
                        beat.play(2, t + 15, 1, 0.67, repeats: 2)
                    }
                    low.play(root, t, 5, 0.95, shift: 6, gate: 93)
                    low.play(root + (bar % 2 == 0 ? 12 : 7), t + 6, 2, 0.62, shift: 4, gate: 74)
                    low.play(root, t + (bar == 2 ? 8 : 10), 4, 0.87)
                    let next = roots[(bar + 1) % 4]
                    low.play(next + (bar == 1 ? 1 : -1), t + 15, 1, 0.58, shift: 12, gate: 75)
                } else if bar > 0 {
                    beat.play(9, t + 4, 1, 0.63, shift: 10)
                    beat.play(9, t + 12, 1, 0.49, shift: 16)
                }
                if pocket || bar > 0 {
                    for step in stride(from: 0, to: 16, by: 2) {
                        let open = pocket && step == 14 && bar % 2 == 0
                        let v: Double = step % 4 == 0 ? 0.66 : 0.43
                        beat.play(open ? 5 : 4, t + step, 1, pocket ? v : v * 0.55, shift: step % 4 == 0 ? -3 : 5)
                    }
                    if hook || row == 5 {
                        for step in [3, 7, 11, 15] { beat.play(11, t + step, 1, 0.44) }
                        beat.play(4, t + 7, 1, 0.32, repeats: bar == 3 ? 2 : 1)
                    }
                }
                let pickup = !sparse && bar == 1 ? 2 : 0
                tines.chord(tones, t + pickup, sparse ? 10 : 5, 0.79, lag: 9, roll: 4)
                if pocket {
                    tines.chord(Array(tones.suffix(3)), t + 7, 2, 0.51, lag: 22)
                    tines.chord(tones, t + 11, 3, 0.66, lag: 20)
                }
                if hook || sparse {
                    bed.chord([tones[0], tones[2], tones[3]], t, 14, hook ? 0.59 : 0.47)
                }
                if hook || row == 4 {
                    for (i, step) in [2, 5, 7, 11].enumerated() {
                        let grace = (row == 6 && i == 2) ? 2 : 1
                        melody.play(motif[bar][i], t + step, i == 3 ? 4 : 2, i == 0 ? 0.86 : 0.72,
                                    shift: step % 2 == 1 ? 18 : 0, repeats: grace)
                    }
                } else if bar % 2 == 1 {
                    melody.play(motif[bar][1], t + 10, 2, 0.59)
                    melody.play(motif[bar][2], t + 13, 2, 0.54, shift: 18)
                }
                if bar == 3 && !hook {
                    air.chord([61, 68], t + 4, 12, 0.64)
                }
            }
            beat.append(to: &song, drums, row, name)
            low.append(to: &song, bass, row, name)
            tines.append(to: &song, keys, row, name)
            bed.append(to: &song, pad, row, name)
            melody.append(to: &song, lead, row, name)
            air.append(to: &song, swell, row, name)
        }
        return song
    }
}

// MARK: - Fault Line guitar source

extension StyleDemo {
    // Two takes. Each has E5, G5, A5, C5, D5, muted E and A, then a single
    // picked string for melody. No imported samples or rendered song stems.
    static var guitarCuts: [Int] {
        var cuts = [0]
        for i in 0..<16 {
            let muted = i % 8 == 5 || i % 8 == 6
            cuts.append(cuts[i] + (muted ? sampleRate / 3 : sampleRate * 2))
        }
        return cuts
    }

    static func writeGuitars(to url: URL) throws {
        let cuts = guitarCuts
        let file = try SampleIO.output(url)
        for slice in 0..<16 {
            let count = cuts[slice + 1] - cuts[slice]
            guard let block = AVAudioPCMBuffer(pcmFormat: SampleIO.format, frameCapacity: AVAudioFrameCount(count)),
                  let pcm = block.floatChannelData else { throw StudioError("Couldn’t make the guitar bank.") }
            block.frameLength = AVAudioFrameCount(count)
            let right = slice >= 8
            let key = slice % 8
            let root = [40, 43, 45, 48, 50, 40, 45, right ? 64 : 59][key]
            let muted = key == 5 || key == 6
            let lead = key == 7
            let intervals = lead ? [0] : (muted ? [0, 7] : [0, 7, 12])
            var wave = [Double](repeating: 0, count: count)
            for (string, interval) in intervals.enumerated() {
                let pick = right ? 0.176 : 0.123
                let offset = string * (right ? 293 : 187)
                let cents = (right ? 3.1 : -2.4) + [0, 1.6, -1.9][string]
                let tuning = Double(root + interval - 69) + cents / 100
                let frequency = 440 * pow(2.0, tuning / 12)
                let gain = [1.0, 0.83, 0.63][string]
                stringStroke(into: &wave, start: offset, frequency: frequency, gain: gain,
                             pick: pick, muted: muted, lead: lead, seed: UInt32(17 + 13 * slice + string))
            }
            let peak = wave.reduce(0.001) { max($0, abs($1)) }
            let scale = 0.86 / peak
            for i in wave.indices {
                let edge = min(1.0, Double(count - i - 1) / 1400)
                let value = Float(wave[i] * scale * edge)
                pcm[0][i] = value
                pcm[1][i] = value
            }
            try file.write(from: block)
        }
    }

    // A fractional-delay string with position-dependent excitation and pickup
    // notches. The two-point damping filter adds half a sample of loop delay.
    // Muted strokes lose energy much faster; the soloist adds a late vibrato.
    private static func stringStroke(into wave: inout [Double], start: Int, frequency: Double,
                                     gain: Double, pick: Double, muted: Bool, lead: Bool, seed: UInt32) {
        let rate = Double(sampleRate)
        let period = rate / frequency
        let delay = period - 0.5
        let prefix = Int(ceil(period)) + 8
        let length = wave.count - start
        var line = [Double](repeating: 0, count: prefix + length)
        var state = seed
        for i in 0..<prefix {
            let phase = 2 * Double.pi * Double(i) / period
            var excitation = 0.0
            for k in 1...min(40, Int(10500 / frequency)) {
                let harmonic = Double(k)
                let weight = sin(Double.pi * harmonic * pick) * sin(Double.pi * harmonic * 0.21)
                excitation += weight * sin(phase * harmonic) / harmonic
            }
            state = state &* 1664525 &+ 1013904223
            let scrape = Double(state >> 8) / 8388608 - 1
            line[i] = excitation + (muted ? 0.17 : 0.08) * scrape
        }
        let feedback = exp(-(muted ? 21.0 : 0.95) / frequency)
        var previous = line[prefix - 1]
        for i in 0..<length {
            var distance = delay
            if lead && i > 7200 {
                let depth = min(1, Double(i - 7200) / 9000)
                distance += period * 0.005 * depth * sin(33.6 * Double(i) / rate)
            }
            let whole = Int(distance)
            let frac = distance - Double(whole)
            let index = prefix + i - whole
            let tap = line[index] + frac * (line[index - 1] - line[index])
            let sample = (tap + previous) * 0.5 * feedback
            line[prefix + i] = sample
            previous = tap
            wave[start + i] += gain * sample * min(1.0, Double(i) / 37)
        }
    }
}

// MARK: - Fault Line, E minor

private extension StyleDemo {
    static func guitarTrack(_ project: inout Session, strip: Int, name: String, source: Sample,
                            first: Int, pan: Double, level: Double) -> SongTrack {
        let lead = first == 7
        var fx = space(lead ? 140 : 82, room: lead ? 0.16 : 0.08, delay: lead ? 0.16 : 0)
        fx.lowPassOn = true
        fx.lowPassHz = pan < 0 ? 4900 : 5500
        fx.bands = [-1, -2.3, 2.4, -0.8]
        fx.drive = 0.91
        fx.saturation = SaturationSettings(model: pan < 0 ? .tube : .softClip,
                                            driveDB: lead ? 21 : 17, tone: 0.17, outputDB: -3)
        project.pads[strip] = Pad(sample: source.id, slice: first, level: level, pan: pan,
                                  sampleMode: .repitch, gate: true, chopRegion: source.region(first), fx: fx)
        return SongTrack(name: name, kind: .chops, strip: strip)
    }

    static func faultLine(in project: inout Session, drums: SongTrack, guitar: Sample) -> TrackSong {
        var picked = LightSynthPreset.addInit.settings
        picked.patchName = "Picked bass"
        picked.harmonics = [1, 0.55, 0.33, 0.21, 0.11, 0.13, 0.08, 0.07]
        picked.attack = 1.5
        picked.decay = 420
        picked.sustain = 0.59
        picked.release = 54
        picked.cutoff = 730
        picked.envelopeAmount = 2.5
        picked.envAttack = 1
        picked.envDecay = 115
        picked.colour = 0.35
        picked.setVoices(1)
        let bass = instrument(&project, 16, "Picked bass", picked, 0.51)
        let left = guitarTrack(&project, strip: 17, name: "Rhythm L", source: guitar, first: 0, pan: -0.86, level: 0.235)
        let right = guitarTrack(&project, strip: 18, name: "Rhythm R", source: guitar, first: 8, pan: 0.86, level: 0.225)
        let solo = guitarTrack(&project, strip: 19, name: "Lead guitar", source: guitar, first: 7, pan: 0, level: 0.255)
        let organ = instrument(&project, 20, "Drawbars", SignaturePatch.organ, 0.25, pan: -0.25,
                               fx: space(180, room: 0.19, chorus: 0.26))
        let piano = instrument(&project, 21, "Hammer keys", SignaturePatch.dancePiano, 0.37, pan: 0.26,
                               fx: space(150, room: 0.13))
        var song = TrackSong(tracks: [drums, bass, left, right, solo, organ, piano])
        // Index the same open chords as the source. Relative thirds live on the
        // keyboard tracks, leaving the guitar fifths free of unwanted beating.
        let progression = [
            [0, 1, 2, 4], [0, 0, 3, 4], [3, 4, 0, 1], [1, 4, 0, 3], [1, 4, 3, 4],
            [0, 0, 3, 4], [2, 3, 0, 4], [0, 1, 2, 3], [1, 4, 0, 3], [1, 4, 3, 0]
        ]
        let sections = ["Ignition", "Verse", "Lift", "Chorus", "Answer", "Verse II", "Half-time", "Solo", "Final chorus", "Stop"]
        let voicings = [[55, 59, 64], [55, 59, 62], [57, 60, 64], [55, 60, 64], [57, 62, 66]]
        let roots = [28, 31, 33, 36, 38]
        let hooks = [[67, 71, 74, 71], [69, 66, 62, 64], [67, 64, 62, 59], [64, 67, 69, 67]]
        let soloLine = [[64, 67, 69, 70, 71, 74], [76, 74, 71, 67, 69, 71],
                        [69, 72, 69, 67, 64, 62], [60, 64, 67, 71, 69, 67]]

        for (row, name) in sections.enumerated() {
            let chorus = [3, 4, 8, 9].contains(row)
            let half = row == 6
            let verse = row == 1 || row == 5
            var beat = Phrase(), low = Phrase(), g1 = Phrase(), g2 = Phrase()
            var lead = Phrase(), bed = Phrase(), stabs = Phrase()
            for bar in 0..<4 {
                let t = 16 * bar
                let h = progression[row][bar]
                let root = roots[h]
                let last = row == 9 && bar == 3
                let intro = row == 0 && bar < 2
                let fill = bar == 3 && !last
                let stop = row == 9 && bar == 2
                if last {
                    beat.play(0, t, 1, 1)
                    beat.play(12, t, 1, 0.98)
                    low.play(28, t, 12, 0.96)
                    g1.stroke(guitar, 0, t, 13, 0.99)
                    g2.stroke(guitar, 8, t, 13, 0.99, shift: 9)
                    lead.soloNote(guitar, 76, t, 9, 0.87)
                    stabs.chord([52, 55, 59, 64], t, 10, 0.76)
                    continue
                }
                if !intro {
                    if bar == 0 || (row == 0 && bar == 2) { beat.play(12, t, 1, 0.89) }
                    let kicks = half ? [0, 3, 6, 12] : (chorus ? [0, 2, 6, 8, 10] : [0, 6, 8, 11])
                    for step in kicks where !stop || step < 8 {
                        beat.play(0, t + step, 1, step == 0 || step == 8 ? 0.98 : 0.77)
                    }
                    for step in (half ? [8] : [4, 12]) where !stop || step < 8 {
                        beat.play(2, t + step, 1, 0.97, shift: 3)
                        if chorus || half { beat.play(14, t + step, 1, 0.60, shift: 15) }
                    }
                    let limit = stop ? 8 : (fill ? 12 : 16)
                    for step in stride(from: 0, to: limit, by: 2) {
                        let hat = step == 14 && !half ? 5 : 4
                        let cymbal = chorus || row == 7 ? 11 : hat
                        beat.play(cymbal, t + step, 1, step % 4 == 0 ? 0.73 : 0.47, shift: step % 4 == 0 ? -3 : 2)
                    }
                    if verse && !fill { beat.play(2, t + 10, 1, 0.28, shift: 6) }
                    if fill {
                        for (i, key) in [8, 7, 6].enumerated() {
                            beat.play(key, t + 13 + i, 1, 0.73 + Double(i) * 0.11, repeats: i == 0 && row == 7 ? 2 : 1)
                        }
                    }
                } else if bar == 1 {
                    for i in 0..<4 { beat.play(2, t + 12 + i, 1, 0.33 + Double(i) * 0.17) }
                }

                let pattern: [(Int, Int, Bool)]
                if stop { pattern = [(0, 3, false), (4, 2, false), (6, 1, true)] }
                else if half { pattern = [(0, 6, false), (6, 1, true), (8, 7, false)] }
                else if chorus || row == 7 { pattern = [(0, 6, false), (6, 2, false), (8, 4, false), (12, 4, false)] }
                else { pattern = [(0, 3, false), (3, 1, true), (4, 2, true), (6, 2, false),
                                  (8, 2, true), (10, 1, true), (11, 3, false), (14, 2, true)] }
                for (step, length, mute) in pattern {
                    let sourceKey = mute ? (h < 2 ? 5 : 6) : h
                    let pitch = mute ? root - (sourceKey == 5 ? 28 : 33) : 0
                    let velocity = mute ? 0.69 : (step == 0 ? 0.96 : 0.84)
                    g1.stroke(guitar, sourceKey, t + step, length, velocity, pitch: pitch)
                    if !intro && !(verse && mute && row == 1) {
                        g2.stroke(guitar, sourceKey + 8, t + step, length, velocity - 0.05,
                                  pitch: pitch, shift: step % 4 == 0 ? 8 : 14)
                    }
                }
                if !intro {
                    let steps = half ? [0, 3, 6, 8, 12] : (verse ? [0, 3, 6, 8, 10, 11, 14] : [0, 2, 4, 6, 8, 10, 12, 14])
                    for (index, step) in steps.enumerated() where !stop || step < 8 {
                        let next = index + 1 < steps.count ? steps[index + 1] : 16
                        var key = root
                        if step == 10 && !verse { key += 7 }
                        if step == 14 && bar < 3 && !stop {
                            let destination = roots[progression[row][bar + 1]]
                            key = destination > root ? destination - 1 : destination + 1
                        }
                        low.play(key, t + step, next - step, step % 4 == 0 ? 0.96 : 0.75, gate: step == 0 ? 96 : 83)
                    }
                }
                if chorus && !stop {
                    for (i, step) in [0, 5, 8, 12].enumerated() {
                        var key = hooks[bar][i]
                        if row == 4 && bar >= 2 { key = voicings[h][i % 3] + 12 }
                        lead.soloNote(guitar, key, t + step, [5, 3, 4, 3][i], 0.85)
                    }
                } else if row == 7 {
                    for (i, step) in [0, 3, 4, 6, 8, 11].enumerated() {
                        lead.soloNote(guitar, soloLine[bar][i], t + step, [3, 1, 2, 2, 3, 5][i], i == 5 ? 0.98 : 0.78)
                    }
                } else if half {
                    lead.soloNote(guitar, voicings[h][2], t + 8, 7, 0.61)
                }
                if chorus || row == 2 || half {
                    bed.chord(voicings[h], t, stop ? 7 : 14, 0.67)
                }
                if row == 2 || row == 5 || chorus {
                    stabs.chord(voicings[h], t + 2, 3, 0.62, roll: 6)
                    if !stop { stabs.chord(voicings[h], t + 10, 3, 0.73, roll: 5) }
                }
            }
            beat.append(to: &song, drums, row, name)
            low.append(to: &song, bass, row, name)
            g1.append(to: &song, left, row, name)
            g2.append(to: &song, right, row, name)
            lead.append(to: &song, solo, row, name)
            bed.append(to: &song, organ, row, name)
            stabs.append(to: &song, piano, row, name)
        }
        return song
    }
}
