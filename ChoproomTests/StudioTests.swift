import XCTest
import AVFoundation
@testable import LightStudio

@MainActor final class StudioTests: XCTestCase {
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
        XCTAssertEqual(restored.session.patterns[1][16], 1)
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
}
