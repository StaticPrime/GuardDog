import AppKit

/// A list whose rows can be chosen several at a time (Details', and the Map view's panel). A plain click on one of the
/// rows chosen chooses it alone at once, as a click on any other row would. AppKit would leave them all chosen, wait
/// for a double-click, then choose whichever row is at that place in the list by then: with the traffic moving the
/// rows, often another one. ⌘-click, ⇧-click, a drag and a double-click stay AppKit's.
class ChoosingOutlineView: NSOutlineView {
    /// Whether clicking the only row chosen lets go of it.
    var clickLetsGo = false
    /// Whether every other row is striped, in rounded stripes inset as the rows' highlights are, over the panel the list
    /// lies on (its own background is clear). AppKit's alternating rows run edge to edge.
    var isStriped = false

    override func drawBackground(inClipRect clipRect: NSRect) {
        super.drawBackground(inClipRect: clipRect)
        guard isStriped, rowHeight > 0 else { return }
        Theme.stripeNS.setFill()
        // Down the rows, and on past the last one to the bottom of the list.
        var top = numberOfRows > 0 ? rect(ofRow: 0).minY : 0
        var row = 0
        while top < clipRect.maxY {
            let height = row < numberOfRows ? rect(ofRow: row).height : rowHeight + intercellSpacing.height
            if row % 2 == 1, top + height > clipRect.minY {
                NSBezierPath(roundedRect: NSRect(x: 10, y: top, width: bounds.width - 20, height: height), xRadius: 5, yRadius: 5).fill()
            }
            top += height
            row += 1
        }
    }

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
