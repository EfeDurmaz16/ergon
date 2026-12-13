# Feasibility check for a Swift capability macro

Run `Examples/CapabilityMacro/check.sh` on an Apple silicon Mac with Xcode 27.2. This opt-in compiler experiment uses SwiftSyntax from the active toolchain. The Ergon package has no plug-in target or dependency on SwiftSyntax.

```swift
@Capability(description: "Count words", effect: .read)
func countWords(text: String) -> Int {
    text.split(whereSeparator: \.isWhitespace).count
}
```

The [peer macro](../Examples/CapabilityMacro/ReadMacro.swift) adds a `countWordsTool()` factory. Its body calls `DynamicTool.read("countWords", description: "Count words", argument: "text", run: countWords)`. Swift infers the input and output types from the function. The host still chooses which tools to register. The [probe](../Examples/CapabilityMacro/Probe.swift) uses the existing `Capability` type alongside the attribute, checks the integer output schema, invokes the tool on three words and checks that an unsupported write fails compilation.

The prototype handles a single labeled input on a non-generic free function with an explicit result. Only mark a function as a read after reviewing its effects. The compiler cannot prove it is side-effect free. Use the typed closure API for writes and their required previews.

The script relies on the compiler plug-in loader and local SwiftPM build layout. Both can change with Xcode. A distributable version would need a [Swift macro target](https://docs.swift.org/latest/documentation/the-swift-programming-language/macros/) and a [SwiftSyntax release](https://github.com/swiftlang/swift-syntax/releases) compatible with each supported compiler. The regular SDK works without this experiment.
