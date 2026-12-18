import Foundation
import Testing
import ErgonScan

@Suite("Menu commands a project declares")
struct MenuCommandsTests {
    private func project(_ files: [String: String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ergon-menus-\(UUID().uuidString)")
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        return root
    }

    private let storyboard = """
    <?xml version="1.0" encoding="UTF-8"?>
    <document type="com.apple.InterfaceBuilder3.Cocoa.Storyboard.XIB" version="3.0">
        <scenes><scene sceneID="a"><objects><application id="b">
            <menu key="mainMenu" title="Main Menu" systemMenu="main" id="29">
                <items>
                    <menuItem title="Text" id="1">
                        <menu key="submenu" title="Text" id="2">
                            <items>
                                <menuItem title="Lines" id="3">
                                    <menu key="submenu" title="Lines" id="4">
                                        <items>
                                            <menuItem title="Sort" id="5"><connections><action selector="sortLinesAscending:" target="x" id="6"/></connections></menuItem>
                                            <menuItem isSeparatorItem="YES" id="7"/>
                                            <menuItem title="Export…" id="8"><connections><action selector="export:" target="x" id="9"/></connections></menuItem>
                                        </items>
                                    </menu>
                                </menuItem>
                                <menuItem title="No Action Yet" id="10"/>
                            </items>
                        </menu>
                    </menuItem>
                </items>
            </menu>
        </application>
        <menu title="Context" id="50"><items><menuItem title="Not In The Main Menu" id="51"><connections><action selector="x:" target="x" id="52"/></connections></menuItem></items></menu>
        </objects></scene></scenes>
    </document>
    """

    @Test func aStoryboardGivesEveryCommandOfTheMainMenuWithItsAction() throws {
        let root = try project(["App/Base.lproj/Main.storyboard": storyboard, "App/tr.lproj/Main.storyboard": storyboard])
        defer { try? FileManager.default.removeItem(at: root) }
        let found = MenuCommands.find(root: root.path)
        // The translated copy and the context menu are left out, the separator is no command.
        #expect(found.map(\.id) == ["menu:Text > Lines > Sort", "menu:Text > Lines > Export…", "menu:Text > No Action Yet"])
        #expect(found.map(\.action) == ["sortLinesAscending:", "export:", nil])
        #expect(found[0].file == "App/Base.lproj/Main.storyboard")
    }

    @Test func swiftUICommandsGiveTheirButtonsUnderTheMenuTheyGoIn() throws {
        let root = try project(["Sources/App/Commands.swift": """
        import SwiftUI
        struct NoteCommands: Commands {
            var body: some Commands {
                CommandMenu("Note") {
                    Button("Make Uppercase") { }
                    Menu("Export As") { Button("PDF…") { } }
                    Button(title) { }
                }
                CommandGroup(after: .newItem) { Button("New From Clipboard") { } }
                CommandGroup(replacing: .appInfo) { Button("About") { } }
            }
        }
        struct Elsewhere: View { var body: some View { Button("Not A Menu Command") { } } }
        """])
        defer { try? FileManager.default.removeItem(at: root) }
        // A title that is not a literal, the app menu and a button in a view are not listed.
        #expect(MenuCommands.find(root: root.path).map(\.id) == ["menu:Note > Make Uppercase", "menu:Note > Export As > PDF…", "menu:File > New From Clipboard"])
    }

    @Test func anIdIsATitlePathAndGivesAToolName() {
        #expect(MenuCommands.path(ofID: "menu:Text > Lines > Sort by Pattern…") == ["Text", "Lines", "Sort by Pattern…"])
        #expect(MenuCommands.path(ofID: "menu:Export") == nil)
        #expect(MenuCommands.path(ofID: "Sources/A.swift#A.b()") == nil)
        #expect(MenuCommands.toolName("Sort by Pattern…") == "sortByPattern")
        #expect(MenuCommands.toolName("3D View") == "menu3dView")
        let candidate = MenuCommands.candidate(path: ["Text", "Sort"])
        #expect(candidate.binding.status == .bindable && candidate.binding.inputs.isEmpty && candidate.signature.name == "sort")
    }
}
