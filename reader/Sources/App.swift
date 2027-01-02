import CoreText
import SwiftUI

@main
struct ReaderApp: App {
    private let model = ReaderModel.shared

    init() {
        // The Devanagari and Bengali in the export are drawn with VedaBase's own fonts.
        for url in Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [] {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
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
        Window("VedaBase Reader", id: "main") {
            ContentView().environment(model).frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 1180, height: 820)
        .commands {
            CommandGroup(after: .textEditing) {
                Button("Find") { model.searchFocused = true }.keyboardShortcut("f")
            }
            CommandMenu("Go") {
                Button("Library") { model.showLibrary() }.keyboardShortcut("l")
                Button("Switch Book…") { model.switching = true }.keyboardShortcut("o")
                Divider()
                Button("Back") { model.back() }.keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                    .disabled(model.history.isEmpty)
                Button("Previous Chapter") { model.step(-1) }.keyboardShortcut("[")
                Button("Next Chapter") { model.step(1) }.keyboardShortcut("]")
            }
            CommandGroup(before: .toolbar) {
                Button("Bigger Text") { model.zoom(1) }.keyboardShortcut("+")
                Button("Smaller Text") { model.zoom(-1) }.keyboardShortcut("-")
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

    let library = Library.shared
    private(set) var book: Book
    private(set) var chapter: Chapter
    private(set) var passages: [Passage] = []
    private(set) var position = 0  // block at the top of the page
    private(set) var jump = Jump(block: 0)
    private(set) var history: [Int] = []  // blocks to go back to
    private(set) var inLibrary: Bool
    private(set) var places: [String: Place]

    var query = ""
    var scope = Scope.book
    private(set) var matches = Matches()
    var highlight: [String] = []
    var searchFocused = false
    var switching = false  // the book switcher is open
    var sidebar = NavigationSplitViewVisibility.all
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
        inLibrary = last == nil || saved.bool(forKey: "inLibrary")
        position = block
        jump = Jump(block: block)
        passages = library.passages(in: chapter)
        if inLibrary { sidebar = .detailOnly }
    }

    // MARK: Moving around

    private static func block(in book: Book, _ places: [String: Place]) -> Int {
        let start = book.blocks.lowerBound
        if let place = places[book.code] { return min(start + place.offset, book.blocks.upperBound) }
        return (book.chapters.first { $0.number == 1 } ?? book.chapters[0]).blocks.lowerBound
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
        if !inLibrary, block != position {
            history.append(position)
            if history.count > 50 { history.removeFirst() }
        }
        show(block, in: target)
    }

    func back() {
        if let block = history.popLast() { show(block) }
    }

    private func show(_ block: Int, in target: Book? = nil) {
        book = target ?? library.books.first { $0.blocks.contains(block) } ?? book
        let next = book.chapter(at: block)
        if next != chapter {
            chapter = next
            passages = library.passages(in: next)
        }
        if inLibrary {
            inLibrary = false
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
        !inLibrary && book.chapters.firstIndex(of: chapter).map { book.chapters.indices.contains($0 + by) } ?? false
    }

    func showLibrary() {
        query = ""
        switching = false
        inLibrary = true
        sidebar = .detailOnly
        save()
    }

    func zoom(_ by: Double) { textSize = min(28, max(13, textSize + by)) }

    // MARK: Search

    func startSearch() {
        if inLibrary { scope = .all }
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
        if !inLibrary { places[book.code] = Place(offset: position - book.blocks.lowerBound, date: .now) }
        UserDefaults.standard.set(inLibrary, forKey: "inLibrary")
        UserDefaults.standard.set(try? JSONEncoder().encode(places), forKey: "places")
    }
}
