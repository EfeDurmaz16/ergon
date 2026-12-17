import SwiftUI

@main
struct TimesheetApp: App {
    @State private var sheet = Timesheet.load()

    var body: some Scene {
        WindowGroup("Timesheet") {
            List(sheet.projects(), id: \.self) { project in
                LabeledContent(project, value: String(format: "%.2f h", sheet.hoursLogged(on: project)))
            }
            .frame(minWidth: 320, minHeight: 200)
        }
    }
}
