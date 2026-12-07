import AVFoundation
import AudioToolbox
import CoreAudioKit
import SwiftUI

enum Slot: String, Identifiable, CaseIterable { case instrument = "Instrument", effect = "Master insert"; var id: Self { self } }
struct PluginID: Codable, Hashable {
    let type, subtype, manufacturer: UInt32
    init(_ d: AudioComponentDescription) { type = d.componentType; subtype = d.componentSubType; manufacturer = d.componentManufacturer }
    var description: AudioComponentDescription {
        AudioComponentDescription(componentType:type, componentSubType:subtype, componentManufacturer:manufacturer, componentFlags:0, componentFlagsMask:0)
    }
}
struct PluginState: Codable {
    let id: PluginID, name: String
    var document: Data?
}
struct PluginChoice: Identifiable {
    let id: PluginID, name: String, manufacturer: String
    static func list(_ slot: Slot) -> [Self] {
        let types = slot == .instrument ? [kAudioUnitType_MusicDevice] : [kAudioUnitType_Effect,kAudioUnitType_MusicEffect]
        var choices: [PluginChoice] = []
        for type in types {
            let match = AudioComponentDescription(componentType:type,componentSubType:0,componentManufacturer:0,componentFlags:0,componentFlagsMask:0)
            let found: [AVAudioUnitComponent] = AVAudioUnitComponentManager.shared().components(matching:match)
            for item in found {
                choices.append(PluginChoice(id:PluginID(item.audioComponentDescription),name:item.name,manufacturer:item.manufacturerName))
            }
        }
        return choices.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
private final class MusicalClock {
    let handle = cr_host_clock_create()!
    deinit { cr_host_clock_destroy(handle) }
}
final class HostedUnit {
    let av: AVAudioUnit, slot: Slot, label: String
    let renderGraph: AVAudioEngine
    let renderBlock: AVAudioEngineManualRenderingBlock
    let midiUnit: AudioUnit
    let inBus: AVAudioPCMBuffer?
    let outBus: AVAudioPCMBuffer
    private let clock: MusicalClock
    func syncClock(_ core: OpaquePointer) { cr_host_publish(clock.handle,core) }
    private init(_ av: AVAudioUnit, state: PluginState, slot: Slot) throws {
        self.av = av; self.slot = slot; label = state.name
        let au = av.auAudioUnit
        let timeline = MusicalClock(); clock = timeline
        au.musicalContextBlock = { tempo, numerator, denominator, beat, toNext, bar in
            let t = cr_host_time(timeline.handle)
            tempo?.pointee = t.bpm; numerator?.pointee = 4; denominator?.pointee = 4
            beat?.pointee = t.beat; bar?.pointee = floor(t.beat/4)*4
            toNext?.pointee = Int(((ceil(t.beat)-t.beat)*60*Double(sampleRate)/t.bpm).rounded())
            return true
        }
        au.transportStateBlock = { flags, position, start, end in
            let t = cr_host_time(timeline.handle)
            flags?.pointee = t.playing ? [.moving,.cycling] : []
            position?.pointee = t.samplePosition; start?.pointee = 0; end?.pointee = Double(t.loopBeats)
            return true
        }
        if let data = state.document {
            let propertyList = try PropertyListSerialization.propertyList(from:data, options:[], format:nil)
            guard let values = propertyList as? [String:Any] else { throw StudioError("Couldn’t read the saved settings for " + state.name) }
            au.fullStateForDocument = values
        }
        guard au.outputBusses.count > 0, slot != .effect || au.inputBusses.count > 0 else {
            throw StudioError(state.name + " needs an unsupported audio bus layout.")
        }
        let format = SampleIO.format
        let graph = AVAudioEngine()
        renderGraph = graph
        midiUnit = av.audioUnit
        outBus = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:1024)!
        graph.attach(av)
        if slot == .effect {
            let bus = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:1024)!
            inBus = bus
            let source = AVAudioSourceNode(format:format) { _, _, count, list in
                let targets = UnsafeMutableAudioBufferListPointer(list)
                guard count <= bus.frameLength, targets.count == 2 else { return kAudioUnitErr_TooManyFramesToProcess }
                for ch in 0..<2 {
                    guard let p = targets[ch].mData else { return kAudio_ParamError }
                    memcpy(p,bus.floatChannelData![ch],Int(count)*MemoryLayout<Float>.size)
                }
                return noErr
            }
            graph.attach(source); graph.connect(source,to:av,format:format)
        } else {
            inBus = nil
            guard au.scheduleMIDIEventBlock != nil else { throw StudioError(state.name + " does not accept MIDI notes.") }
        }
        try graph.enableManualRenderingMode(.realtime,format:format,maximumFrameCount:1024)
        graph.connect(av,to:graph.mainMixerNode,format:format)
        try graph.start()
        renderBlock = graph.manualRenderingBlock
    }
    deinit { renderGraph.stop() }
    func render(_ count: AUAudioFrameCount) -> OSStatus {
        outBus.frameLength = count
        var error: OSStatus = noErr
        let result = renderBlock(count,outBus.mutableAudioBufferList,&error)
        return result == .success ? noErr : (error == noErr ? kAudioUnitErr_CannotDoInCurrentContext : error)
    }
    func resetAudio() {
        av.auAudioUnit.reset()
        if slot == .instrument {
            MusicDeviceMIDIEvent(midiUnit,0xb0,123,0,0)
            MusicDeviceMIDIEvent(midiUnit,0xb0,120,0,0)
            // Consume panic messages before scheduling the first note of a new take.
            _ = render(256)
        }
    }
    static func open(_ state: PluginState, in slot: Slot) async throws -> HostedUnit {
        if state.id.type == kAudioUnitType_MusicDevice && state.id.subtype == kAudioUnitSubType_Sampler && state.id.manufacturer == kAudioUnitManufacturer_Apple {
            return try HostedUnit(AVAudioUnitSampler(),state:state,slot:slot)
        }
        let unit: AVAudioUnit = try await withCheckedThrowingContinuation { continuation in
            AVAudioUnit.instantiate(with:state.id.description,options:[]) { result, error in
                if let result { continuation.resume(returning:result) }
                else { continuation.resume(throwing:error ?? StudioError("Install " + state.name + " to restore this slot.")) }
            }
        }
        return try HostedUnit(unit,state:state,slot:slot)
    }
    func snapshot() throws -> PluginState {
        let au = av.auAudioUnit
        let state = au.fullStateForDocument ?? au.fullState
        let data = try state.map { try PropertyListSerialization.data(fromPropertyList:$0, format:.binary,options:0) }
        return PluginState(id:PluginID(au.componentDescription),name:label,document:data)
    }
}

// One private stereo buffer per bus. Both the device callback and WAV renderer use this exact path.
// Slot changes and mixdowns run with the device graph stopped; each plug-in has one render consumer.
final class PluginChain {
    var instrument: HostedUnit?, effect: HostedUnit?
    func unit(_ slot: Slot) -> HostedUnit? { slot == .instrument ? instrument : effect }
    func set(_ unit: HostedUnit?, in slot: Slot) { if slot == .instrument { instrument = unit } else { effect = unit } }

    // Only pads with their own audio path need additional AU instances.
    var padInstruments: [Int: HostedUnit] = [:]
    var padInserts: [Int: HostedUnit] = [:]
    func resetAudio() {
        instrument?.resetAudio(); effect?.resetAudio()
        for unit in padInstruments.values { unit.resetAudio() }
        for unit in padInserts.values { unit.resetAudio() }
    }

    private func insertAudio(_ unit: HostedUnit, _ core: OpaquePointer, _ l: UnsafeMutablePointer<Float>,
                             _ r: UnsafeMutablePointer<Float>, _ frames: Int) -> OSStatus {
        unit.syncClock(core)
        let count = AUAudioFrameCount(frames), input = unit.inBus!
        input.frameLength = count
        input.floatChannelData![0].update(from:l,count:frames)
        input.floatChannelData![1].update(from:r,count:frames)
        let status = unit.render(count)
        if status == noErr {
            l.update(from:unit.outBus.floatChannelData![0],count:frames)
            r.update(from:unit.outBus.floatChannelData![1],count:frames)
        }
        return status
    }

    func process(_ core: OpaquePointer, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) -> OSStatus {
        var offset = 0
        while offset < frames {
            let n = Int(cr_prepare_block(core,Int32(min(Int(CR_BLOCK),frames-offset)))), l = left+offset, r = right+offset
            cr_begin_block(core,l,r,Int32(n))
            if let events = cr_midi_events(core) {
                for i in 0..<Int(cr_midi_count(core)) {
                    let e = events[i]
                    if e.pad < 0 {
                        for unit in padInstruments.values { MusicDeviceMIDIEvent(unit.midiUnit,UInt32(e.status),UInt32(e.note),0,UInt32(e.offset)) }
                    }
                    let target = padInstruments[Int(e.pad)] ?? (cr_pad_isolated(core,e.pad) ? nil : instrument)
                    if let target {
                        let status = MusicDeviceMIDIEvent(target.midiUnit,UInt32(e.status),UInt32(e.note),UInt32(e.velocity),UInt32(e.offset))
                        if status != noErr { return status }
                    }
                }
            }
            if let instrument {
                instrument.syncClock(core)
                let status = instrument.render(AUAudioFrameCount(n))
                guard status == noErr else { return status }
                if cr_shared_instrument_audible(core) {
                    let bus = instrument.outBus.floatChannelData!
                    for i in 0..<n { l[i] += bus[0][i]; r[i] += bus[1][i] }
                }
            }
            var mask = cr_active_buses(core)
            for (index, unit) in padInstruments {
                unit.syncClock(core)
                let status = unit.render(AUAudioFrameCount(n))
                guard status == noErr else { return status }
                let a = cr_pad_buffer(core,Int32(index),0)!, b = cr_pad_buffer(core,Int32(index),1)!
                let bus = unit.outBus.floatChannelData!
                for i in 0..<n { a[i] += bus[0][i]; b[i] += bus[1][i] }
                mask |= UInt64(1) << index
            }
            for index in padInserts.keys { mask |= UInt64(1) << index }
            while mask != 0 {
                let index = mask.trailingZeroBitCount, pad = Int32(index)
                mask &= mask-1
                cr_strip_fx(core,pad,Int32(n))
                if let insert = padInserts[index] {
                    let status = insertAudio(insert,core,cr_pad_buffer(core,pad,0)!,cr_pad_buffer(core,pad,1)!,n)
                    guard status == noErr else { return status }
                }
                cr_sum_strip(core,pad,l,r,Int32(n))
            }
            cr_sum_groups(core,l,r,Int32(n))
            cr_process_master(core,l,r,Int32(n))
            if let effect {
                let status = insertAudio(effect,core,l,r,n)
                guard status == noErr else { return status }
            }
            cr_scale_output(core,l,r,Int32(n))
            offset += n
        }
        return noErr
    }
}

struct PluginPanel: UIViewControllerRepresentable {
    let controller: UIViewController
    func makeUIViewController(context: Context) -> UIViewController { controller }
    func updateUIViewController(_ controller: UIViewController, context: Context) {}
}
