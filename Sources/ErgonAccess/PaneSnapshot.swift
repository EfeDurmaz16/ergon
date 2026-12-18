#if os(macOS)
import AppKit
import SwiftUI

/// Renders the pane off screen, for tests and for documentation images. No window is shown.
@MainActor
enum PaneSnapshot {
    static func host(_ view: ErgonAccessView) -> NSHostingView<ErgonAccessView> {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        return host
    }

    /// A PNG of the pane. The window that backs the drawing is never put on screen.
    static func png(_ view: ErgonAccessView, appearance: NSAppearance.Name = .aqua) -> Data? {
        let host = host(view)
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
