import Foundation

/// Factory voices are independent of saved user patches. A recalled patch carries
/// every setting (and any generated table) with the song, even after an update.
struct SignaturePatch: Identifiable {
    let category: String
    let name: String
    let tags: [String]
    let settings: SynthSettings
    var id: String { name }
    var engine: SynthMode { settings.mode }

    static let all: [SignaturePatch] = [
        keys, pads, swells, risers, effects, bass, leads, plucks, stabs
    ].flatMap { $0 }

    static let categories: [String] = all.reduce(into: [String]()) { list, patch in
        if !list.contains(patch.category) { list.append(patch.category) }
    }

    // Named entry points for the example songs, independent of browser ordering.
    static var dancePiano: SynthSettings { club.settings }
    static var tineKeys: SynthSettings { tines.settings }
    static var organ: SynthSettings { drawbars.settings }
    static var warmPad: SynthSettings { velvet.settings }
    static var swell: SynthSettings { tide.settings }
    static var pluck: SynthSettings { thumb.settings }

    private enum Source {
        case additive([Double])
        case fm(Double, Double, Double) // ratio, index, modulation decay (ms); 0 holds index
        case analogue(SynthWave, SynthWave, SynthWave)
        case table(SynthWaveTable, Double)
    }

    private typealias Amp = (Double, Double, Double, Double) // ADSR, times in ms
    private typealias Tone = (SynthCharacter, Double, Double, Double, Double) // model, Hz, Q, drive, tracking
    private typealias Sweep = (Double, Double, Double, Double, Double) // octaves, ADSR
    private typealias LFO = (SynthModTarget, Double, Double) // destination, Hz, depth

    private static func sound(
        _ category: String, _ name: String, _ tags: [String], _ source: Source,
        amp: Amp, tone: Tone, sweep: Sweep,
        lfo: LFO = (.vibrato, 5.1, 0), voices: Int = 8,
        shape: (inout SynthSettings) -> Void = { _ in }
    ) -> SignaturePatch {
        var p = SynthSettings.productionInit
        p.patchName = name
        p.setVoices(voices)
        switch source {
        case .additive(let weights):
            p.mode = .additive
            p.harmonics = weights
        case .fm(let ratio, let index, let decay):
            p.mode = .fm
            p.ratio = ratio
            p.index = index
            if decay > 0 { p.fmDecay = decay }
        case .analogue(let a, let b, let c):
            p.mode = .analogue
            p.wave = a
            p.secondWave = b
            p.thirdWave = c
        case .table(let wave, let position):
            p.mode = .wavetable
            p.wavetable = wave
            p.morph = position
        }
        p.attack = amp.0
        p.decay = amp.1
        p.sustain = amp.2
        p.release = amp.3
        p.model = tone.0
        p.cutoff = tone.1
        p.resonance = tone.2
        p.colour = tone.3
        p.tracking = tone.4
        p.envelopeAmount = sweep.0
        p.envAttack = sweep.1
        p.envDecay = sweep.2
        p.envSustain = sweep.3
        p.envRelease = sweep.4
        p.lfoTarget = lfo.0
        p.lfoRate = lfo.1
        p.lfoAmount = lfo.2
        p.rockerTarget = .cutoff
        p.rockerAmount = 0.68
        shape(&p)
        return SignaturePatch(category: category, name: name, tags: tags, settings: p)
    }

    // Bright, short hammer overtones give way to a darker, stretched string pair.
    private static let club = sound("Keys", "Piano 12", ["house", "dance", "M1 style"],
        .additive([1, 0.73, 0.43, -0.28, 0.16, 0.21, -0.11, 0.13]),
        amp: (1.3, 1170, 0.12, 235), tone: (.stateVariable, 1470, 0.38, 0.16, 0.81),
        sweep: (2.85, 0.9, 425, 0.05, 125), voices: 16) { p in
            p.hammer = 0.96
        }

    private static let tines = sound("Keys", "Midnight Tines", ["DX7 style", "electric piano", "soul"],
        .fm(7.01, 0.85, 640),
        amp: (2.8, 1940, 0.11, 445), tone: (.clean, 2050, 0.16, 0.02, 0.63),
        sweep: (1.83, 1, 490, 0.06, 240), lfo: (.cutoff, 4.65, 0.084), voices: 16) { p in
            p.hammer = 0.23
            p.rockerTarget = .vibrato; p.rockerAmount = 0.12
        }

    private static let drawbars = sound("Keys", "Hot Drawbars", ["rock", "organ", "grit"],
        .additive([1, 0.93, 0.68, 0.62, 0.22, 0.37, 0.09, 0.28]),
        amp: (1.2, 115, 0.84, 95), tone: (.driven, 3950, 0.22, 0.56, 0.53),
        sweep: (1.26, 0.5, 58, 0.05, 65), lfo: (.vibrato, 5.68, 0.029)) { p in
            p.rockerTarget = .vibrato; p.rockerAmount = 0.095
        }

    private static let keys: [SignaturePatch] = [
        club, tines, drawbars,
        sound("Keys", "Riviera Grand", ["rave", "piano", "octaves"], .table(wire, 0.61),
            amp: (1.7, 1650, 0.075, 380), tone: (.clean, 1970, 0.16, 0.14, 0.62),
            sweep: (2.07, 0.8, 610, 0.03, 210), voices: 16) { p in
                p.hammer = 0.78
            },
        sound("Keys", "Dusty Upright", ["felt", "lo-fi", "piano"],
            .additive([1, 0.42, 0.19, 0.072, -0.041, 0.048, 0.021, 0.01]),
            amp: (6, 1520, 0.035, 490), tone: (.ladder, 1260, 0.09, 0.095, 0.66),
            sweep: (1.28, 3, 245, 0.11, 180), lfo: (.vibrato, 0.63, 0.017), voices: 16) { p in
                p.hammer = 0.47
            },
        sound("Keys", "Quartz EP", ["DX7 style", "bell", "pop"], .fm(13.97, 0.69, 305),
            amp: (1.1, 2230, 0.085, 560), tone: (.stateVariable, 4200, 0.23, 0.025, 0.5),
            sweep: (1.59, 0.8, 460, 0, 285), voices: 16) { p in
                p.hammer = 0.31
            },
        sound("Keys", "Suitcase Reed", ["vintage", "electric piano", "warm"], .fm(1.002, 1.38, 1320),
            amp: (3.4, 1610, 0.14, 275), tone: (.driven, 1070, 0.17, 0.16, 0.75),
            sweep: (1.43, 2.3, 370, 0.12, 110), lfo: (.cutoff, 4.12, 0.21), voices: 16) { p in
                p.hammer = 0.16
            },
        sound("Keys", "Garage Organ", ["house", "M1 style", "bass"],
            .additive([1, 0.82, 0.29, 0.09, 0.014, 0.015, 0, 0.008]),
            amp: (1, 265, 0.57, 110), tone: (.stateVariable, 1120, 0.34, 0.2, 0.84),
            sweep: (1.88, 0.5, 78, 0, 62)),
        sound("Keys", "Funk Clav", ["muted", "pluck", "wah"], .analogue(.pulse, .triangle, .square),
            amp: (0.9, 225, 0.08, 63), tone: (.driven, 720, 0.54, 0.18, 0.68),
            sweep: (2.6, 2.4, 115, 0.08, 49)) { p in
                p.mixB = 0.24; p.detune = 2; p.width = 0.24; p.mixC = 0.09; p.tuneC = 12
            },
        sound("Keys", "Chorus Poly", ["analogue", "80s", "soft"], .analogue(.triangle, .saw, .pulse),
            amp: (16, 865, 0.31, 365), tone: (.ladder, 1860, 0.2, 0.15, 0.49),
            sweep: (1.12, 7, 340, 0.22, 204), lfo: (.pulseWidth, 0.67, 0.45)) { p in
                p.mixB = 0.31; p.detune = -8; p.mixC = 0.23; p.tuneC = 0.067; p.instability = 0.25
            },
        sound("Keys", "Ice Celeste", ["glass", "music box", "bell"], .fm(3.92, 1.13, 578),
            amp: (1.9, 1260, 0.04, 875), tone: (.clean, 3790, 0.12, 0.04, 0.42),
            sweep: (1.11, 1.2, 425, 0.05, 512)),
        sound("Keys", "Tape Chords", ["hypnotic", "lo-fi", "wobble"], .table(reed, 0.32),
            amp: (25, 870, 0.44, 470), tone: (.stateVariable, 1280, 0.43, 0.26, 0.37),
            sweep: (0.92, 33, 510, 0.18, 300), lfo: (.vibrato, 1.14, 0.039)) { p in
                p.rockerTarget = .blend
            }
    ]

    private static let velvet = sound("Pads", "Velvet Ladder", ["warm", "Moog style", "wide"],
        .analogue(.saw, .saw, .triangle),
        amp: (390, 1560, 0.76, 1780), tone: (.ladder, 880, 0.27, 0.24, 0.41),
        sweep: (1.97, 860, 1420, 0.38, 1680), lfo: (.cutoff, 0.17, 0.28)) { p in
            p.mixB = 0.48; p.detune = 7; p.mixC = 0.27; p.tuneC = -0.087; p.instability = 0.23
        }

    private static let pads: [SignaturePatch] = [
        velvet,
        sound("Pads", "Papier Strings", ["ensemble", "chorus", "silk"], .analogue(.saw, .pulse, .saw),
            amp: (258, 1470, 0.81, 1475), tone: (.stateVariable, 2190, 0.31, 0.08, 0.37),
            sweep: (1.03, 455, 1160, 0.53, 1210), lfo: (.pulseWidth, 0.49, 0.47)) { p in
                p.mixB = 0.38; p.width = 0.42; p.detune = -11; p.mixC = 0.29; p.tuneC = 0.09; p.instability = 0.34
            },
        sound("Pads", "Choir Loft", ["vowel", "air", "voices"], .table(choir, 0.43),
            amp: (650, 1610, 0.71, 2210), tone: (.stateVariable, 2330, 0.33, 0.11, 0.24),
            sweep: (0.93, 1230, 1800, 0.17, 1900), lfo: (.blend, 0.12, 0.42)) { p in
                p.rockerTarget = .blend; p.rockerAmount = 0.47
            },
        sound("Pads", "Polar Glass", ["FM", "halo", "slow"], .fm(2.006, 1.22, 4100),
            amp: (1120, 2460, 0.46, 2520), tone: (.clean, 2350, 0.29, 0, 0.48),
            sweep: (1.2, 550, 2300, 0.23, 1400), lfo: (.cutoff, 0.21, 0.41)),
        sound("Pads", "Night Ferry", ["dark", "organ", "soft"],
            .additive([1, 0.54, 0.12, 0.31, -0.12, 0.03, 0.06, 0.17]),
            amp: (485, 2070, 0.72, 1960), tone: (.ladder, 765, 0.37, 0.19, 0.42),
            sweep: (1.65, 1190, 1990, 0.29, 1740), lfo: (.cutoff, 0.29, 0.46)),
        sound("Pads", "North Star", ["crystalline", "shimmer", "choir"], .table(prism, 0.52),
            amp: (720, 2200, 0.63, 2480), tone: (.clean, 3770, 0.33, 0.095, 0.31),
            sweep: (-1.62, 1550, 3200, 0.17, 2100), lfo: (.blend, 0.27, 0.56)),
        sound("Pads", "Soft Brass", ["haze", "horn", "gentle"], .fm(1.003, 1.7, 0),
            amp: (173, 1290, 0.62, 1290), tone: (.ladder, 1180, 0.29, 0.07, 0.45),
            sweep: (1.41, 307, 1190, 0.11, 650), lfo: (.vibrato, 4.27, 0.022)),
        sound("Pads", "Ivory Dust", ["dream", "harmonic", "breathy"],
            .additive([1, 0.065, -0.24, 0.08, 0.39, 0.026, 0.11, 0.28]),
            amp: (845, 2050, 0.57, 3150), tone: (.stateVariable, 2840, 0.44, 0.135, 0.57),
            sweep: (-1.25, 1420, 2340, 0.41, 1760), lfo: (.cutoff, 0.19, 0.42))
    ]

    private static let tide = sound("Swells", "Last Train", ["reverse", "soul", "strings"],
        .analogue(.saw, .saw, .pulse),
        amp: (1090, 650, 0.33, 1160), tone: (.ladder, 510, 0.32, 0.2, 0.48),
        sweep: (3.33, 1170, 730, 0.08, 780), lfo: (.pulseWidth, 0.44, 0.49)) { p in
            p.mixB = 0.49; p.detune = -9; p.mixC = 0.19; p.tuneC = 12.08; p.width = 0.35; p.instability = 0.27
        }

    private static let swells: [SignaturePatch] = [
        tide,
        sound("Swells", "Cathedral", ["choir", "rise", "cinematic"], .table(choir, 0.25),
            amp: (2430, 1480, 0.67, 3290), tone: (.stateVariable, 672, 0.44, 0.19, 0.29),
            sweep: (2.68, 2660, 1480, 0.36, 2420), lfo: (.blend, 0.14, 0.59)),
        sound("Swells", "Brass Fan", ["horn", "bloom", "Moog style"], .analogue(.saw, .square, .saw),
            amp: (562, 970, 0.46, 930), tone: (.ladder, 525, 0.43, 0.24, 0.67),
            sweep: (3.07, 740, 880, 0.12, 785), lfo: (.blend, 0.57, 0.24)) { p in
                p.mixB = 0.26; p.detune = 6; p.mixC = 0.33; p.tuneC = -0.081; p.instability = 0.17
            },
        sound("Swells", "Reverse Mallet", ["bell", "tine", "short"], .fm(4.005, 1.54, 1840),
            amp: (475, 265, 0.01, 860), tone: (.clean, 720, 0.12, 0.025, 0.7),
            sweep: (3.78, 475, 150, 0, 265)),
        sound("Swells", "Solar Bloom", ["octave", "bright", "harmonic"],
            .additive([0.58, 1, 0.42, 0.53, 0.22, -0.13, 0.36, 0.31]),
            amp: (1580, 1250, 0.32, 1780), tone: (.stateVariable, 610, 0.52, 0.27, 0.59),
            sweep: (3.51, 1480, 1060, 0.12, 1310), lfo: (.resonance, 0.69, 0.2)),
        sound("Swells", "Moving Skyline", ["wide", "digital", "wave"], .table(brass, 0.47),
            amp: (3150, 1320, 0.42, 2760), tone: (.driven, 410, 0.38, 0.14, 0.43),
            sweep: (3.58, 3160, 950, 0.19, 1210), lfo: (.blend, 0.62, 0.52))
    ]

    // The filter attack is also the pitch ramp duration. Hold to the crest.
    private static let risers: [SignaturePatch] = [
        sound("Risers", "Runway 2s", ["octave", "saw", "house"], .analogue(.saw, .saw, .triangle),
            amp: (1870, 530, 0.15, 190), tone: (.ladder, 515, 0.57, 0.27, 0.21),
            sweep: (3.96, 2000, 385, 0.18, 125), lfo: (.cutoff, 2, 0.11), voices: 1) { p in
                p.pitchRise = 12; p.mixB = 0.39; p.detune = 16; p.mixC = 0.24; p.tuneC = -0.17; p.noise = 0.28
            },
        sound("Risers", "Jetstream 4s", ["noise", "sweep", "club"], .analogue(.pulse, .pulse, .triangle),
            amp: (3650, 250, 0.07, 340), tone: (.stateVariable, 730, 0.71, 0.18, 0.11),
            sweep: (3.75, 4000, 270, 0.63, 185), lfo: (.pulseWidth, 6.5, 0.16), voices: 1) { p in
                p.pitchRise = 24; p.filter = .bandPass; p.noise = 1; p.width = 0.09; p.mixB = 0.46
                p.detune = -27; p.mixC = 0.35; p.tuneC = 7.17
            },
        sound("Risers", "Spiral 1s", ["arcade", "staircase", "fast"], .table(circuit, 0.45),
            amp: (780, 160, 0.16, 220), tone: (.driven, 1030, 0.26, 0.21, 0.42),
            sweep: (2.92, 1000, 115, 0, 140), lfo: (.blend, 8, 0.63), voices: 1) { p in
                p.pitchRise = 19; p.lfoShape = .square
            },
        sound("Risers", "Lift Bell 3s", ["FM", "metal", "lift"], .fm(3.49, 2.84, 0),
            amp: (2780, 1250, 0.11, 1090), tone: (.clean, 510, 0.26, 0.06, 0.27),
            sweep: (3.79, 3000, 510, 0.08, 630), lfo: (.vibrato, 5.41, 0.11), voices: 4) { p in
                p.pitchRise = 12
            },
        sound("Risers", "Glass Ladder 5s", ["shimmer", "slow", "two octaves"], .table(prism, 0.37),
            amp: (4790, 710, 0.09, 480), tone: (.stateVariable, 680, 0.55, 0.24, 0.24),
            sweep: (3.64, 5000, 510, 0.09, 260), lfo: (.blend, 0.33, 0.64), voices: 4) { p in
                p.pitchRise = 24
            },
        sound("Risers", "Pipe Rush 500ms", ["fast", "whoop", "fill"],
            .additive([1, 0.75, 0.08, 0.12, -0.21, 0.54, 0.03, 0.44]),
            amp: (463, 160, 0, 175), tone: (.stateVariable, 940, 0.59, 0.18, 0.31),
            sweep: (2.32, 500, 155, 0, 105), voices: 1) { p in
                p.pitchRise = 17
            }
    ]

    private static let effects: [SignaturePatch] = [
        sound("FX", "Orbit Drop", ["downlifter", "Moog style", "laser"], .analogue(.saw, .pulse, .saw),
            amp: (3, 1470, 0, 380), tone: (.ladder, 370, 0.74, 0.19, 0.16),
            sweep: (3.64, 48, 1160, 0.02, 195), lfo: (.cutoff, 3.12, 0.28), voices: 1) { p in
                p.mixB = 0.32; p.width = 0.28; p.detune = 13; p.mixC = 0.22; p.tuneC = 7
                p.rockerTarget = .resonance; p.rockerAmount = 0.32
            },
        sound("FX", "VHS Brake", ["tape", "stop", "fall"], .table(reed, 0.66),
            amp: (8, 1200, 0, 270), tone: (.driven, 4310, 0.24, 0.25, 0.41),
            sweep: (-3.71, 940, 830, 1, 155), lfo: (.vibrato, 2.03, 0.16), voices: 4) { p in
                p.pitchRise = -24
            },
        sound("FX", "Coin Return", ["blip", "metal", "retro"], .fm(5.35, 3.8, 137),
            amp: (0.8, 327, 0, 175), tone: (.clean, 3220, 0.2, 0.09, 0.45),
            sweep: (1.67, 93, 185, 0, 105), lfo: (.vibrato, 11, 0.48), voices: 4) { p in
                p.pitchRise = 7; p.lfoShape = .square
            },
        sound("FX", "Sub Impact", ["boom", "drop", "cinematic"], .fm(1, 2.9, 84),
            amp: (0.7, 1450, 0, 625), tone: (.driven, 1640, 0.14, 0.12, 0.33),
            sweep: (-2.31, 165, 1120, 1, 434), voices: 1) { p in
                p.pitchRise = -31
            },
        sound("FX", "Dust Tunnel", ["space", "noise", "Moog style"], .analogue(.pulse, .pulse, .sine),
            amp: (125, 2430, 0.15, 1410), tone: (.ladder, 490, 0.72, 0.16, 0.2),
            sweep: (3.67, 245, 2250, 0.04, 1180), lfo: (.cutoff, 1.48, 0.53), voices: 4) { p in
                p.mixB = 0.49; p.detune = 19; p.mixC = 0.17; p.tuneC = -11.82; p.noise = 0.92; p.width = 0.13
                p.lfoShape = .triangle; p.rockerTarget = .pulseWidth
            },
        sound("FX", "Broken Beacon", ["siren", "alarm", "signal"],
            .additive([1, 0.3, 0.07, -0.11, 0.42, 0.18, 0.07, 0.21]),
            amp: (22, 1550, 0.46, 665), tone: (.stateVariable, 1570, 0.54, 0.21, 0.6),
            sweep: (1.9, 370, 960, 0.1, 475), lfo: (.vibrato, 1.53, 0.96), voices: 1) { p in
                p.lfoShape = .triangle; p.pitchRise = -5
            }
    ]

    private static let bass: [SignaturePatch] = [
        sound("Bass", "Ladder 73", ["Moog style", "round", "sub"], .analogue(.saw, .saw, .triangle),
            amp: (2, 309, 0.62, 118), tone: (.ladder, 435, 0.42, 0.35, 0.43),
            sweep: (2.32, 3, 208, 0.07, 75), voices: 1) { p in
                p.mixB = 0.39; p.detune = -6; p.mixC = 0.21; p.tuneC = -12.01; p.sub = 0.18; p.instability = 0.14
            },
        sound("Bass", "Pulse Funk", ["snap", "syncopated", "wah"], .analogue(.pulse, .saw, .square),
            amp: (1.6, 235, 0.33, 85), tone: (.ladder, 365, 0.65, 0.29, 0.49),
            sweep: (3.42, 9, 138, 0.09, 86), lfo: (.pulseWidth, 0.58, 0.29), voices: 1) { p in
                p.mixB = 0.32; p.width = 0.29; p.detune = 4; p.mixC = 0.12; p.tuneC = -12; p.sub = 0.23
            },
        sound("Bass", "Warehouse Pair", ["detuned", "rave", "dark"], .analogue(.saw, .saw, .sine),
            amp: (13, 790, 0.78, 232), tone: (.driven, 660, 0.34, 0.39, 0.38),
            sweep: (1.08, 110, 630, 0.35, 166), lfo: (.cutoff, 0.38, 0.36), voices: 1) { p in
                p.mixB = 0.52; p.detune = -28; p.mixC = 0.29; p.tuneC = -12; p.bendRange = 12
            },
        sound("Bass", "Tight Slap", ["DX7 style", "pop", "punch"], .fm(2.01, 3.97, 172),
            amp: (0.85, 485, 0.28, 113), tone: (.clean, 1260, 0.28, 0.13, 0.56),
            sweep: (2.13, 1, 137, 0.05, 70), voices: 1),
        sound("Bass", "Deep Pocket", ["hip-hop", "sub", "clean"], .fm(1, 0.82, 280),
            amp: (4, 1040, 0.43, 260), tone: (.ladder, 375, 0.18, 0.16, 0.63),
            sweep: (1.36, 7, 205, 0.05, 185), voices: 1) { p in
                p.bendRange = 12
            },
        sound("Bass", "Pocket Organ", ["garage", "house", "short"],
            .additive([1, 0.96, 0.045, 0.16, 0, 0.08, 0, 0.04]),
            amp: (1.5, 191, 0.29, 97), tone: (.driven, 590, 0.33, 0.23, 0.76),
            sweep: (2.38, 1.2, 118, 0.02, 52), voices: 4),
        sound("Bass", "Hydraulic", ["growl", "movement", "wobble"], .table(circuit, 0.46),
            amp: (3.9, 495, 0.7, 116), tone: (.ladder, 775, 0.46, 0.33, 0.43),
            sweep: (1.3, 19, 290, 0.2, 77), lfo: (.blend, 2.1, 0.59), voices: 1) { p in
                p.lfoShape = .triangle
            },
        sound("Bass", "Bronze Plectrum", ["picked", "rock", "metal"], .table(wire, 0.77),
            amp: (1, 490, 0.23, 130), tone: (.driven, 630, 0.32, 0.27, 0.62),
            sweep: (3.12, 1, 147, 0.07, 73), voices: 1) { p in
                p.hammer = 0.22
            }
    ]

    private static let leads: [SignaturePatch] = [
        sound("Leads", "Highway Solo", ["Moog style", "singing", "warm"], .analogue(.saw, .pulse, .saw),
            amp: (17, 320, 0.75, 285), tone: (.ladder, 1220, 0.42, 0.29, 0.62),
            sweep: (1.84, 47, 270, 0.27, 220), lfo: (.vibrato, 5.47, 0.027), voices: 1) { p in
                p.mixB = 0.29; p.width = 0.29; p.detune = 8; p.mixC = 0.22; p.tuneC = -0.09; p.instability = 0.18
                p.rockerTarget = .vibrato; p.rockerAmount = 0.24
            },
        sound("Leads", "Octave Anthem", ["festival", "bright", "saw"], .analogue(.saw, .saw, .saw),
            amp: (5, 390, 0.71, 350), tone: (.stateVariable, 3420, 0.23, 0.29, 0.39),
            sweep: (1.31, 8, 390, 0.19, 270), lfo: (.blend, 0.53, 0.26), voices: 4) { p in
                p.mixB = 0.5; p.detune = 14; p.mixC = 0.29; p.tuneC = -12.115; p.instability = 0.39
                p.rockerTarget = .resonance; p.rockerAmount = 0.49
            },
        sound("Leads", "Neon Flute", ["wind", "whistle", "soft"],
            .additive([1, 0.23, 0.085, 0.06, -0.017, 0.026, 0.012, 0.007]),
            amp: (49, 420, 0.69, 300), tone: (.clean, 2170, 0.32, 0.03, 0.63),
            sweep: (1.52, 69, 235, 0.09, 193), lfo: (.vibrato, 4.99, 0.039), voices: 1) { p in
                p.rockerTarget = .vibrato; p.rockerAmount = 0.17
            },
        sound("Leads", "Arc Light", ["digital", "bite", "FM"], .fm(1.5, 3.16, 1790),
            amp: (4, 530, 0.58, 250), tone: (.driven, 1750, 0.33, 0.18, 0.55),
            sweep: (1.79, 22, 440, 0.12, 112), lfo: (.vibrato, 5.31, 0.033), voices: 1),
        sound("Leads", "Electric Reed", ["brass", "fusion", "expression"], .fm(1.998, 2.11, 0),
            amp: (27, 345, 0.71, 180), tone: (.stateVariable, 1710, 0.51, 0.07, 0.61),
            sweep: (1.67, 56, 210, 0.27, 141), lfo: (.cutoff, 4.74, 0.086), voices: 1) { p in
                p.rockerTarget = .vibrato; p.rockerAmount = 0.21
            },
        sound("Leads", "Vox Ribbon", ["voice", "talking", "formant"], .table(choir, 0.49),
            amp: (29, 505, 0.6, 350), tone: (.driven, 3140, 0.39, 0.19, 0.26),
            sweep: (0.92, 81, 235, 0.38, 150), lfo: (.blend, 1.5, 0.32), voices: 4) { p in
                p.rockerTarget = .blend; p.bendRange = 7
            }
    ]

    private static let thumb = sound("Plucks", "Thumb Piano", ["wood", "mallet", "kalimba"],
        .fm(3.019, 0.93, 166), amp: (1.4, 545, 0.04, 421),
        tone: (.clean, 2190, 0.22, 0.055, 0.54), sweep: (1.57, 1.6, 190, 0.14, 175)) { p in
            p.hammer = 0.15
        }

    private static let plucks: [SignaturePatch] = [
        thumb,
        sound("Plucks", "Pizzicato", ["string", "orchestral", "short"],
            .additive([1, 0.64, 0.42, -0.23, 0.07, 0.17, -0.19, 0.11]),
            amp: (3.8, 267, 0, 196), tone: (.ladder, 910, 0.33, 0.19, 0.71),
            sweep: (2.8, 2.8, 148, 0, 115)) { p in
                p.hammer = 0.28
            },
        sound("Plucks", "Sunset Arp", ["house", "pluck", "bright"], .analogue(.saw, .pulse, .saw),
            amp: (1.9, 319, 0.03, 205), tone: (.ladder, 725, 0.49, 0.23, 0.64),
            sweep: (3.36, 2, 158, 0.09, 95)) { p in
                p.mixB = 0.26; p.detune = 11; p.width = 0.37; p.mixC = 0.13; p.tuneC = 12.04
            },
        sound("Plucks", "Rain Harp", ["crystal", "arpeggio", "long"], .table(wire, 0.38),
            amp: (4.1, 1090, 0.06, 960), tone: (.clean, 2100, 0.23, 0.15, 0.6),
            sweep: (1.59, 4, 340, 0.23, 420), lfo: (.blend, 0.27, 0.12), voices: 16),
        sound("Plucks", "Hollow Blocks", ["wood", "marimba", "percussion"],
            .additive([1, 0.057, 0.12, 0.76, -0.03, 0.04, 0.09, 0.28]),
            amp: (0.76, 355, 0, 255), tone: (.stateVariable, 920, 0.36, 0.21, 0.87),
            sweep: (2.37, 0.7, 87, 0.05, 67)),
        sound("Plucks", "Copper Glass", ["crystal", "metal", "FM"], .fm(2.41, 2.3, 307),
            amp: (1.3, 741, 0.015, 650), tone: (.clean, 3240, 0.27, 0.025, 0.28),
            sweep: (1.27, 2, 190, 0.13, 470))
    ]

    private static let stabs: [SignaturePatch] = [
        sound("Stabs", "Piano 12 Short", ["rave", "M1 style", "piano"],
            .additive([0.81, 1, 0.57, -0.4, 0.33, 0.28, -0.25, 0.16]),
            amp: (0.8, 351, 0.055, 135), tone: (.driven, 1980, 0.31, 0.18, 0.68),
            sweep: (2.42, 0.7, 171, 0.03, 89)) { p in
                p.hammer = 0.85
            },
        sound("Stabs", "Disco Horns", ["brass", "funk", "section"], .analogue(.saw, .saw, .pulse),
            amp: (19, 280, 0.27, 142), tone: (.ladder, 1090, 0.44, 0.24, 0.56),
            sweep: (2.58, 41, 179, 0.17, 99)) { p in
                p.mixB = 0.43; p.detune = -10; p.mixC = 0.19; p.tuneC = 0.096; p.width = 0.41; p.instability = 0.26
            },
        sound("Stabs", "Pirate Radio", ["rave", "buzz", "fifth"], .analogue(.pulse, .saw, .saw),
            amp: (1.2, 230, 0.09, 129), tone: (.driven, 1760, 0.31, 0.21, 0.47),
            sweep: (2.27, 4.2, 118, 0.15, 77)) { p in
                p.width = 0.29; p.mixB = 0.53; p.detune = -13; p.mixC = 0.28; p.tuneC = 7.03
            },
        sound("Stabs", "Chrome Brass", ["DX7 style", "horn", "80s"], .fm(1, 3.18, 420),
            amp: (12, 388, 0.24, 181), tone: (.stateVariable, 1600, 0.34, 0.09, 0.7),
            sweep: (1.81, 29, 187, 0.19, 109)),
        sound("Stabs", "Club Trumpets", ["house", "bright", "horns"], .table(brass, 0.74),
            amp: (8, 266, 0.14, 119), tone: (.driven, 1420, 0.38, 0.13, 0.56),
            sweep: (2.33, 21, 174, 0.09, 79)),
        sound("Stabs", "Short Circuit", ["electro", "click", "glitch"], .table(circuit, 0.29),
            amp: (0.75, 148, 0.01, 79), tone: (.stateVariable, 1240, 0.58, 0.14, 0.41),
            sweep: (2.44, 1, 82, 0.09, 33), lfo: (.blend, 13, 0.43)) { p in
                p.lfoShape = .square
            }
    ]

    // Original harmonic spectra. Each row defines one loop, phase-aligned
    // across the table for interpolation. The engine makes its own mipmaps.
    // Revisioned keys let the real-time table cache share all six across songs.
    private static let basis: [[Double]] = (1...16).map { harmonic in
        let n = Double(harmonic)
        let shift = Double.pi * n * (n - 1) / 16
        let step = 2 * Double.pi * n / Double(SynthWaveTable.cycleSize)
        return (0..<SynthWaveTable.cycleSize).map { sin(step * Double($0) - shift) }
    }

    private static func table(_ name: String, _ key: UInt64, _ spectra: [[Double]]) -> SynthWaveTable {
        let count = SynthWaveTable.cycleSize
        var samples: [Float] = []
        samples.reserveCapacity(spectra.count * count)
        for spectrum in spectra {
            var cycle = [Double](repeating: 0, count: count)
            for (partial, gain) in spectrum.enumerated() where gain != 0 {
                let wave = basis[partial]
                for i in 0..<count { cycle[i] += wave[i] * gain }
            }
            let peak = cycle.reduce(0.0) { max($0, abs($1)) }
            let scale = 0.94 / max(0.001, peak)
            samples.append(contentsOf: cycle.map { Float($0 * scale) })
        }
        return SynthWaveTable(name: name, cycles: spectra.count, sourceCycles: spectra.count,
                              samples: samples, key: key)
    }

    private static let wire = table("Wire", 0x4C535447_00000101, [
        [1, 0.32, 0.21, 0.08, 0.05, 0.03, 0, 0.021],
        [1, 0.59, 0.42, 0.16, 0.11, 0.08, 0.13, 0.04, 0.03, 0, 0.04],
        [1, 0.86, 0.55, 0.22, 0.27, 0.09, 0.2, 0.17, 0.13, 0.08, 0.12, 0.03, 0.06],
        [0.82, 1, 0.7, 0.28, 0.35, 0.2, 0.27, 0.19, 0.17, 0.12, 0.19, 0.07, 0.11, 0.13, 0.09, 0.04]
    ])
    private static let reed = table("Reed", 0x4C535447_00000102, [
        [1, 0.034, 0.23, 0, 0.03],
        [1, 0.074, 0.43, 0, 0.16, 0, 0.071],
        [1, 0.12, 0.71, 0.04, 0.34, 0, 0.24, 0, 0.11, 0, 0.05],
        [0.82, 0.22, 1, 0.11, 0.64, 0.02, 0.39, 0, 0.23, 0, 0.17, 0, 0.12, 0, 0.06]
    ])
    private static let choir = table("Vowels", 0x4C535447_00000103, [
        [1, 0.66, 0.17, 0.13, 0.06, 0.03, 0.13, 0.19, 0.11],
        [0.72, 1, 0.45, 0.23, 0.41, 0.27, 0.15, 0.03, 0.05, 0.15, 0.08],
        [0.65, 0.57, 1, 0.64, 0.13, 0.04, 0.11, 0.22, 0.31, 0.16, 0.07],
        [1, 0.21, 0.07, 0.05, 0.09, 0.11, 0.4, 0.71, 0.36, 0.13, 0.26, 0.2, 0.13]
    ])
    private static let prism = table("Prism", 0x4C535447_00000104, [
        [1, 0.13, 0, 0.21, 0, 0, 0, 0.16],
        [1, 0.38, 0, 0.57, 0, 0.13, 0.25, 0.12, 0, 0.19, 0, 0.045],
        [0.76, 0.29, 0, 0.44, 0.31, 0, 0.24, 0.58, 0, 0.34, 0.14, 0.32, 0, 0.08],
        [0.47, 0.35, 0, 0.22, 0.4, 0, 0.15, 0.26, 0.52, 0, 0.34, 0.15, 0.21, 0, 0.36, 0.59]
    ])
    private static let brass = table("Brass", 0x4C535447_00000105, [
        [1, 0.26, 0.18, 0.065, 0.08],
        [1, 0.59, 0.47, 0.26, 0.22, 0.12, 0.16, 0.085],
        [0.86, 1, 0.78, 0.53, 0.39, 0.24, 0.29, 0.17, 0.14, 0.1, 0.04],
        [0.58, 0.89, 1, 0.89, 0.59, 0.37, 0.48, 0.38, 0.31, 0.2, 0.12, 0.13, 0.08, 0.061]
    ])
    private static let circuit = table("Circuit", 0x4C535447_00000106, [
        [1, 0.17, -0.31, 0.19, 0, 0.11],
        [1, 0.64, 0.19, -0.34, 0.5, -0.19, 0.22, 0.11, 0.24],
        [0.77, 0.12, 0.72, -0.11, 0.18, -0.32, 0.05, 0.3, 0.09, 0.15, -0.32, 0.44],
        [0.69, -0.06, 0.24, 0.33, -0.13, -0.06, 0.28, 0.17, -0.24, 0.04, 0.06, 0.17, 0.25, 0.46, -0.35, 0.16]
    ])
}
