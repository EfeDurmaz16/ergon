import Testing

@testable import ErgonUI

struct ScreenTests {
    @available(macOS 26.0, iOS 26.1, *)
    @Test func followUpsKeepTheirOrderWithoutBlankOrDuplicateActions() {
        #expect(
            followUpPrompts(["  Ankara'da hava? ", "\n", "Ankara'da hava?", "See tomorrow\n"])
                == ["Ankara'da hava?", "See tomorrow"])
    }
}
