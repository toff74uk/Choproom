import AVFoundation
import SwiftUI

@MainActor final class Studio: ObservableObject {
    @Published private(set) var session = Session()
    @Published var selectedSample: UUID?
    @Published var slice = 0
    @Published var pad = 0
    @Published var pattern = 0
    @Published var playing = false
    @Published var overdub = false
    @Published var recording = false
    @Published var busy = true
    @Published var ready = false
    @Published var message: String?
    @Published var exportURL: URL?
    let sound = SoundEngine()
    private let folder: URL
    private var saveWork: Task<Void, Never>?
    private var dirty = false
    private var recorder: AVAudioRecorder?
    private var recordLimit: Task<Void, Never>?
    private var interrupted: NSObjectProtocol?
    private var initialized = false

    init(folder: URL? = nil) {
        self.folder = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("LightStudio", isDirectory: true)
        interrupted = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let value = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if value == AVAudioSession.InterruptionType.began.rawValue {
                Task { @MainActor in self?.suspend() }
            }
        }
    }
    deinit { if let interrupted { NotificationCenter.default.removeObserver(interrupted) } }
    var sample: Sample? { session.samples.first { $0.id == selectedSample } }
    var bank: Int { pad / 16 }
    var head: Int { Int(cr_step(sound.core)) }
    var available: Int { sampleRate * 300 - session.samples.reduce(0) { $0 + $1.frames } }
    private var manifest: URL { folder.appendingPathComponent("session.json") }

    func open() async {
        guard !initialized else { return }; initialized = true
        defer { busy = false }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: manifest.path) {
                let stored = try JSONDecoder().decode(Session.self, from: Data(contentsOf: manifest)).validated()
                var budget = sampleRate * 300
                for (slot, asset) in stored.samples.enumerated() {
                    let url = folder.appendingPathComponent(asset.file)
                    let limit = budget
                    let decoded = try await Task.detached { try SampleIO.read(url, budget: limit) }.value
                    guard decoded.frames == asset.frames else { throw StudioError("The saved sample length has changed.") }
                    try sound.install(decoded, slot: slot); budget -= decoded.frames
                }
                session = stored
            } else {
                guard let url = Bundle.main.url(forResource: "DustCircuit", withExtension: "wav") else { throw StudioError("The demo kit is missing.") }
                let kit = try await addFile(url, name: "Dust Circuit", demo: true)
                for n in 0..<16 { session.pads[n] = Pad(sample: kit.id, slice: n) }
                session.patterns[0][0] = 0x1111; session.patterns[0][1] = 0x1010
                session.patterns[0][2] = 0x4444; session.patterns[0][7] = 0x8888
                dirty = true
            }
            selectedSample = session.samples.first?.id
            SoundEngine.configure(sound.core, project: session, pattern: pattern)
            var missing: [String] = []
            for slot in Slot.allCases {
                if let state = session.plugin(slot) {
                    do { try sound.replace(try await HostedUnit.open(state,in:slot),in:slot) }
                    catch { missing.append(state.name) }
                }
            }
            for n in session.pads.indices {
                do {
                    if let state = session.pads[n].insert {
                        sound.chain.padInserts[n] = try await HostedUnit.open(state,in:.effect)
                    }
                    if session.pads[n].hasInstrumentStrip, let state = session.instrument {
                        sound.chain.padInstruments[n] = try await HostedUnit.open(state,in:.instrument)
                    }
                } catch { missing.append(padName(n) + ": " + error.localizedDescription) }
            }
            ready = true; flush()
            if !missing.isEmpty { message = "Couldn’t restore " + missing.joined(separator:", ") + ". Its saved settings are in Plug-ins." }
            // Prewarm for immediate first-pad response. Capture stays off until Record Mic is pressed.
            try sound.start()
        } catch { message = error.localizedDescription }
    }
    private func addFile(_ url: URL, name: String, demo: Bool = false) async throws -> Sample {
        guard session.samples.count < 32 else { throw StudioError("This session already has 32 samples.") }
        let id = UUID(), ext = url.pathExtension
        let file = ext.isEmpty ? id.uuidString : id.uuidString + "." + ext
        let target = folder.appendingPathComponent(file), limit = available
        let decoded = try await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                // Decode first to enforce duration and memory limits before saving the source.
                let result = try SampleIO.read(url, budget: limit)
                try FileManager.default.copyItem(at: url, to: target)
                return result
            } catch { try? FileManager.default.removeItem(at: target); throw error }
        }.value
        do { try sound.install(decoded, slot: session.samples.count) }
        catch { try? FileManager.default.removeItem(at: target); throw error }
        let added = Sample(id: id, name: name, file: file, frames: decoded.frames, peaks: decoded.peaks, attacks: decoded.attacks,
                           cuts: Sample.equal(demo ? 16 : 1, frames: decoded.frames), demo: demo)
        session.samples.append(added)
        return added
    }
    func load(_ url: URL, name: String? = nil) async {
        guard ready, !busy, !recording else { return }
        busy = true; defer { busy = false }
        do {
            let s = try await addFile(url, name: name ?? url.deletingPathExtension().lastPathComponent)
            selectSample(s.id); changed(); flush()
        } catch { message = error.localizedDescription }
    }
    func selectSample(_ id: UUID) { selectedSample = id; slice = 0 }
    func changed() {
        dirty = true
        saveWork?.cancel()
        saveWork = Task { try? await Task.sleep(nanoseconds: 300_000_000); if !Task.isCancelled { flush() } }
    }
    func flush() {
        guard ready, dirty else { return }
        do { try JSONEncoder().encode(session).write(to: manifest, options: .atomic); dirty = false }
        catch { message = "Couldn't save this session. " + error.localizedDescription }
    }
    func selectBank(_ b: Int) { pad = b * 16 + pad % 16 }
    func padTitle(_ n: Int) -> String {
        let p = session.pads[n]
        if let note = p.instrumentNote { return Self.noteName(note + p.semitones) }
        guard let s = session.samples.first(where: { $0.id == p.sample }) else { return "Empty" }
        return s.count == 1 ? s.name : s.title(p.slice)
    }
    func startAudio() -> Bool {
        do { try sound.start(); return true } catch { message = error.localizedDescription; return false }
    }
    func hit(_ n: Int, velocity: Float = 1) {
        pad = n
        if session.pads[n].instrumentNote != nil && sound.chain.instrument == nil { message = "Load an instrument in Plug-ins to play this pad."; return }
        guard (session.pads[n].sample != nil || session.pads[n].instrumentNote != nil), startAudio() else { return }
        cr_hit(sound.core, Int32(n), velocity)
        if playing && overdub {
            let bit = UInt16(1) << Int(cr_nearest_step(sound.core))
            setRow(n, session.patterns[pattern][n] | bit)
        }
    }
    func release(_ n: Int) { cr_release(sound.core, Int32(n)) }
    func audition() {
        guard let s = sample, startAudio() else { return }
        cr_audition(sound.core, SoundEngine.native(Pad(sample: s.id, slice: slice), in: session))
    }
    func setCuts(_ cuts: [Int], for id: UUID, persist: Bool = true) {
        guard let i = session.samples.firstIndex(where: { $0.id == id }) else { return }
        session.samples[i].cuts = cuts; slice = min(slice, cuts.count - 2)
        for n in session.pads.indices where session.pads[n].sample == id {
            session.pads[n].slice = min(session.pads[n].slice, cuts.count - 2); syncPad(n)
        }
        if persist { changed() }
    }
    func move(_ boundary: Int, to frame: Int) {
        guard let s = sample, boundary > 0, boundary < s.count else { return }
        var cuts = s.cuts
        cuts[boundary] = min(cuts[boundary+1]-1, max(cuts[boundary-1]+1, frame))
        setCuts(cuts, for: s.id)
    }
    func split() {
        guard let s = sample, s.count < 16 else { return }
        let start = s.cuts[slice], end = s.cuts[slice+1]
        guard end-start >= 2 else { return }
        var cuts = s.cuts; cuts.insert((start+end)/2, at: slice+1)
        for n in session.pads.indices where session.pads[n].sample == s.id && session.pads[n].slice > slice { session.pads[n].slice += 1 }
        setCuts(cuts, for: s.id)
    }
    func assign(all: Bool) {
        guard let s = sample else { return }
        let targets = all ? Array(0..<s.count).map { (bank*16+$0, $0) } : [(pad, slice)]
        for (n, part) in targets {
            session.pads[n].instrumentNote = nil; session.pads[n].sample = s.id; session.pads[n].slice = part; syncPad(n)
        }
        if targets.contains(where: { sound.chain.padInstruments[$0.0] != nil }) {
          do {
            try sound.updateRouting {
                for (n, _) in targets {
                    sound.chain.padInstruments[n] = nil
                    session.pads[n].isolatedInstrument = nil
                }
            }
          } catch { message = error.localizedDescription }
        }
        changed()
    }
    private func syncPad(_ n: Int) { cr_pad(sound.core, Int32(n), SoundEngine.native(session.pads[n], in: session)) }
    func editPad<T>(_ key: WritableKeyPath<Pad,T>, _ value: T) { session.pads[pad][keyPath:key] = value; syncPad(pad); changed() }
    func mixPad<T>(_ n: Int, _ key: WritableKeyPath<Pad,T>, _ value: T) {
        session.pads[n][keyPath:key] = value
        syncPad(n); changed()
    }
    func setPadRack(_ n: Int, _ rack: Rack) {
        session.pads[n].fx = rack
        cr_pad_fx(sound.core,Int32(n),rack.native); changed()
    }
    func prepareInstrumentStrip(_ n: Int) async {
        guard session.pads[n].instrumentNote != nil, sound.chain.padInstruments[n] == nil, !busy else { return }
        guard let source = sound.chain.instrument else { message = "Load the instrument in Plug-ins first."; return }
        busy = true; defer { busy = false }
        do {
            let unit = try await HostedUnit.open(try source.snapshot(),in:.instrument)
            try sound.updateRouting {
                source.resetAudio()
                sound.chain.padInstruments[n] = unit
                session.pads[n].isolatedInstrument = true
                syncPad(n); changed()
            }
        } catch { message = error.localizedDescription }
    }
    func refreshInstrumentPatch() {
        guard let source = sound.chain.instrument, !sound.chain.padInstruments.isEmpty else { return }
        let patch = source.av.auAudioUnit.fullStateForDocument ?? source.av.auAudioUnit.fullState
        do { try sound.updateRouting {
            for unit in sound.chain.padInstruments.values { unit.av.auAudioUnit.fullStateForDocument = patch }
        } } catch { message = error.localizedDescription }
    }
    func padInsert(_ choice: PluginChoice?, on n: Int) async {
        guard ready, !busy, !recording else { return }
        busy = true; defer { busy = false }
        do {
            let state = choice.map { PluginState(id:$0.id,name:$0.name) }
            var next: HostedUnit?
            if let state { next = try await HostedUnit.open(state,in:.effect) }
            try sound.updateRouting {
                sound.chain.padInserts[n] = next; session.pads[n].insert = state; changed()
            }
            flush()
        } catch { message = error.localizedDescription }
    }
    func setMasterRack(_ rack: Rack) {
        session.rack = rack; cr_mix(sound.core,rack.native); changed()
    }
    func fx(_ key: WritableKeyPath<Rack,Double>, _ value: Double) {
        session.rack[keyPath:key] = value; cr_mix(sound.core, session.rack.native); changed()
    }
    func resetFX() { session.rack = Rack(); cr_mix(sound.core, session.rack.native); changed() }
    func clock(tempo: Double? = nil, swing: Double? = nil, pattern: Int? = nil) {
        if let tempo { session.tempo = tempo }; if let swing { session.swing = swing }
        if let pattern { self.pattern = pattern }
        cr_clock(sound.core, session.tempo, session.swing, Int32(self.pattern)); changed()
    }
    func setRow(_ n: Int, _ value: UInt16) {
        session.patterns[pattern][n] = value; cr_row(sound.core, Int32(pattern), Int32(n), value); changed()
    }
    func toggleStep(_ step: Int) { setRow(pad, session.patterns[pattern][pad] ^ (UInt16(1) << step)) }
    func transport() {
        guard startAudio() else { return }
        playing.toggle(); cr_transport(sound.core, playing)
    }
    func suspend() {
        if recording { finishMic() }
        playing = false
        cr_transport(sound.core,false)
        overdub = false; sound.suspend(); savePluginStates(); flush()
    }

    func toggleMic() async {
        if recording { finishMic(); return }
        guard ready, !busy else { return }
        busy = true; defer { busy = false }
        let audio = AVAudioSession.sharedInstance()
        let allowed = await withCheckedContinuation { continuation in
            audio.requestRecordPermission { continuation.resume(returning: $0) }
        }
        guard allowed else { message = "Allow microphone access in Settings to record a sample."; return }
        do {
            if playing { transport() }
            sound.suspend()
            try audio.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try audio.setActive(true)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
            let mic = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16])
            guard mic.record() else { throw StudioError("Recording could not start.") }
            recorder = mic; recording = true
            recordLimit = Task {
                try? await Task.sleep(nanoseconds: 119_000_000_000)
                if !Task.isCancelled && recording { finishMic() }
            }
        } catch { try? audio.setCategory(.playback); message = error.localizedDescription }
    }
    func finishMic() {
        guard let mic = recorder else { return }
        recordLimit?.cancel(); recordLimit = nil
        recording = false; mic.stop(); recorder = nil
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        let name = "Take " + String(session.samples.count)
        Task {
            await load(mic.url, name: name)
            try? FileManager.default.removeItem(at: mic.url)
        }
    }

    func bounce(resample: Bool) async {
        guard !busy, ready, !recording else { return }
        for slot in Slot.allCases where session.plugin(slot) != nil && sound.chain.unit(slot) == nil {
            message = "Restore or remove the unavailable plug-in before bouncing."; return
        }
        for n in session.pads.indices where session.audible(n) {
            let lane = session.pads[n]
            if (lane.insert != nil && sound.chain.padInserts[n] == nil) ||
               (lane.hasInstrumentStrip && sound.chain.padInstruments[n] == nil) {
                message = "Restore the plug-in for " + padName(n) + " before bouncing."; return
            }
        }
        let hasKeys = session.patterns[pattern].enumerated().contains {
            $0.element != 0 && session.pads[$0.offset].instrumentNote != nil && session.audible($0.offset)
        }
        if hasKeys && sound.chain.instrument == nil { message = "Load an instrument or mute its pad lanes before bouncing this pattern."; return }
        guard savePluginStates() else { return }
        guard session.patterns[pattern].enumerated().contains(where: { $0.element != 0 && (session.pads[$0.offset].sample != nil || session.pads[$0.offset].instrumentNote != nil) && session.audible($0.offset) }) else {
            message = "Add a hit to this pattern before bouncing it."; return
        }
        busy = true; defer { busy = false }
        if playing { transport() }
        let resume = sound.running
        sound.suspend()
        defer { if resume { _ = startAudio() } }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let name = "Pattern " + bankLetters[pattern]
        let url = dir.appendingPathComponent("Light Studio - " + name + ".wav")
        let snapshot = session, p = pattern, engine = sound
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try await engine.bounce(project:snapshot,pattern:p,to:url)
            if resample {
                let s = try await addFile(url, name: name + " bounce"); selectSample(s.id); changed(); flush()
                try? FileManager.default.removeItem(at: dir)
            } else { exportURL = url }
        } catch { try? FileManager.default.removeItem(at: dir); message = error.localizedDescription }
    }

    static func noteName(_ number: Int) -> String {
        let n = max(0,min(127,number))
        return ["C","C♯","D","D♯","E","F","F♯","G","G♯","A","A♯","B"][n%12] + String(n/12-1)
    }
    func mapKeys(to bank: Int) async {
        let wasBusy = busy
        busy = true
        defer { busy = wasBusy }
        var units = sound.chain.padInstruments
        do {
            for n in (bank*16)..<(bank*16+16) where units[n] == nil && (session.pads[n].fx != nil || session.pads[n].insert != nil) {
                guard let source = sound.chain.instrument else { throw StudioError("Load an instrument first.") }
                units[n] = try await HostedUnit.open(try source.snapshot(),in:.instrument)
            }
            try sound.updateRouting { sound.chain.padInstruments = units }
        } catch { message = error.localizedDescription; return }
        for i in 0..<16 {
            let n = bank*16+i
            session.pads[n].isolatedInstrument = units[n] != nil
            session.pads[n].instrumentNote = 60+i
            session.pads[n].sample = nil
            session.pads[n].semitones = 0
            syncPad(n)
        }
        selectBank(bank); changed()
    }
    func choosePlugin(_ choice: PluginChoice?, slot: Slot) async {
        guard ready, !busy, !recording else { return }
        busy = true; defer { busy = false }
        do {
            let state = choice.map { PluginState(id:$0.id,name:$0.name) }
            var unit: HostedUnit?
            if let state { unit = try await HostedUnit.open(state,in:slot) }
            if playing { transport() }
            cr_transport(sound.core,false)
            var routed: [Int: HostedUnit] = [:]
            if slot == .instrument, let state {
                for n in session.pads.indices where session.pads[n].hasInstrumentStrip {
                    routed[n] = try await HostedUnit.open(state,in:.instrument)
                }
            }
            try sound.replace(unit,in:slot)
            if slot == .instrument { try sound.updateRouting { sound.chain.padInstruments = routed } }
            session.setPlugin(state,in:slot)
            if slot == .instrument, unit != nil, !session.pads.contains(where: { $0.instrumentNote != nil }) {
                if let empty = (0..<4).reversed().first(where: { b in
                    session.pads[(b*16)..<(b*16+16)].allSatisfy { $0.sample == nil }
                }) { await mapKeys(to:empty) }
            }
            changed(); flush()
        } catch { message = error.localizedDescription }
    }
    @discardableResult func savePluginStates() -> Bool {
        do {
            for slot in Slot.allCases {
                if let unit = sound.chain.unit(slot) { session.setPlugin(try unit.snapshot(),in:slot); changed() }
            }
            for (n, unit) in sound.chain.padInserts { session.pads[n].insert = try unit.snapshot(); changed() }
            return true
        } catch { message = "Couldn’t save plug-in settings. " + error.localizedDescription; return false }
    }
}
