import AppKit
import SwiftUI

/// The Mac wrapper around the shared `InboxView`: auto-sizes the window to the
/// loaded rows on first sync and applies browser-style zoom.
struct RootView: View {
    typealias Presentation = InboxPresentation

    @Environment(AppModel.self) private var app
    @Environment(\.uiFontScale) private var uiFontScale

    @State private var lockedIdealHeight: CGFloat?

    var presentation: Presentation = .window

    var body: some View {
        InboxView(
            presentation: presentation,
            idealHeight: currentIdealHeight,
            onFirstSyncCompleted: {
                if presentation == .window, lockedIdealHeight == nil {
                    let target = computeIdealContentHeight()
                    lockedIdealHeight = target
                    resizeWindowHeight(to: target)
                }
            }
        )
        // Browser-style zoom. .scaleEffect alone scales the rendered output
        // but NOT the layout bounds — at scale > 1.0 the Table lays out
        // against the full window width, then renders at width * scale, so
        // the right edge spills outside the window with no horizontal
        // scroll. BrowserZoomEffect wraps the content in a GeometryReader
        // and compensates the inner frame to `bounds / scale` so layout is
        // computed against the smaller pixel space, then scales the result
        // back up. Table's column auto-sizing and internal NSScrollView see
        // real, compensated bounds — both scroll axes work, columns
        // compress instead of overflowing.
        //
        // At identity (1.0) we return the content untouched so SwiftUI
        // doesn't install a CATransform layer that would block scroll-wheel
        // hit testing on the Table's NSScrollView.
        .modifier(BrowserZoomEffect(scale: uiFontScale))
    }

    /// Resize the live NSWindow to the target content height, anchored to the
    /// window's current top edge so the title bar stays put. SwiftUI's
    /// `.windowResizability(.contentSize)` only honors `idealHeight` at window
    /// creation, so once the window is on-screen we drive AppKit directly.
    /// Deferred a few frames so the loading-state transition completes before
    /// the resize animation kicks in.
    private func resizeWindowHeight(to targetContentHeight: CGFloat) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard let window = NSApp.windows.first(where: {
                $0.styleMask.contains(.titled) && $0.contentView != nil
            }) else { return }

            let currentFrame = window.frame
            let currentContent = window.contentRect(forFrameRect: currentFrame)
            let targetContentRect = NSRect(
                x: currentContent.origin.x,
                y: currentContent.origin.y,
                width: currentContent.width,
                height: targetContentHeight
            )
            let targetFrame = window.frameRect(forContentRect: targetContentRect)

            // Clamp against the screen the window currently lives on (falling
            // back to main, then to the current frame as a no-op). Without
            // this, a remembered position near the screen bottom would push
            // the resized window's bottom edge off-screen — see #29.
            let visibleFrame =
                window.screen?.visibleFrame
                ?? NSScreen.main?.visibleFrame
                ?? currentFrame
            let newFrame = WindowResizeClamp.clampedFrame(
                currentFrame: currentFrame,
                targetFrameHeight: targetFrame.height,
                visibleFrame: visibleFrame
            )

            window.setFrame(newFrame, display: true, animate: true)
        }
    }

    private var currentIdealHeight: CGFloat {
        if presentation == .menuBar { return 520 }
        return lockedIdealHeight ?? loadingIdealHeight
    }

    private var loadingIdealHeight: CGFloat { 320 }

    /// Compute the window's ideal content height from the current snapshot.
    /// With `.windowResizability(.contentSize)` the `WindowGroup` follows this
    /// value, so we apply it once on first-sync completion to grow the window
    /// to fit the loaded data. Capped at 80% of the screen's visible height.
    private func computeIdealContentHeight() -> CGFloat {
        let screenHeight =
            NSScreen.main?.visibleFrame.height
            ?? InboxWindowHeight.fallbackScreenHeight
        return InboxWindowHeight.compute(
            authoredPRCount: app.snapshot?.authoredPRs.count ?? 0,
            reviewRequestedPRCount: app.reviewSection.count,
            assignedIssueCount: app.snapshot?.assignedIssues.count ?? 0,
            screenVisibleHeight: screenHeight
        )
    }

    // MARK: - Browser-style zoom modifier

    /// Browser-style zoom: lay content out against a frame of `bounds / scale`,
    /// then scale the rendered output back up. This way Table's column
    /// auto-sizing and the internal NSScrollView see real, compensated layout
    /// bounds — columns compress instead of overflowing off-screen, and both
    /// scroll axes work.
    ///
    /// At identity (1.0) we return the content untouched. SwiftUI's
    /// `.scaleEffect(1.0, …)` still installs a CATransform layer that
    /// interferes with scroll-wheel hit testing on the `NSScrollView` backing
    /// `Table`, so the identity passthrough is load-bearing for default zoom.
    private struct BrowserZoomEffect: ViewModifier {
        let scale: CGFloat

        func body(content: Content) -> some View {
            if abs(scale - 1.0) < 0.001 {
                content
            } else {
                GeometryReader { proxy in
                    content
                        .frame(
                            width: proxy.size.width / scale,
                            height: proxy.size.height / scale
                        )
                        .scaleEffect(scale, anchor: .topLeading)
                }
            }
        }
    }
}
