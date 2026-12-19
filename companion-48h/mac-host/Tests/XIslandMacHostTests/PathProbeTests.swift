import XCTest
@testable import XIslandMacHost

final class PathProbeTests: XCTestCase {
    func testClassify() {
        XCTAssertEqual(PathProbe.classify(candidateType: "host", address: "192.168.1.8"), .lan)
        XCTAssertEqual(PathProbe.classify(candidateType: "host", address: "abc.local"), .lan)
        XCTAssertEqual(PathProbe.classify(candidateType: "host", address: "2409:8a00::1"), .ipv6)
        XCTAssertEqual(PathProbe.classify(candidateType: "host", address: "fe80::1"), .lan)
        XCTAssertEqual(PathProbe.classify(candidateType: "srflx", address: "1.2.3.4"), .stun)
        XCTAssertEqual(PathProbe.classify(candidateType: "relay", address: "1.2.3.4"), .state)
    }
    func testFirstFrameThenUpgradeAndFallbackKeepsApprovals() {
        var sel = PathSelector()
        XCTAssertEqual(sel.current, .state) // 永不黑屏起步
        sel.trackApproval("ap-1")
        XCTAssertEqual(sel.report(.relayChunk), .relayChunk) // 分片先出帧
        XCTAssertEqual(sel.report(.stun, rttMs: 80), .stun) // 打洞通了切换
        XCTAssertEqual(sel.approvalsToReplay, ["ap-1"]) // 切换不丢审批
        XCTAssertEqual(sel.fail(.stun), .relayChunk) // 失败降回分片
        XCTAssertFalse(sel.uiText.contains("192."))
    }
}
