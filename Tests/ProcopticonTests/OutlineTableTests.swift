import AppKit
import XCTest
@testable import Procopticon

/// The table behind the process list, driven without a window.
@MainActor
final class OutlineTableTests: XCTestCase {
    /// Rows are prepared on a background queue and applied on the main one, so the test waits
    /// for what it expects of them.
    private func waitUntil(_ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    /// Switching a long flat list to a tree with a row selected far down it. The outline reads
    /// the item of a row only when asked, so asking for the selection once the nodes were the
    /// tree's indexed the tree's few roots with the flat list's row and crashed.
    func testSelectionSurvivesSwitchingAFlatListToATree() {
        let table = OutlineTable<Int>(roots: Array(0..<500), children: nil, revision: 0,
                                      columns: [TableColumnSpec("number", "Number", text: { "\($0)" })],
                                      autosaveName: "OutlineTableTests", key: { AnyHashable($0) })
        let coordinator = OutlineTableCoordinator(table)
        let outline = KeyOutlineView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        coordinator.outline = outline
        coordinator.installColumns()
        outline.dataSource = coordinator
        outline.delegate = coordinator
        coordinator.reload(force: true)
        waitUntil { outline.numberOfRows == 500 }
        XCTAssertEqual(outline.numberOfRows, 500)

        outline.selectRowIndexes([400], byExtendingSelection: false)
        coordinator.parent.roots = [0]
        coordinator.parent.children = { $0 == 0 ? Array(1..<500) : [] }
        coordinator.reload(force: false)
        waitUntil { outline.numberOfChildren(ofItem: nil) == 1 }

        XCTAssertEqual(outline.numberOfRows, 500)
        XCTAssertEqual(coordinator.selectedItems(), [400])
    }

    /// The other way never crashed, but the selection has to survive it too.
    func testSelectionSurvivesSwitchingATreeToAFlatList() {
        let table = OutlineTable<Int>(roots: [0], children: { $0 == 0 ? Array(1..<500) : [] }, revision: 0,
                                      columns: [TableColumnSpec("number", "Number", text: { "\($0)" })],
                                      autosaveName: "OutlineTableTests", key: { AnyHashable($0) })
        let coordinator = OutlineTableCoordinator(table)
        let outline = KeyOutlineView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        coordinator.outline = outline
        coordinator.installColumns()
        outline.dataSource = coordinator
        outline.delegate = coordinator
        coordinator.reload(force: true)
        waitUntil { outline.numberOfRows == 500 }
        XCTAssertEqual(outline.numberOfRows, 500)

        outline.selectRowIndexes([400], byExtendingSelection: false)
        coordinator.parent.roots = Array(0..<500)
        coordinator.parent.children = nil
        coordinator.reload(force: false)
        waitUntil { outline.numberOfChildren(ofItem: nil) == 500 }

        XCTAssertEqual(outline.numberOfRows, 500)
        XCTAssertEqual(coordinator.selectedItems(), [400])
    }
}
