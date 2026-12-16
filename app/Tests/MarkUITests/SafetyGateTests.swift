import CoreGraphics
import Foundation
import Testing
import MarkCore

@Suite("SafetyGate")
struct SafetyGateTests {
    private func expectSuccess(_ result: Result<Void, SafetyError>, _ context: String = "") {
        if case .failure(let error) = result {
            Issue.record("beginAction failed\(context.isEmpty ? "" : " (\(context))"): \(error)")
        }
    }

    private func expectPausedFailure(_ result: Result<Void, SafetyError>) {
        switch result {
        case .success:
            Issue.record("beginAction should fail while paused")
        case .failure(let error):
            guard case .pausedByUser = error else {
                Issue.record("expected pausedByUser, got \(error)")
                return
            }
        }
    }

    private func isPaused(_ error: SafetyError?) -> Bool {
        guard let error else { return false }
        if case .pausedByUser = error { return true }
        return false
    }

    private func isAborted(_ error: SafetyError?) -> Bool {
        guard let error else { return false }
        if case .abortedByUser = error { return true }
        return false
    }

    @Test("beginAction and finishAction transition between idle and acting")
    func beginFinishCycle() {
        let gate = SafetyGate()
        #expect(gate.state == .idle)
        #expect(gate.currentAction == nil)
        #expect(gate.isInterrupted() == nil)

        expectSuccess(gate.beginAction("Click Save"), "from idle")
        #expect(gate.state == .acting)
        #expect(gate.currentAction == "Click Save")
        #expect(gate.isInterrupted() == nil)

        gate.finishAction()
        #expect(gate.state == .idle)
        #expect(gate.currentAction == nil)
        #expect(gate.isInterrupted() == nil)
    }

    @Test("mouse jitter under 10pt is ignored; >= 10pt pauses and blocks new actions")
    func mouseMovePause() {
        let gate = SafetyGate()
        expectSuccess(gate.beginAction("Click Save"), "from idle")
        let t0 = Date()

        #expect(gate.handlePhysicalMouseMove(to: CGPoint(x: 100, y: 100), now: t0) == false)
        #expect(gate.state == .acting)

        #expect(gate.handlePhysicalMouseMove(
            to: CGPoint(x: 105, y: 100),
            now: t0.addingTimeInterval(0.02)) == false)
        #expect(gate.state == .acting)
        #expect(gate.currentAction == "Click Save")

        #expect(gate.handlePhysicalMouseMove(
            to: CGPoint(x: 110, y: 100),
            now: t0.addingTimeInterval(0.04)) == true)
        #expect(gate.state == .paused)
        #expect(gate.currentAction == nil)
        #expect(gate.reason == "Paused — mouse moved")
        #expect(isPaused(gate.isInterrupted()))

        expectPausedFailure(gate.beginAction("Click Cancel"))
        #expect(gate.state == .paused)
        #expect(isPaused(gate.isInterrupted()))
    }

    @Test("synthetic event classification uses user data and recent noted events")
    func syntheticEventClassification() {
        let gate = SafetyGate()
        #expect(SafetyGate.syntheticUserData == 0x4D41524B)

        let t0 = Date()
        #expect(gate.isSyntheticEvent(
            userData: SafetyGate.syntheticUserData,
            location: nil,
            now: t0))
        #expect(gate.isSyntheticEvent(
            userData: SafetyGate.syntheticUserData,
            location: CGPoint(x: 999, y: 999),
            now: t0.addingTimeInterval(10)))

        #expect(gate.isSyntheticEvent(
            userData: 0,
            location: CGPoint(x: 42, y: 42),
            now: t0) == false)

        gate.noteSyntheticEvent(at: CGPoint(x: 200, y: 150), now: t0)
        #expect(gate.isSyntheticEvent(
            userData: 0,
            location: CGPoint(x: 202, y: 151),
            now: t0.addingTimeInterval(0.04)))
        #expect(gate.isSyntheticEvent(
            userData: 0,
            location: CGPoint(x: 202, y: 151),
            now: t0.addingTimeInterval(0.2)) == false)
        #expect(gate.isSyntheticEvent(
            userData: 0,
            location: CGPoint(x: 300, y: 150),
            now: t0.addingTimeInterval(0.04)) == false)
    }

    @Test("double Esc hard-aborts; single or slow Esc presses do not")
    func doubleEscAbort() {
        let gate = SafetyGate()
        expectSuccess(gate.beginAction("Click Save"), "from idle")
        let t0 = Date()

        #expect(gate.handlePhysicalKeyDown(keyCode: 53, modifiersEmpty: true, now: t0) == false)
        #expect(gate.state == .acting)
        #expect(gate.isInterrupted() == nil)

        #expect(gate.handlePhysicalKeyDown(
            keyCode: 53,
            modifiersEmpty: true,
            now: t0.addingTimeInterval(0.2)) == true)
        #expect(gate.state == .aborted)
        #expect(gate.currentAction == nil)
        #expect(gate.reason == "Stopped — double-Esc")
        #expect(isAborted(gate.isInterrupted()))

        let slowGate = SafetyGate()
        expectSuccess(slowGate.beginAction("Click Cancel"), "from idle")
        #expect(slowGate.handlePhysicalKeyDown(keyCode: 53, modifiersEmpty: true, now: t0) == false)
        #expect(slowGate.handlePhysicalKeyDown(
            keyCode: 53,
            modifiersEmpty: true,
            now: t0.addingTimeInterval(0.8)) == false)
        #expect(slowGate.state == .acting)
        #expect(slowGate.isInterrupted() == nil)
    }

    @Test("physical Esc is never misclassified as synthetic right after a synthetic click")
    func physicalEscNotSyntheticAfterClick() {
        let gate = SafetyGate()
        let t0 = Date()
        gate.noteSyntheticEvent(at: CGPoint(x: 200, y: 150), now: t0)
        // Mouse event near synthetic point is synthetic, but physical keyDown is NOT.
        #expect(gate.isSyntheticEvent(userData: 0, location: CGPoint(x: 200, y: 150), now: t0.addingTimeInterval(0.02)) == true)
        #expect(gate.isSyntheticKeyEvent(userData: 0) == false)
        #expect(gate.isSyntheticKeyEvent(userData: SafetyGate.syntheticUserData) == true)
    }

    @Test("human stops require human confirmation to resume; System-1 confirmation pauses allow agent resume")
    func humanOnlyResumeLock() {
        let t0 = Date()
        let escGate = SafetyGate()
        expectSuccess(escGate.beginAction("Click"), "from idle")
        _ = escGate.handlePhysicalKeyDown(keyCode: 53, modifiersEmpty: true, now: t0)
        #expect(escGate.handlePhysicalKeyDown(keyCode: 53, modifiersEmpty: true, now: t0.addingTimeInterval(0.2)) == true)
        #expect(escGate.state == .aborted)
        #expect(escGate.requiresHumanResume == true)

        // Agent / MCP cannot self-resume a double-Esc abort.
        if case .failure(let err) = escGate.tryResume(humanConfirmed: false) {
            #expect(err.code == "human_resume_required")
        } else {
            Issue.record("expected tryResume(humanConfirmed: false) to fail after double-Esc")
        }
        #expect(escGate.state == .aborted)

        // Human confirmation clears the lock.
        expectSuccess(escGate.tryResume(humanConfirmed: true), "human resume after double-Esc")
        #expect(escGate.state == .idle)
        #expect(escGate.requiresHumanResume == false)

        // Mouse-move pause also requires human resume.
        let mouseGate = SafetyGate()
        expectSuccess(mouseGate.beginAction("Type"), "from idle")
        _ = mouseGate.handlePhysicalMouseMove(to: CGPoint(x: 10, y: 10), now: t0)
        #expect(mouseGate.handlePhysicalMouseMove(to: CGPoint(x: 40, y: 10), now: t0.addingTimeInterval(0.05)) == true)
        #expect(mouseGate.requiresHumanResume == true)
        if case .failure(let err) = mouseGate.tryResume(humanConfirmed: false) {
            #expect(err.code == "human_resume_required")
        } else {
            Issue.record("expected tryResume(humanConfirmed: false) to fail after mouse move")
        }
        #expect(mouseGate.state == .paused)

        // System-1 confirmation pause does NOT set requiresHumanResume.
        let confirmGate = SafetyGate()
        confirmGate.pauseForConfirmation(reason: "Confirm destructive action (95%): Delete")
        #expect(confirmGate.state == .paused)
        #expect(confirmGate.requiresHumanResume == false)
        expectSuccess(confirmGate.tryResume(humanConfirmed: false), "agent resume after user confirmed guardrail")
        #expect(confirmGate.state == .idle)
    }

    @Test("resume clears paused and aborted; manualStop aborts")
    func resumeAndManualStop() {
        let paused = SafetyGate()
        expectSuccess(paused.beginAction("Click"), "from idle")
        _ = paused.handlePhysicalMouseMove(to: CGPoint(x: 10, y: 10), now: Date())
        _ = paused.handlePhysicalMouseMove(to: CGPoint(x: 30, y: 10), now: Date())
        #expect(paused.state == .paused)

        paused.resume()
        #expect(paused.state == .idle)
        #expect(paused.reason == nil)
        #expect(paused.currentAction == nil)
        #expect(paused.isInterrupted() == nil)
        expectSuccess(paused.beginAction("Click again"), "after resume")

        let aborted = SafetyGate()
        expectSuccess(aborted.beginAction("Type"), "from idle")
        aborted.manualStop()
        #expect(aborted.state == .aborted)
        #expect(aborted.currentAction == nil)
        #expect(aborted.reason == "Stopped by user")
        #expect(isAborted(aborted.isInterrupted()))

        aborted.resume()
        #expect(aborted.state == .idle)
        #expect(aborted.reason == nil)
        #expect(aborted.currentAction == nil)
        #expect(aborted.isInterrupted() == nil)

        let manual = SafetyGate()
        manual.manualStop(reason: "Custom stop")
        #expect(manual.state == .aborted)
        #expect(manual.reason == "Custom stop")
    }
}
