import XCTest
@testable import QuiteNote

/// 起流凭证（#193）：系统的 startCapture 回调可能很晚才到，也可能永不回。
/// 超时 / 取消之后才回的那一轮不许再动控制器状态——否则会起一段没有界面、停不掉的录制。
final class RecordingStartGateTests: XCTestCase {

    func testFreshTokenIsCurrent() {
        var gate = RecordingStartGate()
        let token = gate.begin()
        XCTAssertTrue(gate.isCurrent(token))
    }

    func testNothingIsCurrentBeforeTheFirstRound() {
        var gate = RecordingStartGate()
        XCTAssertFalse(gate.isCurrent(0), "还没开始过，任何凭证都不该作数")
    }

    /// 超时 / 取消：在等的这一轮作废，它之后回来不许再动状态
    func testInvalidatedRoundIsNoLongerCurrent() {
        var gate = RecordingStartGate()
        let first = gate.begin()
        gate.invalidate()
        XCTAssertFalse(gate.isCurrent(first), "作废的那一轮回来时不该再被当成当前这一轮")
    }

    /// 作废后马上重试：新一轮的凭证作数，旧凭证永远不再匹配（不会撞号）
    func testNewRoundAfterInvalidationNeverRevivesTheOldToken() {
        var gate = RecordingStartGate()
        let first = gate.begin()
        gate.invalidate()
        let second = gate.begin()
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(gate.isCurrent(second))
        XCTAssertFalse(gate.isCurrent(first))

        gate.invalidate()
        let third = gate.begin()
        XCTAssertTrue(gate.isCurrent(third))
        XCTAssertFalse(gate.isCurrent(first))
        XCTAssertFalse(gate.isCurrent(second))
    }
}
