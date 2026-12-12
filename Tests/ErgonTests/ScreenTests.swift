import Testing

@testable import ErgonUI

struct ScreenTests {
    @Test func followUpsKeepTheirOrderWithoutBlankOrDuplicateActions() {
        #expect(
            followUpPrompts(["  Ankara'da hava? ", "\n", "Ankara'da hava?", "See tomorrow\n"])
                == ["Ankara'da hava?", "See tomorrow"])
    }
}
