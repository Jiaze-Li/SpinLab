import AppKit
import SwiftUI
import Testing
@testable import SpinLabApp

@MainActor
@Suite("LibraryHoverPreviewAndDividerCursor")
struct LibraryHoverPreviewAndDividerCursorTests {

    @Test("divider cursor view never intercepts clicks or drags")
    func cursorViewIsTransparentToHits() {
        let view = ResizeCursorRectView(frame: NSRect(x: 0, y: 0, width: 9, height: 100))
        #expect(view.hitTest(NSPoint(x: 4, y: 50)) == nil)
    }

    @Test("divider cursor view installs and refreshes its rect inside a window without error")
    func cursorViewWorksInWindow() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: true)
        let view = ResizeCursorRectView(frame: NSRect(x: 0, y: 0, width: 9, height: 100))
        window.contentView?.addSubview(view)
        view.resetCursorRects()
        view.setFrameSize(NSSize(width: 9, height: 150))
        #expect(view.window === window)
        #expect(ResizeCursorRectView.cursor == NSCursor.resizeLeftRight)
    }
}
