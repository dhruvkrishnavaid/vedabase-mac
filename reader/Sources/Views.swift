import SwiftUI

struct ContentView: View {
    @Environment(ReaderModel.self) private var model
    @FocusState private var searchFocus: Bool

    var body: some View {
        @Bindable var model = model
        NavigationSplitView(columnVisibility: $model.sidebar) {
            Group {
                if !model.query.isEmpty {
                    ResultList()
                } else if model.screen == .page {
                    ChapterList()
                } else {
                    ContentUnavailableView {
                        Label("Search All Books", systemImage: "magnifyingglass")
                    } description: {
                        Text("Type words, or a verse like SB 1.2.6")
                    } actions: {
                        Button("Close") { model.endSearch() }
                    }
                }
            }
            .toolbar(removing: model.screen == .page ? nil : .sidebarToggle)
            .searchable(text: $model.query, placement: .sidebar, prompt: "Search, or a verse like SB 1.2.6")
            .searchFocused($searchFocus)
            .frame(minWidth: 260)  // a sidebar that starts hidden otherwise opens squashed
            .navigationSplitViewColumnWidth(min: 260, ideal: 310, max: 440)
        } detail: {
            switch model.screen {
            case .home: HomeView().transition(.opacity)
            case .library: LibraryView().transition(.opacity)
            case .finder: FindVerseView().transition(.opacity)
            case .marks: MarksView().transition(.opacity)
            case .page: ReadingView().transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.25), value: model.screen)
        .sheet(isPresented: Binding(get: { model.switching && !model.switchesInSidebar }, set: { if !$0 { model.switching = false } })) {
            BookPicker()
        }
        .task(id: model.query) {
            try? await Task.sleep(for: .milliseconds(120))
            if !Task.isCancelled { model.runSearch() }
        }
        .onChange(of: searchFocus) { _, focused in if !focused { model.endSearch() } }
        .onChange(of: model.query) { _, query in if query.isEmpty, !searchFocus { model.endSearch() } }
        .onChange(of: model.searchFocused) { _, wanted in
            guard wanted else { return }
            model.searchFocused = false
            let wasHidden = model.sidebar == .detailOnly
            model.startSearch()
            Task {
                // The field only takes focus once the sidebar is on screen.
                if wasHidden { try? await Task.sleep(for: .milliseconds(350)) }
                searchFocus = true
            }
        }
        .tint(.saffron)
    }
}

// MARK: Sidebar

extension View {
    /// Keeps a header and footer beside a list, not over it: the list would show through them.
    func pinned(@ViewBuilder top: () -> some View, @ViewBuilder bottom: () -> some View = { EmptyView() }) -> some View {
        VStack(spacing: 0) {
            top()
            self.clipped()
            bottom()
        }
    }
}

struct ChapterList: View {
    @Environment(ReaderModel.self) private var model
    @State private var open: Set<String> = []

    var body: some View {
        let book = model.book
        List(selection: Binding(get: { model.screen == .page ? model.chapter : nil },
                                set: { if let c = $0 { model.highlight = []; model.open(c) } })) {
            ForEach(book.sections) { section in
                if let part = section.part, !section.isOnlyItsTitle {
                    Section(isExpanded: Binding(get: { open.contains(part) }, set: { open.toggle(part, $0) })) {
                        rows(section.chapters)
                    } header: {
                        Text(book.short(part)).lineLimit(2).help(part)
                    }
                } else {
                    Section { rows(section.chapters) }
                }
            }
        }
        .pinned { BookSwitcher().padding(.horizontal, 10).padding(.bottom, 6) }
        .onChange(of: model.chapter, initial: true) { _, chapter in
            if let part = chapter.part { open.insert(part) }
        }
        .onChange(of: model.book) { _, _ in open = Set([model.chapter.part].compactMap { $0 }) }
    }

    private func rows(_ chapters: [Chapter]) -> some View {
        ForEach(chapters) { chapter in
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if let number = chapter.number {
                    Text("\(number)").monospacedDigit().foregroundStyle(.secondary).frame(width: 20, alignment: .trailing)
                }
                Text(chapter.name).lineLimit(2)
            }
            .tag(chapter)
        }
    }
}

extension Set {
    mutating func toggle(_ item: Element, _ on: Bool) {
        if on { insert(item) } else { remove(item) }
    }
}

struct ResultList: View {
    @Environment(ReaderModel.self) private var model
    @State private var selected: Int?

    struct Group: Identifiable {
        let title: String
        let total: Int
        let hits: [Hit]
        var book: Book?  // set when the group is one of several books
        var id: String { title }
    }

    /// Within a book, results are grouped by kind; across books, each book shows its first few.
    @MainActor static func sections(_ model: ReaderModel) -> [Group] {
        let library = model.library
        if model.scope == .all {
            return library.books.compactMap { book in
                guard let found = model.matches.books[book.id] else { return nil }
                let ids = (found[.translation] ?? []).prefix(3) + found.filter { $0.key != .translation }.values.flatMap { $0.prefix(3) }.sorted().prefix(3)
                return Group(title: book.title, total: model.matches.count(in: book.id), hits: library.hits(ids.prefix(3)), book: book)
            }
        }
        let found = model.matches.books[model.book.id] ?? [:]
        let kinds: [(String, [Kind])] = [
            ("Translations", [.translation]),
            ("Verses and synonyms", [.verse, .uvaca, .synonyms]),
            (found[.translation] == nil ? "Text" : "Purports and essays", [.heading, .para, .quote, .ending, .subheading, .row, .link, .label]),
        ]
        return kinds.compactMap { title, kinds in
            let lists = kinds.compactMap { found[$0] }  // each in order; "the" finds hundreds of thousands, so sort only what shows
            let ids = lists.flatMap { $0.prefix(200) }.sorted().prefix(200)
            return ids.isEmpty ? nil : Group(title: title, total: lists.reduce(0) { $0 + $1.count }, hits: library.hits(ids))
        }
    }

    var body: some View {
        @Bindable var model = model
        let words = Library.words(model.query)
        let place = model.typedPlace
        let groups = Self.sections(model)

        List(selection: $selected) {
            if let place {
                Button {
                    model.submitSearch()
                } label: {
                    Label("Go to \(place.label)", systemImage: "arrow.right.circle")
                }
                .buttonStyle(.plain)
            }
            ForEach(groups) { group in
                Section {
                    ForEach(group.hits) { hit in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(label(hit)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Text(snippet(hit.text, words)).foregroundStyle(.secondary).lineLimit(3)
                        }
                        .padding(.vertical, 3)
                        .tag(hit.id)
                    }
                    if group.total > group.hits.count {
                        if let book = group.book {
                            Button("Show all \(group.total) in this book") {
                                model.scope = .book
                                let query = model.query
                                model.open(book)
                                model.query = query
                            }
                            .buttonStyle(.link)
                        } else {
                            Text("Showing the first \(group.hits.count). Add a word to narrow it down.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("\(group.title) · \(group.total)")
                }
            }
        }
        .overlay {
            if groups.isEmpty, place == nil {
                if model.scope == .book, model.matches.total > 0 {
                    ContentUnavailableView {
                        Label("Not in This Book", systemImage: "magnifyingglass")
                    } description: {
                        Text("“\(model.query)” is in other books.")
                    } actions: {
                        Button("Search All Books") { model.scope = .all }
                    }
                } else {
                    ContentUnavailableView.search(text: model.query)
                }
            }
        }
        .pinned {
            Picker("Search in", selection: $model.scope) {
                Text("This Book (\(model.matches.count(in: model.book.id)))").tag(ReaderModel.Scope.book)
                Text("All Books (\(model.matches.total))").tag(ReaderModel.Scope.all)
            }
            .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 10).padding(.bottom, 8)
        } bottom: {
            Button { model.showFinder(model.query) } label: {
                Label("Not sure of the words? Find a Verse", systemImage: "text.magnifyingglass")
                    .font(.callout).frame(maxWidth: .infinity).padding(10).contentShape(.rect)
            }
            .buttonStyle(.plain).foregroundStyle(.saffron)
        }
        .onChange(of: selected) { _, id in
            if let hit = groups.flatMap(\.hits).first(where: { $0.id == id }) { model.open(hit) }
        }
    }

    private func label(_ hit: Hit) -> String {
        if let ref = hit.ref { return ref }
        guard let book = model.library.books.first(where: { $0.blocks.contains(hit.id) }) else { return "" }
        let chapter = book.chapter(at: hit.id)
        return [chapter.shortPart, chapter.number.map { "Chapter \($0)" } ?? chapter.name].compactMap { $0 }.joined(separator: ", ")
    }

    /// The text around the first match, with the matches in bold.
    private func snippet(_ text: String, _ words: [String]) -> AttributedString {
        let flat = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: "  ")
        var cut = flat
        if let first = Library.matches(of: words, in: flat).first {
            let back = flat.index(first.lowerBound, offsetBy: -40, limitedBy: flat.startIndex) ?? flat.startIndex
            let start = back == flat.startIndex ? back : flat[back...].firstIndex(of: " ").map(flat.index(after:)) ?? back
            cut = (start == flat.startIndex ? "" : "…") + flat[start...].prefix(200)
        }
        var out = AttributedString(cut)
        for range in Library.matches(of: words, in: cut) {
            if let r = Range(range, in: out) { out[r].font = .body.bold(); out[r].foregroundColor = .primary }
        }
        return out
    }
}

/// Back to wherever this screen was opened from.
struct BackButton: View {
    @Environment(ReaderModel.self) private var model

    var body: some View {
        Button("Back", systemImage: "arrow.uturn.backward") { model.back() }
            .disabled(model.history.isEmpty)
            .help(model.history.isEmpty ? "Back" : "Back to \(model.backTitle) (⌥⌘←)")
    }
}

// MARK: Reading

struct ReadingView: View {
    @Environment(ReaderModel.self) private var model
    @AppStorage("showDevanagari") private var showDevanagari = true
    @AppStorage("showVerse") private var showVerse = true
    @AppStorage("showSynonyms") private var showSynonyms = true
    @AppStorage("showPurport") private var showPurport = true

    var body: some View {
        PageView(model: model, book: model.book, passages: model.passages, jump: model.jump,
                 marks: model.chapterMarks, editing: model.editing,
                 style: PageStyle(size: model.textSize, hidden: hidden, highlight: model.highlight))
        .ignoresSafeArea(edges: [.top, .bottom])
        .overlay(alignment: .bottom) { VerseBar().padding(.bottom, 18) }
        .navigationTitle(model.chapter.name)
        .navigationSubtitle([model.book.title, model.chapter.shortPart.map(model.book.short), model.chapter.number.map { "Chapter \($0)" }]
            .compactMap { $0 }.filter { $0 != model.chapter.name }.joined(separator: " · "))
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button("Library", systemImage: "books.vertical") { model.showLibrary() }.help("Library (⌘L)")
            }
            ToolbarItemGroup(placement: .navigation) {
                Button("Previous Chapter", systemImage: "chevron.left") { model.step(-1) }.disabled(!model.canStep(-1)).help("Previous chapter (⌘[)")
                Button("Next Chapter", systemImage: "chevron.right") { model.step(1) }.disabled(!model.canStep(1)).help("Next chapter (⌘])")
            }
            ToolbarItem {
                BackButton()
            }
            ToolbarItemGroup {
                let marked = model.bookmark != nil
                Button(marked ? "Remove Bookmark" : "Add Bookmark", systemImage: marked ? "bookmark.fill" : "bookmark") { model.toggleBookmark() }
                    .help(marked ? "Remove the bookmark here (⌘D)" : "Bookmark what you are reading (⌘D)")
                Menu("Highlight and Notes", systemImage: "highlighter") {
                    Section(model.selection.isEmpty ? "Select text to highlight it" : "Highlight") {
                        ForEach(Mark.Colour.allCases) { colour in
                            Button { model.highlightSelection(colour) } label: {
                                Label { Text(colour.name) } icon: { Image(nsImage: colour.dot) }
                            }
                            .disabled(model.selection.isEmpty)
                        }
                    }
                    Button("Add Note…") { model.addNote() }
                    Divider()
                    Button("Bookmarks and Notes") { model.showMarks() }
                }
            }
            ToolbarItemGroup {
                Button("Smaller Text", systemImage: "textformat.size.smaller") { model.zoom(-1) }.help("Smaller text (⌘−)")
                Button("Bigger Text", systemImage: "textformat.size.larger") { model.zoom(1) }.help("Bigger text (⌘+)")
            }
            ToolbarItem {
                Menu("Show", systemImage: "eye") {
                    Toggle("Original Script", isOn: $showDevanagari)
                    Toggle("Transliteration", isOn: $showVerse)
                    Toggle("Synonyms", isOn: $showSynonyms)
                    Toggle("Purport", isOn: $showPurport)
                }
            }
        }
    }

    private var hidden: Set<Kind> {
        var out: Set<Kind> = []
        if !showDevanagari { out.formUnion([.devanagari, .bengali]) }
        if !showVerse { out.formUnion([.verse, .uvaca]) }
        if !showSynonyms { out.insert(.synonyms) }
        if !showPurport { out.formUnion([.para, .quote]) }
        return out
    }
}

/// Floating glass control: shows the current verse, steps through verses, and opens a verse grid.
struct VerseBar: View {
    @Environment(ReaderModel.self) private var model
    @State private var showGrid = false

    var body: some View {
        let verses = model.passages.filter { $0.ref != nil }
        if !verses.isEmpty {
            let current = verses.lastIndex { $0.id <= model.position }
            HStack(spacing: 4) {
                Button("Previous verse", systemImage: "chevron.up") { go(verses, (current ?? 0) - 1) }
                    .disabled((current ?? 0) == 0)
                Button {
                    showGrid.toggle()
                } label: {
                    Text(current.flatMap { verses[$0].ref.map(model.book.number) } ?? "Verses")
                        .font(.body.weight(.medium)).monospacedDigit().frame(minWidth: 64)
                }
                .labelStyle(.titleOnly)
                .help("Go to a verse")
                .popover(isPresented: $showGrid, arrowEdge: .top) { grid(verses, current) }
                Button("Next verse", systemImage: "chevron.down") { go(verses, (current ?? -1) + 1) }
                    .disabled(current == verses.count - 1)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .padding(.horizontal, 14)
            .frame(height: 38)
            .glass()
        }
    }

    private func go(_ verses: [Passage], _ i: Int) {
        if verses.indices.contains(i) { model.go(to: verses[i].id) }
    }

    private func grid(_ verses: [Passage], _ current: Int?) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(58), spacing: 6), count: 6), spacing: 6) {
                    ForEach(Array(verses.enumerated()), id: \.element.id) { i, verse in
                        Button {
                            go(verses, i)
                            showGrid = false
                        } label: {
                            Text(verse.ref.map(model.book.number)?.split(separator: ".").last.map(String.init) ?? "")
                                .monospacedDigit().frame(maxWidth: .infinity, minHeight: 28)
                                .background(i == current ? Color.saffron.opacity(0.25) : Color.primary.opacity(0.06),
                                            in: .rect(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(14)
            }
            .onAppear { if let current { scroll.scrollTo(verses[current].id, anchor: .center) } }
        }
        .frame(maxHeight: 360)
    }
}

// MARK: Looks

extension NSColor {
    static let saffron = NSColor(name: nil) { look in
        look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(red: 0.98, green: 0.66, blue: 0.30, alpha: 1)
            : NSColor(red: 0.72, green: 0.36, blue: 0.02, alpha: 1)
    }
}

extension Color {
    static let saffron = Color(nsColor: .saffron)
}

extension ShapeStyle where Self == Color {
    static var saffron: Color { Color.saffron }
}

extension View {
    @ViewBuilder func glass() -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular.interactive(), in: .capsule)
        } else {
            background(.regularMaterial, in: .capsule).shadow(color: .black.opacity(0.15), radius: 8, y: 2)
        }
    }
}
