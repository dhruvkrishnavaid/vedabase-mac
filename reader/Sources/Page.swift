import AppKit
import SwiftUI

struct PageStyle: Equatable {
    var size: Double
    var hidden: Set<Kind>
    var highlight: [String]
}

/// The reading page: one chapter in a native text view, so scrolling, selection and jumps are exact.
struct PageView: NSViewRepresentable {
    let model: ReaderModel
    let book: Book
    let passages: [Passage]
    let jump: Jump
    let marks: [Mark]
    let editing: Mark.ID?
    let style: PageStyle

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    func makeNSView(context: Context) -> NSScrollView {
        let text = ColumnTextView(usingTextLayoutManager: false)
        text.isEditable = false
        text.isRichText = true
        text.usesFindBar = true
        text.drawsBackground = false
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = false  // see ColumnTextView.fit
        text.textContainer?.lineFragmentPadding = 0
        text.linkTextAttributes = [.foregroundColor: NSColor.saffron, .cursor: NSCursor.pointingHand]
        text.delegate = context.coordinator

        let scroll = PageScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        scroll.documentView = text
        scroll.contentView.postsBoundsChangedNotifications = true
        context.coordinator.attach(scroll, text)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.show(book, passages, style, jump)
        context.coordinator.mark(marks, editing: editing)
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate, NSPopoverDelegate {
        private let model: ReaderModel
        private weak var scroll: NSScrollView?
        private weak var text: ColumnTextView?
        private var starts: [(block: Int, location: Int)] = []
        private var texts: [Typesetter.Text] = []
        private var marks: [Mark] = []
        private var spots: [(mark: Mark.ID, range: NSRange)] = []  // highlights on the page
        private var popover: MarkPopover?
        private var book: Book?
        private var passages: [Passage] = []
        private var style: PageStyle?
        private var jump: Jump?
        private var moving = false  // ignore scroll events we caused
        private var settling: Task<Void, Never>?
        private var top = CGFloat.nan  // where the page was last seen
        private var width = CGFloat.nan
        private var sidebarMoves = 0
        private var held = Date.distantPast  // macOS moves the page a little when its width changes: until then, put it back
        private var arriving = false  // a jump is set but the page isn't there yet: a shorter page moves by itself

        init(_ model: ReaderModel) { self.model = model }

        func attach(_ scroll: NSScrollView, _ text: ColumnTextView) {
            self.scroll = scroll
            self.text = text
            text.rewrap = { [weak self] change in
                self?.arriving = true
                change()
                self?.settle()
            }
            text.clicked = { [weak self] in self?.clicked($0) ?? false }
            text.badgeClicked = { [weak self] in self?.model.editing = $0 }
            (scroll as? PageScrollView)?.insetsChanged = { [weak self] in self?.restore() }
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                name: NSView.boundsDidChangeNotification, object: scroll.contentView)
            NotificationCenter.default.addObserver(self, selector: #selector(readerScrolls),
                name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        }

        func show(_ book: Book, _ passages: [Passage], _ style: PageStyle, _ jump: Jump) {
            let changed = style != self.style || passages.first?.id != self.passages.first?.id
            if changed || jump != self.jump { arriving = true }
            if changed, let text {
                self.book = book
                self.passages = passages
                self.style = style
                let page = Typesetter(book: book, style: style, references: model.references).page(passages)
                starts = page.starts
                texts = page.texts
                marks = []
                spots = []
                text.badges = []
                moving = true
                text.column = style.size * 40
                text.textStorage?.setAttributedString(page.text)
                moving = false
            }
            if changed || jump != self.jump {
                self.jump = jump
                // After this update the view has its final width.
                DispatchQueue.main.async { self.settle() }
            }
        }

        // MARK: Marks

        func mark(_ marks: [Mark], editing: Mark.ID?) {
            if marks != self.marks, let book, let text, let manager = text.layoutManager {
                self.marks = marks
                manager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: text.string.utf16.count))
                let places = Dictionary(texts.map { ($0.block.id, $0) }, uniquingKeysWith: { a, _ in a })
                var badges: [ColumnTextView.Badge] = []
                spots = []
                for mark in marks {
                    if mark.isBookmark {
                        let block = book.blocks.lowerBound + mark.pieces[0].offset
                        if let start = starts.first(where: { $0.block == block }) {
                            badges.append(.init(mark: mark.id, location: start.location, symbol: mark.note.isEmpty ? "bookmark.fill" : "note.text"))
                        }
                        continue
                    }
                    for piece in mark.pieces {
                        guard let place = places[book.blocks.lowerBound + piece.offset], piece.isIn(place.block.text) else { continue }
                        let range = NSRange(location: place.range.location + piece.start, length: piece.text.utf16.count)
                        if !mark.note.isEmpty, !badges.contains(where: { $0.mark == mark.id }) {
                            badges.append(.init(mark: mark.id, location: range.location, symbol: "note.text"))
                        }
                        spots.append((mark.id, range))
                        manager.addTemporaryAttribute(.backgroundColor, value: (mark.colour ?? .yellow).color.withAlphaComponent(0.32),
                                                      forCharacterRange: range)
                    }
                }
                text.badges = badges
            }
            if editing != popover?.mark { DispatchQueue.main.async { self.edit() } }
        }

        /// Open or close the note, next to its text.
        private func edit() {
            let id = model.editing
            guard id != popover?.mark else { return }
            popover?.close()
            popover = nil
            guard let id, let text, let location = spots.first(where: { $0.mark == id })?.range.location
                    ?? text.badges.first(where: { $0.mark == id })?.location else { return }
            let popover = MarkPopover(id)
            popover.behavior = .transient
            popover.delegate = self
            let view = MarkEditor(store: model.marks, id: id) { [weak self] in self?.model.editing = nil }
            popover.contentViewController = NSHostingController(rootView: view)
            self.popover = popover
            let line = text.line(at: location)
            popover.show(relativeTo: line.intersects(text.visibleRect) ? line : sliver(of: text), of: text, preferredEdge: .maxY)
        }

        /// The top of the page, for a mark that is scrolled out of sight.
        private func sliver(of text: NSTextView) -> NSRect {
            let page = text.visibleRect
            return NSRect(x: page.midX - 1, y: page.minY + (scroll?.contentInsets.top ?? 0) + 8, width: 2, height: 2)
        }

        func popoverDidClose(_ notification: Notification) {
            guard let closed = notification.object as? MarkPopover, closed === popover else { return }
            popover = nil
            if model.editing == closed.mark { model.editing = nil }
        }

        private func clicked(_ index: Int) -> Bool {
            guard let spot = spots.last(where: { NSLocationInRange(index, $0.range) }) else { return false }
            model.editing = spot.mark
            return true
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !moving, let text else { return }
            let range = text.selectedRange()
            let selected: [ReaderModel.Selected] = range.length == 0 ? [] : texts.compactMap { item in
                let part = NSIntersectionRange(range, item.range)
                guard part.length > 0 else { return nil }
                let start = part.location - item.range.location
                return .init(block: item.block.id, start: start,
                             text: (item.block.text as NSString).substring(with: NSRange(location: start, length: part.length)))
            }
            if selected != model.selection { model.selection = selected }
        }

        /// A mention of a verse was clicked.
        func textView(_ view: NSTextView, clickedOnLink link: Any, at index: Int) -> Bool {
            guard let block = Typesetter.block(link) else { return false }
            model.highlight = []
            model.visit(block)
            return true
        }

        private func restore() {
            if !moving { settle() }
        }

        /// Put the page at the saved position, and again once the window has stopped rearranging itself.
        /// Until then, movement comes from layout and not from the reader.
        private func settle() {
            scrollTo(model.position)
            arriving = false
            settling?.cancel()
            settling = Task {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                scrollTo(model.position)
                settling = nil
                model.scrolled(atEnd: isAtEnd)
            }
        }

        @objc private func readerScrolls() {
            settling?.cancel()
            settling = nil
            held = .distantPast
            sidebarMoves = model.sidebarMoves
        }

        private func scrollTo(_ block: Int) {
            guard let scroll, let text, let manager = text.layoutManager, let container = text.textContainer else { return }
            moving = true
            defer { moving = false }
            manager.ensureLayout(for: container)
            text.placeBadges()
            let start = -scroll.contentInsets.top
            var y = start
            if let place = starts.last(where: { $0.block <= block }), place.location > 0 {
                let glyph = manager.glyphIndexForCharacter(at: place.location)
                let line = manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
                y = line.minY + text.textContainerOrigin.y + start - 52  // room for a label above it
            }
            let end = max(start, text.frame.height - scroll.contentView.bounds.height + scroll.contentInsets.bottom)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: min(y, end)))
            scroll.reflectScrolledClipView(scroll.contentView)
            top = scroll.contentView.bounds.minY
            width = scroll.contentView.bounds.width
            sidebarMoves = model.sidebarMoves
        }

        @objc private func scrolled() {
            guard !moving, !arriving, settling == nil, let scroll, let text, let manager = text.layoutManager, let container = text.textContainer,
                  !starts.isEmpty else { return }
            let bounds = scroll.contentView.bounds
            if bounds.width != width || model.sidebarMoves != sidebarMoves {  // it may move before the width changes
                width = bounds.width
                sidebarMoves = model.sidebarMoves
                held = .now + 0.5
            }
            guard abs(bounds.minY - top) >= 1 else { return }
            if held > .now {
                moving = true
                scroll.contentView.scroll(to: NSPoint(x: 0, y: top))
                scroll.reflectScrolledClipView(scroll.contentView)
                moving = false
                return
            }
            top = bounds.minY
            // The block just below the toolbar is the one being read.
            let y = scroll.contentView.bounds.minY + scroll.contentInsets.top + 60 - text.textContainerOrigin.y
            let glyph = manager.glyphIndex(for: NSPoint(x: 0, y: max(0, y)), in: container)
            let location = manager.characterIndexForGlyph(at: glyph)
            if let block = starts.last(where: { $0.location <= location })?.block { model.scrolled(to: block, atEnd: isAtEnd) }
        }

        /// The last line is on the screen: under it is only room for the verse control.
        private var isAtEnd: Bool {
            guard let scroll, let text, text.frame.height > 0 else { return false }
            return scroll.contentView.bounds.maxY - scroll.contentInsets.bottom >= text.frame.height - 130
        }

        func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at index: Int) -> NSMenu? {
            guard let block = starts.last(where: { $0.location <= index })?.block else { return menu }
            var items: [NSMenuItem] = []
            func add(_ title: String, _ image: NSImage? = nil, _ action: @escaping () -> Void) {
                let item = ActionItem(title, action)
                item.image = image
                items.append(item)
            }
            if let spot = spots.last(where: { NSLocationInRange(index, $0.range) }) {
                add("Edit Note…") { self.model.editing = spot.mark }
                add("Remove Highlight") { self.model.marks.remove(spot.mark) }
                items.append(.separator())
            }
            if !model.selection.isEmpty {
                for colour in Mark.Colour.allCases { add("Highlight \(colour.name)", colour.dot) { self.model.highlightSelection(colour) } }
            }
            add("Add Note…") { self.model.addNote(at: block) }
            add(model.bookmark(at: block) == nil ? "Add Bookmark" : "Remove Bookmark") { self.model.toggleBookmark(at: block) }
            items.append(.separator())
            for (i, item) in items.enumerated() { menu.insertItem(item, at: i) }
            guard let passage = passages.last(where: { $0.id <= block }), let ref = passage.ref, let number = book?.number(ref)
            else { return menu }
            let item = NSMenuItem(title: "Copy Verse \(number) and Translation", action: #selector(copyVerse), keyEquivalent: "")
            item.target = self
            item.representedObject = passage.id
            menu.insertItem(item, at: 0)
            menu.insertItem(.separator(), at: 1)
            return menu
        }

        @objc private func copyVerse(_ sender: NSMenuItem) {
            guard let passage = passages.first(where: { $0.id == sender.representedObject as? Int }) else { return }
            let verse = passage.blocks.filter { [.uvaca, .verse].contains($0.kind) }.map(\.text).joined(separator: "\n")
            let translation = passage.blocks.first { $0.kind == .translation }?.text ?? ""
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("\(verse)\n\n\(translation)\n\n\(book?.title ?? "") \(passage.ref.flatMap { book?.number($0) } ?? "")",
                                           forType: .string)
        }
    }
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(act), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("Made in code only") }

    @objc private func act() { run() }
}

final class MarkPopover: NSPopover {
    let mark: Mark.ID

    init(_ mark: Mark.ID) {
        self.mark = mark
        super.init()
    }

    required init?(coder: NSCoder) { fatalError("Made in code only") }
}

/// Reports when the toolbar's height under the page becomes known or changes.
final class PageScrollView: NSScrollView {
    var insetsChanged: () -> Void = {}
    private var top = 0.0

    override func tile() {
        super.tile()
        if contentInsets.top != top {
            top = contentInsets.top
            insetsChanged()
        }
    }
}

/// Keeps the text in a centred column of readable width, with signs for bookmarks and notes beside it.
final class ColumnTextView: NSTextView {
    struct Badge: Equatable {
        let mark: Mark.ID
        let location: Int  // the line it stands beside
        let symbol: String
    }

    var badges: [Badge] = [] { didSet { if badges != oldValue { showBadges() } } }
    var badgeClicked: (Mark.ID) -> Void = { _ in }
    var clicked: (Int) -> Bool = { _ in false }  // on a character, without selecting
    private var signs: [NSButton] = []

    /// The line of text at a character, in the view.
    func line(at location: Int) -> NSRect {
        guard let manager = layoutManager, location < string.utf16.count else { return .zero }
        let glyph = manager.glyphIndexForCharacter(at: location)
        return manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    private func showBadges() {
        signs.forEach { $0.removeFromSuperview() }
        signs = badges.map { badge in
            let name = badge.symbol == "note.text" ? "Open note" : "Open bookmark"
            let image = NSImage(systemSymbolName: badge.symbol, accessibilityDescription: name)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .medium)) ?? NSImage()
            let sign = NSButton(image: image, target: self, action: #selector(signClicked))
            sign.isBordered = false
            sign.contentTintColor = .saffron
            sign.toolTip = name
            addSubview(sign)
            return sign
        }
        placeBadges()
    }

    /// Call again when the lines have moved.
    func placeBadges() {
        for (sign, badge) in zip(signs, badges) {
            sign.frame = NSRect(x: textContainerOrigin.x - 32, y: line(at: badge.location).midY - 11, width: 22, height: 22)
        }
    }

    @objc private func signClicked(_ sign: NSButton) {
        if let i = signs.firstIndex(of: sign) { badgeClicked(badges[i].mark) }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
        let isLink = index < string.utf16.count && textStorage?.attribute(.link, at: index, effectiveRange: nil) != nil
        super.mouseDown(with: event)  // returns when the button is up
        if event.clickCount == 1, !isLink, selectedRange().length == 0 { _ = clicked(index) }
    }

    var pasteboard = NSPasteboard.general

    /// Copies the text without links that only work in here.
    override func copy(_ sender: Any?) {
        guard let storage = textStorage, selectedRange().length > 0 else { return super.copy(sender) }
        let text = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: selectedRange()))
        for key in [NSAttributedString.Key.link, .toolTip] { text.removeAttribute(key, range: NSRange(location: 0, length: text.length)) }
        pasteboard.clearContents()
        pasteboard.writeObjects([text])
    }

    var column = 680.0 { didSet { if column != oldValue { wrap() } } }
    /// Runs a change that breaks the lines anew, and puts the page back in place.
    var rewrap: (() -> Void) -> Void = { $0() }
    private var waiting: Task<Void, Never>?

    override func setFrameSize(_ size: NSSize) {
        let wider = size.width != frame.width
        super.setFrameSize(size)
        if wider { fit() }
    }

    private var wanted: CGFloat { max(200, min(column, frame.width - 72)) }

    /// Breaking a whole chapter into lines takes a tenth of a second, and the sidebar changes the width on every frame.
    /// So the lines stay as they are while the page moves, and are broken again once it stands still, if they need to be.
    private func fit() {
        centre()
        waiting?.cancel()
        waiting = nil
        guard wanted != textContainer?.size.width else { return }
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            if !Task.isCancelled { self?.wrap() }
        }
    }

    private func wrap() {
        waiting?.cancel()
        waiting = nil
        guard let textContainer, textContainer.size.width != wanted else { return }
        rewrap {
            textContainer.size = NSSize(width: wanted, height: .greatestFiniteMagnitude)
            centre()
        }
    }

    private func centre() {
        let inset = NSSize(width: max(36, ((frame.width - (textContainer?.size.width ?? CGFloat(column))) / 2).rounded()), height: 48)
        guard inset != textContainerInset else { return }
        textContainerInset = inset
        placeBadges()
    }
}

/// Turns blocks into one styled text.
struct Typesetter {
    /// Where a block's own text stands on the page.
    struct Text {
        let block: Block
        let range: NSRange
    }

    let book: Book
    let style: PageStyle
    let references: References

    /// The block a link leads to.
    static func block(_ link: Any) -> Int? {
        (link as? URL).flatMap { $0.scheme == "vedabase" ? Int($0.absoluteString.dropFirst("vedabase:".count)) : nil }
    }

    func page(_ passages: [Passage]) -> (text: NSAttributedString, starts: [(block: Int, location: Int)], texts: [Text]) {
        let out = NSMutableAttributedString()
        var texts: [Text] = []
        var starts: [(block: Int, location: Int)] = []
        let size = style.size
        let blocks = passages.flatMap(\.blocks)
        let tables = tables(blocks), columns = columns(blocks)

        func add(_ string: NSAttributedString, before: Double, after: Double = 0, line: Double, centred: Bool, tabs: Columns? = nil) {
            let p = NSMutableParagraphStyle()
            if let tabs {
                p.tabStops = tabs.stops.map { NSTextTab(textAlignment: .natural, location: $0) }
                p.headIndent = tabs.hanging ? tabs.stops.last ?? 0 : 0
            }
            p.defaultTabInterval = size * 1.6
            p.paragraphSpacingBefore = before
            p.paragraphSpacing = after
            p.lineSpacing = line
            p.alignment = centred ? .center : .natural
            // Line breaks inside a block must not start a new, spaced paragraph.
            let s = NSMutableAttributedString(attributedString: string)
            s.mutableString.replaceOccurrences(of: "\n", with: "\u{2028}", range: NSRange(location: 0, length: s.length))
            s.append(NSAttributedString(string: "\n", attributes: string.length > 0 ? string.attributes(at: string.length - 1, effectiveRange: nil) : [:]))
            s.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: s.length))
            out.append(s)
        }

        func label(_ title: String) {
            add(NSAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: size * 0.78, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor,
            ]), before: size * 1.7, after: size * 0.4, line: 0, centred: false)
        }

        /// The cells of a row are paragraphs: each tab in its text becomes the end of one.
        func add(_ row: Row, _ string: NSAttributedString) {
            let s = NSMutableAttributedString(attributedString: string)
            s.mutableString.replaceOccurrences(of: "\n", with: "\u{2028}", range: NSRange(location: 0, length: s.length))
            let cells = s.string.components(separatedBy: "\t")
            s.mutableString.replaceOccurrences(of: "\t", with: "\n", range: NSRange(location: 0, length: s.length))
            let alone = cells.count == 1  // a title over the whole table
            let empty = alone ? 0 : row.table.numberOfColumns - cells.count
            s.append(NSAttributedString(string: String(repeating: "\n", count: 1 + empty), attributes: [.font: serif(size * 0.9)]))
            var at = 0
            for i in 0..<(cells.count + empty) {
                let length = (i < cells.count ? cells[i].utf16.count : 0) + 1
                let cell = NSTextTableBlock(table: row.table, startingRow: row.number, rowSpan: 1, startingColumn: i,
                                            columnSpan: alone ? row.table.numberOfColumns : 1)
                cell.setWidth(size * 0.45, type: .absoluteValueType, for: .padding)
                cell.setWidth(0.5, type: .absoluteValueType, for: .border)
                cell.setBorderColor(.separatorColor)
                let p = NSMutableParagraphStyle()
                p.textBlocks = [cell]
                p.lineSpacing = size * 0.2
                s.addAttribute(.paragraphStyle, value: p, range: NSRange(location: at, length: length))
                at += length
            }
            out.append(s)
        }

        for passage in passages {
            if let number = passage.ref.map(book.number) {
                starts.append((passage.id, out.length))
                add(NSAttributedString(string: number, attributes: [
                    .font: serif(size * 1.5, .semibold), .foregroundColor: NSColor.saffron,
                ]), before: size * 3.6, line: 0, centred: true)
            }
            var previous: Kind?
            for block in passage.blocks where block.kind != .number && (passage.ref == nil || !style.hidden.contains(block.kind)) {
                let first = block.kind != previous
                if passage.ref != nil, first {
                    switch block.kind {
                    case .synonyms: label("Synonyms")
                    case .translation: label("Translation")
                    case .para where previous == .translation || previous == nil: label("Purport")
                    default: break
                    }
                }
                starts.append((block.id, out.length))
                if block.kind != .picture {
                    texts.append(Text(block: block, range: NSRange(location: out.length, length: block.text.utf16.count)))
                }
                let afterLabel = passage.ref != nil && (previous == .translation || previous == nil)
                switch block.kind {
                case .heading:
                    add(styled(block, serif(size * 1.9, .semibold)), before: size, after: size * 1.4, line: 0, centred: true)
                case .devanagari:
                    add(script(block.text, size * 1.55), before: size * 0.9, line: size * 0.5, centred: true)
                case .bengali:
                    add(script(block.text, size * 1.35), before: size * 0.9, line: size * 0.5, centred: true)
                case .subheading:
                    add(styled(block, serif(size * 1.25, .semibold)), before: size * 1.8, after: size * 0.3, line: 0, centred: false)
                case .verse, .uvaca:
                    let more = previous == .verse || previous == .uvaca
                    add(styled(block, serif(size * 1.06), italic: true), before: more ? size * 0.3 : size * 1.2, line: 0, centred: true)
                case .synonyms:
                    add(styled(block, serif(size * 0.94), color: .secondaryLabelColor), before: 0, line: size * 0.36, centred: false)
                case .translation:
                    add(styled(block, serif(size * 1.14, .semibold)), before: 0, line: size * 0.38, centred: false)
                case .quote:
                    add(styled(block, serif(size), italic: true), before: size * 1.2, after: size * 0.4, line: size * 0.3, centred: true)
                case .ending:
                    add(styled(block, serif(size * 0.94), color: .secondaryLabelColor, italic: true), before: size * 3, line: 0, centred: true)
                case .picture:
                    if let picture = picture(block.text) { add(picture, before: size * 1.8, after: size * 0.5, line: 0, centred: true) }
                case .label:
                    add(styled(block, .systemFont(ofSize: size * 0.72), color: .secondaryLabelColor), before: size * 0.5, line: 0, centred: passage.ref != nil)
                    continue  // it may stand between a verse and its synonyms
                case .link:
                    let under = block.text.hasPrefix("Translations ")
                    add(styled(block, serif(size * (under ? 0.86 : 1))), before: size * (under ? 0.15 : 0.7), line: size * 0.3, centred: false)
                case .row:
                    if let row = tables[block.id] { add(row, styled(block, serif(size * 0.9))) }
                case .para, .number:
                    let tabs = columns[block.id]
                    add(styled(block, serif(size)), before: afterLabel ? 0 : size * (tabs?.follows == true ? 0.3 : 0.9),
                        line: size * (tabs == nil ? 0.42 : 0.25), centred: false, tabs: tabs)
                }
                previous = block.kind
            }
        }
        // Room for the floating verse control.
        add(NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: 60)]), before: 0, line: 0, centred: false)
        return (out, starts, texts)
    }

    private struct Row {
        let table: NSTextTable
        let number: Int
    }

    /// Rows that follow each other are one table.
    private func tables(_ blocks: [Block]) -> [Int: Row] {
        var out: [Int: Row] = [:]
        for group in blocks.split(whereSeparator: { $0.kind != .row }) {
            let table = NSTextTable()
            table.numberOfColumns = group.map { $0.text.count { $0 == "\t" } + 1 }.max() ?? 1
            table.collapsesBorders = true
            table.hidesEmptyCells = false
            table.setContentWidth(99.5, type: .percentageValueType)
            for (i, block) in group.enumerated() { out[block.id] = Row(table: table, number: i) }
        }
        return out
    }

    struct Columns {
        var stops: [Double]
        var hanging: Bool  // the last column wraps under itself
        var follows = false  // another line of the same list is above
    }

    /// Where the tabs stop in paragraphs that line things up with them: after the widest text in each column.
    private func columns(_ blocks: [Block]) -> [Int: Columns] {
        var out: [Int: Columns] = [:]
        let font = serif(style.size)
        for group in blocks.split(whereSeparator: { $0.kind != .para || !$0.text.contains("\t") }) {
            let lines = group.flatMap { $0.text.components(separatedBy: "\n") }.map { $0.components(separatedBy: "\t") }
            var widths: [Double] = []
            for cells in lines where cells.contains(where: { !$0.isEmpty }) {
                for (i, cell) in cells.dropLast().enumerated() {
                    if widths.count == i { widths.append(0) }
                    widths[i] = max(widths[i], (cell as NSString).size(withAttributes: [.font: font]).width)
                }
            }
            var stops: [Double] = []
            for width in widths { stops.append((stops.last ?? 0) + width + style.size) }
            guard let last = stops.last, last < style.size * 32 else { continue }  // tabs inside running text
            let even = Set(lines.map(\.count)).count == 1 && last < style.size * 24
            for (i, block) in group.enumerated() {
                out[block.id] = Columns(stops: stops, hanging: even, follows: i > 0 && !block.text.contains("\n"))
            }
        }
        return out
    }

    /// The block holds the file's name.
    private func picture(_ name: String) -> NSAttributedString? {
        guard let url = LibraryFiles.file("pictures/" + name),
              let image = NSImage(contentsOf: url), let pixels = image.representations.first else { return nil }
        let scale = min(1, style.size * 36 / Double(pixels.pixelsWide), style.size * 40 / Double(pixels.pixelsHigh))
        let bounds = NSSize(width: Double(pixels.pixelsWide) * scale, height: Double(pixels.pixelsHigh) * scale)
        image.size = bounds
        image.accessibilityDescription = (name as NSString).deletingPathExtension  // "1-04 Gaura Kisora"
            .replacingOccurrences(of: #"^\d+-\d+ "#, with: "", options: .regularExpression)
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(origin: .zero, size: bounds)
        return NSAttributedString(attachment: attachment)
    }

    /// Script text holds font codes, not Unicode: convert.py marks each font with its own range.
    private func script(_ text: String, _ size: Double) -> NSAttributedString {
        let out = NSMutableAttributedString()
        func add(_ part: String, _ name: String) {
            out.append(NSAttributedString(string: part, attributes: [
                .font: NSFont(name: name, size: size) ?? .systemFont(ofSize: size), .foregroundColor: NSColor.labelColor,
            ]))
        }
        var run = "", font = "Indevr20"
        for c in text.unicodeScalars {
            var next = font, glyph = c
            switch c.value {
            case 0xF000..<0xF100: next = "Inbenr11"
            case 0xF100..<0xF200:
                next = "Inbeni11"
                glyph = Unicode.Scalar(c.value - 0x100)!
            case 0xF200..<0xF300:
                next = "RM-Devanagari"
                let byte = UInt8(c.value - 0xF200)
                glyph = String(bytes: [byte], encoding: .windowsCP1252)?.unicodeScalars.first ?? Unicode.Scalar(byte)
            case 0x21...: next = "Indevr20"
            default: break  // spaces and line breaks stay in the font before them
            }
            if next != font {
                if !run.isEmpty { add(run, font) }
                run = ""
                font = next
            }
            run.unicodeScalars.append(glyph)
        }
        if !run.isEmpty { add(run, font) }
        return out
    }

    private func serif(_ size: Double, _ weight: NSFont.Weight = .regular) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        return base.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }

    private func styled(_ block: Block, _ font: NSFont, color: NSColor = .labelColor, italic: Bool = false) -> NSAttributedString {
        func with(_ traits: NSFontDescriptor.SymbolicTraits) -> NSFont {
            NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(traits)), size: font.pointSize) ?? font
        }
        let slanted = with(.italic)
        let out = NSMutableAttributedString(string: block.text, attributes: [
            .font: italic ? slanted : font, .foregroundColor: color,
        ])
        for span in block.spans {
            var traits: NSFontDescriptor.SymbolicTraits = italic || span.flags & 1 != 0 ? .italic : []
            if span.flags & 2 != 0, block.kind != .translation, block.kind != .heading { traits.insert(.bold) }
            if !traits.isEmpty { out.addAttribute(.font, value: with(traits), range: NSRange(location: span.start, length: span.length)) }
        }
        if let target = block.target {
            let line = block.text.components(separatedBy: "\n\u{2217} ")[0]
            out.addAttributes([.link: URL(string: "vedabase:\(target)")!], range: NSRange(location: 0, length: line.utf16.count))
        }
        if [.para, .quote, .translation, .synonyms, .ending, .subheading, .row, .link].contains(block.kind) {
            for reference in references.find(in: block.text, of: book) {
                out.addAttributes([.link: URL(string: "vedabase:\(reference.block)")!, .toolTip: "Go to this verse"], range: reference.range)
            }
        }
        for range in Library.matches(of: style.highlight, in: block.text) {
            out.addAttribute(.backgroundColor, value: NSColor.saffron.withAlphaComponent(0.3), range: NSRange(range, in: block.text))
        }
        return out
    }
}
