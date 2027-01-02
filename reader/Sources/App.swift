import SwiftUI

@main
struct ReaderApp: App {
    @State private var hasLibrary = LibraryFiles.folder != nil
    private var model: ReaderModel { .shared }  // needs a library, so nothing may ask for it before there is one

    init() {
        LibraryFiles.registerFonts()
        // onSubmit(of: .search) doesn't fire for a sidebar search field on macOS, so catch Return here.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.charactersIgnoringModifiers == "\r",
               let editor = event.window?.firstResponder as? NSTextView, editor.delegate is NSSearchField {
                MainActor.assumeIsolated { ReaderModel.shared.submitSearch() }
                return nil
            }
            return event
        }
    }

    var body: some Scene {
        Window("VedaBase", id: "main") {
            Group {
                if hasLibrary {
                    ContentView().environment(model)
                } else {
                    WelcomeView {
                        LibraryFiles.registerFonts()
                        hasLibrary = true
                    }
                }
            }
            .frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 1180, height: 820)
        .commands {
            CommandGroup(after: .textEditing) {
                Group {
                    Button("Find") { model.searchFocused = true }.keyboardShortcut("f")
                    Button("Find a Verse…") { model.showFinder() }.keyboardShortcut("f", modifiers: [.command, .shift])
                }
                .disabled(!hasLibrary)
            }
            CommandMenu("Mark") {
                Group {
                    Button(model.bookmark == nil ? "Add Bookmark" : "Remove Bookmark") { model.toggleBookmark() }
                        .keyboardShortcut("d").disabled(model.screen != .page)
                    Button("Highlight") { model.highlightSelection() }
                        .keyboardShortcut("h", modifiers: [.command, .shift]).disabled(model.selection.isEmpty)
                    Button("Add Note…") { model.addNote() }
                        .keyboardShortcut("n", modifiers: [.command, .shift]).disabled(model.screen != .page)
                    Divider()
                    Button("Bookmarks and Notes") { model.showMarks() }.keyboardShortcut("b", modifiers: [.command, .shift])
                }
                .disabled(!hasLibrary)
            }
            CommandMenu("Go") {
                Group {
                    Button("Library") { model.showLibrary() }.keyboardShortcut("l")
                    Button("Switch Book…") { model.switching = true }.keyboardShortcut("o")
                    Divider()
                    Button("Back") { model.back() }.keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                        .disabled(!hasLibrary || model.history.isEmpty)
                    Button("Previous Chapter") { model.step(-1) }.keyboardShortcut("[")
                    Button("Next Chapter") { model.step(1) }.keyboardShortcut("]")
                }
                .disabled(!hasLibrary)
            }
            CommandGroup(before: .toolbar) {
                Group {
                    Button("Bigger Text") { model.zoom(1) }.keyboardShortcut("+")
                    Button("Smaller Text") { model.zoom(-1) }.keyboardShortcut("-")
                }
                .disabled(!hasLibrary)
                Divider()
            }
        }
    }
}

/// A request to scroll; a new id makes repeated jumps to the same block count.
struct Jump: Equatable {
    let block: Int
    let id = UUID()
}

@MainActor @Observable
final class ReaderModel {
    static let shared = ReaderModel()

    enum Scope: Hashable { case book, all }
    enum Screen { case page, library, finder, marks }
    enum Stop { case block(Int), finder, marks }  // somewhere to go back to

    let library = Library.shared
    private(set) var book: Book
    private(set) var chapter: Chapter
    private(set) var passages: [Passage] = []
    private(set) var position = 0  // block at the top of the page
    private(set) var jump = Jump(block: 0)
    private(set) var history: [Stop] = []
    private(set) var screen: Screen
    private(set) var places: [String: Place]

    var query = ""
    var scope = Scope.book
    private(set) var matches = Matches()
    var highlight: [String] = []
    var searchFocused = false
    var switching = false  // the book switcher is open
    var sidebar = NavigationSplitViewVisibility.all { didSet { if sidebar != oldValue { sidebarMoves += 1 } } }
    @ObservationIgnored private(set) var sidebarMoves = 0

    // Bookmarks, highlights and notes
    let marks = MarkStore(.shared)
    @ObservationIgnored private(set) lazy var references = References(library)
    var selection: [Selected] = []  // on the page
    var editing: Mark.ID?  // the mark whose note is open on the page
    private(set) var colour: Mark.Colour { didSet { UserDefaults.standard.set(colour.rawValue, forKey: "colour") } }

    /// The part of a block that is selected.
    struct Selected: Equatable {
        let block, start: Int
        let text: String
    }

    // Find a Verse
    @ObservationIgnored private(set) lazy var finder = Finder(library)
    var remembered = ""
    var rememberedBy = Remembered.anything
    var rememberedBooks: Set<Int> = []  // empty: all
    private(set) var found: [Found] = []
    private(set) var searched = ""  // what `found` answers

    var textSize: Double { didSet { UserDefaults.standard.set(textSize, forKey: "textSize") } }

    /// Where a book was left. Blocks count from the start of the book, so rebuilding the library keeps places.
    struct Place: Codable {
        var offset: Int
        var date: Date
        var finished: Bool?
    }

    private var atEnd = false  // the last line of the chapter is on the screen

    init() {
        let saved = UserDefaults.standard
        colour = saved.string(forKey: "colour").flatMap(Mark.Colour.init) ?? .yellow
        textSize = saved.object(forKey: "textSize") as? Double ?? 17
        var places = saved.data(forKey: "places").flatMap { try? JSONDecoder().decode([String: Place].self, from: $0) } ?? [:]
        if saved.integer(forKey: "edition") < library.edition {
            for (code, place) in places {
                places[code]?.offset = library.moved(place.offset, in: code)
                // Version 2 didn't note when a book was finished.
                if place.finished == nil, let book = library.books.first(where: { $0.code == code }) {
                    let block = Self.block(in: book, places)
                    places[code]?.finished = Self.isLast(book.chapter(at: block), in: book) && book.blocks.upperBound - block <= 20
                }
            }
            saved.set(library.edition, forKey: "edition")
            saved.set(try? JSONEncoder().encode(places), forKey: "places")
        }
        self.places = places
        let last = library.books.filter { places[$0.code] != nil }.max { places[$0.code]!.date < places[$1.code]!.date }
        let book = last ?? library.books[0]
        let block = Self.block(in: book, places)
        self.book = book
        chapter = book.chapter(at: block)
        let inLibrary = last == nil || saved.bool(forKey: "inLibrary")
        screen = inLibrary ? .library : .page
        position = block
        jump = Jump(block: block)
        passages = library.passages(in: chapter)
        if inLibrary { sidebar = .detailOnly }
    }

    // MARK: Moving around

    private static func block(in book: Book, _ places: [String: Place]) -> Int {
        let start = book.blocks.lowerBound
        if let place = places[book.code] { return min(start + place.offset, book.blocks.upperBound) }
        // In the archive, what comes before the first year or issue is a list of them.
        return (book.chapters.first { $0.number == 1 } ?? book.chapters.first { $0.part != nil } ?? book.chapters[0]).blocks.lowerBound
    }

    /// Where the book will open.
    func place(in book: Book) -> Int { Self.block(in: book, places) }

    func isFinished(_ book: Book) -> Bool { places[book.code]?.finished == true }

    /// The plates after the text don't count.
    private static func isLast(_ chapter: Chapter, in book: Book) -> Bool {
        chapter.id >= (book.chapters.last { $0.part != "Pictures" } ?? chapter).id
    }

    var recent: [Book] {
        library.books.filter { places[$0.code] != nil }.sorted { places[$0.code]!.date > places[$1.code]!.date }
    }

    func open(_ target: Book) {
        highlight = []
        query = ""
        visit(place(in: target), in: target)
    }

    func open(_ target: Chapter) { visit(target.blocks.lowerBound, in: library.book(target.book)) }

    /// Jump anywhere, remembering where we were.
    func visit(_ block: Int, in target: Book? = nil) {
        if screen == .finder {
            history.append(.finder)
        } else if screen == .marks {
            history.append(.marks)
        } else if screen == .page, block != position {
            history.append(.block(position))
        }
        if history.count > 50 { history.removeFirst() }
        show(block, in: target)
    }

    func back() {
        switch history.popLast() {
        case .block(let block): show(block)
        case .finder: showFinder()
        case .marks: showMarks()
        case nil: break
        }
    }

    private func show(_ block: Int, in target: Book? = nil) {
        book = target ?? library.books.first { $0.blocks.contains(block) } ?? book
        let next = book.chapter(at: block)
        editing = nil
        if next != chapter {
            selection = []
            chapter = next
            passages = library.passages(in: next)
        }
        if screen != .page {
            screen = .page
            sidebar = .all
        }
        switching = false
        go(to: block)
    }

    /// Scroll inside the chapter.
    func go(to block: Int) {
        position = block
        jump = Jump(block: block)
        atEnd = false  // the page will tell
        save()
    }

    /// The page was scrolled by hand, or has arrived.
    func scrolled(to block: Int? = nil, atEnd: Bool) {
        let block = block ?? position
        guard block != position || atEnd != self.atEnd else { return }
        position = block
        self.atEnd = atEnd
        save()
    }

    func step(_ by: Int) {
        guard canStep(by), let i = book.chapters.firstIndex(of: chapter) else { return }
        show(book.chapters[i + by].blocks.lowerBound, in: book)
    }

    func canStep(_ by: Int) -> Bool {
        screen == .page && book.chapters.firstIndex(of: chapter).map { book.chapters.indices.contains($0 + by) } ?? false
    }

    func showLibrary() {
        query = ""
        switching = false
        screen = .library
        sidebar = .detailOnly
        save()
    }

    func showFinder(_ text: String? = nil) {
        if let text { remembered = text }
        query = ""
        switching = false
        screen = .finder
        sidebar = .detailOnly
    }

    func showMarks() {
        query = ""
        switching = false
        editing = nil
        screen = .marks
        sidebar = .detailOnly
    }

    func findVerse() {
        found = finder.find(remembered, by: rememberedBy, in: rememberedBooks)
        searched = remembered.trimmingCharacters(in: .whitespaces)
    }

    func open(_ verse: Found) {
        highlight = []
        visit(verse.blocks.lowerBound)
    }

    // MARK: Bookmarks, highlights and notes

    /// The marks in the open chapter.
    var chapterMarks: [Mark] {
        let start = book.blocks.lowerBound
        return marks.all.filter { mark in
            mark.book == book.code && mark.pieces.contains { chapter.blocks.contains(start + $0.offset) }
        }
    }

    /// The bookmark on the verse or paragraph being read.
    var bookmark: Mark? { screen == .page ? bookmark(at: position) : nil }

    func bookmark(at block: Int) -> Mark? {
        guard let passage = passage(at: block) else { return nil }
        let offset = passage.id - book.blocks.lowerBound
        return marks.all.first { $0.isBookmark && $0.book == book.code && $0.pieces[0].offset == offset }
    }

    private func passage(at block: Int) -> Passage? { passages.last { $0.id <= block } ?? passages.first }

    func toggleBookmark(at block: Int? = nil) {
        let block = block ?? position
        if let old = bookmark(at: block) { marks.remove(old.id) } else { addBookmark(at: block) }
    }

    @discardableResult private func addBookmark(at block: Int) -> Mark? {
        guard let passage = passage(at: block), let first = passage.blocks.first else { return nil }
        let words = passage.blocks.first { $0.kind == .translation }
            ?? passage.blocks.first { ![.number, .devanagari, .bengali, .picture, .label].contains($0.kind) }
        let mark = Mark(book: book.code, ref: passage.ref, colour: nil,
                        pieces: [.init(offset: first.id - book.blocks.lowerBound, start: 0, text: String(first.text.prefix(200)))],
                        excerpt: String((words?.text ?? chapter.name).prefix(600)))
        marks.add(mark)
        return mark
    }

    /// Highlights the selected text, or recolours it if exactly that is highlighted already.
    @discardableResult func highlightSelection(_ wanted: Mark.Colour? = nil) -> Mark? {
        guard let first = selection.first else { return nil }
        if let wanted { colour = wanted }
        let start = book.blocks.lowerBound
        let pieces = selection.map { Mark.Piece(offset: $0.block - start, start: $0.start, text: $0.text) }
        if let old = marks.all.first(where: { $0.book == book.code && !$0.isBookmark && $0.pieces == pieces }) {
            marks.change(old.id) { $0.colour = colour }
            return old
        }
        // The original script is stored as codes of its font, so the list shows the words instead.
        let passage = passage(at: first.block)
        let kinds = Dictionary(uniqueKeysWithValues: passages.flatMap(\.blocks).map { ($0.id, $0.kind) })
        let words = selection.filter { ![.devanagari, .bengali].contains(kinds[$0.block]) }.map(\.text)
        let verse = passage?.blocks.filter { $0.kind == .verse }.map(\.text) ?? []
        let mark = Mark(book: book.code, ref: passage?.ref, colour: colour, pieces: pieces,
                        excerpt: (words.isEmpty ? verse : words).joined(separator: "\n"))
        marks.add(mark)
        return mark
    }

    /// On the selected text, or else on the verse being read.
    func addNote(at block: Int? = nil) {
        let block = block ?? position
        editing = (highlightSelection() ?? bookmark(at: block) ?? addBookmark(at: block))?.id
    }

    func open(_ mark: Mark) {
        guard let book = library.books.first(where: { $0.code == mark.book }) else { return }
        highlight = []
        visit(min(book.blocks.lowerBound + mark.pieces[0].offset, book.blocks.upperBound), in: book)
    }

    func zoom(_ by: Double) { textSize = min(28, max(13, textSize + by)) }

    // MARK: Search

    func startSearch() {
        if screen != .page { scope = .all }
        sidebar = .all
    }

    func runSearch() {
        matches = library.search(query)
        if query.isEmpty { highlight = [] }
    }

    func open(_ hit: Hit) {
        highlight = Library.words(query)
        visit(hit.id)
    }

    var typedPlace: Library.Place? { library.locate(query, from: chapter) }

    /// Return: go to the typed verse, or the first result in the list.
    func submitSearch() {
        runSearch()
        if let place = typedPlace {
            highlight = []
            visit(place.block, in: place.book)
        } else if let first = ResultList.sections(self).first?.hits.first {
            open(first)
        }
    }

    private func save() {
        if screen == .page {
            // A finished book stays finished until its reader goes back to an earlier chapter.
            let finished = Self.isLast(chapter, in: book) && (atEnd || isFinished(book))
            places[book.code] = Place(offset: position - book.blocks.lowerBound, date: .now, finished: finished)
        }
        UserDefaults.standard.set(screen != .page, forKey: "inLibrary")
        UserDefaults.standard.set(try? JSONEncoder().encode(places), forKey: "places")
    }
}
