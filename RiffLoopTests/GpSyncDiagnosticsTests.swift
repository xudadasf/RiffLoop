import XCTest
@testable import RiffLoop

final class GpSyncDiagnosticsTests: XCTestCase {
    func testSyncSamplesHaveAnIndependentOneSecondLimit() {
        var policy = GpDiagnosticBridgePolicy()
        XCTAssertEqual(policy.kind(for: "positionChanged", now: 10), "sample")
        XCTAssertEqual(policy.kind(for: "reproductionSync", now: 10), "sample")
        XCTAssertNil(policy.kind(for: "positionChanged", now: 10.5))
        XCTAssertNil(policy.kind(for: "reproductionSync", now: 10.5))
        XCTAssertEqual(policy.kind(for: "reproductionSync", now: 11), "sample")
        XCTAssertEqual(policy.kind(for: "positionChanged", now: 11), "sample")
    }

    func testSyncAnomaliesArePreservedInsideTheSampleLimit() {
        var policy = GpDiagnosticBridgePolicy()
        XCTAssertEqual(policy.kind(for: "reproductionSync", now: 100), "sample")
        XCTAssertEqual(policy.kind(for: "reproductionSyncAnomaly", now: 100.1), "incident")
        XCTAssertEqual(policy.kind(for: "reproductionError", now: 100.2), "incident")
        XCTAssertEqual(policy.kind(for: "error", now: 100.3), "incident")
        XCTAssertEqual(policy.kind(for: "reproductionAudio", now: 100.4), "event")
        XCTAssertEqual(policy.kind(for: "reproductionSyncMark", now: 100.4), "event",
                       "A user's immediate snapshot must bypass the periodic sample limit")
        XCTAssertNil(policy.kind(for: "reproductionSync", now: 100.5))
    }

}
