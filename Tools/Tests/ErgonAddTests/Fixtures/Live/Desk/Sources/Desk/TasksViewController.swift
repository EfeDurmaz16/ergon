import AppKit

struct TaskItem {
    var title: String
    var done = false
}

/// A window's content: one table of tasks.
final class TasksViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var tasks = [TaskItem(title: "Buy milk"), TaskItem(title: "Call Ada"), TaskItem(title: "Ship it")]
    let table = NSTableView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))

    /// The titles of the tasks selected in the front task list.
    var selectedTaskTitles: [String] {
        table.selectedRowIndexes.map { tasks[$0].title }
    }

    /// Mark the selected tasks as done.
    func completeSelectedTasks() {
        // Undo is the app's job, as for a menu command. No action name here: Ergon gives the
        // step one, so the Edit menu says "Undo Complete Selected Tasks".
        let before = tasks
        undoManager?.registerUndo(withTarget: self) { controller in
            controller.tasks = before
            controller.table.reloadData()
        }
        for row in table.selectedRowIndexes { tasks[row].done = true }
        table.reloadData(forRowIndexes: table.selectedRowIndexes, columnIndexes: [0])
    }

    override func loadView() {
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title")))
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = true
        let scroll = NSScrollView(frame: table.frame)
        scroll.documentView = table
        view = scroll
    }

    func numberOfRows(in tableView: NSTableView) -> Int { tasks.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let field = NSTextField(labelWithString: (tasks[row].done ? "done: " : "") + tasks[row].title)
        cell.addSubview(field)
        cell.textField = field
        return cell
    }
}
