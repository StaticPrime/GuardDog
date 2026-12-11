import AppKit

/// Tells an outline view which rows came, went or moved, rather than reloading it. A reload makes every row on screen
/// again, and AppKit keeps the disclosure triangle of each row it made, every one of them restyled whenever the window
/// becomes or stops being the key window: with a list reloaded every few seconds, switching to GuardDog or away from it
/// grew slower by the hour (half a second each way after a while).
@MainActor
enum OutlineUpdates {
    /// Each row's children's ids in order, by the row's id, and the top level's under "": rows with children only.
    typealias Levels = [String: [String]]

    /// The levels of a tree of rows.
    static func levels<Row>(_ rows: [Row], id: (Row) -> String, children: (Row) -> [Row]) -> Levels {
        var levels = ["": rows.map(id)]
        func walk(_ row: Row) {
            let below = children(row)
            guard !below.isEmpty else { return }
            levels[id(row)] = below.map(id)
            below.forEach(walk)
        }
        rows.forEach(walk)
        return levels
    }

    /// Whether two trees have the same rows under the same parents, whatever their order.
    static func sameRows(_ a: Levels, _ b: Levels) -> Bool {
        a.count == b.count && a.allSatisfy { key, ids in b[key].map { Set($0) == Set(ids) } == true }
    }

    /// Brings the outline from the rows `old` describes to those `new` does. The data source must already answer with
    /// the new rows; `item` gives the row for an id in them, the same object as before for a row that stays (the outline
    /// knows its rows by identity). Rows that moved slide to their places when `animated`; rows that came or went appear
    /// or vanish at once, as with a reload. The rows that stay aren't drawn again: that's for the caller.
    static func apply(_ outline: NSOutlineView, from old: Levels, to new: Levels, item: (String) -> AnyObject?, animated: Bool) {
        let oldParents = parents(old), newParents = parents(new)
        /// A row the outline knows the children of, kept in its place. (A row that came, or that moved to another parent,
        /// is asked for its children afresh; one that has children now and had none, or the other way round, is shown
        /// again whole.)
        func stays(_ id: String) -> Bool { id == "" || (oldParents[id] != nil && oldParents[id] == newParents[id]) }
        func object(_ id: String) -> AnyObject? { id == "" ? nil : item(id) }
        var reloaded: [String] = []
        var current: Levels = [:]
        if !animated {
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = 0
        }
        outline.beginUpdates()
        // What went, or moved to another parent: from the end, under each row that stays and keeps children.
        for (parent, ids) in old where stays(parent) {
            guard let now = new[parent] else {
                if parent != "" { reloaded.append(parent) }
                continue
            }
            let kept = Set(now)
            let gone = IndexSet(ids.indices.filter { !kept.contains(ids[$0]) })
            if !gone.isEmpty { outline.removeItems(at: gone, inParent: object(parent), withAnimation: []) }
            current[parent] = ids.filter(kept.contains)
        }
        // Then each place in turn, from the first: filled by the row that belongs there, moved up, or by a row that came.
        for (parent, ids) in new where stays(parent) {
            guard var here = current[parent] ?? (parent == "" ? [] : nil) else {
                reloaded.append(parent)
                continue
            }
            for (index, id) in ids.enumerated() where index >= here.count || here[index] != id {
                if let from = here.firstIndex(of: id) {
                    outline.moveItem(at: from, inParent: object(parent), to: index, inParent: object(parent))
                    here.remove(at: from)
                } else {
                    outline.insertItems(at: [index], inParent: object(parent), withAnimation: [])
                }
                here.insert(id, at: index)
            }
        }
        outline.endUpdates()
        if !animated { NSAnimationContext.endGrouping() }
        for id in reloaded {
            if let row = item(id) { outline.reloadItem(row, reloadChildren: true) }
        }
    }

    /// Each row's parent's id ("" for the top level), by its id.
    private static func parents(_ levels: Levels) -> [String: String] {
        var parents: [String: String] = [:]
        for (parent, ids) in levels { for id in ids { parents[id] = parent } }
        return parents
    }
}
