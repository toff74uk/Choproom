import XCTest
import SwiftUI
import AVFoundation
import AudioToolbox
import CoreMIDI
@testable import LightStudio

@MainActor final class StudioTests: XCTestCase {
    func testFixedEffectGridFitsTypicalLandscapeWidths() {
        XCTAssertEqual(FXParameterGrid.columns(550),7)
        XCTAssertEqual(FXParameterGrid.height(550,14),83)
        XCTAssertEqual(FXParameterGrid.height(400,10),83)
        XCTAssertEqual(FXParameterGrid.height(300,10),169)
    }

    func testArrangementDragSnappingAndCollisionProtection() {
        let track=SongTrack(name:"Keys",kind:.instrument,strip:0)
        let first=SongClip(track:track.id,name:"A",position:16,length:16,notes:[SongNote(tick:4,length:4,key:60)])
        let next=SongClip(track:track.id,name:"B",position:48,length:16)
        let song=TrackSong(tracks:[track],clips:[first,next])
        XCTAssertEqual(TrackSong.snappedArrangementDelta(points:22,tickWidth:5),4)
        XCTAssertEqual(TrackSong.snappedArrangementDelta(points:-22,tickWidth:5),-4)
        XCTAssertEqual(TrackSong.snappedArrangementDelta(points:44,tickWidth:10),4)
        XCTAssertEqual(song.arrangementResize(first,delta:40),32)
        XCTAssertEqual(song.arrangementResize(first,delta:-40),8)
        XCTAssertFalse(song.arrangementMove(first,delta:32).valid)
        XCTAssertTrue(song.arrangementMove(first,delta:-40).valid)
        XCTAssertEqual(song.arrangementMove(first,delta:-40).position,0)
    }

    func testJamDragMovesAndSwapsWithoutChangingSong() throws {
        let track=SongTrack(name:"Keys",kind:.instrument,strip:0)
        let a=SongClip(track:track.id,name:"A",position:0,length:16,notes:[SongNote(tick:0,length:4,key:60)],jamSlot:0)
        let b=SongClip(track:track.id,name:"B",position:16,length:16,jamSlot:1)
        var song=TrackSong(tracks:[track],clips:[a,b])
        try song.moveJamPart(a.id,to:3)
        XCTAssertNil(song.jamSlots(for:track.id)[0])
        XCTAssertEqual(song.jamSlots(for:track.id)[3]?.id,a.id)
        try song.moveJamPart(a.id,to:1)
        XCTAssertEqual(song.jamSlots(for:track.id)[1]?.id,a.id)
        XCTAssertEqual(song.jamSlots(for:track.id)[3]?.id,b.id)
        XCTAssertEqual(song.clip(a.id)?.position,0)
        XCTAssertEqual(song.clip(b.id)?.position,16)
        XCTAssertEqual(song.clip(a.id)?.notes.first?.id,a.notes.first?.id)
        XCTAssertThrowsError(try song.moveJamPart(a.id,to:TrackSong.maxClips))
        let restored=try JSONDecoder().decode(TrackSong.self,from:JSONEncoder().encode(song))
        XCTAssertEqual(restored.jamSlots(for:track.id)[3]?.id,b.id)
    }

    func testLiveRecordingLocationsUseTransportAndPartLength() {
        let track=SongTrack(name:"Keys",kind:.instrument,strip:0)
        let a=SongClip(track:track.id,name:"Intro",position:0,length:16)
        let b=SongClip(track:track.id,name:"Verse",position:16,length:32)
        let song=TrackSong(tracks:[track],clips:[a,b])
        XCTAssertEqual(song.recordingLocation(track:track.id,tick:18.2,launch:nil)?.clip.id,b.id)
        XCTAssertEqual(song.recordingLocation(track:track.id,tick:18.2,launch:nil)?.tick,2)
        XCTAssertEqual(song.recordingLocation(track:track.id,tick:18.2,launch:[a.id])?.tick,2)
        XCTAssertNil(song.recordingLocation(track:track.id,tick:48,launch:nil))
        XCTAssertEqual(song.recordingLocation(track:track.id,tick:15.9,launch:[a.id])?.tick,15)
    }

    func testChopModesAndBankAssignments() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let studio = Studio(folder: root)
        await studio.open()
        let source = try XCTUnwrap(studio.sample)
        let initial = SoundEngine.native(studio.session.pads[15], in: studio.session)
        studio.editChops { try $0.regenerate(.equal, sample: source, tempo: 120) }
        XCTAssertEqual(studio.sample?.count, 8)
        let pinned = SoundEngine.native(studio.session.pads[15], in: studio.session)
        XCTAssertEqual(pinned.start, initial.start)
        XCTAssertEqual(pinned.end, initial.end)
        studio.editChops { map in
            map.options.voices[1] = ChopVoice(play: .loop, reverse: true)
            map.insert(at: (map.cuts[1]+map.cuts[2])/2)
        }
        XCTAssertEqual(studio.slice, 2)
        studio.beginChopGesture()
        let boundary = try XCTUnwrap(studio.sample).cuts[2]
        studio.move(2, to: boundary+10); studio.move(2, to: boundary+20)
        studio.endChopGesture()
        studio.recallChops(redo: false)
        XCTAssertEqual(studio.sample?.cuts[2], boundary)
        studio.recallChops(redo: true)
        XCTAssertEqual(studio.sample?.cuts[2], boundary+20)
        studio.editChops { $0.remove(boundary: 2) }
        studio.selectBank(1); studio.assign(all: true)
        let assigned = SoundEngine.native(studio.session.pads[17], in: studio.session)
        XCTAssertTrue(assigned.reverse && assigned.gate && assigned.loop)
        XCTAssertNil(studio.session.pads[24].sample)
        studio.suspend()
        let restored = Studio(folder: root); await restored.open()
        defer { restored.suspend() }
        XCTAssertEqual(restored.sample?.count, 8)
        XCTAssertEqual(restored.sample?.voice(1).play, .loop)
        XCTAssertEqual(restored.session.pads[17].chopRegion, studio.session.pads[17].chopRegion)
        XCTAssertEqual(SoundEngine.native(restored.session.pads[15], in: restored.session).start, initial.start)
    }

    func testGridAndTransientBoundaries() throws {
        let source = Sample(id: UUID(), name: "Loop", file: "loop.wav", frames: 352800,
                            peaks: [], attacks: [0, 2000, 8000, 16000, 352800], cuts: [0,352800], attackOrder: [8000,16000,2000])
        var map = ChopMap(source, selected: 0)
        try map.regenerate(.grid, sample: source, tempo: 120)
        XCTAssertEqual(map.count, 16)
        XCTAssertEqual(map.cuts[1], 22050)
        XCTAssertThrowsError(try map.regenerate(.grid, sample: source, tempo: 240))
        map.options.sensitivity = 33
        try map.regenerate(.transient, sample: source, tempo: 120)
        XCTAssertEqual(map.cuts, [0,8000,352800])
        map.options.sensitivity = 100
        try map.regenerate(.transient, sample: source, tempo: 120)
        XCTAssertEqual(map.cuts, source.attacks)
        map.insert(at: 8000)
        XCTAssertEqual(map.count, 4)
    }

    func testChopAssistThresholdAndNonDestructiveSnapping() throws {
        var source=Sample(id:UUID(),name:"Loop",file:"loop.wav",frames:44100,peaks:[0.2],
                          attacks:[0,44100],cuts:[0,44100])
        source.transientAnalysis=[
            SampleTransient(frame:4400,strengthDB:10),
            SampleTransient(frame:8800,strengthDB:22),
            SampleTransient(frame:13200,strengthDB:31)
        ]
        XCTAssertEqual(source.transients(threshold:8).map(\.frame),[4400,8800,13200])
        XCTAssertEqual(source.transients(threshold:24).map(\.frame),[13200])
        var assist=ChopAssistSettings(zeroCross:false,showTransients:true,snapTransients:true,thresholdDB:8)
        XCTAssertEqual(assist.target(4500,in:1...44099,sample:source),4400)
        assist.showTransients=false // visibility is independent of editing
        XCTAssertEqual(assist.target(4500,in:1...44099,sample:source),4400)
        assist.thresholdDB=24
        XCTAssertEqual(assist.target(4500,in:1...44099,sample:source),4500)
        XCTAssertEqual(assist.target(13100,in:1...13150,sample:source),13100)
        XCTAssertEqual(assist.target(13100,in:1...44099,sample:source),13200)
        assist.snapTransients=false
        XCTAssertEqual(assist.target(13100,in:1...44099,sample:source),13100)
        XCTAssertEqual(source.cuts,[0,44100])
        var map=ChopMap(source,selected:0)
        try map.regenerate(.transient,sample:source,tempo:120,thresholdDB:24)
        XCTAssertEqual(map.cuts,[0,13200,44100])
        try map.regenerate(.transient,sample:source,tempo:120,thresholdDB:8)
        XCTAssertEqual(map.cuts,[0,4400,8800,13200,44100])
        // A complete transient display is not limited by the 16-pad auto-chop budget.
        source.transientAnalysis=(1...20).map{SampleTransient(frame:$0*1500,strengthDB:12)}
        XCTAssertEqual(source.transients(threshold:8).count,20)
        try map.regenerate(.transient,sample:source,tempo:120,thresholdDB:8)
        XCTAssertEqual(map.count,16)
        XCTAssertTrue(zip(map.cuts,map.cuts.dropFirst()).allSatisfy{$0.0<$0.1})
        var project=Session();project.samples=[source]
        let restored=try JSONDecoder().decode(Session.self,from:JSONEncoder().encode(project)).validated()
        XCTAssertEqual(restored.samples.first?.transientAnalysis,source.transientAnalysis)
    }

    func testChopAssistUsesActualPCM() throws {
        let core=try XCTUnwrap(cr_create())
        defer{cr_destroy(core)}
        var pcm:[Float]=[]
        for i in 0..<2048{
            let x=Float(0.5*sin(Double(i)*2*Double.pi/100))
            pcm.append(x);pcm.append(-x)
        }
        XCTAssertTrue(pcm.withUnsafeBufferPointer{cr_load(core,0,$0.baseAddress,2048)})
        let boundary=Int(cr_zero_crossing(core,0,127,1,2047,40))
        XCTAssertNotEqual(boundary,127)
        XCTAssertLessThan(abs(pcm[boundary*2]),0.04)
        XCTAssertEqual(cr_zero_crossing(core,0,127,117,140,40),127)
        XCTAssertTrue(SampleIO.detectTransients(Array(repeating:Float(0),count:4096)).isEmpty)
    }

    func testMultibandSaturationRecall() throws {
        var session=Session()
        var sat=SaturationSettings();sat.multiband=true;sat.lowCrossover=200;sat.highCrossover=3500
        var bands=sat.bandSettings;bands[1].model = .hardClip;bands[1].driveDB=18;sat.bands=bands
        session.rack.saturation=sat;session.rack.drive=1
        let copy=try JSONDecoder().decode(Session.self,from:JSONEncoder().encode(session)).validated()
        XCTAssertEqual(copy.rack.saturation,sat)
        XCTAssertTrue(copy.rack.native.saturation.multiband)
        XCTAssertEqual(copy.rack.native.saturation.bands.1.driveDB,18)
    }
    func testEditableCircuitDemo() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:root)}
        let studio=Studio(folder:root,factoryDemo:true);await studio.open()
        defer{studio.suspend()}
        XCTAssertTrue(studio.ready)
        XCTAssertEqual(studio.session.arrangement?.count,8)
        XCTAssertEqual(studio.session.track(2).source,.synth)
        XCTAssertTrue(studio.session.pads[32].synth?.mono == true)
        XCTAssertEqual(studio.session.pads[48].synth?.mode,.additive)
        XCTAssertEqual(studio.session.samples.count,2)
        XCTAssertTrue(studio.session.groups?.contains{($0.fx?.phaser ?? 0)>0} == true)
        let copy=try JSONDecoder().decode(Session.self,from:JSONEncoder().encode(studio.session)).validated()
        XCTAssertTrue(SoundEngine.native(copy.pads[32],in:copy,number:32).synth.enabled)
    }
    func testImportedWavetablePatchBankRoundTrip() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        defer{try? FileManager.default.removeItem(at:root)}
        let bank=root.appendingPathComponent("patches.json")
        let waves=(0..<2048).map{i in Float(sin(2*Double.pi*Double(i%1024)/1024*Double(i<1024 ? 1:3)))}
        let table=SynthWaveTable(name:"Test scan",cycles:2,sourceCycles:2,samples:waves,key:123)
        XCTAssertTrue(table.valid);XCTAssertEqual(table.samples,waves)
        XCTAssertNotEqual(table.preview(position:0),table.preview(position:1))
        var settings=LightSynthPreset.wtInit.settings;settings.wavetable=table;settings.patchName="My wave"
        let patch=SavedSynthPatch(name:"My wave",settings:settings)
        try SynthPatchLibrary.save([patch],to:bank)
        XCTAssertEqual(try SynthPatchLibrary.load(from:bank),[patch])
        XCTAssertEqual(settings.native(note:60).wavetableKey,123)
        let engine=SoundEngine()
        XCTAssertTrue(SoundEngine.registerWavetable(table,on:engine.core))
        XCTAssertTrue(cr_has_wavetable(engine.core,123))
        for mode in SynthMode.allCases{XCTAssertEqual(LightSynthPreset.initial(for:mode).settings.mode,mode)}
    }

    func testFactorySoundPacksAreBoundedAndIndependentlyPlayable() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer{try? FileManager.default.removeItem(at:root)}
        for pack in FactorySoundPack.allCases{
            XCTAssertEqual(pack.names.count,16)
            XCTAssertEqual(pack.cuts.count,17)
            let url=root.appendingPathComponent(pack.rawValue+".wav")
            try SampleIO.writeFactoryPack(pack,to:url)
            let pcm=try SampleIO.read(url,budget:sampleRate*40)
            XCTAssertEqual(pcm.frames,pack.cuts.last)
            for index in 0..<16{
                let range=pack.cuts[index]..<pack.cuts[index+1]
                let peak=range.reduce(Float(0)){max($0,abs(pcm.data[$1*2]))}
                XCTAssertGreaterThan(peak,0.3,pack.title+" "+pack.names[index])
                XCTAssertLessThan(peak,1)
            }
        }
    }

    func testSignatureBankIsPlayableAndPortable() throws {
        let patches=SignaturePatch.all
        XCTAssertEqual(patches.count,64)
        XCTAssertEqual(Set(patches.map(\.name)).count,patches.count)
        XCTAssertEqual(Set(patches.map(\.engine)),Set(SynthMode.allCases))
        XCTAssertEqual(Set(SignaturePatch.categories),Set(["Keys","Pads","Swells","Risers","FX","Bass","Leads","Plucks","Stabs"]))
        let engine=SoundEngine()
        for patch in patches {
            let source=patch.settings
            XCTAssertTrue(source.valid,patch.name)
            XCTAssertEqual(source.patchName,patch.name)
            let restored=try JSONDecoder().decode(SynthSettings.self,from:JSONEncoder().encode(source))
            XCTAssertEqual(restored,source)
            let native=restored.native(note:60)
            XCTAssertEqual(native.pitchRise,Float(source.sweep))
            XCTAssertEqual(native.hammer,Float(source.strike))
            XCTAssertEqual(native.fmDecay,Float(source.indexDecay))
            XCTAssertTrue(SoundEngine.registerWavetable(restored.wavetable,on:engine.core))
        }
        var initial=SynthSettings()
        XCTAssertEqual(initial.native(note:48).pitchRise,0)
        XCTAssertEqual(initial.native(note:48).fmDecay,0)
        XCTAssertEqual(initial.native(note:48).hammer,0)
        initial.sweep=37
        XCTAssertFalse(initial.valid)
        initial.sweep=0;initial.strike = -1
        XCTAssertFalse(initial.valid)
        initial.strike=1;initial.indexDecay=5001
        XCTAssertFalse(initial.valid)
    }

    func testStyleDemoFirstOpenAndEditedReopen() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:root)}
        for style in StyleDemo.allCases {
            let dir=root.appendingPathComponent(style.rawValue)
            let studio=Studio(folder:dir,trackFirst:true,styleDemo:style)
            await studio.open()
            XCTAssertTrue(studio.ready)
            let track=try XCTUnwrap(studio.song.tracks.last)
            let kit=try XCTUnwrap(studio.factoryAsset(style.pack))
            studio.renameSongTrack(track.id,"My edited part")
            studio.flush()
            studio.suspend()
            let again=Studio(folder:dir,trackFirst:true,styleDemo:style)
            await again.open()
            defer{again.suspend()}
            XCTAssertTrue(again.ready)
            XCTAssertEqual(again.song.track(track.id)?.name,"My edited part")
            XCTAssertEqual(again.factoryAsset(style.pack)?.id,kit.id)
            XCTAssertEqual(again.session.samples.count,style == .rock ? 2 : 1)
            XCTAssertFalse(try again.song.schedule(project:again.session).events.isEmpty)
        }
    }

    func testStyleDemosHaveEditableArrangementsAndAlignedJamScenes() throws {
        for style in StyleDemo.allCases {
            let hip = style == .hipHop
            let kitCuts = style.pack.cuts
            let kit = Sample(id: UUID(), name: style.pack.title, file: "drums.wav",
                             frames: try XCTUnwrap(kitCuts.last), peaks: [], attacks: [],
                             cuts: kitCuts, factoryPack: style.pack)
            var project = Session()
            project.samples = [kit]
            if !hip {
                let frames = try XCTUnwrap(StyleDemo.guitarCuts.last)
                project.samples.append(Sample(id: UUID(), name: "Guitar takes", file: "guitar.wav",
                                              frames: frames, peaks: [], attacks: [], cuts: [0, frames]))
            }
            try style.arrange(in: &project, kit: kit)
            let restored = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(project)).validated()
            let song = try XCTUnwrap(restored.trackSong)
            XCTAssertEqual(restored.tempo, hip ? 92 : 142)
            XCTAssertEqual(song.tracks.count, hip ? 6 : 7)
            XCTAssertTrue(song.tracks.allSatisfy { !song.clips(for: $0.id).isEmpty })
            let drumTrack = try XCTUnwrap(song.tracks.first { $0.kind == .drumRack })
            XCTAssertEqual(drumTrack.rackSwing, hip ? 55 : 50)
            XCTAssertEqual(drumTrack.renderStrips.count, 16)
            let hits = song.clips(for: drumTrack.id).flatMap { $0.notes }
            XCTAssertGreaterThan(Set(hits.map { $0.velocity }).count, 6)
            XCTAssertTrue(hits.contains { $0.repeatCount > 1 })
            let plan = try song.schedule(project: restored)
            XCTAssertEqual(plan.ticks, hip ? 512 : 640)
            XCTAssertFalse(plan.needsStretchPreparation)
            XCTAssertTrue(plan.events.allSatisfy { $0.frame >= 0 && $0.frame <= plan.frames })
            for row in 0..<(hip ? 8 : 10) {
                let parts = song.clips.filter { $0.jamSlot == row }
                XCTAssertTrue(parts.allSatisfy { $0.position == row * 64 && $0.length == 64 })
                let jam = try song.schedule(project: restored, launch: parts.map { $0.id })
                XCTAssertTrue(jam.loop)
                XCTAssertEqual(jam.ticks, 64)
            }
            if hip {
                XCTAssertTrue(restored.pads.contains { $0.synth == SignaturePatch.tineKeys })
                XCTAssertTrue(hits.contains { $0.shiftMS > 10 })
            } else {
                XCTAssertEqual(song.tracks.filter { $0.kind == .chops }.count, 3)
                let picked = song.clips.flatMap { $0.notes }.filter { $0.region != nil }
                XCTAssertEqual(Set(picked.map { $0.key }).count, 16)
                XCTAssertTrue(picked.contains { ($0.pitchOffset ?? 0) >= 10 })
                XCTAssertTrue(picked.allSatisfy { $0.gateSample == true })
            }
        }
    }

    func testFaultLineGuitarBankHasSixteenDistinctTakes() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try StyleDemo.writeGuitars(to: url)
        let cuts = StyleDemo.guitarCuts
        let audio = try SampleIO.read(url, budget: sampleRate * 30)
        XCTAssertEqual(cuts.count, 17)
        XCTAssertEqual(audio.frames, cuts.last)
        guard cuts.last == audio.frames else { return }
        var attacks = Set<[Float]>()
        for i in 0..<16 {
            let start = cuts[i] * 2
            let attack = Array(audio.data[start..<(start + 2048)])
            XCTAssertTrue(attack.allSatisfy { $0.isFinite && abs($0) < 0.9 })
            XCTAssertTrue(attack.contains { abs($0) > 0.05 })
            attacks.insert(attack)
        }
        XCTAssertEqual(attacks.count, 16)
    }

    func testNativeSynthRecall() throws {
        var p=Session()
        var synth=SynthSettings();synth.mode = .fm;synth.mono=true
        p.pads[32]=Pad(synth:synth,synthNote:29,level:0.4,gate:true)
        let copy=try JSONDecoder().decode(Session.self,from:JSONEncoder().encode(p)).validated()
        let native=SoundEngine.native(copy.pads[32],in:copy,number:32)
        XCTAssertTrue(native.synth.enabled);XCTAssertEqual(native.synth.note,29)
        XCTAssertEqual(native.synth.mode,2);XCTAssertEqual(native.choke,12)
    }
    func testProductionSynthPatchRecallAndLegacyCompatibility() throws {
        let old=SynthSettings()
        let oldData=try JSONEncoder().encode(old)
        let recalled=try JSONDecoder().decode(SynthSettings.self,from:oldData)
        XCTAssertEqual(recalled.wave,.legacy)
        XCTAssertEqual(recalled.native(note:48).waveA,0)
        XCTAssertEqual(recalled.voiceCount,0)
        for preset in LightSynthPreset.allCases {
            let patch=preset.settings
            XCTAssertTrue(patch.valid,preset.rawValue)
            let encoded=try JSONEncoder().encode(patch)
            let saved=try JSONDecoder().decode(SynthSettings.self,from:encoded)
            XCTAssertEqual(saved,patch)
            let native=saved.native(note:60)
            XCTAssertEqual(native.waveA,Int32(patch.wave.rawValue))
            XCTAssertEqual(native.character,Int32(patch.model.rawValue))
            XCTAssertEqual(native.voiceLimit,Int32(patch.voiceCount))
            XCTAssertEqual(native.envAmount,Float(patch.envelopeAmount))
        }
        var p=Session()
        var patch=LightSynthPreset.stab.settings
        patch.setVoices(16);patch.width=0.35;patch.detune=18;patch.filter = .bandPass
        patch.thirdWave = .triangle;patch.mixC=0.24;patch.tuneC = -12
        patch.tracking=0.55;patch.lfoAmount=0.2;patch.lfoTarget = .cutoff
        patch.rockerTarget = .resonance;patch.rockerAmount=0.8;patch.bendRange=7
        p.pads[0]=Pad(synth:patch,synthNote:60,level:0.35,gate:true)
        let restored=try JSONDecoder().decode(Session.self,from:JSONEncoder().encode(p)).validated()
        XCTAssertEqual(restored.pads[0].synth,patch)
        let native=SoundEngine.native(restored.pads[0],in:restored,number:0).synth
        XCTAssertEqual(native.voiceLimit,16)
        XCTAssertEqual(native.waveC,2);XCTAssertEqual(native.oscMixC,Float(0.24))
        XCTAssertEqual(native.wheelTarget,Int32(SynthModTarget.resonance.rawValue))
        XCTAssertEqual(restored.pads[0].synth?.bendRange,7)
    }

    func testJamExplicitEmptyCellsPersistWithoutChangingArrange() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:root)}
        let studio=Studio(folder:root,trackFirst:true);await studio.open()
        defer{studio.suspend()}
        let first=try XCTUnwrap(studio.addSongTrack(.instrument))
        let second=try XCTUnwrap(studio.addSongTrack(.oneShot))
        let arranged=try XCTUnwrap(studio.createSongClip(track:first,length:16,position:32))
        let loop=try XCTUnwrap(studio.createSongClip(track:first,length:16,library:true,jamSlot:3))
        let other=try XCTUnwrap(studio.createSongClip(track:second,length:16,library:true,jamSlot:3))
        XCTAssertEqual(studio.song.jamSlots(for:first)[0]?.id,arranged)
        XCTAssertNil(studio.song.jamSlots(for:first)[1])
        XCTAssertEqual(studio.song.jamSlots(for:first)[3]?.id,loop)
        XCTAssertEqual(studio.song.jamSlots(for:second)[3]?.id,other)
        XCTAssertEqual(studio.song.clip(arranged)?.position,32)
        XCTAssertNil(studio.song.clip(loop)?.position)
        let restored=try JSONDecoder().decode(Session.self,from:JSONEncoder().encode(studio.session)).validated()
        XCTAssertEqual(restored.trackSong?.jamSlots(for:first)[3]?.id,loop)
        let copy=try XCTUnwrap(studio.duplicateSongClip(loop))
        XCTAssertNotEqual(copy,loop)
        XCTAssertNil(studio.song.clip(copy)?.jamSlot)
        XCTAssertEqual(studio.song.jamSlots(for:first)[3]?.id,loop)
        XCTAssertTrue(studio.song.valid(in:studio.session))
    }

    func testClipDeleteTargetsExactIDAndPreservesJamCells() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:root)}
        let studio=Studio(folder:root,trackFirst:true);await studio.open()
        defer{studio.suspend()}
        let first=try XCTUnwrap(studio.addSongTrack(.instrument))
        let second=try XCTUnwrap(studio.addSongTrack(.instrument))
        let a=try XCTUnwrap(studio.createSongClip(track:first,length:16,position:0))
        let b=try XCTUnwrap(studio.createSongClip(track:first,length:16,position:16))
        let c=try XCTUnwrap(studio.createSongClip(track:first,length:16,library:true))
        let other=try XCTUnwrap(studio.createSongClip(track:second,length:16,position:0))
        XCTAssertEqual(studio.song.jamSlots(for:first)[0]?.id,a)
        XCTAssertEqual(studio.song.jamSlots(for:first)[1]?.id,b)
        XCTAssertEqual(studio.song.jamSlots(for:first)[2]?.id,c)
        XCTAssertTrue(studio.deleteSongClip(b))
        XCTAssertNil(studio.song.clip(b))
        XCTAssertNil(studio.song.jamSlots(for:first)[1])
        XCTAssertEqual(studio.song.jamSlots(for:first)[2]?.id,c)
        XCTAssertEqual(studio.song.clip(a)?.position,0)
        XCTAssertEqual(studio.song.clip(other)?.position,0)
        XCTAssertNotNil(studio.song.track(first))
        XCTAssertTrue(studio.song.valid(in:studio.session))
        XCTAssertFalse(studio.deleteSongClip(b))
        let replacement=try XCTUnwrap(studio.createSongClip(track:first,length:16,library:true,jamSlot:1))
        XCTAssertEqual(studio.song.jamSlots(for:first)[1]?.id,replacement)
        let restored=try JSONDecoder().decode(Session.self,from:JSONEncoder().encode(studio.session)).validated()
        XCTAssertEqual(restored.trackSong?.jamSlots(for:first)[2]?.id,c)
        XCTAssertNil(restored.trackSong?.clip(b))
    }

    func testChoiceSheetLandscape() async throws {
        let options=LightSynthPreset.allCases.map{preset in
            FXMenuOption(title:preset.rawValue,selected:preset == .stab){}
        }
        let host=UIHostingController(rootView:FXChoiceSheet(title:"Factory presets",options:options,close:{}))
        let window=UIWindow(frame:CGRect(x:0,y:0,width:580,height:220))
        window.rootViewController=host;window.isHidden=false
        defer{window.isHidden=true}
        host.view.frame=window.bounds;window.layoutIfNeeded()
        try await Task.sleep(for:.milliseconds(150))
        let renderer=UIGraphicsImageRenderer(bounds:host.view.bounds)
        let attachment=XCTAttachment(image:renderer.image{_ in host.view.drawHierarchy(in:host.view.bounds,afterScreenUpdates:true)})
        attachment.name="Landscape scrollable synth options";attachment.lifetime = .keepAlways;add(attachment)
    }

    func testKnobExactEntryUsesDisplayedUnits() throws {
        let frequency=KnobEntryScale.actual(20...20000,logarithmic:true,unit:"Hz")
        let f=try XCTUnwrap(frequency.fraction(for:"440 Hz"))
        XCTAssertEqual(frequency.value(at:f),440,accuracy:0.00001)
        XCTAssertNil(frequency.fraction(for:"0"))
        XCTAssertNil(frequency.fraction(for:"NaN"))
        XCTAssertNil(frequency.fraction(for:"Infinity"))
        XCTAssertNil(frequency.fraction(for:"abc"))
        XCTAssertNil(frequency.fraction(for:"20001"))
        let threshold=KnobEntryScale.linear(-60...0,unit:"dB")
        let db=try XCTUnwrap(threshold.fraction(for:"−12,5 dB"))
        XCTAssertEqual(threshold.value(at:db),-12.5,accuracy:1e-8)
        let seconds=KnobEntryScale.seconds(0...88200)
        XCTAssertEqual(try XCTUnwrap(seconds.fraction(for:"1.25")),0.625,accuracy:1e-8)
        XCTAssertEqual(try XCTUnwrap(KnobEntryScale.pan.fraction(for:"-25%")),0.375,accuracy:1e-8)
        XCTAssertEqual(KnobEntryScale.pan.value(at:0.5),0,accuracy:1e-8)
        XCTAssertEqual(try XCTUnwrap(KnobEntryScale.gain.fraction(for:"-6 dB")),pow(10,-6.0/20),accuracy:1e-8)
        XCTAssertEqual(KnobEntryScale.gain.fraction(for:"-∞"),0)
        XCTAssertEqual(try XCTUnwrap(KnobEntryScale.automatic(.resonance).fraction(for:"75")),0.75,accuracy:1e-8)
        let bounded=KnobEntryScale.automatic(.cutoff,limits:100...1000)
        XCTAssertEqual(bounded.value(at:0.5),sqrt(100*1000),accuracy:1e-8)
        XCTAssertNil(bounded.fraction(for:"1200"))
        XCTAssertEqual(KnobEntryScale.number(1.25),"1.25")
        XCTAssertEqual(KnobEntryScale.number(0),"0")
        XCTAssertEqual(KnobEntryScale.linear(4...4).fraction(for:"4"),0)
        let singleFrame=KnobEntryScale.seconds(1...100)
        XCTAssertEqual(try XCTUnwrap(singleFrame.fraction(for:KnobEntryScale.number(singleFrame.range.upperBound))),1,accuracy:1e-8)
        let velocity=KnobEntryScale.linear(1...127)
        XCTAssertEqual((1+126*(try XCTUnwrap(velocity.fraction(for:"64")))).rounded(),64)
    }

    func testFXTimingUnitsAndLongDelayRecall() throws {
        XCTAssertEqual(FXTiming.milliseconds.display(2500,bpm:120,inBeats:true),5,accuracy:1e-9)
        XCTAssertEqual(FXTiming.beats.display(5,bpm:124,inBeats:false),5*60000/124,accuracy:1e-9)
        for bpm in [40.0,90,120,124,240] {
            for timing in FXTiming.allCases {
                let raw=timing == .hertz ? 0.5:timing == .beats ? 5:120.0
                let value=timing.display(raw,bpm:bpm,inBeats:true)
                XCTAssertEqual(timing.native(value,bpm:bpm,inBeats:true),raw,accuracy:1e-9)
            }
        }
        var delay=DelaySettings();delay.beats=8;delay.time=12000
        XCTAssertTrue(delay.valid)
        let restored=try JSONDecoder().decode(DelaySettings.self,from:JSONEncoder().encode(delay))
        XCTAssertEqual(restored.beats,8);XCTAssertEqual(restored.time,12000)
        XCTAssertEqual(restored.native.beats,8)
        delay.beats=9;XCTAssertFalse(delay.valid)
    }

    func testLightStudioTerminologyKeepsSavedFormatCompatible() throws {
        // User-facing vocabulary must not change the persisted model keys or
        // legacy raw values used by existing projects.
        XCTAssertEqual(ChopFit.clip.title,"Fit part")
        XCTAssertEqual(try JSONDecoder().decode(ChopFit.self,from:Data("-2".utf8)),.clip)
        XCTAssertEqual(TrackSource.audio.displayName,"Audio parts")
        XCTAssertEqual(try JSONDecoder().decode(TrackSource.self,from:Data("\"Audio clips\"".utf8)),.audio)
        var project=Session()
        XCTAssertEqual(project.sceneName(0),"Set A")
        project.sceneNames=["Intro","Groove","Break","Main"]
        let restored=try JSONDecoder().decode(Session.self,from:JSONEncoder().encode(project))
        XCTAssertEqual(restored.sceneName(0),"Intro")
        let track=SongTrack(name:"Bass",kind:.instrument,strip:0)
        let part=SongClip(track:track.id,name:"Bass riff",position:16,length:16,jamSlot:2)
        var song=TrackSong();song.tracks=[track];song.clips=[part]
        let saved=try JSONDecoder().decode(TrackSong.self,from:JSONEncoder().encode(song))
        XCTAssertEqual(saved.clip(part.id)?.position,16)
        XCTAssertEqual(saved.jamSlots(for:track.id)[2]?.id,part.id)
    }

    func testSynthPianoRunHitTesting() {
        let piano=SynthPianoLayout(size:CGSize(width:700,height:100),octave:4)
        XCTAssertEqual(piano.keys.count,24)
        XCTAssertEqual(piano.note(at:CGPoint(x:25,y:85)),60)
        XCTAssertEqual(piano.note(at:CGPoint(x:50,y:20)),61)
        XCTAssertEqual(piano.note(at:CGPoint(x:75,y:85)),62)
        XCTAssertEqual(piano.note(at:CGPoint(x:100,y:20)),63)
        XCTAssertEqual(piano.note(at:CGPoint(x:125,y:85)),64)
        XCTAssertEqual(piano.note(at:CGPoint(x:150,y:20)),65) // no black key between E/F
        XCTAssertEqual(piano.note(at:CGPoint(x:375,y:85)),72)
        XCTAssertNil(piano.note(at:CGPoint(x:701,y:85)))
        XCTAssertNil(piano.note(at:CGPoint(x:25,y:-1)))
        XCTAssertEqual(SynthPianoLayout(size:piano.size,octave:5).note(at:CGPoint(x:25,y:85)),72)
        let run=(0..<14).compactMap{piano.note(at:CGPoint(x:25+50*$0,y:85))}
        XCTAssertEqual(run,[60,62,64,65,67,69,71,72,74,76,77,79,81,83])
    }

    func testPianoKeybedCapturesTapsBeforeScrollPan() throws {
        let keyboard=SynthPianoTouchView(frame:CGRect(x:0,y:0,width:700,height:100))
        let recognizer=try XCTUnwrap(keyboard.gestureRecognizers?.compactMap{$0 as? PianoKeyGestureRecognizer}.first)
        let scroll=UIScrollView()
        scroll.addSubview(keyboard)
        XCTAssertFalse(recognizer.delaysTouchesBegan)
        XCTAssertFalse(recognizer.delaysTouchesEnded)
        XCTAssertTrue(recognizer.canPrevent(scroll.panGestureRecognizer))
        XCTAssertFalse(recognizer.canBePrevented(by:scroll.panGestureRecognizer))
        var notes=PianoTouchState<Int>(),events=[String](),token=0
        func on(_ note:Int)->Int?{token+=1;events.append("on \(note) \(token)");return token}
        func off(_ note:Int,_ voice:Int){events.append("off \(note) \(voice)")}
        // Two stationary taps, with no intervening touchesMoved event.
        notes.move(1,to:60,on:on,off:off)
        notes.move(1,to:nil,on:on,off:off)
        notes.move(2,to:60,on:on,off:off)
        notes.move(2,to:nil,on:on,off:off)
        XCTAssertEqual(events,["on 60 1","off 60 1","on 60 2","off 60 2"])
        XCTAssertTrue(notes.activeNotes.isEmpty)
    }

    func testSynthPianoSlideAndMultiTouchTokens() {
        var keys=PianoTouchState<Int>(),events:[String]=[]
        var serial=0
        func on(_ note:Int)->Int?{serial+=1;events.append("on \(note) \(serial)");return serial}
        func off(_ note:Int,_ token:Int){events.append("off \(note) \(token)")}
        keys.move(1,to:60,on:on,off:off)
        keys.move(1,to:60,on:on,off:off) // no repeat while stationary
        keys.move(1,to:62,on:on,off:off)
        keys.move(2,to:64,on:on,off:off) // independent held chord note
        keys.move(1,to:64,on:on,off:off) // two fingers share E
        keys.move(2,to:nil,on:on,off:off) // E remains sounding
        XCTAssertEqual(keys.activeNotes,[64])
        keys.move(1,to:65,on:on,off:off)
        keys.move(1,to:nil,on:on,off:off)
        XCTAssertEqual(events,["on 60 1","off 60 1","on 62 2","on 64 3","off 62 2","off 64 3","on 65 4","off 65 4"])
        XCTAssertTrue(keys.activeNotes.isEmpty)
        keys.move(1,to:67,on:on,off:off)
        keys.move(2,to:71,on:on,off:off)
        keys.releaseAll(off:off)
        XCTAssertTrue(keys.activeNotes.isEmpty)
        XCTAssertEqual(Set(events.suffix(2)),["off 67 5","off 71 6"])
        keys.move(3,to:72,on:{_ in nil},off:off)
        XCTAssertTrue(keys.activeNotes.isEmpty)
    }

    func testLightSynthLandscape() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:root)}
        let studio=Studio(folder:root,trackFirst:true);await studio.open()
        defer{studio.suspend()}
        let id=try XCTUnwrap(studio.addSongTrack(.instrument))
        let track=try XCTUnwrap(studio.song.track(id))
        studio.setSongSynth(id,LightSynthPreset.stab.settings)
        let window=UIWindow(frame:CGRect(x:0,y:0,width:820,height:225))
        window.isHidden=false
        defer{window.isHidden=true}
        for size in [CGSize(width:580,height:185),CGSize(width:820,height:225),CGSize(width:1194,height:450)] {
            window.frame=CGRect(origin:.zero,size:size)
            for page in 0..<6 {
                let host=UIHostingController(rootView:SongInstrumentDesk(studio:studio,track:track,initialPage:page).preferredColorScheme(.dark))
                window.rootViewController=host;host.view.frame=window.bounds;window.layoutIfNeeded()
                try await Task.sleep(for:.milliseconds(100))
                let renderer=UIGraphicsImageRenderer(bounds:host.view.bounds)
                let attachment=XCTAttachment(image:renderer.image{_ in host.view.drawHierarchy(in:host.view.bounds,afterScreenUpdates:true)})
                attachment.name="Light Synth no-scroll page \(page)-\(Int(size.width))x\(Int(size.height))"
                attachment.lifetime = .keepAlways;add(attachment)
            }
        }
    }

    func testDelayAndLimiterAdvancedRecall() throws {
        var p=Session()
        var echo=DelaySettings();echo.pingPong=true;echo.sync=false;echo.time=725;echo.feedback=0.76;echo.highCut=3200
        p.rack.echo=echo;p.rack.delay=0.45
        var limiter=MasterLimit();limiter.character = .punch;limiter.hold=42;limiter.link=0.6;limiter.dcFilter=true
        p.limiter=limiter
        let restored=try JSONDecoder().decode(Session.self,from:JSONEncoder().encode(p)).validated()
        XCTAssertEqual(restored.rack.echo,echo)
        XCTAssertEqual(restored.rack.native.echo.timeMS,725)
        XCTAssertTrue(restored.rack.native.echo.pingPong)
        XCTAssertEqual(restored.limiter?.character,.punch)
        XCTAssertEqual(restored.limiter?.hold,42)
        XCTAssertEqual(restored.limiter?.link,0.6)
        XCTAssertEqual(restored.limiter?.dcFilter,true)
        XCTAssertNil(Rack().echo)
        XCTAssertEqual(MasterLimit().character,.legacy)
    }

    func testCreativeEffectsRestore() throws {
        var p=Session()
        p.rack.dualFilter=DualFilterSettings(highOn:true,lowOn:true,highHz:180,lowHz:6000,model:.ms20Early)
        p.rack.phaser=0.4;p.rack.shape=0.8
        let restored=try JSONDecoder().decode(Session.self,from:JSONEncoder().encode(p)).validated()
        XCTAssertEqual(restored.rack.dualFilter,p.rack.dualFilter)
        XCTAssertTrue(restored.rack.native.dual.highOn && restored.rack.native.dual.lowOn)
        XCTAssertEqual(restored.rack.phaser,0.4);XCTAssertEqual(restored.rack.shape,0.8)
    }
    func testTrackDeskLandscapeAndConvertedDemo() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:root)}
        let studio=Studio(folder:root,factoryDemo:true,trackFirst:true);await studio.open()
        defer{studio.suspend()}
        XCTAssertTrue(studio.ready);XCTAssertGreaterThan(studio.song.tracks.count,4)
        XCTAssertEqual(studio.song.endTick,64*16)
        let plan=try studio.song.schedule(project:studio.session)
        XCTAssertGreaterThan(plan.events.count,100)
        let window=UIWindow(frame:CGRect(x:0,y:0,width:820,height:315))
        let host=UIHostingController(rootView:TrackDesk(studio:studio).preferredColorScheme(.dark))
        window.rootViewController=host;window.isHidden=false
        defer{window.isHidden=true}
        host.view.frame=window.bounds;window.layoutIfNeeded()
        try await Task.sleep(for:.milliseconds(250))
        let renderer=UIGraphicsImageRenderer(bounds:host.view.bounds)
        let image=renderer.image{_ in host.view.drawHierarchy(in:host.view.bounds,afterScreenUpdates:true)}
        let attachment=XCTAttachment(image:image);attachment.name="Track-first arrangement";attachment.lifetime = .keepAlways;add(attachment)
    }
    func testBlankTrackProjectAndNativeTimelineExport() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:root)}
        let studio=Studio(folder:root,trackFirst:true);await studio.open()
        defer{studio.suspend()}
        XCTAssertTrue(studio.ready);XCTAssertEqual(studio.song.tracks.count,0)
        let id=try XCTUnwrap(studio.addSongTrack(.instrument))
        let clip=try XCTUnwrap(studio.createSongClip(track:id,length:16))
        studio.toggleSongNote(clip:clip,key:60,tick:0,length:4)
        studio.toggleSongNote(clip:clip,key:64,tick:8,length:4)
        let plan=try studio.song.schedule(project:studio.session)
        XCTAssertEqual(plan.events.count,4)
        studio.playTrackSong()
        try await Task.sleep(for:.milliseconds(100));studio.refreshTrackPosition()
        XCTAssertTrue(studio.trackPlayback)
        studio.stopTrackSong();await studio.exportTrackSong()
        let url=try XCTUnwrap(studio.exportURL)
        defer{try? FileManager.default.removeItem(at:url.deletingLastPathComponent())}
        let file=try AVAudioFile(forReading:url)
        XCTAssertEqual(file.length,plan.frames)
        studio.flush()
        let reopened=try JSONDecoder().decode(Session.self,from:Data(contentsOf:root.appendingPathComponent("session.json"))).validated()
        XCTAssertEqual(reopened.trackSong?.clips.first?.notes.count,2)
    }
    func testDrumRackTimingAndIndependentRouting() throws {
        var p=Session()
        p.tempo=120
        let asset=Sample(id:UUID(),name:"Kit",file:"kit.wav",frames:44100,peaks:[0.3],attacks:[],cuts:[0,44100])
        p.samples=[asset]
        let group=MixerGroup(name:"Drums",members:Set(0..<16))
        p.groups=[group]
        var tr=SongTrack(name:"Drums",kind:.drumRack,strip:0)
        tr.rackStrips=Array(0..<16);tr.rackBus=group.id;tr.rackSwing=54
        for n in [0,1] {
            p.pads[n]=Pad(sample:asset.id,level:0.65,choke:1)
        }
        var rack=Rack();rack.drive=0.5;p.pads[1].fx=rack
        var kick=SongNote(tick:0,length:1,key:0,velocity:0.9)
        kick.probability=100
        var snare=SongNote(tick:5,length:1,key:1,velocity:0.6)
        snare.microShiftMS=12;snare.probability=80;snare.ratchets=2
        let c=SongClip(track:tr.id,name:"Beat",position:0,length:16,notes:[kick,snare])
        var song=TrackSong();song.tracks=[tr];song.clips=[c];p.trackSong=song
        XCTAssertTrue(song.valid(in:p))
        let restored=try JSONDecoder().decode(Session.self,from:JSONEncoder().encode(p)).validated()
        let plan=try XCTUnwrap(restored.trackSong).schedule(project:restored)
        let ons=plan.events.filter{!$0.release}
        XCTAssertEqual(ons.count,3);XCTAssertEqual(ons[0].strip,0)
        XCTAssertEqual(ons[1].strip,1);XCTAssertEqual(ons[2].strip,1)
        let framesPerStep:Double = Double(sampleRate)*0.125
        let straight=Int64((framesPerStep*5.0).rounded())
        let swing=Int64((framesPerStep*0.08).rounded())
        XCTAssertEqual(ons[1].frame,straight+swing+529)
        XCTAssertEqual(ons[1].chancePlusOne,81);XCTAssertEqual(ons[1].velocity,0.6,accuracy:0.001)
        XCTAssertEqual(restored.pads[1].fx?.drive,0.5)
        XCTAssertEqual(SoundEngine.native(restored.pads[1],in:restored,number:1).busPlusOne,1)
        XCTAssertEqual(SoundEngine.native(restored.pads[0],in:restored,number:0).choke,
                       SoundEngine.native(restored.pads[1],in:restored,number:1).choke)
        var duplicate=SongTrack(name:"Collision",kind:.oneShot,strip:1)
        duplicate.name="Collision"
        song.tracks.append(duplicate)
        XCTAssertFalse(song.valid(in:p))
    }

    func testRackAuditionAndPatternReachMasterWithoutSolo() throws {
        var p=Session()
        p.tempo=120;p.outputLevel=1
        let asset=Sample(id:UUID(),name:"Audition",file:"test.wav",frames:4096,peaks:[0.4],attacks:[],cuts:[0,4096])
        p.samples=[asset]
        let strips=Array(16..<32)
        var group=MixerGroup(name:"Rack",members:Set(strips));group.volume=0.5
        p.groups=[group]
        var tr=SongTrack(name:"Rack",kind:.drumRack,strip:16)
        tr.rackStrips=strips;tr.rackBus=group.id
        p.pads[16]=Pad(sample:asset.id,level:0.5)
        p.pads[31]=Pad(sample:asset.id,level:0.75)
        // Simulate an old hidden, unallocated strip with a stale solo flag.
        p.pads[63].solo=true
        let n=SongNote(tick:0,length:1,key:15,velocity:0.8)
        let clip=SongClip(track:tr.id,name:"Pattern",position:0,length:16,notes:[n])
        var song=TrackSong();song.tracks=[tr];song.clips=[clip];p.trackSong=song
        XCTAssertTrue(song.valid(in:p))
        XCTAssertFalse(p.hasMixerSolo);XCTAssertTrue(p.audible(31))
        XCTAssertFalse(SoundEngine.native(p.pads[63],in:p,number:63).solo)
        let core=try XCTUnwrap(cr_create())
        defer{cr_destroy(core)}
        let source=Array(repeating:Float(0.4),count:8192)
        XCTAssertTrue(source.withUnsafeBufferPointer{cr_load(core,0,$0.baseAddress,4096)})
        SoundEngine.configure(core,project:p,pattern:0)
        var left=Array(repeating:Float(0),count:1024),right=left
        func render() {
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    cr_render(core,l.baseAddress,r.baseAddress,1024)
                }
            }
        }
        let first=SongNote(tick:0,length:1,key:0,velocity:0.8)
        let hit=try song.nativeEvent(note:first,track:tr,project:p,token:-2)
        XCTAssertEqual(hit.strip,16)
        XCTAssertTrue(cr_track_hit(core,hit));render()
        XCTAssertEqual(left[64],0.08,accuracy:0.0001)
        XCTAssertEqual(right[64],0.08,accuracy:0.0001)
        for _ in 0..<5{render()}
        let last=try song.nativeEvent(note:n,track:tr,project:p,token:-3)
        XCTAssertEqual(last.strip,31)
        XCTAssertTrue(cr_track_hit(core,last));render()
        XCTAssertEqual(left[64],0.12,accuracy:0.0001)
        for _ in 0..<5{render()}
        let plan=try song.schedule(project:p,launch:[clip.id])
        XCTAssertTrue(plan.loop)
        XCTAssertTrue(plan.events.withUnsafeBufferPointer{cr_timeline_set(core,$0.baseAddress,Int32($0.count),plan.frames,plan.loop)})
        XCTAssertTrue(cr_timeline_play(core));render()
        XCTAssertEqual(left[64],0.12,accuracy:0.0001)
        group.mute=true;p.groups=[group]
        XCTAssertTrue(SoundEngine.syncGroup(core,slot:0,group:group,project:p,reset:false))
        render()
        XCTAssertEqual(left.map{abs($0)}.max() ?? 1,0,accuracy:0.0001)
    }

    func testDrumRackAllocationAndDeletion() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:root)}
        let studio=Studio(folder:root,trackFirst:true);await studio.open()
        defer{studio.suspend()}
        let rackID=try XCTUnwrap(studio.addSongTrack(.drumRack))
        let tr=try XCTUnwrap(studio.song.track(rackID))
        XCTAssertEqual(tr.renderStrips.count,16)
        XCTAssertEqual(tr.renderStrip(0),tr.strip)
        XCTAssertEqual(studio.session.groups?.first?.members,Set(tr.renderStrips))
        let other=try XCTUnwrap(studio.addSongTrack(.instrument))
        XCTAssertFalse(tr.renderStrips.contains(try XCTUnwrap(studio.song.track(other)).strip))
        let clip=try XCTUnwrap(studio.createSongClip(track:rackID,length:16))
        XCTAssertNotNil(studio.toggleSongNote(clip:clip,key:15,tick:4))
        XCTAssertTrue(studio.song.valid(in:studio.session))
        let otherTrack=try XCTUnwrap(studio.song.track(other))
        studio.mixPad(otherTrack.strip,\.solo,true)
        XCTAssertTrue(studio.session.hasMixerSolo)
        XCTAssertFalse(studio.session.audible(tr.strip))
        studio.clearMixerSolos()
        XCTAssertFalse(studio.session.hasMixerSolo)
        XCTAssertTrue(studio.session.audible(tr.strip))
        studio.mixPad(otherTrack.strip,\.solo,true)
        studio.deleteSongTrack(other)
        XCTAssertFalse(studio.session.hasMixerSolo)
        XCTAssertTrue(studio.session.audible(tr.strip))
        studio.deleteSongTrack(rackID)
        XCTAssertTrue(studio.song.valid(in:studio.session))
        XCTAssertTrue((studio.session.groups ?? []).isEmpty)
    }

    func testNoteDeskAndEventInspectorLandscape() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:root)}
        let studio=Studio(folder:root,trackFirst:true);await studio.open()
        defer{studio.suspend()}
        let id=try XCTUnwrap(studio.addSongTrack(.instrument))
        let clipID=try XCTUnwrap(studio.createSongClip(track:id,length:16))
        let noteID=try XCTUnwrap(studio.toggleSongNote(clip:clipID,key:60,tick:0,length:2,velocity:0.6,probability:50))
        studio.editSongNote(clip:clipID,note:noteID,length:6,velocity:0.42,probability:25)
        let track=try XCTUnwrap(studio.song.track(id)),clip=try XCTUnwrap(studio.song.clip(clipID))
        XCTAssertEqual(clip.notes.first?.length,6)
        XCTAssertEqual(clip.notes.first?.chancePercent,25)
        let window=UIWindow(frame:CGRect(x:0,y:0,width:820,height:315))
        let host=UIHostingController(rootView:SongNoteDesk(studio:studio,track:track,clip:clip,focus:PatternFocus(clipID:clipID,kind:track.kind)).preferredColorScheme(.dark))
        window.rootViewController=host;window.isHidden=false
        defer{window.isHidden=true}
        for size in [CGSize(width:580,height:260),CGSize(width:820,height:315),CGSize(width:1194,height:680)] {
            window.frame=CGRect(origin:.zero,size:size);host.view.frame=window.bounds
            window.layoutIfNeeded()
            try await Task.sleep(for:.milliseconds(150))
            let renderer=UIGraphicsImageRenderer(bounds:host.view.bounds)
            let attachment=XCTAttachment(image:renderer.image{_ in host.view.drawHierarchy(in:host.view.bounds,afterScreenUpdates:true)})
            attachment.name="Event controls-"+String(Int(size.width))
            attachment.lifetime = .keepAlways;add(attachment)
        }
        studio.deleteSongNote(clip:clipID,note:noteID)
        XCTAssertEqual(studio.song.clip(clipID)?.notes.count,0)
    }
    func testPerEventLengthVelocityProbabilityAndLegacyTail() throws {
        var project=Session()
        let asset=Sample(id:UUID(),name:"Test",file:"test.wav",frames:44100,peaks:[0.3],attacks:[],cuts:[0,44100])
        project.samples=[asset]
        let tr=SongTrack(name:"Kick",kind:.oneShot,strip:0)
        let n=SongNote(tick:2,length:1,key:0,velocity:0.8,region:SongSampleRegion(asset:asset.id,start:0,end:asset.frames))
        let other=SongNote(tick:8,length:1,key:0,region:n.region)
        let clip=SongClip(track:tr.id,name:"Beat",position:0,length:16,notes:[n,other])
        var song=TrackSong(tracks:[tr],clips:[clip])
        project.pads[0]=Pad(sample:asset.id)
        project.trackSong=song
        let old=try song.schedule(project:project)
        XCTAssertTrue(old.events.contains{$0.token==1 && $0.release && $0.frame==old.frames})
        try song.editNote(clip:clip.id,note:n.id,length:3,velocity:0.37,probability:42)
        project.trackSong=song
        let restored=try JSONDecoder().decode(Session.self,from:JSONEncoder().encode(project)).validated()
        let saved=try XCTUnwrap(restored.trackSong?.clip(clip.id)?.notes.first)
        XCTAssertEqual(saved.length,3);XCTAssertEqual(saved.velocity,0.37)
        XCTAssertEqual(saved.chancePercent,42);XCTAssertEqual(saved.gateSample,true)
        XCTAssertNil(restored.trackSong?.clip(clip.id)?.notes.last?.probability)
        let plan=try song.schedule(project:restored)
        let on=try XCTUnwrap(plan.events.first{$0.token==1 && !$0.release})
        let off=try XCTUnwrap(plan.events.first{$0.token==1 && $0.release})
        XCTAssertEqual(on.chancePlusOne,43);XCTAssertEqual(on.velocity,0.37,accuracy:0.001)
        XCTAssertEqual(off.frame,Int64((5*Double(sampleRate)*60/(4*project.tempo)).rounded()))
        try song.editNote(clip:clip.id,note:n.id,length:99,velocity:2,probability:-5)
        XCTAssertEqual(song.clip(clip.id)?.notes.first?.length,14)
        XCTAssertEqual(song.clip(clip.id)?.notes.first?.chancePercent,0)
        try song.editNote(clip:clip.id,note:n.id,gateSample:false)
        XCTAssertEqual(song.clip(clip.id)?.notes.first?.gateSample,false)
        let decoded=try JSONDecoder().decode(SongNote.self,from:Data(#"{"id":"ABCD0000-0000-0000-0000-000000000001","tick":0,"length":2,"key":60,"velocity":0.8}"#.utf8))
        XCTAssertEqual(decoded.chancePercent,100);XCTAssertNil(decoded.gateSample)
    }
    func testOneShotEditsPreserveTimingAndOtherSamples() throws {
        var project=Session();project.tempo=120
        let sample=Sample(id:UUID(),name:"Hit",file:"hit.wav",frames:44100,peaks:[0.4],attacks:[0,44100],cuts:[0,44100])
        let other=Sample(id:UUID(),name:"Other",file:"other.wav",frames:44100,peaks:[0.4],attacks:[0,44100],cuts:[0,44100])
        project.samples=[sample,other]
        let tr=SongTrack(name:"Sampler",kind:.oneShot,strip:0)
        let separate=SongTrack(name:"Other",kind:.oneShot,strip:1)
        let original=SongSampleRegion(asset:sample.id,start:0,end:44100)
        let different=SongSampleRegion(asset:other.id,start:0,end:44100)
        let a=SongNote(tick:0,length:2,key:0,velocity:0.6,region:original)
        let b=SongNote(tick:4,length:3,key:0,region:different)
        let c=SongClip(track:tr.id,name:"First",position:0,length:16,notes:[a,b])
        let d=SongClip(track:separate.id,name:"Separate",position:0,length:16,notes:[a])
        var song=TrackSong(tracks:[tr,separate],clips:[c,d])
        let before=try song.schedule(project:project)
        var edited=original;edited.start=100;edited.reverse=true;edited.stretch=true;edited.stretchPercent=150;edited.pitch=3
        try song.setOneShotRegion(track:tr.id,region:edited)
        XCTAssertEqual(song.clip(c.id)?.notes.first?.id,a.id)
        XCTAssertEqual(song.clip(c.id)?.notes.first?.region,edited)
        XCTAssertEqual(song.clip(c.id)?.notes.last?.region,different)
        XCTAssertEqual(song.clip(d.id)?.notes.first?.region,original)
        let after=try song.schedule(project:project)
        XCTAssertEqual(before.events.map(\.frame),after.events.map(\.frame))
        XCTAssertEqual(before.events.map(\.token),after.events.map(\.token))
        let hit=try XCTUnwrap(after.events.first{!$0.release && $0.strip==0})
        XCTAssertTrue(hit.reverse);XCTAssertTrue(hit.stretch)
        XCTAssertEqual(hit.durationRatio,1.5)
        XCTAssertEqual(hit.semitones,3)
        XCTAssertTrue(after.needsStretchPreparation)
    }

    func testClipChopFitAndIndependentRegions() throws {
        var p=Session();p.tempo=120
        var source=Sample(id:UUID(),name:"Disco",file:"disco.wav",frames:176400,peaks:[0.4],attacks:[0,22050,44100,176400],cuts:[22050,44100,176400])
        var options=ChopOptions()
        options.voices=[ChopVoice(),ChopVoice()]
        options.voices[0].fit = .bar
        options.voices[0].pitch = 3
        source.chopOptions=options;p.samples=[source]
        let t=SongTrack(name:"Chops",kind:.chops,strip:0)
        p.pads[0]=Pad(sample:source.id,slice:0,level:0.5,chopRegion:source.region(0))
        var song=TrackSong();song.tracks=[t]
        let original=try XCTUnwrap(source.songRegion(0))
        XCTAssertEqual(original.start,22050);XCTAssertEqual(original.end,44100)
        XCTAssertEqual(original.pitch,3);XCTAssertEqual(original.timing,.bar)
        let n=SongNote(tick:0,length:16,key:0,region:original)
        let first=SongClip(track:t.id,name:"First",position:0,length:16,notes:[n])
        let other=SongClip(track:t.id,name:"Other",position:16,length:16,notes:[n])
        song.clips=[first,other]
        var adjusted=original;adjusted.start=24000;adjusted.end=40000;adjusted.pitch=0;adjusted.fit = .clip
        try song.setChop(clip:first.id,key:0,region:adjusted)
        XCTAssertEqual(song.clip(first.id)?.region(for:0),adjusted)
        XCTAssertEqual(song.clip(other.id)?.notes.first?.region,original)
        XCTAssertEqual(song.clip(first.id)?.notes.first?.length,16)
        let launch=try song.schedule(project:p,launch:[first.id])
        let on=try XCTUnwrap(launch.events.first{!$0.release})
        XCTAssertEqual(on.start,24000);XCTAssertEqual(on.end,40000)
        XCTAssertEqual(on.fitFrames,88200);XCTAssertTrue(on.stretch)
        XCTAssertEqual(launch.events.last?.frame,88200)
        var fixed=adjusted;fixed.fit = .twoBeats
        try song.setChop(clip:first.id,key:0,region:fixed)
        let short=try song.schedule(project:p,launch:[first.id])
        XCTAssertEqual(short.events.first?.fitFrames,44100)
        XCTAssertEqual(song.clip(first.id)?.notes.first?.length,8)
        var unused=SongClip(track:t.id,name:"New",position:nil,length:32)
        song.clips.append(unused)
        try song.setChop(clip:unused.id,key:0,region:adjusted,addAtStart:true)
        unused=try XCTUnwrap(song.clip(unused.id))
        XCTAssertEqual(unused.notes.first?.length,32)
        XCTAssertEqual(try song.schedule(project:p,launch:[unused.id]).events.first?.fitFrames,176400)
        p.trackSong=song
        let restored=try JSONDecoder().decode(Session.self,from:JSONEncoder().encode(p)).validated()
        XCTAssertEqual(restored.trackSong?.clip(first.id)?.region(for:0),fixed)
        XCTAssertEqual(restored.trackSong?.clip(other.id)?.notes.first?.region,original)
        XCTAssertEqual(restored.samples.first?.cuts,source.cuts)
    }

    func testLiveClipChopEditQueuesNextLoop() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:root)}
        let studio=Studio(folder:root,trackFirst:true);await studio.open()
        defer{studio.suspend()}
        let url=root.appendingPathComponent("Test tone.wav")
        // Write a complete PCM WAV fixture atomically. AVAudioFile(forWriting:)
        // may leave its RIFF lengths unfinalized until the writer is released.
        // Do not import a recording that still has a live file writer.
        let frames=22050,channels=2,bits=16
        let bytes=frames*channels*(bits/8)
        var wav=Data()
        func fourCC(_ name:String){wav.append(contentsOf:name.utf8)}
        func u16(_ value:UInt16){
            var little=value.littleEndian
            withUnsafeBytes(of:&little){wav.append(contentsOf:$0)}
        }
        func u32(_ value:UInt32){
            var little=value.littleEndian
            withUnsafeBytes(of:&little){wav.append(contentsOf:$0)}
        }
        fourCC("RIFF");u32(UInt32(36+bytes));fourCC("WAVE")
        fourCC("fmt ");u32(16);u16(1);u16(UInt16(channels))
        u32(UInt32(sampleRate));u32(UInt32(sampleRate*channels*(bits/8)))
        u16(UInt16(channels*(bits/8)));u16(UInt16(bits))
        fourCC("data");u32(UInt32(bytes))
        for i in 0..<frames {
            let value=Int16((0.2*32767*sin(Double(i)*440*2*Double.pi/Double(sampleRate))).rounded())
            u16(UInt16(bitPattern:value));u16(UInt16(bitPattern:value))
        }
        try wav.write(to:url,options:.atomic)
        XCTAssertEqual(try SampleIO.read(url,budget:frames).frames,frames,"The import fixture must contain a finalized WAV")
        let id=try XCTUnwrap(studio.addSongTrack(.chops))
        await studio.importSongSample(url,to:id)
        XCTAssertNil(studio.message,"Sample import must succeed before testing live edits")
        let tr=try XCTUnwrap(studio.song.track(id))
        let asset=try XCTUnwrap(studio.session.pads[tr.strip].sample,studio.message ?? "Imported sample must be assigned to its track")
        XCTAssertEqual(studio.session.samples.first(where:{$0.id==asset})?.frames,frames)
        let clipID=try XCTUnwrap(studio.createSongClip(track:id,length:16,library:true))
        let noteID=try XCTUnwrap(studio.toggleSongNote(clip:clipID,key:0,tick:0),studio.message ?? "Chop note creation must succeed")
        let region=try XCTUnwrap(studio.song.clip(clipID)?.notes.first(where:{$0.id==noteID})?.region)
        XCTAssertEqual(region.asset,asset)
        studio.playTrackSong(launch:[clipID])
        for _ in 0..<100 {
            if studio.jamPlayback && cr_timeline_frame(studio.sound.core)>=0 {break}
            try await Task.sleep(for:.milliseconds(50))
        }
        XCTAssertTrue(studio.jamPlayback)
        XCTAssertGreaterThanOrEqual(cr_timeline_frame(studio.sound.core),0)
        var adjusted=region;adjusted.start=1024;adjusted.end=18000;adjusted.fit = .clip
        studio.editClipChop(clipID,key:0,region:adjusted)
        try await Task.sleep(for:.milliseconds(180))
        for _ in 0..<100 {
            if !studio.preparingStretch && !cr_timeline_pending(studio.sound.core){break}
            try await Task.sleep(for:.milliseconds(50))
        }
        XCTAssertTrue(studio.playing)
        XCTAssertFalse(studio.preparingStretch,"HQ preparation must complete")
        XCTAssertFalse(cr_timeline_pending(studio.sound.core),"The prepared loop must be consumed at its musical boundary")
        XCTAssertNil(studio.message,"The live HQ edit must not report an audio preparation failure")
        XCTAssertEqual(studio.song.clip(clipID)?.notes.first?.region,adjusted)
        XCTAssertEqual(studio.song.clip(clipID)?.notes.first?.length,16)
        let future=try XCTUnwrap(studio.makeSongNote(track:tr,key:0,tick:8,length:1,velocity:0.8,clip:studio.song.clip(clipID)))
        XCTAssertEqual(future.region,adjusted);XCTAssertEqual(future.length,8)
        studio.stopTrackSong()
        XCTAssertFalse(studio.playing)
    }

    func testIndependentTrackSongAndClipEdits() throws {
        var project=Session();var song=TrackSong()
        for n in 0..<9 {
            let tr=SongTrack(name:"Instrument "+String(n),kind:.instrument,strip:n)
            song.tracks.append(tr);project.pads[n]=Pad(synth:SynthSettings(),synthNote:60,level:0.3,gate:true)
            song.clips.append(SongClip(track:tr.id,name:"Notes",position:n*4,length:16,notes:[SongNote(tick:0,length:8,key:60+n)]))
        }
        let original=song.clips[0].id
        let copy=try song.duplicate(original)
        XCTAssertThrowsError(try song.move(copy,to:0))
        try song.move(copy,to:32)
        let right=try song.split(copy,at:4)
        XCTAssertEqual(song.clip(right)?.notes.first?.length,4)
        XCTAssertEqual(song.clip(original)?.notes.first?.length,8)
        project.trackSong=song
        let reopened=try JSONDecoder().decode(Session.self,from:JSONEncoder().encode(project)).validated()
        let plan=try XCTUnwrap(reopened.trackSong).schedule(project:reopened)
        XCTAssertEqual(reopened.trackSong?.tracks.count,9)
        XCTAssertTrue(plan.events.contains{$0.strip==8})
        XCTAssertTrue(plan.events.contains{$0.strip==0 && $0.frame>0})
        XCTAssertEqual(plan.frames,Int64((Double(plan.ticks)*Double(sampleRate)*60/(4*project.tempo)).rounded()))
    }
    func testTrackClipMoveAndArrangementRoundTrip() throws {
        var p=Session()
        p.tracks=(0..<4).map{BankTrack(name:"Track "+String($0+1),source:.chops)}
        p.sceneNames=["Intro","Groove","Break","Main"];p.arrangement=[0,1,2,3,1]
        p.patterns[0][16].set(3,on:true)
        p.automation=[AutoLane(pattern:0,target:16,control:.cutoff,points:[0:500])]
        try p.copyClip(bank:1,from:0,to:1,move:false)
        XCTAssertTrue(p.patterns[0][16].on(3));XCTAssertTrue(p.patterns[1][16].on(3))
        XCTAssertThrowsError(try p.copyClip(bank:1,from:0,to:1,move:false))
        try p.copyClip(bank:1,from:1,to:2,move:true)
        XCTAssertFalse(p.clipExists(bank:1,scene:1));XCTAssertTrue(p.clipExists(bank:1,scene:2))
        XCTAssertTrue(p.automation?.contains{$0.pattern==2 && $0.target==16} == true)
        let restored=try JSONDecoder().decode(Session.self,from:JSONEncoder().encode(p)).validated()
        XCTAssertEqual(restored.arrangement,p.arrangement);XCTAssertEqual(restored.tracks,p.tracks)
    }
    func testEffectBypassPreservesSettings() throws {
        var project=Session()
        project.rack.enabledEffects=["Saturation","Chorus","Compressor"]
        project.rack.drive=0.7
        project.rack.saturation=SaturationSettings(model:.tape,driveDB:12,tone:0.2,outputDB:-3)
        project.rack.chorus=0.6
        project.rack.setBypass("Saturation",true)
        project.rack.setBypass("Chorus",true)
        var limiter=MasterLimit();limiter.bypassed=true;project.limiter=limiter
        var restored=try JSONDecoder().decode(Session.self,from:JSONEncoder().encode(project)).validated()
        XCTAssertEqual(restored.rack.enabledEffects,project.rack.enabledEffects)
        XCTAssertEqual(restored.rack.saturation,project.rack.saturation)
        XCTAssertEqual(restored.rack.chorus,0.6)
        XCTAssertEqual(restored.rack.native.bypassMask,UInt32(1<<1|1<<8))
        XCTAssertEqual(restored.limiter?.bypassed,true)
        restored.rack.setBypass("Saturation",false)
        XCTAssertEqual(restored.rack.native.bypassMask,UInt32(1<<8))
        XCTAssertEqual(restored.rack.drive,0.7)
    }
    func testModulationAndSaturationRoundTrip() throws {
        var project=Session()
        project.rack.saturation=SaturationSettings(model:.tape,driveDB:12,tone:0.2,outputDB:-3)
        project.rack.drive=0.7
        project.rack.chorus=0.4;project.rack.flanger=0.6
        let restored=try JSONDecoder().decode(Session.self,from:JSONEncoder().encode(project)).validated()
        XCTAssertEqual(restored.rack.saturation,project.rack.saturation)
        XCTAssertEqual(restored.rack.chorus,0.4)
        XCTAssertEqual(restored.rack.flanger,0.6)
        XCTAssertEqual(restored.rack.native.saturation.model,2)
        XCTAssertEqual(restored.rack.native.chorus.mix,0.4,accuracy:0.0001)
        let old=try JSONDecoder().decode(Rack.self,from:Data(#"{"cutoff":18000,"resonance":0,"drive":0.2,"crush":0,"compression":0,"delay":0,"reverb":0}"#.utf8))
        XCTAssertFalse(old.native.saturation.enabled)
        XCTAssertEqual(old.native.chorus.mix,0)
        XCTAssertEqual(old.native.flanger.mix,0)
    }
    func testAdvancedEffectSettingsRestoreAndLegacyProjectsRemainDry() throws {
        var session = Session()
        session.rack.compressor = CompressorSettings(threshold: -24, ratio: 6, attack: 3, release: 240, knee: 9, makeup: 2)
        session.rack.compression = 0.7
        session.pads[3].fx = Rack()
        session.pads[3].fx?.crusher = CrusherSettings(bits: 7, rate: 8000, drive: 4, cutoff: 6000)
        session.pads[3].fx?.crush = 0.6
        session.rack.room = ReverbSettings(decay: 3, preDelay: 42, size: 0.8, damping: 4000, lowCut: 200, width: 0.6)
        session.rack.reverb = 0.2
        session.rack.filterHighPass = true; session.rack.filterSlope = 48
        let data = try JSONEncoder().encode(session)
        let restored = try JSONDecoder().decode(Session.self, from: data).validated()
        XCTAssertEqual(restored.rack.compressor, session.rack.compressor)
        XCTAssertEqual(restored.rack.room, session.rack.room)
        XCTAssertEqual(restored.pads[3].fx?.crusher, session.pads[3].fx?.crusher)
        XCTAssertEqual(restored.rack.native.compressor.attackMS, 3)
        XCTAssertEqual(restored.rack.native.room.preDelayMS, 42)
        XCTAssertTrue(restored.rack.native.filterHighPass)
        XCTAssertEqual(restored.rack.native.filterSlope, 48)
        XCTAssertEqual(restored.pads[3].fx?.native.crusher.rate, 8000)
        let legacyData = Data(#"{"cutoff":18000,"resonance":0,"drive":0,"crush":0.4,"compression":0.2,"delay":0,"reverb":0.3}"#.utf8)
        let legacy = try JSONDecoder().decode(Rack.self, from: legacyData)
        XCTAssertNil(legacy.compressor); XCTAssertNil(legacy.crusher); XCTAssertNil(legacy.room)
        XCTAssertFalse(legacy.native.filterHighPass)
        XCTAssertEqual(legacy.native.filterSlope, 0)
        XCTAssertFalse(legacy.native.compressor.enabled)
        XCTAssertFalse(legacy.native.crusher.enabled)
        XCTAssertFalse(legacy.native.room.enabled)
        var invalid = restored; invalid.rack.filterSlope = 11
        XCTAssertThrowsError(try invalid.validated())
        invalid = restored; invalid.rack.room?.decay = -1
        XCTAssertThrowsError(try invalid.validated())
    }

    func testParametricEQRecallComparisonAndLegacyDefaults() throws {
        var session = Session()
        var rack = Rack(), settings = EQSettings()
        settings.bands[1] = EQBand(hz: 312, q: 2.2, shape: .lowShelf)
        settings.highPassSlope = 48; settings.lowPassSlope = 18; settings.trim = -1.5
        rack.highPassOn = true; rack.lowPassOn = true; rack.bands = [0, 4, 0, 0]
        rack.eqSettings = settings; rack.compareEQ()
        settings.bypass = true; rack.eqSettings = settings
        rack.compression = 0.4; session.rack = rack
        let data = try JSONEncoder().encode(session)
        var recalled = try JSONDecoder().decode(Session.self, from: data).validated().rack
        XCTAssertTrue(recalled.native.equalizer.bypass)
        recalled.compareEQ()
        XCTAssertFalse(recalled.native.equalizer.bypass)
        XCTAssertEqual(recalled.native.equalizer.bands.1.hz, 312)
        XCTAssertEqual(recalled.native.equalizer.highPassSlope, 48)
        XCTAssertEqual(recalled.native.equalizer.lowPassSlope, 18)
        XCTAssertEqual(recalled.compression, 0.4)
        XCTAssertEqual(Rack().equalizer.highPassSlope, 12)
        session.rack.eqSettings?.bands = []
        XCTAssertThrowsError(try session.validated())
    }

    func testEffectOrderPersistsPerRackAndPreservesSettings() throws {
        var rack = Rack()
        rack.enabledEffects = [RackEffect.compression.rawValue, RackEffect.drive.rawValue, RackEffect.graphic.rawValue]
        rack.compression = 0.7; rack.drive = 0.4
        rack.setBypass(RackEffect.drive.rawValue, true)
        XCTAssertEqual(rack.activeEffects, [.compression, .drive, .graphic])
        XCTAssertEqual(rack.packedEffectOrder, 0)
        rack.reorderActiveEffects([.graphic, .drive, .compression])
        XCTAssertEqual(rack.activeEffects, [.graphic, .drive, .compression])
        XCTAssertEqual(rack.compression, 0.7)
        XCTAssertTrue(rack.isBypassed(RackEffect.drive.rawValue))
        XCTAssertNotEqual(rack.packedEffectOrder, 0)
        let encoded = try JSONEncoder().encode(rack)
        let decoded = try JSONDecoder().decode(Rack.self, from: encoded)
        XCTAssertEqual(decoded.activeEffects, rack.activeEffects)
        XCTAssertEqual(decoded.native.effectOrder, rack.native.effectOrder)
        XCTAssertEqual(decoded.drive, 0.4)
        var other = Rack()
        other.enabledEffects = rack.enabledEffects
        XCTAssertEqual(other.activeEffects, [.compression, .drive, .graphic])
        XCTAssertEqual(other.native.effectOrder, 0)
        rack.reorderActiveEffects([.compression, .compression, .graphic])
        XCTAssertEqual(rack.activeEffects, [.graphic, .drive, .compression])
    }

    func testSharedEffectsDisplayChoices() {
        XCTAssertEqual(FXDisplayMode.choices(for:.graphic),[.spectrum])
        XCTAssertEqual(FXDisplayMode.choices(for:.cutoff),[.spectrum])
        XCTAssertEqual(FXDisplayMode.choices(for:.shape),[.waveform,.spectrum])
        XCTAssertEqual(FXDisplayMode.choices(for:.drive),[.spectrum,.waveform,.curve])
        XCTAssertEqual(FXDisplayMode.choices(for:.crush),[.spectrum,.waveform,.curve])
        XCTAssertEqual(FXDisplayMode.choices(for:.delay),[.spectrum,.waveform])
    }

    func testMasteringControlsAndLiveWaveformCaptures() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let studio = Studio(folder: root); await studio.open()
        defer { studio.suspend() }
        var rack = Rack()
        rack.compressor = CompressorSettings(); rack.compression = 1
        rack.crusher = CrusherSettings(); rack.crush = 0.4
        rack.room = ReverbSettings(); rack.reverb = 0.15
        rack.bands = [3, -3, 1, 2]
        rack.cutoff = 600; rack.filterHighPass = true; rack.filterSlope = 24
        var eq = EQSettings(); eq.highPassSlope = 24; eq.lowPassSlope = 48
        rack.eqSettings = eq; rack.highPassOn = true; rack.highPassHz = 38
        rack.lowPassOn = true; rack.lowPassHz = 15800
        rack.enabledEffects = [RackEffect.graphic.rawValue, RackEffect.compression.rawValue, RackEffect.crush.rawValue, RackEffect.reverb.rawValue, RackEffect.cutoff.rawValue]
        studio.setMasterRack(rack); studio.setLimiter(MasterLimit())
        var filterRack = Rack()
        filterRack.enabledEffects = [RackEffect.cutoff.rawValue]
        var filter = DualFilterSettings()
        filter.highOn = true; filter.highSlope = 12
        filter.lowOn = true; filter.lowSlope = 24
        filterRack.dualFilter = filter
        studio.setPadRack(0, filterRack)
        var bus=MixerGroup(name:"FX test bus",members:[0])
        bus.fx=rack;studio.setGroup(bus)
        studio.transport()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 820, height: 315))
        defer { window.isHidden = true }
        for size in [CGSize(width: 580, height: 260), CGSize(width: 820, height: 315), CGSize(width: 1194, height: 680)] {
            // Track and bus FX must receive the same selected-effect desk
            // as the master, with no outer scrolling editor.
            let inline = UIHostingController(rootView:
                EffectsView(studio:studio,pad:0,initialEffect:.cutoff).padding(4).preferredColorScheme(.dark))
            window.frame = CGRect(origin: .zero, size: size); window.rootViewController = inline; window.isHidden = false
            inline.view.frame = window.bounds; window.layoutIfNeeded()
            try await Task.sleep(nanoseconds: 150_000_000)
            let inlineAttachment = XCTAttachment(image: UIGraphicsImageRenderer(bounds: inline.view.bounds).image { _ in
                inline.view.drawHierarchy(in: inline.view.bounds, afterScreenUpdates: true)
            })
            inlineAttachment.name = "Track-FX-Filter-\(Int(size.width))"
            inlineAttachment.lifetime = .keepAlways; add(inlineAttachment)
            for effect in [RackEffect.graphic,.compression,.reverb] {
                let busHost=UIHostingController(rootView:EffectsView(studio:studio,busID:bus.id,initialEffect:effect).preferredColorScheme(.dark))
                window.rootViewController=busHost;busHost.view.frame=window.bounds;window.layoutIfNeeded()
                try await Task.sleep(for:.milliseconds(200))
                let attachment=XCTAttachment(image:UIGraphicsImageRenderer(bounds:busHost.view.bounds).image{_ in
                    busHost.view.drawHierarchy(in:busHost.view.bounds,afterScreenUpdates:true)
                })
                attachment.name="Bus-FX-\(effect.title)-\(Int(size.width))"
                attachment.lifetime = .keepAlways;add(attachment)
            }
            for index in 0..<6 {
                let effect = [RackEffect.graphic, .compression, .crush, .reverb, .graphic, .cutoff][index]
                let host = UIHostingController(rootView: EffectsView(studio:studio,initialEffect:effect,initialLimiter:index==4).preferredColorScheme(.dark))
                window.frame = CGRect(origin: .zero, size: size); window.rootViewController = host; window.isHidden = false
                host.view.frame = window.bounds; window.layoutIfNeeded()
                try await Task.sleep(nanoseconds: 500_000_000)
                host.view.layoutIfNeeded()
                var bins = Array(repeating: CRWaveBin(), count: 192)
                XCTAssertGreaterThan(cr_scope_read(studio.sound.core, 64, Int32(index == 4 ? 7 : effect.scopeStage), &bins, 192), 0, "Live display must survive an effect view change")
                var spectrum = Array(repeating: CRSpectrumBin(), count: 240)
                XCTAssertTrue(cr_spectrum_read(studio.sound.core, 64, Int32(index == 4 ? 7 : effect.scopeStage), &spectrum, 240))
                let renderer = UIGraphicsImageRenderer(bounds: host.view.bounds)
                let image = renderer.image { _ in host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true) }
                let attachment = XCTAttachment(image: image)
                attachment.name = "Master-\(index == 4 ? "Limiter" : effect.title)-\(Int(size.width))"
                attachment.lifetime = .keepAlways; add(attachment)
                if index == 1 {
                    var adjusted = rack
                    adjusted.compressor = CompressorSettings(threshold: -30, ratio: 8, attack: 10, release: 120, knee: 18, makeup: 3)
                    studio.setMasterRack(adjusted)
                    try await Task.sleep(nanoseconds: 250_000_000)
                    host.view.layoutIfNeeded()
                    let updated = XCTAttachment(image: renderer.image { _ in host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true) })
                    updated.name = "Master-Compressor-Adjusted-\(Int(size.width))"
                    updated.lifetime = .keepAlways; add(updated)
                    studio.setMasterRack(rack)
                }
            }
        }
    }

    func testSequencerMapsPatternTimeToRepeatingTracksAndPersistsEdits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let studio = Studio(folder: root); await studio.open()
        studio.clock(pattern: 1); studio.setBeats(7); studio.pad = 0
        studio.setLaneBeats(3); studio.setTrackTiming(interval: 2, gate: 1)
        studio.clearLane()
        XCTAssertEqual(studio.session.sequencerStep(pattern: 1, pad: 0, tick: 2), 1)
        XCTAssertEqual(studio.session.sequencerStep(pattern: 1, pad: 0, tick: 14), 1)
        XCTAssertEqual(studio.session.sequencerStep(pattern: 1, pad: 0, tick: 26), 1)
        XCTAssertNil(studio.session.sequencerStep(pattern: 1, pad: 0, tick: 13))
        for tick in [-1, 28, 128] { XCTAssertNil(studio.session.sequencerStep(pattern: 1, pad: 0, tick: tick)) }
        XCTAssertNil(studio.session.sequencerStep(pattern: 4, pad: 0, tick: 0))
        XCTAssertNil(studio.session.sequencerStep(pattern: 1, pad: 64, tick: 0))
        let step = try XCTUnwrap(studio.session.sequencerStep(pattern: 1, pad: 0, tick: 26))
        let detail = StepDetail(velocity: 79, chance: 33, repeats: 3)
        studio.editHit(pattern: 1, pad: 0, step: step, detail: detail)
        studio.suspend()
        let restored = Studio(folder: root); await restored.open()
        let lane = restored.session.patterns[1][0]
        XCTAssertTrue(lane.on(1)); XCTAssertEqual(lane.details?[1], detail)
        XCTAssertEqual(lane.interval, 2); XCTAssertEqual(lane.gate, 1); XCTAssertEqual(lane.beats, 3)
        restored.clock(pattern: 1); restored.pad = 0; restored.toggleStep(1)
        XCTAssertFalse(restored.session.patterns[1][0].on(1))
        XCTAssertNil(restored.session.patterns[1][0].details?[1])
        restored.suspend()
    }

    func testTrackLabelPreviewsAssignedSoundDuringOverdub() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let studio = Studio(folder: root)
        await studio.open()
        defer { studio.suspend() }
        studio.clock(pattern: 1)
        studio.pad = 1
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 850, height: 380))
        let host = UIHostingController(rootView: StepEditor(studio: studio, landscape: true))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(250))

        func previewControl(in view: UIView) -> TriggerControl? {
            if let control = view as? TriggerControl, control.accessibilityLabel?.hasPrefix("Preview A01,") == true {
                return control
            }
            for child in view.subviews {
                if let found = previewControl(in: child) { return found }
            }
            return nil
        }
        let control = try XCTUnwrap(previewControl(in: host.view))
        let core = studio.sound.core
        cr_monitor_peaks(core, true)
        studio.overdub = true
        studio.transport()
        let original = studio.session.patterns[1][0].pages
        XCTAssertTrue(control.accessibilityActivate())
        XCTAssertEqual(studio.pad, 0)
        var peak: Float = 0
        for _ in 0..<100 {
            peak = cr_channel_peak(core, 0).left
            if peak > 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertGreaterThan(peak, 0)
        XCTAssertEqual(studio.session.patterns[1][0].pages, original)
    }

    func testSequencerLandscapeLayoutsAndCaptureWorkspaces() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let studio = Studio(folder: root); await studio.open()
        defer { studio.suspend() }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 932, height: 430))
        defer { window.isHidden = true }
        for size in [CGSize(width: 667, height: 375), CGSize(width: 932, height: 430), CGSize(width: 1194, height: 834)] {
            let host = UIHostingController(rootView: Console(studio: studio, initialPage: .steps).preferredColorScheme(.dark))
            window.frame = CGRect(origin: .zero, size: size)
            window.rootViewController = host; window.isHidden = false
            host.view.frame = window.bounds; window.setNeedsLayout(); window.layoutIfNeeded()
            try await Task.sleep(nanoseconds: 250_000_000)
            host.view.layoutIfNeeded()
            let available = host.view.safeAreaLayoutGuide.layoutFrame.width - 12
            let layout = SequencerLayout(width: available)
            let gridWidth = available - (layout.inspector ? 256 : 0)
            let cellWidth = (gridWidth - 12 - layout.labelWidth - layout.gap * CGFloat(layout.columns)) / CGFloat(layout.columns)
            XCTAssertGreaterThanOrEqual(cellWidth, 44)
            // Insets vary between simulator families, including when the test window is resized.
            if size.width == 667 { XCTAssertEqual(layout.columns, 8) }
            if size.width == 1194 { XCTAssertEqual(layout.columns, 16) }
            let renderer = UIGraphicsImageRenderer(bounds: host.view.bounds)
            let snapshot = renderer.image { _ in host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true) }
            let attachment = XCTAttachment(image: snapshot)
            attachment.name = "Sequencer-\(Int(size.width))x\(Int(size.height))"
            attachment.lifetime = .keepAlways; add(attachment)
        }
        for page in [Page.pads, .chop, .mixer, .fx] {
            let host = UIHostingController(rootView: Console(studio: studio, initialPage: page).preferredColorScheme(.dark))
            window.frame = CGRect(x: 0, y: 0, width: 932, height: 430)
            window.rootViewController = host; window.isHidden = false
            host.view.frame = window.bounds; window.layoutIfNeeded()
            try await Task.sleep(nanoseconds: 250_000_000)
            host.view.layoutIfNeeded()
            let renderer = UIGraphicsImageRenderer(bounds: host.view.bounds)
            let attachment = XCTAttachment(image: renderer.image { _ in host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true) })
            attachment.name = page.rawValue + "-932x430"
            attachment.lifetime = .keepAlways; add(attachment)
        }
    }

    func testLandscapeKeepsAllPadTouchTargetsInOneHalf() async throws {
        let studio = Studio()
        let host = UIHostingController(rootView: Console(studio:studio,initialPage:.pads))
        let window = UIWindow(frame:CGRect(x:0,y:0,width:667,height:375))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        func targets(in view: UIView) -> [UIView] {
            if view is UIControl, let label = view.accessibilityLabel, label.hasPrefix("A"), label.contains(", ") { return [view] }
            return view.subviews.flatMap { targets(in:$0) }
        }
        for size in [CGSize(width:667,height:375), CGSize(width:932,height:430), CGSize(width:1024,height:768)] {
            window.frame = CGRect(origin:.zero,size:size)
            host.view.frame = window.bounds
            window.setNeedsLayout(); window.layoutIfNeeded()
            try await Task.sleep(nanoseconds:150_000_000)
            host.view.layoutIfNeeded()
            let frames = targets(in:host.view).map { $0.convert($0.bounds,to:host.view) }
            XCTAssertEqual(frames.count,16)
            let area = frames.reduce(CGRect.null) { $0.union($1) }
            let safe = host.view.safeAreaLayoutGuide.layoutFrame
            XCTAssertTrue(safe.insetBy(dx:-1,dy:-1).contains(area))
            XCTAssertEqual(area.width,(safe.width-28)/2,accuracy:2)
            for frame in frames {
                XCTAssertGreaterThanOrEqual(frame.height,44)
                XCTAssertGreaterThanOrEqual(frame.width,44)
            }
            for (index, frame) in frames.enumerated() {
                for other in frames.dropFirst(index+1) { XCTAssertFalse(frame.intersects(other)) }
            }
        }
    }

    func testGroupAutomationAndOutsideTrimsRestore() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:root)}
        let studio=Studio(folder:root); await studio.open()
        let sample=try XCTUnwrap(studio.sample)
        studio.move(0,to:5);studio.move(sample.count,to:sample.frames-8)
        var drums=MixerGroup(name:"Drums",members:[])
        let emptySaved=await studio.commitBus(drums);XCTAssertTrue(emptySaved)
        var fx=Rack();fx.drive=0.5
        drums.members=[0,1];drums.fx=fx;drums.volume=0.6;drums.solo=true
        let saved=await studio.commitBus(drums);XCTAssertTrue(saved)
        let disk=try JSONDecoder().decode(Session.self,from:Data(contentsOf:root.appendingPathComponent("session.json")))
        XCTAssertEqual(disk.group(0)?.fx?.drive,0.5);XCTAssertEqual(disk.group(1)?.id,drums.id)
        XCTAssertFalse(studio.session.audible(2))
        XCTAssertEqual(studio.session.pads[0].level,0.56,accuracy:0.0001)
        studio.point(0,.pan,2,-0.5);studio.point(64,.high,16,6)
        studio.point(0,.pan,7,1);studio.point(0,.pan,7,nil)
        studio.suspend()
        let restored=Studio(folder:root); await restored.open()
        XCTAssertTrue(restored.ready)
        XCTAssertEqual(restored.sample?.cuts.first,5);XCTAssertEqual(restored.sample?.cuts.last,sample.frames-8)
        XCTAssertEqual(restored.session.group(1)?.name,"Drums")
        XCTAssertEqual(restored.session.automation?.first(where:{$0.control == .pan})?.points,[2:-0.5])
        XCTAssertEqual(restored.session.automation?.first(where:{$0.control == .high})?.points,[16:6])
        restored.suspend()
    }

    func testPerformanceSwitchAndStarterGroove() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:root)}
        let studio=Studio(folder:root);await studio.open()
        studio.selectSheet(.hipHop)
        let control=try XCTUnwrap(studio.controls.first(where:{$0.hold != nil}))
        let original=studio.performanceValue(control)
        studio.hold(control);XCTAssertEqual(studio.performanceValue(control),try XCTUnwrap(control.hold))
        studio.lift(control);XCTAssertEqual(studio.performanceValue(control),original)
        let before=studio.session.patterns[0][0].pages
        await studio.loadGroove(.hipHop)
        XCTAssertEqual(studio.session.patterns[0][0].pages,before)
        XCTAssertEqual(studio.session.tempo,92);XCTAssertEqual(studio.session.beats(studio.pattern),8)
        XCTAssertTrue(studio.session.patterns[studio.pattern][0].on(6))
        var knob=PerformanceControl("Hat pan",.pan,target:2)
        studio.selectSheet(.custom);studio.saveControls([knob]);studio.turn(knob,0.4)
        knob.minimum = -0.3;knob.maximum = 0.5;knob.fader=true
        studio.turn(knob,1);XCTAssertEqual(studio.session.pads[2].pan,0.5)
        studio.turn(knob,-1);XCTAssertEqual(studio.session.pads[2].pan,-0.3)
        studio.turn(knob,0.4);studio.renamePad(2,"Tin hats")
        knob.hold = -1;studio.saveControls([knob]);studio.hold(knob)
        XCTAssertEqual(studio.performanceValue(knob),-0.3);studio.suspend()
        let restored=Studio(folder:root);await restored.open()
        XCTAssertEqual(restored.sheetType,.custom);XCTAssertEqual(restored.controls.first?.name,"Hat pan")
        XCTAssertEqual(restored.padTitle(2),"Tin hats");XCTAssertEqual(restored.controls.first?.maximum,0.5)
        XCTAssertEqual(restored.session.pads[2].pan,0.4);XCTAssertTrue(restored.heldControls.isEmpty)
        restored.suspend()
    }

    func testGlobalMixerSwitchesIncludeOtherBanksAndBuses() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:root)}
        let studio=Studio(folder:root);await studio.open()
        studio.setGroup(MixerGroup(name:"Drums",members:[0,1]))
        studio.mixPad(1,\.mute,true)
        studio.toggleAllChannels(solo:true)
        XCTAssertTrue(studio.session.allChannelsOn(solo:true))
        XCTAssertTrue(studio.session.pads[1].mute)
        XCTAssertFalse(studio.session.allChannelsOn(solo:false))
        studio.toggleAllChannels(solo:false)
        XCTAssertTrue(studio.session.pads[63].mute)
        XCTAssertEqual(studio.session.group(0)?.mute,true)
        studio.toggleAllChannels(solo:true)
        XCTAssertFalse(studio.session.pads.contains {$0.solo==true})
        XCTAssertEqual(studio.session.group(0)?.solo,false)
        XCTAssertTrue(studio.session.allChannelsOn(solo:false))
        studio.toggleAllChannels(solo:false)
        XCTAssertFalse(studio.session.pads.contains {$0.mute})
        XCTAssertEqual(studio.session.group(0)?.mute,false)
        studio.suspend()
    }

    func testControllerPackets() throws {
        let list=UnsafeMutablePointer<MIDIEventList>.allocate(capacity:1)
        defer {list.deallocate()}
        var packet=MIDIEventListInit(list,._1_0)
        let size=MemoryLayout<MIDIEventList>.size
        var first:UInt32=0x20903c7f
        packet=try XCTUnwrap(MIDIEventListAdd(list,size,packet,10,1,&first))
        let second:[UInt32]=[0x10f80000,0x20b13040,0x20803c01]
        _=try XCTUnwrap(MIDIEventListAdd(list,size,packet,20,second.count,second))
        let result=MIDIController.decode(list,source:-42)
        XCTAssertEqual(result.map {$0.value},[127,64,0])
        XCTAssertEqual(result.map {$0.address.channel},[0,1,0])
        XCTAssertEqual(result.map {$0.address.source},[-42,-42,-42])
    }

    func testControllerInputLearnAndPickup() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:root)}
        let studio=Studio(folder:root);await studio.open()
        func send(_ word:UInt32) {studio.receiveMIDI([MIDIInputEvent(source:17,word:word)!])}
        send(0x20902550)
        XCTAssertEqual(studio.pad,1)
        studio.selectBank(1);send(0x20902500)
        XCTAssertTrue(studio.midiNotes.isEmpty)
        studio.midiLearning=true;studio.midiTarget = .strip(0,.volume)
        send(0x20b03002)
        let before=studio.session.pads[16].level
        send(0x20b03003)
        XCTAssertEqual(studio.session.pads[16].level,before)
        send(0x20b0307f);send(0x20b03040)
        XCTAssertEqual(studio.session.pads[16].level,64.0/127,accuracy:0.0001)
        studio.mixPad(16,\.level,0.1);send(0x20b03048)
        XCTAssertEqual(studio.session.pads[16].level,0.1)
        send(0x20b03000);XCTAssertEqual(studio.session.pads[16].level,0)
        studio.suspend()
        let disk=try JSONDecoder().decode(Session.self,from:Data(contentsOf:root.appendingPathComponent("session.json")))
        XCTAssertEqual(disk.midiMappings?.first?.target,.strip(0,.volume))
    }

    func testPerformLayoutGeometryAndRoundTrip() throws {
        var layout=SurfaceLayout(name:"My live keys")
        var keys=SurfaceControl.make(.keyboard)
        keys.name="Keys";keys.y=1
        layout.controls=[keys]
        var cutoff=SurfaceControl.make(.knob)
        cutoff.name="Sweep";cutoff.primary.parameter = .synthCutoff
        cutoff.primary.minimum=0.8;cutoff.primary.maximum=0.1
        XCTAssertTrue(layout.fits(cutoff))
        cutoff.y=1;XCTAssertFalse(layout.fits(cutoff))
        cutoff=try XCTUnwrap(layout.place(cutoff));layout.controls.append(cutoff)
        XCTAssertTrue(layout.valid)
        XCTAssertEqual(cutoff.primary.fraction(cutoff.primary.value(0.4)),0.4,accuracy:0.0001)
        var session=Session();session.surfaceLayouts=[layout];session.activeSurfaceID=layout.id
        let copy=try JSONDecoder().decode(Session.self,from:JSONEncoder().encode(session)).validated()
        XCTAssertEqual(copy.surfaceLayouts,[layout])
        XCTAssertEqual(copy.activeSurfaceID,layout.id)
    }

    func testPerformMIDITrackIdentityAndMomentaryRestore() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:root)}
        let studio=Studio(folder:root,trackFirst:true);await studio.open()
        defer{studio.suspend()}
        let a=try XCTUnwrap(studio.addSongTrack(.instrument,name:"Bass"))
        let b=try XCTUnwrap(studio.addSongTrack(.instrument,name:"Keys"))
        let track=try XCTUnwrap(studio.song.track(a))
        let other=try XCTUnwrap(studio.song.track(b))
        studio.mixPad(track.strip,\.level,0.5)
        studio.selectSongTrack(b)
        func send(_ word:UInt32){studio.receiveMIDI([MIDIInputEvent(source:17,word:word)!])}
        studio.midiLearning=true;studio.midiTarget = .track(a,.volume)
        send(0x20b03040)
        send(0x20b0307f);send(0x20b03020)
        XCTAssertEqual(studio.session.pads[track.strip].level,32.0/127,accuracy:0.0001)
        XCTAssertEqual(studio.session.pads[other.strip].level,0.35,accuracy:0.0001)
        studio.ensureSurface()
        var layout=try XCTUnwrap(studio.activeSurface)
        var hold=SurfaceControl.make(.momentary);hold.name="Mute Bass"
        hold.primary=SurfaceBinding(target:.track(a),targetName:"Bass",parameter:.mute)
        hold=try XCTUnwrap(layout.place(hold));layout.controls.append(hold);studio.saveSurface(layout)
        studio.surfacePress(hold,down:true)
        XCTAssertTrue(studio.session.pads[track.strip].mute)
        studio.releaseSurfaceHolds()
        XCTAssertFalse(studio.session.pads[track.strip].mute)
        studio.midiLearning=true;studio.midiTarget = .surface(hold.id,0)
        send(0x20b0317f);send(0x20b03100)
        send(0x20b0317f);XCTAssertTrue(studio.session.pads[track.strip].mute)
        send(0x20b03100);XCTAssertFalse(studio.session.pads[track.strip].mute)
        studio.surfaceTurn(SurfaceControl(name:"Bass cutoff",kind:.knob,primary:SurfaceBinding(target:.track(a),targetName:"Bass",parameter:.synthCutoff)),0.5)
        XCTAssertLessThan(studio.session.pads[track.strip].synth!.cutoff,2000)
        studio.flush()
        let disk=try JSONDecoder().decode(Session.self,from:Data(contentsOf:root.appendingPathComponent("session.json"))).validated()
        XCTAssertEqual(disk.surfaceLayouts?.first?.controls.last?.id,hold.id)
        XCTAssertTrue(disk.midiMappings?.contains(where:{$0.target == .surface(hold.id,0)}) == true)
        studio.addSurface("Preset copy",template:layout)
        XCTAssertNotEqual(studio.activeSurface?.id,layout.id)
        XCTAssertNotEqual(studio.activeSurface?.controls.last?.id,hold.id)
    }

    func testPreviouslySavedDemoConvertsToTrackWorkspace() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:root)}
        let old=Studio(folder:root,factoryDemo:true)
        await old.open();XCTAssertNotNil(old.session.arrangement);XCTAssertNil(old.session.trackSong);old.suspend()
        let new=Studio(folder:root,factoryDemo:true,trackFirst:true)
        await new.open()
        defer{new.suspend()}
        XCTAssertTrue(new.ready);XCTAssertNotNil(new.session.trackSong)
        XCTAssertGreaterThan(new.song.tracks.count,4)
        XCTAssertEqual(new.song.endTick,64*16)
        XCTAssertGreaterThan(try new.song.schedule(project:new.session).events.count,100)
    }

    func testStudioDeclaresBothLandscapeDirections() throws {
        let expected:Set<String>=["UIInterfaceOrientationLandscapeLeft","UIInterfaceOrientationLandscapeRight"]
        let values=try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey:"UISupportedInterfaceOrientations") as? [String])
        XCTAssertEqual(Set(values),expected)
    }

    func testOddLengthExportAndOldLaneMigration() async throws {
        let old = try JSONDecoder().decode(Lane.self,from:Data("4369".utf8))
        XCTAssertEqual(old.pages,[0x1111,0,0,0,0,0,0,0])
        XCTAssertNil(old.beats)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let studio = Studio(folder:root); await studio.open()
        XCTAssertEqual(studio.session.beats(0),32); XCTAssertEqual(studio.padTitle(14),"Filter riser")
        studio.clock(tempo:120,pattern:1); studio.setBeats(7)
        studio.pad = 0; studio.toggleStep(27)
        await studio.bounce(resample:true)
        XCTAssertEqual(studio.sample?.frames,154350)
        studio.setLaneBeats(32); studio.toggleStep(127)
        studio.setBeats(5); studio.setBeats(32)
        XCTAssertTrue(studio.session.patterns[1][0].on(127))
        studio.suspend()
        let loaded = Studio(folder:root); await loaded.open()
        XCTAssertEqual(loaded.session.beats(1),32)
        XCTAssertTrue(loaded.session.patterns[1][0].on(127))
        loaded.suspend()
    }

    func testSampleStretchDefaultsAndLegacyTuning() throws {
        XCTAssertEqual(Pad().playbackMode,.stretch)
        var data = try JSONSerialization.jsonObject(with:JSONEncoder().encode(Pad())) as! [String:Any]
        data.removeValue(forKey:"sampleMode")
        data["semitones"] = 12
        let old = try JSONDecoder().decode(Pad.self,from:JSONSerialization.data(withJSONObject:data))
        XCTAssertEqual(old.playbackMode,.repitch)
        var edited = old
        edited.sampleMode = .stretch; edited.stretchPercent = 150; edited.fitBeats = 3
        let saved = try JSONDecoder().decode(Pad.self,from:JSONEncoder().encode(edited))
        XCTAssertEqual(saved.playbackMode,.stretch); XCTAssertEqual(saved.fitBeats,3)
        XCTAssertEqual(saved.stretchPercent,150); XCTAssertEqual(saved.semitones,12)
    }

    func testDemoEditBounceAndRestore() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let studio = Studio(folder: root)
        await studio.open()
        let source = try XCTUnwrap(studio.sample)
        XCTAssertTrue(studio.ready); XCTAssertEqual(source.count, 16)
        XCTAssertEqual(studio.padTitle(0), "Kick")
        studio.selectBank(1)
        studio.slice = 7
        studio.assign(all: false)
        XCTAssertEqual(studio.padTitle(16), "Shaker")
        studio.move(7, to: source.cuts[7] + 100)
        studio.editPad(\.reverse, true)
        studio.clock(tempo: 120, swing: 0.2, pattern: 1)
        studio.toggleStep(0)
        studio.fx(\.reverb, 0.2)
        await studio.bounce(resample: true)
        XCTAssertEqual(studio.session.samples.count, 2)
        let bounced = try XCTUnwrap(studio.sample)
        XCTAssertEqual(bounced.frames, 88200)
        XCTAssertGreaterThan(bounced.peaks.max() ?? 0, 0.01)
        await studio.bounce(resample: false)
        let export = try XCTUnwrap(studio.exportURL)
        defer { try? FileManager.default.removeItem(at: export.deletingLastPathComponent()) }
        XCTAssertEqual(try AVAudioFile(forReading: export).length, 88200)
        studio.suspend()
        let restored = Studio(folder: root)
        await restored.open()
        XCTAssertEqual(restored.session.samples.count, 2)
        XCTAssertEqual(restored.session.pads[16].slice, 7)
        XCTAssertTrue(restored.session.pads[16].reverse)
        XCTAssertEqual(restored.session.patterns[1][16].pages[0], 1)
        XCTAssertEqual(restored.session.samples[0].cuts[7], source.cuts[7] + 100)
        // Import a separate file and check that existing banks still play their own sources.
        await restored.load(export)
        XCTAssertEqual(restored.session.samples.count, 3)
        XCTAssertEqual(restored.padTitle(0), "Chop 01")
        await restored.load(root.appendingPathComponent("missing.wav"))
        XCTAssertEqual(restored.session.samples.count, 3)
        XCTAssertNotNil(restored.message)
        restored.suspend()
    }

    func testPadMixerPrintsOneInsertAndRestoresAcrossBanks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let studio = Studio(folder:root)
        await studio.open()
        studio.selectBank(1); studio.assign(all:false)
        studio.clock(tempo:120,pattern:1)
        studio.setRow(0,1); studio.setRow(16,1)
        studio.mixPad(16,\.solo,true)
        studio.mixPad(16,\.level,0.6)
        await studio.bounce(resample:true)
        let dry = try XCTUnwrap(studio.sample)
        let d = AudioComponentDescription(componentType:kAudioUnitType_Effect,componentSubType:kAudioUnitSubType_LowPassFilter,
                                         componentManufacturer:kAudioUnitManufacturer_Apple,componentFlags:0,componentFlagsMask:0)
        await studio.padInsert(PluginChoice(id:PluginID(d),name:"Low-pass",manufacturer:"Apple"),on:16)
        let insert = try XCTUnwrap(studio.sound.chain.padInserts[16])
        let freq = try XCTUnwrap(insert.av.auAudioUnit.parameterTree?.parameter(withAddress:AUParameterAddress(kLowPassParam_CutoffFrequency)))
        freq.value = 60
        var rack = Rack(); rack.delay = 0.5; studio.setPadRack(16,rack)
        await studio.bounce(resample:true)
        let wet = try XCTUnwrap(studio.sample)
        XCTAssertNotEqual(dry.id,wet.id)
        XCTAssertNotEqual(dry.peaks,wet.peaks)
        XCTAssertNil(studio.session.insert); XCTAssertNil(studio.session.pads[0].insert)
        studio.mixPad(0,\.mute,true); studio.suspend()
        let restored = Studio(folder:root); await restored.open()
        XCTAssertEqual(restored.session.pads[16].solo,true)
        XCTAssertEqual(restored.session.pads[16].level,0.6)
        XCTAssertTrue(restored.session.pads[0].mute)
        XCTAssertEqual(restored.session.pads[16].fx?.delay,0.5)
        XCTAssertNotNil(restored.sound.chain.padInserts[16])
        restored.suspend()
    }

    func testInstrumentNotesAndMasterInsertArePrinted() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let studio = Studio(folder:root)
        await studio.open()
        func apple(_ type: OSType,_ subtype: OSType,_ name: String) -> PluginChoice {
            let d = AudioComponentDescription(componentType:type,componentSubType:subtype,componentManufacturer:kAudioUnitManufacturer_Apple,componentFlags:0,componentFlagsMask:0)
            return PluginChoice(id:PluginID(d),name:name,manufacturer:"Apple")
        }
        await studio.choosePlugin(apple(kAudioUnitType_MusicDevice,kAudioUnitSubType_Sampler,"Sampler"),slot:.instrument)
        let synth = try XCTUnwrap(studio.sound.chain.instrument)
        studio.sound.suspend()
        let sampler = try XCTUnwrap(synth.av as? AVAudioUnitSampler)
        let bank = try XCTUnwrap(Bundle(for:Self.self).url(forResource:"StudioTone",withExtension:"sf2"))
        try sampler.loadSoundBankInstrument(at:bank,program:0,bankMSB:UInt8(kAUSampler_DefaultMelodicBankMSB),bankLSB:UInt8(kAUSampler_DefaultBankLSB))
        sampler.startNote(60,withVelocity:110,onChannel:0)
        var referencePeak: Float = 0
        for _ in 0..<8 {
            XCTAssertEqual(synth.render(512),noErr)
            let samples = UnsafeBufferPointer(start:synth.outBus.floatChannelData![0],count:512)
            referencePeak = max(referencePeak,samples.map(abs).max() ?? 0)
        }
        sampler.stopNote(60,onChannel:0)
        XCTAssertGreaterThan(referencePeak,0.001,"The loaded reference patch must sound before testing its sequencer route.")
        XCTAssertEqual(studio.bank,3)
        XCTAssertEqual(studio.padTitle(48),"C4")
        studio.pad = 48; studio.clock(tempo:120,pattern:1); studio.toggleStep(0)
        XCTAssertEqual(studio.session.patterns[1][48].pages[0],1)
        await studio.bounce(resample:true)
        XCTAssertNil(studio.message, studio.message ?? "")
        let dry = try XCTUnwrap(studio.sample)
        XCTAssertEqual(dry.name,"Pattern B bounce")
        XCTAssertGreaterThan(dry.peaks.max() ?? 0,0.001)
        await studio.choosePlugin(apple(kAudioUnitType_Effect,kAudioUnitSubType_LowPassFilter,"Low-pass"),slot:.effect)
        let insert = try XCTUnwrap(studio.sound.chain.effect)
        let cutoff = try XCTUnwrap(insert.av.auAudioUnit.parameterTree?.parameter(withAddress:AUParameterAddress(kLowPassParam_CutoffFrequency)))
        cutoff.value = 60
        XCTAssertEqual(studio.session.patterns[1][48].pages[0],1)
        await studio.bounce(resample:true)
        XCTAssertNil(studio.message, studio.message ?? "")
        let wet = try XCTUnwrap(studio.sample)
        XCTAssertNotEqual(wet.id,dry.id)
        let a = try SampleIO.read(root.appendingPathComponent(dry.file),budget:sampleRate*10)
        let b = try SampleIO.read(root.appendingPathComponent(wet.file),budget:sampleRate*10)
        XCTAssertEqual(a.frames,b.frames)
        let difference = zip(a.data,b.data).reduce(0.0) { $0 + Double(abs($1.0-$1.1)) }
        XCTAssertGreaterThan(difference,0.1)
        studio.suspend()
        let restored = Studio(folder:root)
        await restored.open()
        XCTAssertNotNil(restored.sound.chain.instrument); XCTAssertNotNil(restored.sound.chain.effect)
        XCTAssertEqual(restored.session.pads[48].instrumentNote,60)
        restored.suspend()
    }
    func testStepGeneratorsAndSavedSettings() throws {
        let mask=StepTools.euclidean(steps:16,pulses:5,rotation:0)
        XCTAssertEqual(mask.filter{$0}.count,5)
        XCTAssertEqual(StepTools.euclidean(steps:16,pulses:5,rotation:1)[1],mask[0])
        var arp=StepArpSettings();arp.keys=[60,64,67];arp.order = .up
        arp.velocityVariation=0;arp.timingVariation=0
        let events=StepTools.arp(arp,range:0..<8,melodic:true)
        XCTAssertEqual(events.map(\.key),[60,64,67,60,64,67,60,64])
        XCTAssertEqual(events.allSatisfy{$0.gate==70 && $0.length==1},true)
        arp.order = .noRepeat;arp.octaves=2;arp.seed=123;arp.velocityVariation=20
        let first=StepTools.arp(arp,range:0..<32,melodic:true)
        XCTAssertEqual(first,StepTools.arp(arp,range:0..<32,melodic:true))
        XCTAssertTrue(zip(first,first.dropFirst()).allSatisfy{$0.0.key != $0.1.key})
        arp.seed=124
        XCTAssertNotEqual(first,StepTools.arp(arp,range:0..<32,melodic:true))
        arp.mask[0]=false
        XCTAssertFalse(StepTools.arp(arp,range:0..<32,melodic:true).contains{$0.tick==0 || $0.tick==16})
        let original=SongNote(tick:0,length:1,key:3)
        let other=SongNote(tick:1,length:1,key:4)
        let repeated=StepTools.repeatLane([original,other],key:3,cycle:3,length:16)
        XCTAssertEqual(repeated.filter{$0.key==3}.map(\.tick),[0,3,6,9,12,15])
        XCTAssertEqual(repeated.filter{$0.key==4}.map(\.id),[other.id])
        XCTAssertEqual(Set(repeated.map(\.id)).count,repeated.count)
        var note=SongNote(tick:2,length:2,key:60)
        note.gatePercent=45;note.pitchOffset=7;note.reverseOverride=true
        var part=SongClip(track:UUID(),name:"Steps",position:nil,length:16,notes:[note])
        part.stepSettings=StepSequencerSettings(rate:.sixteenth,swing:62,arp:arp)
        let data=try JSONEncoder().encode(part)
        let decoded=try JSONDecoder().decode(SongClip.self,from:data)
        XCTAssertEqual(decoded.stepSettings,part.stepSettings)
        XCTAssertEqual(decoded.notes.first?.gatePercent,45)
        XCTAssertEqual(decoded.notes.first?.pitchOffset,7)
        XCTAssertEqual(decoded.notes.first?.reverseOverride,true)
    }

    func testAutoMasterProfileReferenceAndSafety() throws {
        let source=AutoMasterMeasurement(loudness:-20,peak:-6,rms:-22,crest:16,bands:[-3,-8,-9,-16],seconds:10)
        let ref=AutoMasterMeasurement(loudness:-12,peak:-1,rms:-14,crest:13,bands:[-8,-6,-6,-11],seconds:20)
        let base=Rack()
        let matched=AutoMasterAnalyzer.proposal(source:source,reference:ref,profile:.balanced,delivery:.stream,strength:1,matchLoudness:true,base:base,customTarget:nil)
        XCTAssertEqual(matched.target,-12)
        XCTAssertLessThan(matched.gains[0],0)
        XCTAssertGreaterThan(matched.gains[3],0)
        XCTAssertEqual(matched.limit.ceiling,-1)
        XCTAssertTrue(matched.gains.allSatisfy{(-4...4).contains($0)})
        XCTAssertTrue(matched.rack.compressor?.valid==true)
        XCTAssertTrue(matched.rack.equalizer.valid)
        XCTAssertTrue(matched.limit.truePeak==true)
        let vinyl=AutoMasterAnalyzer.proposal(source:source,reference:ref,profile:.maxed,delivery:.vinyl,strength:1,matchLoudness:true,base:base,customTarget:-7)
        XCTAssertEqual(vinyl.target,-14)
        XCTAssertEqual(vinyl.limit.ceiling,-3)
        XCTAssertLessThanOrEqual(vinyl.rack.compressor?.ratio ?? 10,1.5)
        let neutral=AutoMasterAnalyzer.proposal(source:source,reference:nil,profile:.balanced,delivery:.personal,strength:0,matchLoudness:false,base:base,customTarget:nil)
        XCTAssertEqual(neutral.rack.compressor?.ratio,1)
        XCTAssertTrue(neutral.gains.allSatisfy{$0==0})
        var project=Session();project.autoMasterBackup=AutoMasterBackup(rack:base,limiter:nil)
        project.rack=matched.rack;project.limiter=matched.limit
        let roundTrip=try JSONDecoder().decode(Session.self,from:JSONEncoder().encode(project))
        XCTAssertNotNil(roundTrip.autoMasterBackup)
        XCTAssertEqual(roundTrip.limiter?.targetLoudness,-12)
    }
    func testAutoMasterMeasuresAudioFile() throws {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".wav")
        defer{try? FileManager.default.removeItem(at:url)}
        func write()throws{
            let file=try SampleIO.analysisOutput(url)
            let buffer=try XCTUnwrap(AVAudioPCMBuffer(pcmFormat:SampleIO.format,frameCapacity:44100))
            buffer.frameLength=44100
            let pcm=try XCTUnwrap(buffer.floatChannelData)
            for i in 0..<44100 {
                let x=Float(0.25*sin(2*Double.pi*100*Double(i)/44100))
                pcm[0][i]=x;pcm[1][i] = -x
            }
            try file.write(from:buffer)
        }
        try write()
        let stats=try AutoMasterAnalyzer.measure(url)
        XCTAssertEqual(stats.peak,-12.04,accuracy:0.1)
        XCTAssertEqual(stats.seconds,1,accuracy:0.01)
        XCTAssertGreaterThan(stats.bands[0],stats.bands[3])
        XCTAssertTrue(stats.loudness.isFinite)
    }

    func testStepPreviewStagesAndDiscardsWithoutSaving() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:root)}
        let studio=Studio(folder:root,trackFirst:true);await studio.open()
        defer{studio.suspend()}
        let track=try XCTUnwrap(studio.addSongTrack(.instrument))
        let id=try XCTUnwrap(studio.createSongClip(track:track,length:16,position:0))
        var draft=try XCTUnwrap(studio.song.clip(id))
        let original=draft.notes
        draft.notes=[SongNote(tick:0,length:1,key:60)]
        draft.length=32
        draft.stepSettings=StepSequencerSettings(rate:.eighth,swing:58)
        XCTAssertTrue(studio.stageSteps(draft))
        XCTAssertEqual(studio.song.clip(id)?.notes,original)
        XCTAssertEqual(studio.song.clip(id)?.length,16)
        XCTAssertEqual(studio.stepDraft(id)?.length,32)
        let plan=try studio.stepPreviewPlan(id)
        XCTAssertEqual(plan.ticks,32)
        XCTAssertTrue(plan.loop)
        XCTAssertEqual(plan.events.filter{!$0.release}.count,1)
        let encoded=try JSONEncoder().encode(studio.session)
        let saved=try JSONDecoder().decode(Session.self,from:encoded)
        XCTAssertEqual(saved.trackSong?.clip(id)?.notes,original)
        studio.discardSteps(id)
        XCTAssertNil(studio.stepDraft(id))
        XCTAssertEqual(studio.song.clip(id)?.notes,original)
        XCTAssertTrue(studio.stageSteps(draft))
        XCTAssertTrue(studio.commitSteps(id))
        XCTAssertNil(studio.stepDraft(id))
        XCTAssertEqual(studio.song.clip(id)?.length,32)
        XCTAssertEqual(studio.song.clip(id)?.stepSettings?.swing,58)
        XCTAssertEqual(studio.song.clip(id)?.notes,draft.notes)
    }

    func testPatternEditorsKeepDrumKeysAndFocusIndependentOfRowOrder() {
        XCTAssertEqual(SongEdit.preferred(for:.drumRack),.steps)
        XCTAssertEqual(SongEdit.preferred(for:.instrument),.notes)
        XCTAssertEqual(SongEdit.preferred(for:.audio),.source)
        XCTAssertEqual(DrumLaneOrder.bottomFirst.keys.last,0)
        XCTAssertEqual(DrumLaneOrder.topFirst.keys.first,0)
        let rack=SongTrack(name:"Kit",kind:.drumRack,strip:10,rackStrips:Array(10..<26))
        for order in DrumLaneOrder.allCases {
            XCTAssertEqual(order.keys.sorted(),Array(0..<16))
            for key in order.keys {XCTAssertEqual(rack.renderStrip(key),10+key)}
        }
        let hit=SongNote(tick:43,length:1,key:9)
        let part=SongClip(track:rack.id,name:"Fill",position:0,length:64,notes:[hit])
        let focus=PatternFocus(clipID:part.id,kind:.drumRack)
        XCTAssertEqual(focus.lane,0)
        XCTAssertEqual(focus.visibleTick(length:64,playhead:18.5),18)
        focus.selected=[hit.id,UUID()]
        focus.reconcile(part)
        focus.revealSelection(in:part)
        XCTAssertEqual(focus.selected,[hit.id])
        XCTAssertEqual(focus.lane,9)
        XCTAssertEqual(focus.visibleTick(length:64,playhead:2),43)
        XCTAssertEqual(focus.visibleTick(length:16,playhead:2),15)
        XCTAssertTrue(PatternFocus(clipID:UUID(),kind:.instrument).selected.isEmpty)
    }

    func testSwitchingPatternViewsKeepsPlayingDraftAndSelection() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:root)}
        let studio=Studio(folder:root,trackFirst:true);await studio.open()
        defer{studio.suspend()}
        let rack=try XCTUnwrap(studio.addSongTrack(.drumRack))
        let kit=try XCTUnwrap(FactorySoundPack.allCases.first(where:{$0.isDrumKit}))
        await studio.loadFactoryRack(kit,track:rack)
        let id=try XCTUnwrap(studio.createSongClip(track:rack,length:128))
        let track=try XCTUnwrap(studio.song.track(rack))
        let saved=try XCTUnwrap(studio.song.clip(id))
        var draft=saved
        for t in stride(from:0,to:128,by:4){draft.notes.append(SongNote(tick:t,length:1,key:0))}
        XCTAssertTrue(studio.stageSteps(draft))
        let hit=try XCTUnwrap(draft.notes.first)
        let focus=PatternFocus(clipID:id,kind:.drumRack)
        focus.selected=[hit.id]
        func editor(_ choice:SongEdit)->some View {
            PatternEditor(studio:studio,track:track,clip:saved,focus:focus,editor:choice).preferredColorScheme(.dark)
        }
        let window=UIWindow(frame:CGRect(x:0,y:0,width:780,height:245))
        let host=UIHostingController(rootView:editor(.steps))
        window.rootViewController=host;window.isHidden=false
        defer{window.isHidden=true}
        studio.previewRack(track:rack,clip:id)
        try await Task.sleep(for:.milliseconds(250))
        var tick=try XCTUnwrap(studio.stepPlayhead(id))
        for choice in [SongEdit.notes,.steps,.notes] {
            host.rootView=editor(choice)
            host.view.frame=window.bounds;window.layoutIfNeeded()
            try await Task.sleep(for:.milliseconds(150))
            XCTAssertTrue(studio.playing && studio.jamPlayback && studio.previewingDraft)
            XCTAssertEqual(studio.stepPreviewID,id)
            XCTAssertEqual(focus.selected,[hit.id])
            XCTAssertEqual(studio.editorPart(id)?.notes,draft.notes)
            XCTAssertTrue(studio.song.clip(id)?.notes.isEmpty == true)
            let now=try XCTUnwrap(studio.stepPlayhead(id))
            XCTAssertGreaterThanOrEqual(now,tick)
            tick=now
        }
        XCTAssertGreaterThan(tick,0)
        XCTAssertNil(studio.message)
    }

    func testPianoRollEditsPreviewAndCommitTheSequencerDraft() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:root)}
        let studio=Studio(folder:root,trackFirst:true);await studio.open()
        defer{studio.suspend()}
        let track=try XCTUnwrap(studio.addSongTrack(.instrument))
        let id=try XCTUnwrap(studio.createSongClip(track:track,length:16))
        let other=try XCTUnwrap(studio.createSongClip(track:track,library:true))
        let original=try XCTUnwrap(studio.toggleSongNote(clip:id,key:60,tick:0))
        let saved=try XCTUnwrap(studio.song.clip(id))
        var draft=saved
        draft.length=32
        draft.stepSettings=StepSequencerSettings(rate:.eighth,swing:61)
        XCTAssertTrue(studio.stageSteps(draft))

        // Position 29 exists only in the longer draft. All Piano Roll operations
        // must use that length and the same note IDs as the Sequencer.
        let added=try XCTUnwrap(studio.toggleSongNote(clip:id,key:67,tick:29))
        studio.editSongNote(clip:id,note:added,length:8,velocity:0.5)
        studio.deleteSongNote(clip:id,note:original)
        let edited=try XCTUnwrap(studio.editorPart(id))
        XCTAssertEqual(edited.notes.map(\.id),[added])
        XCTAssertEqual(edited.notes.first?.length,3)
        XCTAssertEqual(edited.notes.first?.velocity,0.5)
        XCTAssertEqual(edited.stepSettings,draft.stepSettings)
        let preview=try studio.stepPreviewPlan(id)
        XCTAssertEqual(preview.ticks,32)
        XCTAssertEqual(preview.events.filter{!$0.release}.map(\.note),[67])

        // The draft belongs to this clip only, even when both share a track.
        let direct=try XCTUnwrap(studio.toggleSongNote(clip:other,key:50,tick:0))
        XCTAssertEqual(studio.song.clip(other)?.notes.first?.id,direct)
        XCTAssertNil(studio.stepDraft(other))
        XCTAssertEqual(studio.song.clip(id)?.notes,saved.notes)
        XCTAssertEqual(studio.song.clip(id)?.length,16)
        XCTAssertTrue(studio.commitSteps(id))
        XCTAssertNil(studio.stepDraft(id))
        XCTAssertEqual(studio.song.clip(id)?.notes,edited.notes)
        XCTAssertEqual(studio.song.clip(id)?.length,32)
        XCTAssertEqual(studio.song.clip(id)?.stepSettings,draft.stepSettings)
        studio.deleteSongNote(clip:id,note:added)
        XCTAssertEqual(studio.song.clip(id)?.notes.count,0)
    }

    func testDrumRollChangesStayInDraftUntilDiscarded() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:root)}
        let studio=Studio(folder:root,trackFirst:true);await studio.open()
        defer{studio.suspend()}
        let rack=try XCTUnwrap(studio.addSongTrack(.drumRack))
        let id=try XCTUnwrap(studio.createSongClip(track:rack))
        let first=try XCTUnwrap(studio.toggleSongNote(clip:id,key:0,tick:0))
        let saved=try XCTUnwrap(studio.song.clip(id))
        var draft=saved
        draft.notes.append(SongNote(tick:8,length:1,key:15))
        XCTAssertTrue(studio.stageSteps(draft))
        // Crossing the saved state should leave the rest of this edit in the draft.
        studio.deleteSongNote(clip:id,note:draft.notes[1].id)
        XCTAssertNotNil(studio.stepDraft(id))
        XCTAssertNotNil(studio.toggleSongNote(clip:id,key:15,tick:8))
        XCTAssertEqual(studio.song.clip(id)?.notes,saved.notes)
        XCTAssertNil(studio.toggleSongNote(clip:id,key:0,tick:0))
        XCTAssertTrue(studio.changeNotesLive(id){notes in
            for i in notes.indices {notes[i].velocity=0.4}
        })
        let hits=try XCTUnwrap(studio.stepDraft(id)?.notes)
        XCTAssertEqual(hits.map(\.key),[15])
        XCTAssertEqual(hits.first?.velocity,0.4)
        XCTAssertFalse(studio.changeNotesLive(id){$0.append(SongNote(tick:4,length:1,key:16))})
        XCTAssertEqual(studio.editorPart(id)?.notes,hits)
        XCTAssertEqual(studio.song.clip(id)?.notes,saved.notes)
        studio.discardSteps(id)
        XCTAssertNil(studio.stepDraft(id))
        XCTAssertEqual(studio.editorPart(id)?.notes.map(\.id),[first])
        XCTAssertEqual(studio.song.clip(id)?.notes,saved.notes)
    }

    func testRecordGridKeepsOptionalPerformanceTimingWithinPart() {
        let a=Studio.recordPosition(3.8,length:16,tempo:120,grid:.quarter,preserve:true)
        XCTAssertEqual(a.tick,4)
        XCTAssertEqual(a.shift,-25,accuracy:0.0001)
        XCTAssertEqual(Studio.recordPosition(2.8,length:16,tempo:120,grid:.sixteenth,preserve:false).tick,3)
        XCTAssertEqual(Studio.recordPosition(2.8,length:16,tempo:120,grid:.eighth,preserve:false).tick,2)
        XCTAssertEqual(Studio.recordPosition(2.8,length:16,tempo:120,grid:.eighth,preserve:false).shift,0)
        let end=Studio.recordPosition(15.9,length:16,tempo:120,grid:.quarter,preserve:true)
        XCTAssertEqual(end.tick,12)
        XCTAssertEqual(end.shift,60)
    }

    func testRetrospectiveMIDIOnlyCapturesPerformancesInActiveParts() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:root)}
        let studio=Studio(folder:root,trackFirst:true);await studio.open()
        defer{studio.suspend()}
        let track=try XCTUnwrap(studio.addSongTrack(.instrument))
        let part=try XCTUnwrap(studio.createSongClip(track:track,length:64,library:true))
        studio.selectSongTrack(track)
        XCTAssertNotNil(studio.toggleSongNote(clip:part,key:48,tick:0))
        let on=try XCTUnwrap(MIDIInputEvent(source:1,word:0x20903C70))
        let off=try XCTUnwrap(MIDIInputEvent(source:1,word:0x20803C00))
        studio.receiveMIDI([on,off])
        XCTAssertEqual(studio.recentMIDICount,0)
        studio.playTrackSong(launch:[part])
        for _ in 0..<100 {
            if studio.jamPlayback && cr_timeline_frame(studio.sound.core)>=0 {break}
            try await Task.sleep(for:.milliseconds(50))
        }
        XCTAssertTrue(studio.jamPlayback)
        let token=try XCTUnwrap(studio.auditionSongNote(track:track,key:62,clipID:part))
        studio.releaseSongNote(track:track,key:62,token:token)
        XCTAssertEqual(studio.recentMIDICount,0)
        studio.receiveMIDI([on,off])
        XCTAssertEqual(studio.recentMIDICount(for:part),1)
        XCTAssertEqual(studio.song.clip(part)?.notes.count,1)
        studio.stopTrackSong()
        studio.recordGrid = .quarter
        XCTAssertTrue(studio.captureRecentMIDI(part))
        XCTAssertEqual(studio.recentMIDICount,0)
        let note=try XCTUnwrap(studio.song.clip(part)?.notes.first(where:{$0.key==60}))
        XCTAssertEqual(note.tick%4,0)
        XCTAssertEqual(note.velocity,112.0/127,accuracy:0.00001)
        XCTAssertEqual(studio.song.clip(part)?.notes.count,2)
    }

    func testCycleKeepsStableTokensAndChasesNotes() throws {
        var session=Session();session.tempo=120
        session.pads[0]=Pad(synth:SynthSettings(),synthNote:60,level:0.3,gate:true)
        let tr=SongTrack(name:"Keys",kind:.instrument,strip:0)
        let held=SongNote(tick:0,length:16,key:64)
        let late=SongNote(tick:14,length:1,key:70)
        let part=SongClip(track:tr.id,name:"Test",position:0,length:16,notes:[held,late])
        var song=TrackSong(tracks:[tr],clips:[part])
        let map=PlaybackTokens()
        let before=try song.schedule(project:session,cycle:4..<12,tokens:map)
        XCTAssertTrue(before.loop);XCTAssertEqual(before.ticks,8);XCTAssertEqual(before.frames,44100)
        XCTAssertEqual(before.events.count,2);XCTAssertEqual(before.events.first?.frame,0)
        XCTAssertEqual(before.events.last?.frame,before.frames)
        song.clips[0].notes.insert(SongNote(tick:6,length:1,key:52),at:0)
        let after=try song.schedule(project:session,cycle:4..<12,tokens:map)
        XCTAssertEqual(after.events.first?.token,before.events.first?.token)
        XCTAssertEqual(Set(after.events.map(\.token)).count,2)
        XCTAssertThrowsError(try song.schedule(project:session,cycle:2..<23))
        XCTAssertFalse(try song.schedule(project:session).loop)
    }

    func testDraftCommitDiscardAndPianoRollKeepTransport() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:root)}
        let studio=Studio(folder:root,trackFirst:true);await studio.open()
        defer{studio.suspend()}
        let track=try XCTUnwrap(studio.addSongTrack(.instrument))
        let id=try XCTUnwrap(studio.createSongClip(track:track,length:32,position:0))
        let note=try XCTUnwrap(studio.toggleSongNote(clip:id,key:48,tick:0))
        studio.setCycle(0..<32);studio.playTrackSong()
        XCTAssertTrue(studio.playing)
        studio.editSongNote(clip:id,note:note,velocity:0.42)
        XCTAssertEqual(studio.song.clip(id)?.notes.first?.velocity,0.42)
        var draft=try XCTUnwrap(studio.song.clip(id))
        draft.notes.append(SongNote(tick:8,length:2,key:72))
        XCTAssertTrue(studio.stageSteps(draft))
        XCTAssertEqual(studio.stepPreviewID,id)
        studio.editSongNote(clip:id,note:note,velocity:0.75)
        XCTAssertTrue(studio.previewingDraft)
        XCTAssertTrue(studio.playing && studio.trackPlayback && !studio.jamPlayback)
        XCTAssertEqual(studio.editorPart(id)?.notes.first?.velocity,0.75)
        XCTAssertEqual(studio.song.clip(id)?.notes.first?.velocity,0.42)
        XCTAssertEqual(studio.song.clip(id)?.notes.count,1)
        studio.discardSteps(id)
        XCTAssertTrue(studio.playing);XCTAssertNil(studio.stepPreviewID)
        XCTAssertTrue(studio.stageSteps(draft))
        XCTAssertTrue(studio.commitSteps(id))
        XCTAssertTrue(studio.trackPlayback);XCTAssertFalse(studio.jamPlayback)
        XCTAssertEqual(studio.song.clip(id)?.notes.count,2)
        studio.stopTrackSong();studio.previewSteps(id)
        XCTAssertTrue(studio.jamPlayback)
        XCTAssertFalse(studio.previewingDraft)
        draft.notes.removeLast()
        XCTAssertTrue(studio.stageSteps(draft));XCTAssertTrue(studio.commitSteps(id))
        studio.clock(tempo:125)
        try await Task.sleep(for:.milliseconds(350))
        XCTAssertTrue(studio.playing);XCTAssertEqual(studio.session.tempo,125)
        XCTAssertNil(studio.message)
    }

}
