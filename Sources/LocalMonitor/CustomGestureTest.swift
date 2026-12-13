import AppKit

/// `--edit-gesture-test [directory]`: edits a layout in the panel's window content with real
/// mouse and key events, made here and handed to this app's own window only. Nothing is posted
/// to the system: the pointer, the frontmost app and the pasteboard (a private one) are left
/// alone, the window is transparent and lets real clicks through, and the layout is never
/// stored. A key goes to the window's `performKeyEquivalent`, then its `sendEvent`, as AppKit
/// does for a key press; a press, its moves and its release go to the view under the press, as
/// the window routes them while it is key (an app kept in the background never has a key
/// window, so `sendEvent` would keep each press to make it key). Hover and the popover's detach
/// are not driven: both follow the real pointer. After each step the layout is checked:
/// `EDIT_GESTURE_TEST step=<name> ok=<true|false> …`, then `EDIT_GESTURE_TEST_RESULT passed=…
/// failed=…`; the exit status is 0 only when every step passed. With a directory, the window is
/// drawn there halfway through each drag and with sections side by side (PNG).
@MainActor
final class CustomGestureTest {
    private let custom: CustomPanelState
    private let window: NSWindow
    private let directory: String?
    private var actions: [(delay: TimeInterval, run: () -> Void)] = []
    private var results: [Bool] = []
    private var pressed: NSView?

    init(custom: CustomPanelState, window: NSWindow, directory: String?) {
        self.custom = custom
        self.window = window
        self.directory = directory
    }

    private var layout: CustomLayoutStore { custom.layout }
    private var items: [LayoutItem] { layout.tab.items }
    private var kinds: [BlockKind] { items.map { $0.kind } }

    // MARK: Events

    /// A mouse event at `point` (the panel's coordinates, top left).
    private func mouse(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1) {
        let height = window.contentView?.bounds.height ?? 0
        guard let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: point.x, y: height - point.y), modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: clicks,
                                             pressure: type == .leftMouseUp ? 0 : 1) else { return }
        if type == .leftMouseDown { pressed = window.contentView?.hitTest(event.locationInWindow) }
        switch type {
        case .leftMouseDown: pressed?.mouseDown(with: event)
        case .leftMouseDragged: pressed?.mouseDragged(with: event)
        default: pressed?.mouseUp(with: event)
        }
    }

    /// A key press as the keyboard makes it: down (as a key equivalent first) and up.
    private func key(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                               isARepeat: false, keyCode: code) else { continue }
            if type == .keyUp || !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
        }
    }

    private static func function(_ key: Int) -> String { String(Character(UnicodeScalar(UInt32(key)) ?? " ")) }

    private func then(_ delay: TimeInterval = 0.3, _ run: @escaping () -> Void) { actions.append((delay, run)) }

    /// A click (two for a double click), each press and release a frame apart.
    private func click(_ point: @escaping () -> CGPoint?, count: Int = 1) {
        var at: CGPoint?
        then { at = point() }
        for clicks in 1...count {
            then(1.0 / 60) { [self] in at.map { mouse(.leftMouseDown, $0, clicks: clicks) } }
            then(1.0 / 60) { [self] in at.map { mouse(.leftMouseUp, $0, clicks: clicks) } }
        }
    }

    /// Presses at `from`, moves to `to` in `steps` events a frame apart and lets go; `moved`
    /// runs after every move. Halfway, the window is drawn to `<directory>/<name>.png`.
    private func drag(_ name: String, from: @escaping () -> CGPoint?, to: @escaping (CGPoint) -> CGPoint?,
                      steps: Int = 16, moved: @escaping () -> Void = {}) {
        var start: CGPoint?
        var end = CGPoint.zero
        then { [self] in
            start = from()
            if let point = start, let target = to(point) {
                end = target
                mouse(.leftMouseDown, point)
            } else {
                start = nil
            }
        }
        for step in 1...steps {
            then(1.0 / 60) { [self] in
                guard let start else { return }
                let t = CGFloat(step) / CGFloat(steps)
                mouse(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
                moved()
                if step == steps / 2 { draw(name) }
            }
        }
        then(1.0 / 60) { [self] in if start != nil { mouse(.leftMouseUp, end) } }
    }

    private func draw(_ name: String) {
        guard let directory, let view = window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory + "/\(name).png"))
    }

    private func check(_ step: String, _ ok: Bool, _ details: String) {
        results.append(ok)
        print("EDIT_GESTURE_TEST step=\(step) ok=\(ok) \(details)")
        fflush(stdout)
    }

    // MARK: Where things are

    private func center(_ index: Int) -> CGPoint? {
        guard items.indices.contains(index), let frame = custom.frames[items[index].id] else { return nil }
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    private func position(_ kind: BlockKind) -> Int? { items.firstIndex { $0.kind == kind } }

    /// The centre of the + key of `kind`'s row in the library (scrolled to the top; the first
    /// group only): under the rule, the header (8 + 16 + 6) and the group's name (8, a line, 2).
    private func plusKey(_ kind: BlockKind) -> CGPoint? {
        guard let library = custom.frames[CustomPanelState.libraryFrame] else { return nil }
        let style = DSTextRole.tileLabel.style
        let label = NSLayoutManager().defaultLineHeight(for: NSFont.systemFont(ofSize: style.size, weight: .semibold))
        let row = BlockKind.allCases.filter { $0.category == kind.category }.firstIndex(of: kind) ?? 0
        let y = library.minY + 1 + 30 + 10 + label + 22 * (CGFloat(row) + 0.5)
        return CGPoint(x: library.maxX - DSGrid.inset - 8, y: y)
    }

    /// The tab strip's cell `index`: the cells share the strip, less the + of edit mode.
    private func tab(_ index: Int) -> CGPoint {
        let width = (window.contentView?.bounds.width ?? 0) - 2 * DSGrid.inset - (custom.editing ? 26 : 0)
        let cell = width / CGFloat(max(1, layout.layout.tabs.count))
        return CGPoint(x: DSGrid.inset + cell * (CGFloat(index) + 0.5), y: MonitorPanel.headerHeight + MonitorPanel.tabHeight / 2)
    }

    /// Blocks in the first row of the visible tab.
    private var firstRow: Int {
        let tops = items.compactMap { custom.frames[$0.id]?.minY }
        return tops.filter { abs($0 - (tops.min() ?? 0)) < 1 }.count
    }

    /// Pairs of the visible tab's blocks whose frames overlap (by more than a rounding).
    private var overlaps: Int {
        let frames: [CGRect] = items.compactMap { custom.frames[$0.id] }
        var count = 0
        for (index, frame) in frames.enumerated() {
            count += frames[(index + 1)...].filter { $0.insetBy(dx: 0.5, dy: 0.5).intersects(frame) }.count
        }
        return count
    }

    private static func changes<T: Equatable>(_ values: [T]) -> Int {
        zip(values, values.dropFirst()).filter { $0 != $1 }.count
    }

    private func size(_ kind: BlockKind) -> String { items.first { $0.kind == kind }.map { L10n.blockSize($0.size) } ?? "none" }

    // MARK: Steps

    func run(done: @escaping (Bool) -> Void) {
        let machines = (0..<12).map { _ in LayoutItem(.machine, size: BlockSize(width: 1, height: 1)) }
        let start = CustomLayout(tabs: [
            LayoutTab(name: "Test", items: [LayoutItem(.gpu), LayoutItem(.disk, size: BlockSize(width: 2, height: 1)),
                                            LayoutItem(.cpu), LayoutItem(.memory)]),
            LayoutTab(name: "Grid", items: machines),
            CustomLayout.standard.tabs[0],
        ])
        _ = layout.paste(String(decoding: start.json, as: UTF8.self))

        then(1) { [self] in key("e", 14, .command) }
        then { [self] in
            check("edit", custom.editing && custom.focused == items.first?.id,
                  "editing=\(custom.editing) firstFocused=\(custom.focused == items.first?.id) key=⌘E")
        }
        move()
        resize(by: -2.2, expect: BlockSize(width: 2, height: 2), name: "resize-narrower")
        resize(by: 2.2, expect: BlockSize(width: 4, height: 2), name: "resize-wider")
        library()
        keyboard()
        rename()
        copyPaste()
        columns()
        then { [self] in key("\u{1B}", 53) }
        then { [self] in check("escape", !custom.editing, "editing=\(custom.editing)") }
        then { [self] in
            let failed = results.filter { !$0 }.count
            print("EDIT_GESTURE_TEST_RESULT passed=\(results.count - failed) failed=\(failed)")
            fflush(stdout)
            done(failed == 0)
        }
        next()
    }

    private func next() {
        guard !actions.isEmpty else { return }
        let action = actions.removeFirst()
        DispatchQueue.main.asyncAfter(deadline: .now() + action.delay) { [self] in
            window.contentView?.layoutSubtreeIfNeeded()
            action.run()
            next()
        }
    }

    /// The first block dragged onto the second: it takes its place once, one undo step.
    private func move() {
        var orders: [[BlockKind]] = []
        var undo = 0
        then { [self] in
            orders = [kinds]
            undo = layout.undoStack.count
        }
        drag("move", from: { [self] in center(0) }, to: { [self] _ in center(1) }, moved: { [self] in orders.append(kinds) })
        then { [self] in
            check("move", kinds == [.disk, .gpu, .cpu, .memory] && Self.changes(orders) == 1 && layout.undoStack.count == undo + 1,
                  "order=\(kinds.map(\.rawValue)) reordersDuringDrag=\(Self.changes(orders)) undoSteps=\(layout.undoStack.count - undo)")
        }
    }

    /// The CPU chart's corner grip dragged `columns` columns across (and a little down): the
    /// block snaps to the size nearest to the pointer, once, and keeps it.
    private func resize(by columns: CGFloat, expect: BlockSize, name: String) {
        var sizes: [String] = []
        then { [self] in sizes = [size(.cpu)] }
        drag(name, from: { [self] in
            guard let index = position(.cpu), let frame = custom.frames[items[index].id] else { return nil }
            return CGPoint(x: frame.maxX - 11, y: frame.maxY - 11)
        }, to: { CGPoint(x: $0.x + columns * CustomGrid.pitch, y: $0.y + 10) }, moved: { [self] in sizes.append(size(.cpu)) })
        then { [self] in
            check(name, size(.cpu) == L10n.blockSize(expect) && Self.changes(sizes) == 1,
                  "size=\(size(.cpu)) sizesDuringDrag=\(sizes.joined(separator: ","))")
        }
    }

    /// Add Block opens the library; a row dragged onto the first block's left half is in the
    /// grid while the pointer is there and stays where it is let go; + adds at the end; Done.
    private func library() {
        click { [self] in
            let bottom = items.compactMap { custom.frames[$0.id]?.maxY }.max()
            return bottom.map { CGPoint(x: (window.contentView?.bounds.width ?? 0) / 2, y: $0 + 10 + 15) }
        }
        then { [self] in check("library-open", custom.showsLibrary, "library=\(custom.showsLibrary)") }
        var whileDragging: [BlockKind] = []
        var first = BlockKind.cpu
        then { [self] in first = kinds.first ?? .cpu }
        drag("library", from: { [self] in plusKey(.heat).map { CGPoint(x: 40, y: $0.y) } },
             to: { [self] _ in items.first.flatMap { custom.frames[$0.id] }.map { CGPoint(x: $0.minX + $0.width / 4, y: $0.midY) } },
             moved: { [self] in whileDragging = kinds })
        then { [self] in
            let ok = kinds.prefix(2) == [.heat, first] && whileDragging.first == .heat && custom.focused == items.first?.id
            check("library-drag", ok, "order=\(kinds.map(\.rawValue)) inGridWhileDragging=\(whileDragging.first == .heat)")
        }
        var count = 0
        then { [self] in count = items.count }
        click { [self] in plusKey(.topMemory) }
        then { [self] in
            check("plus", items.count == count + 1 && kinds.last == .topMemory && custom.focused == items.last?.id,
                  "count=\(items.count) last=\(kinds.last?.rawValue ?? "none") focused=\(custom.focused == items.last?.id)")
        }
        click { [self] in custom.frames[CustomPanelState.libraryFrame].map { CGPoint(x: $0.maxX - DSGrid.inset - 14, y: $0.minY + 17) } }
        then { [self] in check("library-done", !custom.showsLibrary, "library=\(custom.showsLibrary)") }
    }

    /// ← and → move the focused block; a click focuses another, + (⇧=) and - step its size,
    /// Delete removes it.
    private func keyboard() {
        var last = 0
        then { [self] in last = items.count - 1 }
        then { [self] in key(Self.function(NSLeftArrowFunctionKey), 123, [.numericPad, .function]) }
        then { [self] in check("arrow-left", items[last - 1].kind == .topMemory, "order=\(kinds.map(\.rawValue))") }
        then { [self] in key(Self.function(NSRightArrowFunctionKey), 124, [.numericPad, .function]) }
        then { [self] in check("arrow-right", items[last].kind == .topMemory, "order=\(kinds.map(\.rawValue))") }
        click { [self] in position(.cpu).flatMap(center) }
        then { [self] in check("click-focus", custom.focused == position(.cpu).map { items[$0].id }, "focusedCPU=\(custom.focused == position(.cpu).map { items[$0].id })") }
        then { [self] in key("+", 24, .shift) }
        then { [self] in check("size-up", size(.cpu) == "2×2", "size=\(size(.cpu)) key=+") }
        then { [self] in key("-", 27) }
        then { [self] in check("size-down", size(.cpu) == "4×2", "size=\(size(.cpu)) key=-") }
        then { [self] in key("\u{7F}", 51) }
        then { [self] in check("delete", !kinds.contains(.cpu), "order=\(kinds.map(\.rawValue)) key=Delete") }
    }

    /// A double click on the first tab, a name typed and Return; ⌘Z and ⇧⌘Z.
    private func rename() {
        click({ [self] in tab(0) }, count: 2)
        then { [self] in check("rename-begin", custom.renaming == 0, "renaming=\(custom.renaming.map(String.init) ?? "none")") }
        for (character, code) in [("m", UInt16(46)), ("i", 34), ("n", 45), ("e", 14)] {
            then(0.05) { [self] in key(character, code) }
        }
        then { [self] in key("\r", 36) }
        then { [self] in
            check("rename", layout.layout.tabs[0].name == "mine" && custom.renaming == nil, "name=\(layout.layout.tabs[0].title)")
        }
        then { [self] in key("z", 6, .command) }
        then { [self] in check("undo", layout.layout.tabs[0].name == "Test", "name=\(layout.layout.tabs[0].title) key=⌘Z") }
        then { [self] in key("Z", 6, [.command, .shift]) }
        then { [self] in check("redo", layout.layout.tabs[0].name == "mine", "name=\(layout.layout.tabs[0].title) key=⇧⌘Z") }
    }

    /// Copy Layout, a block removed, Paste Layout: the copied layout is back.
    private func copyPaste() {
        let board = NSPasteboard(name: NSPasteboard.Name("LocalMonitor.editGestureTest"))
        var copied = CustomLayout.standard
        then { [self] in
            custom.copyLayout(to: board)
            copied = layout.layout
        }
        click { [self] in center(0) }
        then { [self] in key("\u{7F}", 51) }
        then { [self] in
            let removed = layout.layout != copied
            custom.pasteLayout(from: board)
            check("copy-paste", removed && layout.layout == copied && custom.note == L10n.layoutPasted,
                  "removedBeforePaste=\(removed) restored=\(layout.layout == copied) note=\(custom.note ?? "none")")
            board.releaseGlobally()
        }
    }

    /// The window 6, 8 and 12 columns wide: as many 1×1 blocks in a row; sections side by side.
    private func columns() {
        then { [self] in key("2", 19, .command) }
        for count in [6, 8, 12] {
            then { [self] in window.setContentSize(NSSize(width: CustomGrid.panelWidth(columns: count), height: 720)) }
            then { [self] in
                check("columns-\(count)", firstRow == count && layout.selectedTab == 1,
                      "width=\(Int(window.contentView?.bounds.width ?? 0)) blocksInFirstRow=\(firstRow)")
            }
        }
        then { [self] in key("3", 20, .command) }
        for count in [12, 8] {
            if count == 8 { then { [self] in window.setContentSize(NSSize(width: CustomGrid.panelWidth(columns: 8), height: 720)) } }
            then { [self] in
                draw("sections-\(count)")
                check("sections-\(count)", firstRow == count / 4 && overlaps == 0,
                      "sectionsInFirstRow=\(firstRow) overlaps=\(overlaps)")
            }
        }
        then { [self] in
            window.setContentSize(NSSize(width: CustomGrid.panelWidth(columns: 4), height: 720))
            key("1", 18, .command)
        }
    }
}

/// The panel's window content in a window that counts as key, as the panel's window does for
/// someone using it.
private final class KeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

extension AppDelegate {
    /// `--edit-gesture-test`: see `CustomGestureTest`. Developer mode is on with a layout that is
    /// never stored; the window holds the panel's window content, never activated or seen.
    func runEditGestureTest(_ options: HarnessOptions) {
        let size = NSRect(x: 0, y: 0, width: CustomGrid.panelWidth(columns: 4), height: CustomPanelWindow.defaultHeight)
        let window = KeyWindow(contentRect: size, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = makeCustomWindowContent()
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        let directory = options.value(after: "--edit-gesture-test").flatMap { $0.hasPrefix("-") ? nil : $0 }
        DispatchQueue.global().asyncAfter(deadline: .now() + 120) {
            print("EDIT_GESTURE_TEST_RESULT timeout")
            exit(2)
        }
        CustomGestureTest(custom: pages.custom, window: window, directory: directory).run { [self] success in
            applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            exit(success ? 0 : 1)
        }
    }
}
