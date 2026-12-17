import AppKit
import SnapNoteCore

/// The menu can outlive AppKit's original selection. Keep its exact UTF-16 quote
/// and recheck the document before dispatching either action.
private struct SelectionQuote {
    let identity: String
    let range: NSRange
    let text: String

    init?(_ selection: NSRange, in string: NSString, identity: String) {
        guard selection.location >= 0, selection.location <= string.length,
              selection.length >= 0, selection.length <= string.length - selection.location else { return nil }
        let scope = selection.length > 0 ? selection : string.lineRange(for: selection)
        let content = CharacterSet.whitespacesAndNewlines.inverted
        let first = string.rangeOfCharacter(from: content, options: [], range: scope)
        guard first.location != NSNotFound else { return nil }
        let last = string.rangeOfCharacter(from: content, options: .backwards, range: scope)
        self.identity = identity
        range = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        text = string.substring(with: range)
    }
}

@MainActor
final class SelectionActions: NSObject {
    private weak var editor: MarkdownTextView?
    private var identity = ""
    private var entries: [JournalEntry] = []
    private var links: [(range: NSRange, entry: JournalEntry)] = []
    private var theme: NoteTheme = .cream
    private let button = SelectionButton()
    private let calendarButton = SelectionButton(calendar: true)
    private var shownQuote: SelectionQuote?
    private var showLine = false
    private var refreshScheduled = false
    var capture: ((String, Int) -> Void)?
    var schedule: ((String, Int) -> Void)?
    var reveal: ((JournalEntry) -> Void)?

    init(editor: MarkdownTextView) {
        self.editor = editor
        super.init()
        button.target = self
        button.action = #selector(activate(_:))
        calendarButton.target = self
        calendarButton.action = #selector(chooseDate(_:))
    }

    func configure(identity: String, entries: [JournalEntry], theme: NoteTheme, reloaded: Bool) {
        let changed = self.identity != identity || self.entries != entries || reloaded
        self.identity = identity
        self.entries = entries
        self.theme = theme
        if changed { refreshLinks() }
        refresh()
    }

    func textChanged() {
        showLine = false
        refreshLinks()
        refresh()
    }

    private func refreshLinks() {
        guard let editor else { return }
        // Keep the same priority as JournalFiles.capture. Abandoned tasks can be added again.
        links = entries.compactMap { entry in
            guard entry.kind == .task || entry.kind == .done, let range = entry.source?.range(in: editor.string),
                  range.length > 0 else { return nil }
            return (range, entry)
        }.sorted { $0.entry.kind == .task && $1.entry.kind == .done }
        editor.needsDisplay = true
    }

    private func candidate(_ range: NSRange) -> SelectionQuote? {
        guard let editor, editor.isEditable, !editor.hasMarkedText(), editor.selectedRanges.count == 1 else { return nil }
        if range.length == 0, let link = links.first(where: { NSLocationInRange(range.location, $0.range) }) {
            return SelectionQuote(link.range, in: editor.string as NSString, identity: identity)
        }
        return SelectionQuote(range, in: editor.string as NSString, identity: identity)
    }

    private func match(_ quote: SelectionQuote) -> JournalEntry? {
        links.first { $0.range == quote.range }?.entry
    }

    private func perform(_ quote: SelectionQuote, chooseDate: Bool = false) {
        guard let editor, editor.isEditable, !editor.hasMarkedText(), quote.identity == identity,
              let current = candidate(quote.range), current.text.utf8.elementsEqual(quote.text.utf8) else { return }
        if let entry = match(quote) {
            reveal?(entry)
        } else if chooseDate {
            schedule?(quote.text, quote.range.location)
        } else {
            capture?(quote.text, quote.range.location)
        }
    }

    @objc private func activate(_ sender: Any) {
        if let quote = quote(for: sender) { perform(quote) }
    }

    @objc private func chooseDate(_ sender: Any) {
        if let quote = quote(for: sender) { perform(quote, chooseDate: true) }
    }

    private func quote(for sender: Any) -> SelectionQuote? {
        if let item = sender as? NSMenuItem { return item.representedObject as? SelectionQuote }
        return shownQuote
    }

    func performShortcut(_ event: NSEvent) -> Bool {
        guard let editor, editor.window?.firstResponder === editor,
              event.modifierFlags.intersection([.command, .option, .control, .shift]) == [.shift, .command],
              event.charactersIgnoringModifiers?.lowercased() == "t",
              let quote = candidate(editor.selectedRange()) else { return false }
        perform(quote)
        return true
    }

    func menuItems(for event: NSEvent) -> [NSMenuItem] {
        guard let editor else { return [] }
        let selected = editor.selectedRange()
        let point = editor.convert(event.locationInWindow, from: nil)
        let hit = editor.characterIndexForInsertion(at: point)
        let inside = hit >= selected.location && hit <= NSMaxRange(selected)
        let range = inside ? selected : NSRange(location: hit, length: 0)
        guard let quote = candidate(range) else { return [] }
        let linked = match(quote) != nil
        let item = NSMenuItem(title: linked ? "查看任务" : "加入今天", action: #selector(activate(_:)), keyEquivalent: "t")
        item.keyEquivalentModifierMask = [.shift, .command]
        item.image = NSImage(systemSymbolName: linked ? "arrow.up.right" : "calendar.badge.plus", accessibilityDescription: nil)
        item.target = self
        item.representedObject = quote
        guard !linked else { return [item] }
        let dateItem = NSMenuItem(title: "安排日期…", action: #selector(chooseDate(_:)), keyEquivalent: "")
        dateItem.image = NSImage(systemSymbolName: "calendar", accessibilityDescription: nil)
        dateItem.target = self
        dateItem.representedObject = quote
        return [item, dateItem]
    }

    func dismiss() {
        button.isHidden = true
        calendarButton.isHidden = true
        shownQuote = nil
        showLine = false
    }

    func clickedLine() {
        showLine = true
        refresh()
    }

    /// Defer until TextKit has finished adjusting the selection and laying out wrapped lines.
    func refresh() {
        guard let editor, editor.isEditable, editor.window?.firstResponder === editor, !editor.hasMarkedText(),
              showLine || editor.selectedRange().length > 0 else { dismiss(); return }
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.refreshScheduled = false
            self?.positionButton()
        }
    }

    private func positionButton() {
        guard let editor, editor.window?.firstResponder === editor, let scroll = editor.enclosingScrollView,
              let layout = editor.layoutManager, let container = editor.textContainer,
              showLine || editor.selectedRange().length > 0,
              let quote = candidate(editor.selectedRange()) else { dismiss(); return }
        let glyphs = layout.glyphRange(forCharacterRange: quote.range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { dismiss(); return }
        let origin = editor.textContainerOrigin
        let anchor = layout.boundingRect(forGlyphRange: glyphs, in: container)
            .offsetBy(dx: origin.x, dy: origin.y)
        let viewport = editor.convert(scroll.contentView.bounds, from: scroll.contentView)
        guard anchor.intersects(viewport) else { dismiss(); return }
        let entry = match(quote)
        let area = viewport.insetBy(dx: 10, dy: 6)
        let used = layout.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        let trailing = max(origin.x + used.maxX, anchor.maxX) + 9
        let space = area.maxX - trailing
        let compact = space >= 90 && space < (entry == nil ? 121 : 134)
        button.configure(entry: entry, theme: theme, compact: compact)
        calendarButton.isHidden = entry != nil
        if entry == nil { calendarButton.configure(entry: nil, theme: theme, compact: compact) }
        shownQuote = quote
        var size = button.intrinsicContentSize
        if entry == nil { size.width += calendarButton.intrinsicContentSize.width }
        var x = anchor.midX - size.width / 2
        var y = anchor.minY - size.height - 5
        if space >= size.width && anchor.height < 40 {
            x = trailing
            y = anchor.midY - size.height / 2
        } else if y < area.minY {
            y = anchor.maxY + 5
        }
        x = max(area.minX, min(x, area.maxX - size.width))
        y = max(area.minY, min(y, area.maxY - size.height))
        let frame = scroll.convert(NSRect(origin: NSPoint(x: round(x), y: round(y)), size: button.intrinsicContentSize), from: editor)
        if button.superview !== scroll { scroll.addSubview(button) }
        if button.frame != frame { button.frame = frame }
        button.isHidden = false
        if entry == nil {
            if calendarButton.superview !== scroll { scroll.addSubview(calendarButton) }
            let dateFrame = NSRect(origin: NSPoint(x: frame.maxX, y: frame.minY), size: calendarButton.intrinsicContentSize)
            if calendarButton.frame != dateFrame { calendarButton.frame = dateFrame }
        }
    }

    /// Draw in the unused leading inset. Never attach attributes to the note's undoable storage.
    func drawMarkers(in dirtyRect: NSRect) {
        guard !links.isEmpty, let editor, !editor.hasMarkedText(), let layout = editor.layoutManager else { return }
        let origin = editor.textContainerOrigin
        var rows = Set<Int>()
        for link in links where NSMaxRange(link.range) <= (editor.textStorage?.length ?? 0) {
            let glyph = layout.glyphIndexForCharacter(at: link.range.location)
            guard glyph < layout.numberOfGlyphs else { continue }
            let line = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let y = Int(round(origin.y + line.midY))
            let box = NSRect(x: origin.x / 2 - 6, y: CGFloat(y) - 6, width: 12, height: 12)
            guard box.intersects(dirtyRect), rows.insert(y).inserted else { continue }
            let symbol = link.entry.kind == .done ? "checkmark.circle" : "circle.dotted"
            let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: [theme.colors.accent]))
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config)
            image?.draw(in: box, from: .zero, operation: .sourceOver, fraction: 0.9, respectFlipped: true, hints: nil)
        }
    }
}

private final class SelectionButton: NSButton {
    private let calendar: Bool
    private var theme: NoteTheme = .cream
    private var status: String?
    private var compact = false
    private var symbolName = "plus"
    override var intrinsicContentSize: NSSize {
        if calendar { return NSSize(width: compact ? 30 : 32, height: 28) }
        if status == nil { return NSSize(width: compact ? 60 : 89, height: 28) }
        return NSSize(width: compact ? 90 : 134, height: 28)
    }
    override var acceptsFirstResponder: Bool { false }

    init(calendar: Bool = false) {
        self.calendar = calendar
        super.init(frame: .zero)
        isBordered = false
        refusesFirstResponder = true
        focusRingType = .none
        wantsLayer = true
        layer?.shadowRadius = 5
        layer?.shadowOpacity = 0.20
        layer?.shadowOffset = CGSize(width: 0, height: -2)
    }

    required init?(coder: NSCoder) { nil }

    func configure(entry: JournalEntry?, theme: NoteTheme, compact: Bool) {
        self.theme = theme
        self.compact = compact
        let label = calendar ? "安排日期…" : entry == nil ? "加入今天" : "查看任务"
        if title != label { title = label }
        status = entry.map { $0.kind == .done ? "已完成" : "待办" }
        symbolName = calendar ? "calendar" : entry == nil ? "plus" : "arrow.up.right"
        if compact && entry?.kind == .done { symbolName = "checkmark" }
        let description = [status, label].compactMap { $0 }.joined(separator: "，")
        toolTip = calendar ? label : "\(description) (⇧⌘T)"
        setAccessibilityLabel(description)
        layer?.shadowColor = theme.colors.accent.cgColor
        needsDisplay = true
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func draw(_ dirtyRect: NSRect) {
        let ink = theme == .graphite ? theme.colors.paper : NSColor.white
        let fill = theme.colors.accent
        (isHighlighted ? fill.blended(withFraction: 0.16, of: ink) ?? fill : fill).setFill()
        // Each half of the capsule is its own keyboard- and VoiceOver-accessible control.
        var pill = bounds
        if status == nil {
            NSBezierPath(rect: bounds).addClip()
            pill.size.width += 14
            if calendar { pill.origin.x -= 14 }
        }
        NSBezierPath(roundedRect: pill, xRadius: 14, yRadius: 14).fill()
        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [ink]))
        let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        let hidePlus = compact && status == nil && !calendar
        if !hidePlus {
            let x = calendar ? bounds.midX - 8 : 11
            symbol?.draw(in: NSRect(x: x, y: 7, width: 14, height: 14), from: .zero, operation: .sourceOver,
                         fraction: 1.0, respectFlipped: true, hints: nil)
        }
        if calendar {
            ink.withAlphaComponent(0.38).setFill()
            NSBezierPath(rect: NSRect(x: 0, y: 6, width: 1, height: 16)).fill()
            return
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: ink]
        let label = title as NSString
        label.draw(at: NSPoint(x: hidePlus ? 8 : 30, y: (bounds.height - label.size(withAttributes: attributes).height) / 2), withAttributes: attributes)
        guard !compact, let status else { return }
        let detail = status as NSString
        let detailAttributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
                                                              .foregroundColor: ink.withAlphaComponent(0.85)]
        let size = detail.size(withAttributes: detailAttributes)
        detail.draw(at: NSPoint(x: bounds.width - size.width - 11, y: (bounds.height - size.height) / 2), withAttributes: detailAttributes)
    }
}
