#if os(macOS)
import AppKit
import SwiftUI

/// Renders the pane, or any other view, off screen, for tests and for documentation images. No window is shown.
@available(macOS 14, *)
@MainActor
enum PaneSnapshot {
    static func host<Content: View>(_ view: Content, height: CGFloat? = nil) -> NSHostingView<Content> {
        let host = NSHostingView(rootView: view)
        var size = host.fittingSize
        if let height { size.height = height }
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        return host
    }

    /// A PNG of the pane, at its ideal size or as tall as asked, so a long pane fits in one image.
    /// The window that backs the drawing is never put on screen.
    static func png<Content: View>(_ view: Content, appearance: NSAppearance.Name = .aqua, height: CGFloat? = nil) -> Data? {
        let host = host(view, height: height)
        let window = NSWindow(
            contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        defer { window.contentView = nil }
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }
}
#endif
