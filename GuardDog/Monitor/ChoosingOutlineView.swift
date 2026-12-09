import AppKit

/// A list whose rows can be chosen several at a time (Details', and the Map view's panel). A plain click on one of the
/// rows chosen chooses it alone at once, as a click on any other row would. AppKit would leave them all chosen, wait
/// for a double-click, then choose whichever row is at that place in the list by then: with the traffic moving the
/// rows, often another one. ⌘-click, ⇧-click, a drag and a double-click stay AppKit's.
class ChoosingOutlineView: NSOutlineView {
    /// Whether clicking the only row chosen lets go of it.
    var clickLetsGo = false

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        let before = selectedRowIndexes
        // A plain click on a row chosen: no ⌘ or ⇧, not the second click of a double-click, not on its disclosure
        // triangle (which only opens or closes it).
        let plain = row >= 0 && before.contains(row) && event.clickCount == 1
            && event.modifierFlags.intersection([.command, .shift]).isEmpty && !frameOfOutlineCell(atRow: row).contains(point)
        guard plain, before.count > 1 else {
            super.mouseDown(with: event)
            if plain, clickLetsGo, selectedRowIndexes == before { deselectAll(nil) }
            return
        }
        window?.makeFirstResponder(self)
        selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        if let action { sendAction(action, to: target) }
    }
}
