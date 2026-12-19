import AppKit
import ErgonBarKit
import ErgonBarUI
import ErgonCatalog
@testable import ErgonLog
import Foundation
import SwiftUI
import Testing

/// Draws the menu bar window into a bitmap: an NSHostingView that is never put in a window, so
/// nothing appears on screen. The PNGs land in /tmp/ergon-bar-render-<pid> for a person to look at.
@MainActor
@Suite("Menu bar rendering", .realFoldersUntouched)
struct RenderTests {
    static let output = URL(filePath: "/tmp/ergon-bar-render-\(getpid())", directoryHint: .isDirectory)

    func render(_ model: BarModel, _ name: String) throws -> NSBitmapImageRep {
        let view = NSHostingView(rootView: BarView(model: model, timeZone: TimeZone(identifier: "UTC")!).fixedSize())
        view.appearance = NSAppearance(named: .aqua)
        view.frame = CGRect(origin: .zero, size: view.fittingSize)
        view.layoutSubtreeIfNeeded()
        #expect(view.window == nil)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try FileManager.default.createDirectory(at: Self.output, withIntermediateDirectories: true)
        try #require(bitmap.representation(using: .png, properties: [:]))
            .write(to: Self.output.appending(path: "\(name).png"))
        return bitmap
    }

    /// Pixels that are not the background: the view drew something.
    func inked(_ bitmap: NSBitmapImageRep) -> Int {
        var count = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                if let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0.1, color.brightnessComponent < 0.8 {
                    count += 1
                }
            }
        }
        return count
    }

    @Test func rendersAppsGrantsAndActivityOffscreen() throws {
        let fixture = BarFixture()
        defer { fixture.remove() }
        try fixture.register("notes", reads: ["look", "find"], writes: ["save"])
        try fixture.register("timer", installed: false)
        try fixture.store.allow("notes", client: "codex")
        try fixture.store.allow("notes", writes: true, client: "cursor")
        try fixture.store.setPaused(true, app: "notes", client: "cursor")
        try fixture.addReceipts(to: fixture.receipts("notes"))
        let model = BarModel(bar: fixture.bar())
        #expect(model.snapshot.apps.count == 2)

        let full = try render(model, "bar")
        #expect(full.pixelsWide >= 340)
        #expect(inked(full) > 500)

        // A change from the view model goes to the files and comes back in the snapshot.
        let cursor = try #require(model.snapshot.apps.first?.access.first { $0.client.key == "cursor" }?.client)
        model.setPaused(false, app: "notes", for: cursor)
        #expect(model.message == nil)
        #expect(model.snapshot.apps.first?.access.first { $0.client.key == "cursor" }?.paused == false)
        model.setPaused(true, app: "timer", for: cursor)
        #expect(model.message?.contains("timer has no grant for cursor") == true)

        let empty = try render(BarModel(bar: nil, snapshot: .empty), "empty")
        #expect(empty.pixelsHigh < full.pixelsHigh)
    }

    /// Orange pixels: red well above blue, clearly saturated.
    func orange(_ bitmap: NSBitmapImageRep) -> Int {
        var count = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.5 else { continue }
                if color.redComponent > 0.8, color.greenComponent > 0.35, color.greenComponent < 0.75, color.blueComponent < 0.3 { count += 1 }
            }
        }
        return count
    }

    /// An expired request is drawn in orange; the same log with only a denial has none.
    @Test func anExpiredRequestIsDrawnInOrange() throws {
        func drawn(_ outcomes: [String]) throws -> Int {
            let fixture = BarFixture()
            defer { fixture.remove() }
            try fixture.register("notes", writes: ["save"])
            let folder = fixture.receipts("notes")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try writeReceipts(outcomes, to: folder.appending(path: "receipts.jsonl"))
            return orange(try render(BarModel(bar: fixture.bar()), "expired-\(outcomes.count)"))
        }
        #expect(try drawn(["denied"]) == 0)
        #expect(try drawn(["denied", "expired"]) > 20)
    }
}
