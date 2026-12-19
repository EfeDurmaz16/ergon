import Kit
import SwiftUI

@main
struct SyncedApp: App {
    var body: some Scene { WindowGroup { Text(Store.shared.exist(key: "a") ? "yes" : "no") } }
}
