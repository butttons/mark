import AppKit
import Testing
import MarkCore
import MarkUI

@Suite("Onboarding smoke")
struct OnboardingSmoke {
    @Test("OnboardingWindow builds and lays out cleanly", .timeLimit(.minutes(1)))
    @MainActor
    func builds() {
        let onboarding = OnboardingWindow()
        onboarding.layoutIfNeeded()
        #expect(onboarding.frame.width > 0)
        #expect(onboarding.frame.height > 0)
        onboarding.close()
    }
}
