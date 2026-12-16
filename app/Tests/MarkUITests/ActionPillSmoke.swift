import AppKit
import Testing
import MarkCore
import MarkUI

@Suite("Control UI smoke")
struct ActionPillSmoke {
    @Test("ActionPill shows acting, paused, and aborted states and hides cleanly", .timeLimit(.minutes(1)))
    @MainActor
    func actionPillStates() {
        let pill = ActionPill()
        #expect(!pill.isVisible)

        let states: [(ControlState, String, String?)] = [
            (.acting, "Clicking \"Save\"", "Esc×2 to stop"),
            (.paused, "Paused — mouse moved", "Resume to continue"),
            (.aborted, "Stopped — double-Esc", nil),
        ]
        for (state, text, hint) in states {
            pill.show(state: state, text: text, hint: hint)
            #expect(pill.isVisible, "\(state.rawValue) pill should be visible")
            pill.reposition()
            #expect(pill.isVisible)
        }

        pill.showOrb()
        #expect(pill.isVisible)
        let anchor = pill.anchorQuartzPoint
        #expect(anchor.x.isFinite && anchor.y.isFinite)

        pill.setHiddenForCapture(true)
        pill.setHiddenForCapture(false)
        #expect(pill.isVisible)

        pill.hide()
        #expect(!pill.isVisible)
        pill.hide()
        #expect(!pill.isVisible)
    }

    @Test("Toast builds and shows without crashing", .timeLimit(.minutes(1)))
    @MainActor
    func toastShows() {
        let toast = Toast()
        toast.show("Stopped")
        toast.show("Paused — mouse moved", symbol: "pause.circle.fill", tint: .systemOrange)
    }

    @Test("Menu bar icon resolves as an 18x18 template image")
    @MainActor
    func menuIconResolves() {
        let icon = markMenuIcon()
        #expect(icon != nil)
        #expect(icon?.isTemplate == true)
        #expect(icon?.size == NSSize(width: 18, height: 18))
    }
}
