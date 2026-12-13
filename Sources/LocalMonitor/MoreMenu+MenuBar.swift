import AppKit

/// Developer mode's part of the ⋯ menu: the composed menu bar. Every item carries its action as
/// a closure, so the submenu keeps no state of its own.
extension MoreMenu {
    /// "Menu Bar" and its submenu: every metric, checked when shown (the shown ones first, left
    /// to right); under each shown one its styles, when it has several, and Move Left / Move
    /// Right; then Reset. The last metric shown cannot be removed; Battery is offered only on a
    /// Mac with a battery, unless it is shown.
    func menuBarItem(_ menuBar: MenuBarSettings, hasBattery: Bool) -> NSMenuItem {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        func add(_ title: String, indent: Int, on: Bool = false, enabled: Bool = true, _ action: @escaping () -> Void) {
            let item = NSMenuItem(title: title, action: #selector(performMenuBarAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action
            item.indentationLevel = indent
            item.state = on ? .on : .off
            item.isEnabled = enabled
            submenu.addItem(item)
        }
        let items = menuBar.items
        let shown = items.map { $0.family }
        let others = MenuBarMetric.Family.allCases.filter { !shown.contains($0) && ($0 != .battery || hasBattery) }
        for family in shown + others {
            let index = items.firstIndex { $0.family == family }
            let first = family.styles[0]
            add(family.label, indent: 0, on: index != nil, enabled: index == nil || items.count > 1) { menuBar.toggle(first) }
            guard let index else { continue }
            for style in family.styles where family.styles.count > 1 {
                add(style.label, indent: 1, on: items[index] == style) { menuBar.choose(style) }
            }
            if items.count > 1 {
                add(L10n.menuBarMoveLeft, indent: 1, enabled: index > 0) { menuBar.move(family, by: -1) }
                add(L10n.menuBarMoveRight, indent: 1, enabled: index < items.count - 1) { menuBar.move(family, by: 1) }
            }
        }
        submenu.addItem(.separator())
        add(L10n.menuBarReset, indent: 0, enabled: menuBar.composed != nil) { menuBar.setItems(nil) }
        let item = NSMenuItem(title: L10n.menuBar, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    @objc func performMenuBarAction(_ sender: NSMenuItem) {
        (sender.representedObject as? () -> Void)?()
    }
}
