import XCTest
import DIShared
@testable import XIsland

@MainActor
final class SessionManagerToolMatchTests: XCTestCase {
    func testLargeImageResultIsSummarizedBeforeCheckpoint() throws {
        let persistence = SessionPersistenceManager()
        XCTAssertTrue(persistence.setupContainer(isStoredInMemoryOnly: true))
        let manager = SessionManager()
        manager.persistenceManager = persistence
        let sessionID = "codex-image-result"

        var start = DIMessage(type: .toolStart, sessionId: sessionID)
        start.agentType = "codex"
        start.tool = "view_image"
        start.toolCallId = "with-start"
        start.toolInput = "/tmp/synthetic.png"
        manager.handleMessage(start)

        let imageResult = String(repeating: "aAbB", count: 1_024 * 1_024)
        var complete = DIMessage(type: .toolComplete, sessionId: sessionID)
        complete.agentType = "codex"
        complete.toolCallId = start.toolCallId
        complete.toolResult = imageResult
        manager.handleMessage(complete)

        complete.tool = "view_image"
        complete.toolCallId = "without-start"
        manager.handleMessage(complete)

        complete.toolCallId = "small-failure"
        complete.toolResult = "Image file could not be opened"
        complete.observedState = "error"
        manager.handleMessage(complete)

        let session = try XCTUnwrap(manager.sessions.first)
        XCTAssertEqual(session.events.count, 3)
        for event in session.events.prefix(2) {
            XCTAssertTrue(event.isComplete)
            XCTAssertLessThan(event.result?.utf8.count ?? .max, 128)
            XCTAssertTrue(event.result?.contains("\(imageResult.utf8.count)") == true)
        }
        XCTAssertEqual(session.events.first?.input, start.toolInput)
        XCTAssertEqual(session.events.last?.result, complete.toolResult)

        XCTAssertTrue(persistence.save(session: session))
        let restored = try XCTUnwrap(persistence.restoreSession(sessionId: sessionID))
        XCTAssertTrue(restored.events.map(\.result) == session.events.map(\.result))
    }

    func testToolCompleteWithEmptyToolDoesNotCompletePendingEvent() throws {
        let sm = SessionManager()
        var start = DIMessage(type: .sessionStart, sessionId: "s1")
        start.agentType = "claude_code"
        sm.handleMessage(start)

        var toolStart = DIMessage(type: .toolStart, sessionId: "s1")
        toolStart.agentType = "claude_code"
        toolStart.tool = "bash"
        sm.handleMessage(toolStart)

        var complete = DIMessage(type: .toolComplete, sessionId: "s1")
        complete.agentType = "claude_code"
        complete.tool = ""
        sm.handleMessage(complete)

        let session = try XCTUnwrap(sm.sessions.first)
        let event = try XCTUnwrap(session.events.first { $0.tool == "bash" })
        XCTAssertFalse(event.isComplete)
    }

    func testToolCompleteWithNilToolDoesNotCompletePendingEvent() throws {
        let sm = SessionManager()
        var start = DIMessage(type: .sessionStart, sessionId: "s2")
        start.agentType = "claude_code"
        sm.handleMessage(start)

        var toolStart = DIMessage(type: .toolStart, sessionId: "s2")
        toolStart.agentType = "claude_code"
        toolStart.tool = "bash"
        sm.handleMessage(toolStart)

        var complete = DIMessage(type: .toolComplete, sessionId: "s2")
        complete.agentType = "claude_code"
        complete.tool = nil
        sm.handleMessage(complete)

        let session = try XCTUnwrap(sm.sessions.first)
        let event = try XCTUnwrap(session.events.first { $0.tool == "bash" })
        XCTAssertFalse(event.isComplete)
    }
}
