import XCTest
@testable import QuiteNote

final class RecordingSnapTests: XCTestCase {
    func testSnapsWhenDraggingTowardBoundaryFromLeftToRight() {
        let target = V2RecordingSnap.target(
            proposed: 4.84,
            lowerBound: 0,
            upperBound: 8,
            candidates: [5])

        XCTAssertEqual(target, 5)
    }

    func testSnapsWhenDraggingTowardBoundaryFromRightToLeft() {
        let target = V2RecordingSnap.target(
            proposed: 5.16,
            lowerBound: 5,
            upperBound: 10,
            candidates: [5])

        XCTAssertEqual(target, 5)
    }

    func testDoesNotSnapOutsideThreshold() {
        let target = V2RecordingSnap.target(
            proposed: 4.5,
            lowerBound: 0,
            upperBound: 8,
            candidates: [5])

        XCTAssertNil(target)
    }

    func testUsesNarrowSnapWindowToAvoidStickyDragging() {
        XCTAssertNil(V2RecordingSnap.target(
            proposed: 4.81,
            lowerBound: 0,
            upperBound: 8,
            candidates: [5]))

        XCTAssertEqual(V2RecordingSnap.target(
            proposed: 4.83,
            lowerBound: 0,
            upperBound: 8,
            candidates: [5]), 5)
    }

    func testIgnoresCandidatesOutsideLegalTrimRange() {
        let target = V2RecordingSnap.target(
            proposed: 5.1,
            lowerBound: 5,
            upperBound: 8,
            candidates: [2, 5])

        XCTAssertEqual(target, 5)
    }

    func testPixelThresholdScalesWithZoomAndClamps() {
        // 常规 30px/s 下 10px ≈ 0.333s
        XCTAssertEqual(V2RecordingSnap.pixelThreshold(zoom: 30, pixelRange: 10), 10.0 / 30.0, accuracy: 0.001)
        // 放大到 400px/s 时夹在下限 0.06s
        XCTAssertEqual(V2RecordingSnap.pixelThreshold(zoom: 400, pixelRange: 10), 0.06, accuracy: 0.001)
        // 缩小到 10px/s 时夹在上限 0.45s
        XCTAssertEqual(V2RecordingSnap.pixelThreshold(zoom: 10, pixelRange: 10), 0.45, accuracy: 0.001)
    }

    func testHitReturnsMarkerKindAndPrioritizesSceneCutOnTie() {
        let candidates: [V2RecordingSnap.Candidate] = [
            .init(time: 7.9, kind: .speechStart),
            .init(time: 7.9, kind: .sceneCut),
            .init(time: 8.6, kind: .speechEnd),
        ]
        let cutHit = V2RecordingSnap.hit(
            proposed: 7.95, lowerBound: 0, upperBound: 20, candidates: candidates, threshold: 0.25)
        XCTAssertEqual(cutHit, .init(time: 7.9, kind: .sceneCut))

        let voiceHit = V2RecordingSnap.hit(
            proposed: 8.5, lowerBound: 0, upperBound: 20, candidates: candidates, threshold: 0.25)
        XCTAssertEqual(voiceHit, .init(time: 8.6, kind: .speechEnd))
    }

    func testAdjacentCutNavigatesForwardAndBackward() {
        let cuts = [12.4, 3.2, 7.9]
        XCTAssertEqual(V2RecordingSnap.adjacentCut(from: 0, direction: 1, cuts: cuts), 3.2)
        XCTAssertEqual(V2RecordingSnap.adjacentCut(from: 3.2, direction: 1, cuts: cuts), 7.9)
        XCTAssertNil(V2RecordingSnap.adjacentCut(from: 12.4, direction: 1, cuts: cuts))
        XCTAssertEqual(V2RecordingSnap.adjacentCut(from: 12.4, direction: -1, cuts: cuts), 7.9)
        XCTAssertNil(V2RecordingSnap.adjacentCut(from: 3.2, direction: -1, cuts: cuts))
    }
}
