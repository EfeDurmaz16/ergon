#if DEBUG
    import Ergon
    import SwiftUI

    /// A single synthetic slot. Only the tool and its inverse change the displayed state.
    @MainActor @Observable
    private final class SampleSlot {
        var event: String?

        func set(_ title: String?) -> String {
            event = title
            return title ?? "Free"
        }
    }

    /// Exercises the SDK's reversible gate without a model request or calendar access.
    struct CalendarDemo: View {
        @State private var slot = SampleSlot()
        @State private var engine: Ergon?
        @State private var working = false
        @State private var errorText: String?

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                Text("Sample calendar").font(.headline)
                Text("09:00").font(.largeTitle.monospacedDigit())
                Text(slot.event ?? "Free").font(.title2)
                if let errorText {
                    Text(errorText)
                } else if working {
                    ProgressView()
                } else {
                    Button(engine == nil ? "Add sample event" : "Undo") {
                        working = true
                        Task {
                            defer { working = false }
                            do { try await toggleEvent() } catch { errorText = error.localizedDescription }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
            .padding(24)
        }

        private func toggleEvent() async throws {
            if let engine {
                guard let action = engine.undoable.last else { throw ErgonError.unknownApproval }
                _ = try await engine.undo(action.id)
                self.engine = nil
                return
            }
            let tool = DynamicTool(
                name: "addSampleEvent", description: "Fill the sample calendar slot.",
                arguments: [SchemaProperty(name: "title", description: "Event title", schema: .string(oneOf: []))],
                effect: .reversible,
                run: { [slot] args in await slot.set(args.string("title")) },
                undo: { [slot] _ in await slot.set(nil) })
            let log = URL.temporaryDirectory.appending(path: "sample-\(UUID()).jsonl")
            let engine = try Ergon(tools: [], dynamicTools: [tool], receiptsURL: log)
            _ = try await engine.invokeTool(named: tool.name, argumentsJSON: #"{"title":"Design review"}"#)
            self.engine = engine
        }
    }
#endif
