import CDSP
import Foundation
import XCTest

/// Capture and render driven like two device callbacks (no hardware).
final class StreamingTests: XCTestCase {
    private func makeEngine(outputRate: Double) throws -> OpaquePointer {
        var cfg = cm_engine_init()
        cfg.capture_rate = 48000
        cfg.output_rate = outputRate
        cfg.config = cm_config_default()
        var engine: OpaquePointer?
        XCTAssertEqual(cm_engine_create(&engine, &cfg), CM_OK)
        return try XCTUnwrap(engine)
    }

    /// Feeds `seconds` of audio in real-time proportion to `block`-sized render callbacks.
    private func run(_ e: OpaquePointer, outputRate: Double, block: Int, seconds: Double) {
        var out = [Float](repeating: 0, count: block)
        let input = (0..<8192).map { Float(sin(Double($0) * 0.05)) * 0.1 }
        var owed = 0.0
        for _ in 0..<Int(seconds * outputRate) / block {
            owed += Double(block) * 48000 / outputRate
            let n = Int(owed)
            owed -= Double(n)
            _ = cm_engine_capture(e, input, n, 1)
            _ = cm_engine_render(e, &out, block, 1)
        }
    }

    private func metrics(_ e: OpaquePointer) -> cm_metrics {
        var m = cm_metrics()
        cm_engine_get_metrics(e, &m)
        return m
    }

    func testOutputRatesOtherThan48kDoNotUnderrun() throws {
        for rate in [44100.0, 48000.0, 88200.0, 96000.0] {
            for block in [256, 512, 2048] {
                let e = try makeEngine(outputRate: rate)
                defer { cm_engine_destroy(e) }
                cm_engine_capture_started(e)
                run(e, outputRate: rate, block: block, seconds: 3)
                let m = metrics(e)
                XCTAssertEqual(m.underrun_events, 0, "rate \(rate) block \(block): \(m.underrun_frames) frames missing")
            }
        }
    }

    /// After a capture stall the ring must rebuild its safety margin instead of underrunning
    /// again on every burst while drift control slowly catches up.
    func testCaptureStallCausesOneUnderrunNotAStream() throws {
        let e = try makeEngine(outputRate: 48000)
        defer { cm_engine_destroy(e) }
        cm_engine_capture_started(e)
        run(e, outputRate: 48000, block: 512, seconds: 1)
        var out = [Float](repeating: 0, count: 512)
        for _ in 0..<20 { _ = cm_engine_render(e, &out, 512, 1) } // capture stalls ~200 ms
        run(e, outputRate: 48000, block: 512, seconds: 5)
        let m = metrics(e)
        XCTAssertEqual(m.underrun_events, 1)
        XCTAssertGreaterThan(m.ring_fill_frames, 900, "safety margin restored")
    }
}
