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
        text.textContainer?.widthTracksTextView = true
        text.textContainer?.lineFragmentPadding = 0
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
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        private let model: ReaderModel
        private weak var scroll: NSScrollView?
        private weak var text: ColumnTextView?
        private var starts: [(block: Int, location: Int)] = []
        private var book: Book?
        private var passages: [Passage] = []
        private var style: PageStyle?
        private var jump: Jump?
        private var moving = false  // ignore scroll events we caused
        private var settling: Task<Void, Never>?
        private var arriving = false  // a jump is set but the page isn't there yet: a shorter page moves by itself

        init(_ model: ReaderModel) { self.model = model }

        func attach(_ scroll: NSScrollView, _ text: ColumnTextView) {
            self.scroll = scroll
            self.text = text
            text.resized = { [weak self] in self?.restore() }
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
                let page = Typesetter(book: book, style: style).page(passages)
                starts = page.starts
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
            }
        }

        @objc private func readerScrolls() {
            settling?.cancel()
            settling = nil
        }

        private func scrollTo(_ block: Int) {
            guard let scroll, let text, let manager = text.layoutManager, let container = text.textContainer else { return }
            moving = true
            defer { moving = false }
            manager.ensureLayout(for: container)
            let top = -scroll.contentInsets.top
            var y = top
            if let start = starts.last(where: { $0.block <= block }), start.location > 0 {
                let glyph = manager.glyphIndexForCharacter(at: start.location)
                let line = manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
                y = line.minY + text.textContainerOrigin.y + top - 52  // room for a label above it
            }
            let end = max(top, text.frame.height - scroll.contentView.bounds.height + scroll.contentInsets.bottom)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: min(y, end)))
            scroll.reflectScrolledClipView(scroll.contentView)
        }

        @objc private func scrolled() {
            guard !moving, !arriving, settling == nil, let scroll, let text, let manager = text.layoutManager, let container = text.textContainer,
                  !starts.isEmpty else { return }
            // The block just below the toolbar is the one being read.
            let y = scroll.contentView.bounds.minY + scroll.contentInsets.top + 60 - text.textContainerOrigin.y
            let glyph = manager.glyphIndex(for: NSPoint(x: 0, y: max(0, y)), in: container)
            let location = manager.characterIndexForGlyph(at: glyph)
            if let block = starts.last(where: { $0.location <= location })?.block { model.scrolled(to: block) }
        }

        func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at index: Int) -> NSMenu? {
            guard let block = starts.last(where: { $0.location <= index })?.block,
                  let passage = passages.last(where: { $0.id <= block }), let ref = passage.ref, let number = book?.number(ref)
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

/// Keeps the text in a centred column of readable width.
final class ColumnTextView: NSTextView {
    var column = 680.0 { didSet { fit(frame.width) } }
    var resized: () -> Void = {}

    override func setFrameSize(_ size: NSSize) {
        let wider = size.width != frame.width
        if wider { fit(size.width) }
        super.setFrameSize(size)
        if wider { resized() }
    }

    private func fit(_ width: Double) {
        let inset = NSSize(width: max(36, (width - column) / 2), height: 48)
        if inset != textContainerInset { textContainerInset = inset }
    }
}

/// Turns blocks into one styled text.
struct Typesetter {
    let book: Book
    let style: PageStyle

    func page(_ passages: [Passage]) -> (text: NSAttributedString, starts: [(block: Int, location: Int)]) {
        let out = NSMutableAttributedString()
        var starts: [(block: Int, location: Int)] = []
        let size = style.size

        func add(_ string: NSAttributedString, before: Double, after: Double = 0, line: Double, centred: Bool) {
            let p = NSMutableParagraphStyle()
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
                case .para, .number:
                    add(styled(block, serif(size)), before: afterLabel ? 0 : size * 0.9, line: size * 0.42, centred: false)
                }
                previous = block.kind
            }
        }
        // Room for the floating verse control.
        add(NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: 60)]), before: 0, line: 0, centred: false)
        return (out, starts)
    }

    /// The block holds the file's name.
    private func picture(_ name: String) -> NSAttributedString? {
        guard let url = LibraryFiles.file("pictures/" + name),
              let image = NSImage(contentsOf: url), let pixels = image.representations.first else { return nil }
        let scale = min(style.size * 36 / Double(pixels.pixelsWide), style.size * 40 / Double(pixels.pixelsHigh))
        let bounds = NSSize(width: Double(pixels.pixelsWide) * scale, height: Double(pixels.pixelsHigh) * scale)
        image.size = bounds
        image.accessibilityDescription = (name as NSString).deletingPathExtension.components(separatedBy: " ").dropFirst().joined(separator: " ")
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
        for range in Library.matches(of: style.highlight, in: block.text) {
            out.addAttribute(.backgroundColor, value: NSColor.saffron.withAlphaComponent(0.3), range: NSRange(range, in: block.text))
        }
        return out
    }
}
