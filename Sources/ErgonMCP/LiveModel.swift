#if canImport(SwiftUI) && canImport(AppKit) && !targetEnvironment(macCatalyst)
import AppKit
import SwiftUI

extension View {
    /// Says that this view's window shows `model`, so an action bound with
    /// `ergon add --receiver current` runs on the model of the window the user is working in.
    ///
    ///     WindowGroup {
    ///         LibraryView(library: library).ergonLive(library)
    ///     }
    ///
    /// The model is held weakly and is forgotten when the view leaves its window. It changes
    /// nothing the user sees. With several windows, each one attaches its own model.
    public func ergonLive(_ model: AnyObject) -> some View {
        background(LiveModelAttachment(model: model))
    }
}

extension View {
    /// Says that this view's window edits `value`, such as the `FileDocument` struct of a
    /// `DocumentGroup` scene. A struct cannot be found again, so the window attaches a box around
    /// the binding and an action bound with `ergon add --receiver current` reads and writes
    /// through it.
    ///
    ///     DocumentGroup(newDocument: TextFile()) { file in
    ///         TextEditor(text: file.$document.text).ergonLive(file.$document)
    ///     }
    public func ergonLive<Value>(_ value: Binding<Value>) -> some View {
        background(LiveValueAttachment(binding: value))
    }
}

/// Keeps one box per view, pointed at the newest binding.
private struct LiveValueAttachment<Value>: NSViewRepresentable {
    let binding: Binding<Value>

    func makeNSView(context: Context) -> LiveModelAttachment.Probe {
        let probe = LiveModelAttachment.Probe()
        let box = ErgonLiveValue<Value>(get: { binding.wrappedValue }, set: { binding.wrappedValue = $0 })
        probe.owned = box
        probe.model = box
        return probe
    }

    func updateNSView(_ probe: LiveModelAttachment.Probe, context: Context) {
        (probe.owned as? ErgonLiveValue<Value>)?.rebind(get: { binding.wrappedValue }, set: { binding.wrappedValue = $0 })
    }

    static func dismantleNSView(_ probe: LiveModelAttachment.Probe, coordinator: ()) {
        probe.detach()
    }
}

/// An empty view that learns which window it is in.
struct LiveModelAttachment: NSViewRepresentable {
    let model: AnyObject

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.model = model
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) {
        guard probe.model !== model else { return }
        probe.detach()
        probe.model = model
        probe.attach()
    }

    static func dismantleNSView(_ probe: Probe, coordinator: ()) {
        probe.detach()
    }

    final class Probe: NSView {
        weak var model: AnyObject?
        /// A box this view made itself, which nothing else keeps alive.
        var owned: AnyObject?
        private weak var attached: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            attach()
        }

        func attach() {
            guard let model, let window else { return }
            ErgonLiveObject.attach(model, to: window)
            attached = window
        }

        func detach() {
            guard let model, let attached else { return }
            ErgonLiveObject.detach(model, from: attached)
            self.attached = nil
        }
    }
}
#endif
