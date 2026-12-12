# Review a generated answer

`ScreenPresenter` produces a structured answer from the request and grounding text. Pass tool results as grounding and keep the original results available. The generated summary and facts can still be wrong.

Use a suggestion as an editable draft. An app can hold it in SwiftUI state and submit it only after the user reviews it.

```swift
import ErgonUI
import SwiftUI

struct Answer: View {
    let screen: ErgonScreen.PartiallyGenerated
    @State private var draft = ""

    var body: some View {
        VStack {
            ErgonScreenView(screen) { draft = $0 }
            TextField("Review follow-up", text: $draft, axis: .vertical)
        }
    }
}
```

The demo asks before replacing a draft. Its Send button is the only path from a suggestion to the router. During generation, the answer view disables follow-ups until the turn finishes. If generation fails, the transcript remains visible. This is a host decision. An SDK host controls its own suggestion callback.

To check the layout in Xcode, add `-previewScreen` to the demo scheme's launch arguments. This opens a fixed weather answer and the same draft editor with no Send action. No router, keychain client, or model session is created by the preview. Try a narrow display and a large Dynamic Type size. Fact values should move below their labels and long suggestions should wrap. Tap two different suggestions to try keeping or replacing your draft.

Run `GenerativeUITests/testSuggestionsBecomeDrafts` for the simulator interaction check. The screenshot uses fixture data and does not measure live model quality.
