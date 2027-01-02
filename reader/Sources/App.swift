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
    enum Screen { case page, library, finder }
    enum Stop { case block(Int), finder }  // somewhere to go back to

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
    var sidebar = NavigationSplitViewVisibility.all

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
    }

    init() {
        let saved = UserDefaults.standard
        textSize = saved.object(forKey: "textSize") as? Double ?? 17
        let places = saved.data(forKey: "places").flatMap { try? JSONDecoder().decode([String: Place].self, from: $0) } ?? [:]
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
        case nil: break
        }
    }

    private func show(_ block: Int, in target: Book? = nil) {
        book = target ?? library.books.first { $0.blocks.contains(block) } ?? book
        let next = book.chapter(at: block)
        if next != chapter {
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
        save()
    }

    /// The page was scrolled by hand.
    func scrolled(to block: Int) {
        guard block != position else { return }
        position = block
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

    func findVerse() {
        found = finder.find(remembered, by: rememberedBy, in: rememberedBooks)
        searched = remembered.trimmingCharacters(in: .whitespaces)
    }

    func open(_ verse: Found) {
        highlight = []
        visit(verse.blocks.lowerBound)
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
        if screen == .page { places[book.code] = Place(offset: position - book.blocks.lowerBound, date: .now) }
        UserDefaults.standard.set(screen != .page, forKey: "inLibrary")
        UserDefaults.standard.set(try? JSONEncoder().encode(places), forKey: "places")
    }
}
