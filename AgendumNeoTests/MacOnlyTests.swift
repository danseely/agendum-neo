import Testing
import Foundation
import CoreGraphics
@testable import AgendumNeo

// Tests for Mac-only code in `AgendumNeo/`: the `gh` CLI wrapper and window
// sizing. Tests for shared code (`Shared/`) live in the other files.

@Suite("GH CLI")
struct GHCLITests {

    @Test("GH CLI missing message is actionable")
    func ghCLIMissingMessage() {
        let message = "gh not found in PATH. Install via Homebrew or run from a terminal."
        #expect(String(describing: GHCLIError.ghNotInstalled) == message)
        #expect(GHCLIError.ghNotInstalled.localizedDescription == message)
    }

    @Test("GH CLI search path covers common Mac install locations")
    func ghCLISearchPath() {
        let components = GHCLI.ghSearchPath.split(separator: ":").map(String.init)
        #expect(components == ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"])
    }

    @Test("GH CLI environment preserves auth context")
    func ghCLIEnvironmentPreservesAuthContext() {
        let environment = GHCLI.ghProcessEnvironment(base: [
            "HOME": "/Users/tester",
            "GH_CONFIG_DIR": "/Users/tester/.config/gh",
            "PATH": "/custom/bin"
        ])

        #expect(environment["PATH"] == GHCLI.ghSearchPath)
        #expect(environment["HOME"] == "/Users/tester")
        #expect(environment["GH_CONFIG_DIR"] == "/Users/tester/.config/gh")
    }
}

@Suite("Inbox window height")
struct InboxWindowHeightTests {

    @Test("Empty snapshot stays at or above the minimum floor")
    func emptySnapshotClampsToFloor() {
        let height = InboxWindowHeight.compute(
            authoredPRCount: 0,
            reviewRequestedPRCount: 0,
            assignedIssueCount: 0,
            screenVisibleHeight: 1000
        )
        // Each empty section still renders one "No ..." row, so the
        // computed height sits just above the 320 floor. The clamp
        // guarantees we never drop below it.
        #expect(height >= InboxWindowHeight.minimumHeight)
        // And the cap is far away, so the floor is the only thing
        // keeping us honest here.
        let cap = 1000 * InboxWindowHeight.screenFraction
        #expect(height < cap)
    }

    @Test("Small snapshot lands between floor and screen cap")
    func smallSnapshotBelowScreenCap() {
        let screen: CGFloat = 1000
        let height = InboxWindowHeight.compute(
            authoredPRCount: 2,
            reviewRequestedPRCount: 1,
            assignedIssueCount: 0,
            screenVisibleHeight: screen
        )
        let cap = screen * InboxWindowHeight.screenFraction
        #expect(height >= InboxWindowHeight.minimumHeight)
        #expect(height <= cap)
    }

    @Test("Huge snapshot is clamped to 80% of screen height")
    func hugeSnapshotClampsToScreenCap() {
        let screen: CGFloat = 1000
        let height = InboxWindowHeight.compute(
            authoredPRCount: 50,
            reviewRequestedPRCount: 50,
            assignedIssueCount: 50,
            screenVisibleHeight: screen
        )
        #expect(height == screen * InboxWindowHeight.screenFraction)
    }

    @Test("Default screen height parameter is deterministic")
    func defaultScreenHeightIsDeterministic() {
        // Callers without an NSScreen (and tests) should get a stable
        // ceiling derived from the documented fallback, not the host's
        // physical display.
        let height = InboxWindowHeight.compute(
            authoredPRCount: 100,
            reviewRequestedPRCount: 100,
            assignedIssueCount: 100
        )
        let expectedCap =
            InboxWindowHeight.fallbackScreenHeight
            * InboxWindowHeight.screenFraction
        #expect(height == expectedCap)
    }
}

@Suite("Window resize clamp")
struct WindowResizeClampTests {

    // A typical screen: 1440x900 with the menu bar excluded.
    private let visibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 875)

    @Test("Target fits within the screen — frame uses the full target height")
    func targetFitsUnclamped() {
        // Window top at y=800, target height 400 — bottom lands at 400,
        // safely above visibleFrame.minY (0).
        let current = CGRect(x: 100, y: 600, width: 720, height: 200)
        let clamped = WindowResizeClamp.clampedFrame(
            currentFrame: current,
            targetFrameHeight: 400,
            visibleFrame: visibleFrame
        )
        #expect(clamped.height == 400)
        // Anchored to the current top edge.
        #expect(clamped.maxY == current.maxY)
    }

    @Test("Target overflows below — height shrinks so the bottom stays on screen")
    func clampsHeightWhenWindowSitsLow() {
        // Window top at y=300, only 300pt of vertical room down to the
        // bottom of the visible frame. Asking for 600 should clamp to 300.
        let current = CGRect(x: 100, y: 100, width: 720, height: 200)
        let clamped = WindowResizeClamp.clampedFrame(
            currentFrame: current,
            targetFrameHeight: 600,
            visibleFrame: visibleFrame
        )
        #expect(clamped.height == 300)
        #expect(clamped.minY == visibleFrame.minY)
        #expect(clamped.maxY == current.maxY)
    }

    @Test("Top above the screen is pulled back to the visible top edge")
    func clampsTopWhenWindowSitsHigh() {
        // Pathological remembered frame: top above the visible area.
        let current = CGRect(x: 100, y: 800, width: 720, height: 200)
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let clamped = WindowResizeClamp.clampedFrame(
            currentFrame: current,
            targetFrameHeight: 400,
            visibleFrame: visible
        )
        #expect(clamped.maxY == visible.maxY)
        #expect(clamped.height == 400)
    }

    @Test("Empty visible frame is a no-op")
    func emptyVisibleFrameIsNoOp() {
        let current = CGRect(x: 100, y: 100, width: 720, height: 200)
        let clamped = WindowResizeClamp.clampedFrame(
            currentFrame: current,
            targetFrameHeight: 600,
            visibleFrame: .zero
        )
        #expect(clamped == current)
    }
}
