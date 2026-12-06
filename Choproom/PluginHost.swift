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
    let render: AURenderBlock
    let midi: AUScheduleMIDIEventBlock?
    private let clock: MusicalClock
    func syncClock(_ core: OpaquePointer) { cr_host_publish(clock.handle,core) }
    private init(_ av: AVAudioUnit, state: PluginState, slot: Slot) throws {
        self.av = av; self.slot = slot; label = state.name
        let au = av.auAudioUnit
        let timeline = MusicalClock(); clock = timeline
        au.musicalContextBlock = { tempo, numerator, denominator, beat, toNext, bar in
            let t = cr_host_time(timeline.handle)
            tempo?.pointee = t.bpm; numerator?.pointee = 4; denominator?.pointee = 4
            beat?.pointee = t.beat; bar?.pointee = 0
            toNext?.pointee = Int(((ceil(t.beat)-t.beat)*60*Double(sampleRate)/t.bpm).rounded())
            return true
        }
        au.transportStateBlock = { flags, position, start, end in
            let t = cr_host_time(timeline.handle)
            flags?.pointee = t.playing ? [.moving,.cycling] : []
            position?.pointee = t.samplePosition; start?.pointee = 0; end?.pointee = 4
            return true
        }
        if let data = state.document {
            let propertyList = try PropertyListSerialization.propertyList(from:data, options:[], format:nil)
            guard let values = propertyList as? [String:Any] else { throw StudioError("Couldn’t read the saved settings for " + state.name) }
            au.fullStateForDocument = values
        }
        if au.renderResourcesAllocated { au.deallocateRenderResources() }
        guard au.outputBusses.count > 0, slot != .effect || au.inputBusses.count > 0 else {
            throw StudioError(state.name + " needs an unsupported audio bus layout.")
        }
        if slot == .effect { try au.inputBusses[0].setFormat(SampleIO.format) }
        try au.outputBusses[0].setFormat(SampleIO.format)
        au.maximumFramesToRender = 1024
        try au.allocateRenderResources()
        midi = au.scheduleMIDIEventBlock
        guard slot != .instrument || midi != nil else { au.deallocateRenderResources(); throw StudioError(state.name + " does not accept MIDI notes.") }
        render = au.renderBlock
    }
    deinit { av.auAudioUnit.deallocateRenderResources() }
    static func open(_ state: PluginState, in slot: Slot) async throws -> HostedUnit {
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
// Slot changes happen while the owning device graph is stopped. Bounces own fresh AU instances.
final class PluginChain {
    var instrument: HostedUnit?, effect: HostedUnit?
    private let instrumentBus = AVAudioPCMBuffer(pcmFormat:SampleIO.format,frameCapacity:1024)!
    private let insertIn = AVAudioPCMBuffer(pcmFormat:SampleIO.format,frameCapacity:1024)!
    private let insertOut = AVAudioPCMBuffer(pcmFormat:SampleIO.format,frameCapacity:1024)!
    private var position: Int64 = 0
    private let input: AURenderPullInputBlock
    private let window = InputWindow()
    private final class InputWindow { var sampleTime = 0.0 }
    init() {
        let bus = insertIn, window = self.window
        input = { _, stamp, count, busNumber, dest in
            guard busNumber == 0 else { return kAudioUnitErr_InvalidElement }
            let start = Int((stamp.pointee.mSampleTime-window.sampleTime).rounded())
            guard start >= 0, start + Int(count) <= Int(bus.frameLength) else { return kAudioUnitErr_TooManyFramesToProcess }
            let buffers = UnsafeMutableAudioBufferListPointer(dest)
            guard buffers.count == 2 else { return kAudioUnitErr_FormatNotSupported }
            let bytes = Int(count)*MemoryLayout<Float>.size
            for ch in 0..<2 {
                let src = bus.floatChannelData![ch]+start
                if let p = buffers[ch].mData { memcpy(p,src,bytes) } else { buffers[ch].mData = UnsafeMutableRawPointer(src) }
                buffers[ch].mDataByteSize = UInt32(bytes)
            }
            return noErr
        }
    }
    func unit(_ slot: Slot) -> HostedUnit? { slot == .instrument ? instrument : effect }
    func set(_ unit: HostedUnit?, in slot: Slot) { if slot == .instrument { instrument = unit } else { effect = unit } }

    func process(_ core: OpaquePointer, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) -> OSStatus {
        if instrument == nil && effect == nil { cr_render(core,left,right,Int32(frames)); position += Int64(frames); return noErr }
        var offset = 0
        while offset < frames {
            let n = min(1024,frames-offset), l = left+offset, r = right+offset
            let count = AUAudioFrameCount(n)
            var time = AudioTimeStamp()
            time.mSampleTime = Double(position); time.mFlags = .sampleTimeValid
            window.sampleTime = time.mSampleTime
            cr_render_sources(core,l,r,Int32(n))
            if let instrument {
                instrument.syncClock(core)
                if let midi = instrument.midi, let events = cr_midi_events(core) {
                    for i in 0..<Int(cr_midi_count(core)) {
                        let e = events[i]
                        var bytes = (e.status,e.note,e.velocity)
                        withUnsafeBytes(of:&bytes) { midi(position+Int64(e.offset),0,3,$0.bindMemory(to:UInt8.self).baseAddress!) }
                    }
                }
                instrumentBus.frameLength = count
                var flags = AudioUnitRenderActionFlags()
                let status = instrument.render(&flags,&time,count,0,instrumentBus.mutableAudioBufferList,nil)
                guard status == noErr else { return status }
                if !flags.contains(.unitRenderAction_OutputIsSilence) {
                    for i in 0..<n { l[i] += instrumentBus.floatChannelData![0][i]; r[i] += instrumentBus.floatChannelData![1][i] }
                }
            }
            cr_process_master(core,l,r,Int32(n))
            if let effect {
                effect.syncClock(core)
                insertIn.frameLength = count; insertOut.frameLength = count
                insertIn.floatChannelData![0].update(from:l,count:n); insertIn.floatChannelData![1].update(from:r,count:n)
                var flags = AudioUnitRenderActionFlags()
                let status = effect.render(&flags,&time,count,0,insertOut.mutableAudioBufferList,input)
                guard status == noErr else { return status }
                if flags.contains(.unitRenderAction_OutputIsSilence) { memset(l,0,n*4); memset(r,0,n*4) }
                else { l.update(from:insertOut.floatChannelData![0],count:n); r.update(from:insertOut.floatChannelData![1],count:n) }
            }
            position += Int64(n); offset += n
        }
        return noErr
    }
}

struct PluginPanel: UIViewControllerRepresentable {
    let controller: UIViewController
    func makeUIViewController(context: Context) -> UIViewController { controller }
    func updateUIViewController(_ controller: UIViewController, context: Context) {}
}
