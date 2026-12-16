import CoreGraphics
import Foundation
import Testing
import MarkCore

@Suite("Control models")
struct ControlModelsTests {
    @Test("MARK_VERSION is set")
    func versionIsSet() {
        #expect(!MARK_VERSION.isEmpty)
    }

    @Test("Frame geometry and CGRect conversion")
    func frameGeometry() {
        let frame = Frame(x: 10, y: 20, w: 100, h: 50)
        #expect(frame.x == 10)
        #expect(frame.y == 20)
        #expect(frame.w == 100)
        #expect(frame.h == 50)
        #expect(frame.cgRect == CGRect(x: 10, y: 20, width: 100, height: 50))
        #expect(frame.center == CGPoint(x: 60, y: 45))
        #expect(Frame(CGRect(x: 1, y: 2, width: 3, height: 4)) == Frame(x: 1, y: 2, w: 3, h: 4))
    }

    @Test("ObserveResult compactText and JSON roundtrip")
    func observeResult() throws {
        let element = UIElementItem(
            id: "e1",
            role: "AXButton",
            label: "Save",
            value: nil,
            identifier: "save-button",
            frame: Frame(x: 420, y: 180, w: 80, h: 28),
            actions: ["AXPress"],
            enabled: true,
            focused: true)

        let result = ObserveResult(
            snapshotId: "snap-1",
            app: AppInfo(name: "Example", bundleId: "com.example.App", pid: 1234),
            windowTitle: "Example Window",
            windowFrame: Frame(x: 0, y: 0, w: 1280, h: 800),
            screenSize: Frame(x: 0, y: 0, w: 1512, h: 982),
            focusedId: "e1",
            controlState: .acting,
            elements: [element],
            screenshotPath: "/tmp/example.png")

        let text = result.compactText()
        #expect(!text.isEmpty)
        #expect(text.contains("snapshot=snap-1"))
        #expect(text.contains("app=Example"))
        #expect(text.contains(#"window="Example Window""#))
        #expect(text.contains(#"[e1] Button "Save" @ (420,180 80x28)"#))
        #expect(text.contains("focused"))
        #expect(text.contains("[AXPress]"))

        let data = try MarkJSON.encoder.encode(result)
        let decoded = try MarkJSON.decoder.decode(ObserveResult.self, from: data)
        #expect(decoded == result)
        #expect(decoded.elements.first?.label == "Save")
    }

    @Test("RPCRequest and RPCResponse Codable roundtrip")
    func rpcRoundtrip() throws {
        let request = RPCRequest(
            id: "req-1",
            command: "observe",
            app: "Example",
            scope: .window,
            screenshot: true,
            interactiveOnly: true,
            maxElements: 50)
        let requestData = try MarkJSON.encoder.encode(request)
        let decodedRequest = try MarkJSON.decoder.decode(RPCRequest.self, from: requestData)
        #expect(decodedRequest == request)
        #expect(decodedRequest.command == "observe")
        #expect(decodedRequest.scope == .window)

        let act = ActResult(
            ok: true,
            action: "click",
            summary: "Clicked Save",
            method: "ax",
            target: "e1",
            point: [460, 194],
            error: nil,
            controlState: .acting)
        let status = ControlStatus(
            daemonVersion: MARK_VERSION,
            controlState: .idle,
            currentAction: nil,
            axTrusted: true,
            screenCapture: false,
            cachedElements: 1,
            lastSnapshotId: "snap-1",
            pauseReason: nil)
        let response = RPCResponse(
            id: "req-1",
            ok: true,
            error: nil,
            observe: nil,
            act: act,
            status: status)
        let responseData = try MarkJSON.encoder.encode(response)
        let decodedResponse = try MarkJSON.decoder.decode(RPCResponse.self, from: responseData)
        #expect(decodedResponse == response)
        #expect(decodedResponse.act?.summary == "Clicked Save")
        #expect(decodedResponse.status?.controlState == .idle)
    }

    @Test("KeyCombo parsing")
    func keyComboParsing() {
        let cmdK = KeyCombo.parse("cmd+k")
        #expect(cmdK?.keyCode == 40)
        #expect(cmdK?.flags.contains(.maskCommand) == true)
        #expect(cmdK?.display == "⌘K")

        let cmdShiftP = KeyCombo.parse("command+shift+p")
        #expect(cmdShiftP?.keyCode == 35)
        #expect(cmdShiftP?.flags.contains(.maskCommand) == true)
        #expect(cmdShiftP?.flags.contains(.maskShift) == true)
        #expect(cmdShiftP?.display == "⌘⇧P")

        let returnKey = KeyCombo.parse("return")
        #expect(returnKey?.keyCode == 36)
        #expect(returnKey?.display == "Return")

        let esc = KeyCombo.parse("esc")
        #expect(esc?.keyCode == 53)
        #expect(esc?.display == "Esc")
        #expect(KeyCombo.parse("escape")?.keyCode == 53)

        let up = KeyCombo.parse("up")
        #expect(up?.keyCode == 126)

        let f5 = KeyCombo.parse("f5")
        #expect(f5?.keyCode == 96)
        #expect(f5?.display == "F5")

        #expect(KeyCombo.parse("") == nil)
        #expect(KeyCombo.parse("cmd+") == nil)
        #expect(KeyCombo.parse("not-a-key") == nil)
        #expect(KeyCombo.parse("cmd+unknown") == nil)
    }
}
