import SwiftUI

@main
struct ReaderApp: App {
    @NSApplicationDelegateAdaptor private var delegate: Delegate
    @State private var hasLibrary = LibraryFiles.folder != nil
    @AppStorage("showDevanagari") private var showDevanagari = true
    @AppStorage("showVerse") private var showVerse = true
    @AppStorage("showSynonyms") private var showSynonyms = true
    @AppStorage("showPurport") private var showPurport = true
    @AppStorage("welcome") private var opensWelcome = true
    private var model: ReaderModel { .shared }  // needs a library, so nothing may ask for it before there is one

    init() {
        LibraryFiles.registerFonts()
        Keys.watch()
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
        .commands {  // `model` only where there is a library
            CommandGroup(after: .pasteboard) {
                if hasLibrary {
                    Button("Copy Verse and Translation") { model.copyVerse() }
                        .keyboardShortcut("c", modifiers: [.command, .shift]).disabled(model.currentVerse == nil)
                }
            }
            CommandGroup(after: .textEditing) {
                if hasLibrary {
                    Button("Find") { model.searchFocused = true }.keyboardShortcut("f")
                    Button("Find a Verse…") { model.showFinder() }.keyboardShortcut("f", modifiers: [.command, .shift])
                }
            }
            CommandMenu("Mark") {
                if hasLibrary {
                    Button(model.bookmark == nil ? "Add Bookmark" : "Remove Bookmark") { model.toggleBookmark() }
                        .keyboardShortcut("d").disabled(model.screen != .page)
                    Button("Highlight") { model.highlightSelection() }
                        .keyboardShortcut("h", modifiers: [.command, .shift]).disabled(model.selection.isEmpty)
                    Menu("Highlight In") {
                        ForEach(Array(Mark.Colour.allCases.enumerated()), id: \.element) { i, colour in
                            Button { model.highlightSelection(colour) } label: {
                                Label { Text(colour.name) } icon: { Image(nsImage: colour.dot) }
                            }
                            .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [.command, .control])
                        }
                    }
                    .disabled(model.selection.isEmpty)
                    Button("Add Note…") { model.addNote() }
                        .keyboardShortcut("n", modifiers: [.command, .shift]).disabled(model.screen != .page)
                    Divider()
                    Button("Bookmarks and Notes") { model.showMarks() }.keyboardShortcut("b", modifiers: [.command, .shift])
                }
            }
            CommandMenu("Go") {
                if hasLibrary {
                    Button("Library") { model.showLibrary() }.keyboardShortcut("l")
                    Button("Continue Reading") { model.continueReading() }.keyboardShortcut("r").disabled(model.screen == .page)
                    Button("Switch Book…") { model.switchBook() }.keyboardShortcut("o")
                    Menu("Recent Books") {
                        ForEach(model.recent.prefix(9)) { book in Button(book.title) { model.open(book) } }
                    }
                    .disabled(model.recent.isEmpty)
                    Divider()
                    Button("Back") { model.back() }.keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                        .disabled(model.history.isEmpty)
                    Divider()
                    Button("Previous Verse") { model.stepVerse(-1) }.keyboardShortcut(.upArrow, modifiers: [.command, .option])
                        .disabled(!model.canStepVerse(-1))
                    Button("Next Verse") { model.stepVerse(1) }.keyboardShortcut(.downArrow, modifiers: [.command, .option])
                        .disabled(!model.canStepVerse(1))
                    Button("Previous Chapter") { model.step(-1) }.keyboardShortcut("[").disabled(!model.canStep(-1))
                    Button("Next Chapter") { model.step(1) }.keyboardShortcut("]").disabled(!model.canStep(1))
                }
            }
            CommandGroup(replacing: .sidebar) {
                if hasLibrary {
                    Button(model.sidebar != .detailOnly ? "Hide Sidebar" : "Show Sidebar") { model.toggleSidebar() }
                        .keyboardShortcut("s", modifiers: [.command, .control]).disabled(model.screen != .page)
                    Divider()
                    Button("Bigger Text") { model.zoom(1) }.keyboardShortcut("+")
                    Button("Smaller Text") { model.zoom(-1) }.keyboardShortcut("-")
                    Button("Normal Text Size") { model.zoom(ReaderModel.normalSize - model.textSize) }.keyboardShortcut("0")
                }
                Divider()
                Toggle("Original Script", isOn: $showDevanagari).keyboardShortcut("1", modifiers: [.command, .option])
                Toggle("Transliteration", isOn: $showVerse).keyboardShortcut("2", modifiers: [.command, .option])
                Toggle("Synonyms", isOn: $showSynonyms).keyboardShortcut("3", modifiers: [.command, .option])
                Toggle("Purport", isOn: $showPurport).keyboardShortcut("4", modifiers: [.command, .option])
                Divider()
            }
            CommandGroup(replacing: .help) {
                Button("VedaBase Guide") { model.showHome() }.keyboardShortcut("?").disabled(!hasLibrary)
                Toggle("Open VedaBase with the Guide", isOn: $opensWelcome)
            }
        }
    }
}

/// Without its window there is nothing to keep running for.
final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
}

/// Keys that the menus and SwiftUI's fields don't catch.
@MainActor enum Keys {
    static func watch() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { LibraryFiles.folder != nil && handled(event) } ? nil : event
        }
    }

    private static func handled(_ event: NSEvent) -> Bool {
        let model = ReaderModel.shared
        let held = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let editor = event.window?.firstResponder as? NSTextView
        let inSearch = editor?.delegate is NSSearchField
        // ⌘= is ⌘+ without Shift.
        if event.charactersIgnoringModifiers == "=", held == .command {
            model.zoom(1)
            return true
        }
        guard editor?.hasMarkedText() != true else { return false }  // still spelling a letter
        // onSubmit(of: .search) doesn't fire for a sidebar search field on macOS.
        if event.charactersIgnoringModifiers == "\r", inSearch {
            model.submitSearch()
            return true
        }
        // Esc leaves an empty search, Find a Verse, and Bookmarks and Notes. Popovers and sheets close themselves.
        guard event.keyCode == 53, held.isEmpty, let window = event.window, window.styleMask.contains(.titled),
              window.attachedSheet == nil, !window.isSheet, !model.switching, model.editing == nil else { return false }
        if inSearch {
            guard model.query.isEmpty, model.screen != .page else { return false }
            window.makeFirstResponder(nil)
            model.endSearch()
            return true
        }
        guard model.screen == .finder || model.screen == .marks else { return false }
        model.back()
        return true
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
    enum Screen { case home, page, library, finder, marks }
    enum Stop: Equatable { case block(Int), home, library, finder, marks }  // somewhere to go back to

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
    var sidebar = NavigationSplitViewVisibility.all {
        didSet {
            if sidebar != oldValue { sidebarMoves += 1 }
            if screen == .page { UserDefaults.standard.set(sidebar == .detailOnly, forKey: "sidebarHidden") }
        }
    }
    /// Beside a page the sidebar is as the reader left it. Other screens have none, except for search results.
    private var sidebarBesidePage: NavigationSplitViewVisibility { UserDefaults.standard.bool(forKey: "sidebarHidden") ? .detailOnly : .all }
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

    static let normalSize = 17.0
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
        textSize = saved.object(forKey: "textSize") as? Double ?? Self.normalSize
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
        screen = saved.object(forKey: "welcome") as? Bool ?? true ? .home : inLibrary ? .library : .page
        position = block
        jump = Jump(block: block)
        passages = library.passages(in: chapter)
        sidebar = screen == .page && !saved.bool(forKey: "sidebarHidden") ? .all : .detailOnly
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
        if screen != .page || block != position { remember() }
        show(block, in: target)
    }

    /// Every way out of a screen leads back to it.
    private func remember() {
        let here: Stop = switch screen {
        case .page: .block(position)
        case .home: .home
        case .library: .library
        case .finder: .finder
        case .marks: .marks
        }
        if history.last != here { history.append(here) }
        if history.count > 50 { history.removeFirst() }
    }

    func back() {
        query = ""
        switch history.popLast() {
        case .block(let block): show(block)
        case .home: show(.home)
        case .library: show(.library)
        case .finder: show(.finder)
        case .marks: show(.marks)
        case nil: if screen != .page { show(.library) }
        }
    }

    /// What Back leads to: "Bhagavad-gītā As It Is, Chapter 4".
    var backTitle: String {
        switch history.last {
        case .block(let block):
            let book = library.books.first { $0.blocks.contains(block) } ?? book, chapter = book.chapter(at: block)
            return "\(book.title), \(chapter.number.map { "Chapter \($0)" } ?? chapter.name)"
        case .home: return "the guide"
        case .finder: return "Find a Verse"
        case .marks: return "Bookmarks and Notes"
        case .library, nil: return "the Library"
        }
    }

    /// A screen without a sidebar.
    private func show(_ next: Screen) {
        query = ""
        switching = false
        editing = nil
        screen = next
        sidebar = .detailOnly
        save()
    }

    private func go(to next: Screen) {
        if screen != next { remember() }
        show(next)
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
            sidebar = query.isEmpty ? sidebarBesidePage : .all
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

    /// The page the app opens to, with the guide.
    func showHome() { go(to: .home) }

    func continueReading() { if screen != .page { open(book) } }

    func switchBook() {
        query = ""
        switching = true
    }

    /// The list of books opens from the sidebar, or as a sheet where there is none.
    var switchesInSidebar: Bool { screen == .page && sidebar != .detailOnly }

    func toggleSidebar() {
        guard screen == .page else { return }
        withAnimation { sidebar = sidebar == .detailOnly ? .all : .detailOnly }
    }

    private var verses: [Passage] { screen == .page ? passages.filter { $0.ref != nil } : [] }

    func stepVerse(_ by: Int) { if let next = verse(by) { go(to: next.id) } }
    func canStepVerse(_ by: Int) -> Bool { verse(by) != nil }

    private func verse(_ by: Int) -> Passage? {
        let verses = verses
        let next = (verses.lastIndex { $0.id <= position } ?? -1) + by
        return verses.indices.contains(next) ? verses[next] : nil
    }

    /// The verse being read.
    var currentVerse: Passage? {
        guard screen == .page else { return nil }
        return passages.last { $0.id <= position }.flatMap { $0.ref == nil ? nil : $0 }
    }

    func copyVerse(_ wanted: Passage? = nil) {
        guard let passage = wanted ?? currentVerse else { return }
        let verse = passage.blocks.filter { [.uvaca, .verse].contains($0.kind) }.map(\.text).joined(separator: "\n")
        let translation = passage.blocks.first { $0.kind == .translation }?.text ?? ""
        let text = [verse, translation, "\(book.title) \(passage.ref.map(book.number) ?? "")"].filter { !$0.isEmpty }.joined(separator: "\n\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func showLibrary() { go(to: .library) }

    func showFinder(_ text: String? = nil) {
        if let text { remembered = text }
        go(to: .finder)
    }

    func showMarks() { go(to: .marks) }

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

    /// Away from a page the sidebar only holds search results.
    func endSearch() {
        if screen != .page, query.isEmpty { withAnimation { sidebar = .detailOnly } }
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
        if screen == .page || screen == .library { UserDefaults.standard.set(screen != .page, forKey: "inLibrary") }
        UserDefaults.standard.set(try? JSONEncoder().encode(places), forKey: "places")
    }
}
