import Foundation
import SwiftData

/// One row of the shopping list, stored with SwiftData.
@Model
final class Item {
    var name: String
    var bought: Bool

    init(name: String, bought: Bool = false) {
        self.name = name
        self.bought = bought
    }

    /// Mark the selected item as bought.
    func markBought() {
        bought = true
    }
}
