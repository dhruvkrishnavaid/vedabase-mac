import SwiftUI

/// The library: what you were reading, then every book as a cover.
struct LibraryView: View {
    @Environment(ReaderModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                Button { model.showFinder() } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "text.magnifyingglass").font(.title2)
                        Text("Find a verse from what you remember: its sound or its meaning").font(.system(size: 17, design: .serif)).lineLimit(1)
                        Spacer(minLength: 0)
                        Text("⇧⌘F").font(.callout)
                    }
                    .foregroundStyle(.secondary).padding(.horizontal, 16).frame(height: 50)
                    .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 14)).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Find a verse")
                cards("Continue reading", model.recent.filter { !model.isFinished($0) }.prefix(3))
                cards("Completed", model.recent.filter(model.isFinished)[...])
                ForEach(shelves, id: \.self) { name in
                    let large = name == shelves.first
                    shelf(name) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: large ? 158 : 126), spacing: large ? 26 : 22, alignment: .top)],
                                  alignment: .leading, spacing: 30) {
                            ForEach(model.library.books.filter { $0.shelf == name }) { BookButton(book: $0, width: large ? 158 : 126) }
                        }
                    }
                }
            }
            .padding(.horizontal, 36).padding(.vertical, 28)
            .frame(maxWidth: 1240).frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .navigationTitle("Library")
        .navigationSubtitle("\(model.library.books.count) books")
        .toolbar {
            ToolbarItem(placement: .navigation) { BackButton() }
            ToolbarItem {
                Button("Bookmarks and Notes", systemImage: "bookmark") { model.showMarks() }.help("Bookmarks and notes (⇧⌘B)")
            }
            ToolbarItem {
                Button("Search All Books", systemImage: "magnifyingglass") { model.searchFocused = true }
                    .help("Search all books (⌘F)")
            }
        }
    }

    @ViewBuilder private func cards(_ title: String, _ books: ArraySlice<Book>) -> some View {
        if !books.isEmpty {
            shelf(title) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 290, maximum: 440), spacing: 16)], spacing: 16) {
                    ForEach(books) { ContinueCard(book: $0) }
                }
            }
        }
    }

    private var shelves: [String] {
        model.library.books.reduce(into: []) { if !$0.contains($1.shelf) { $0.append($1.shelf) } }
    }

    private func shelf(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title).font(.system(.title2, design: .serif, weight: .semibold)).accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

struct BookButton: View {
    @Environment(ReaderModel.self) private var model
    let book: Book
    let width: Double
    @State private var hovering = false

    var body: some View {
        Button { model.open(book) } label: {
            Cover(book: book, width: width)
                .compositingGroup()
                .shadow(color: .black.opacity(hovering ? 0.35 : 0.2), radius: hovering ? 12 : 5, y: hovering ? 8 : 3)
                .offset(y: hovering ? -4 : 0)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.smooth(duration: 0.18), value: hovering)
        .help(book.title)
        .accessibilityLabel(book.title)
    }
}

struct ContinueCard: View {
    @Environment(ReaderModel.self) private var model
    let book: Book
    @State private var hovering = false

    var body: some View {
        let block = model.place(in: book)
        let chapter = book.chapter(at: block)
        let range = book.blocks
        let done = Double(block - range.lowerBound) / Double(max(1, range.count - 1))
        Button { model.open(book) } label: {
            HStack(spacing: 14) {
                Cover(book: book, width: 54, plain: true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(book.title).font(.headline).lineLimit(1)
                    let place = [chapter.shortPart.map(book.short), chapter.number.map { "Chapter \($0)" }]
                        .compactMap { $0 }.filter { $0 != chapter.name }.joined(separator: " · ")
                    if !place.isEmpty { Text(place).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    Text(chapter.name).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    if model.isFinished(book) {
                        Label("Completed", systemImage: "checkmark.circle.fill").font(.callout.weight(.medium)).foregroundStyle(Color.saffron)
                    } else if model.recent.contains(book) {  // not before it has been opened
                        ProgressView(value: min(1, max(0, done))).controlSize(.small).tint(.saffron)
                            .accessibilityLabel("\(Int(done * 100)) percent read")
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(hovering ? 0.09 : 0.05), in: .rect(cornerRadius: 14))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: Switcher

/// Top of the sidebar: the open book. Click it to change books without leaving the page.
struct BookSwitcher: View {
    @Environment(ReaderModel.self) private var model
    @State private var hovering = false

    var body: some View {
        Button { model.switching.toggle() } label: {
            HStack(spacing: 11) {
                Cover(book: model.book, width: 32, plain: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.book.title).font(.headline).lineLimit(2)
                    if !model.book.subtitle.isEmpty {
                        Text(model.book.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .padding(8)
            .background(Color.primary.opacity(hovering || model.switching ? 0.09 : 0.05), in: .rect(cornerRadius: 11))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Switch book (⌘O)")
        .accessibilityLabel("Switch book. Open: \(model.book.title)")
        .popover(isPresented: Binding(get: { model.switching && model.switchesInSidebar }, set: { if !$0 { model.switching = false } }),
                 arrowEdge: .trailing) { BookPicker() }
    }
}

struct BookPicker: View {
    @Environment(ReaderModel.self) private var model
    @State private var filter = ""
    @FocusState private var focused: Bool

    var body: some View {
        let typed = Library.fold(filter)
        let found = model.library.books.filter { typed.isEmpty || Library.fold("\($0.code) \($0.title) \($0.subtitle)").contains(typed) }
        let recent = typed.isEmpty ? Array(model.recent.filter { $0 != model.book }.prefix(3)) : []
        VStack(spacing: 0) {
            TextField("Find a book", text: $filter)
                .textFieldStyle(.roundedBorder).controlSize(.large).focused($focused)
                .onSubmit { if let first = found.first { model.open(first) } }
                .padding(12)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    if !recent.isEmpty {
                        header("Recent")
                        ForEach(recent) { PickerRow(book: $0) }
                        header("All books")
                    }
                    ForEach(found) { PickerRow(book: $0) }
                    if found.isEmpty { Text("No book with that name").foregroundStyle(.secondary).padding(12) }
                }
                .padding(.horizontal, 8).padding(.bottom, 8)
            }
            Divider()
            HStack(spacing: 0) {
                Button { model.showLibrary() } label: {
                    Label("Show Library", systemImage: "books.vertical").frame(maxWidth: .infinity).padding(10).contentShape(.rect)
                }
                .buttonStyle(.plain)
                if !model.switchesInSidebar {
                    Button("Cancel") { model.switching = false }.keyboardShortcut(.cancelAction).padding(.trailing, 12)
                }
            }
        }
        .frame(width: 330, height: 460)
        .onAppear { focused = true }
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 3)
    }
}

struct PickerRow: View {
    @Environment(ReaderModel.self) private var model
    let book: Book
    @State private var hovering = false

    var body: some View {
        Button { model.open(book) } label: {
            HStack(spacing: 10) {
                Cover(book: book, width: 22, plain: true)
                Text(book.title).lineLimit(1)
                Spacer(minLength: 0)
                if book == model.book { Image(systemName: "checkmark").foregroundStyle(.saffron) }
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color.primary.opacity(hovering ? 0.08 : 0), in: .rect(cornerRadius: 7))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: Covers

/// The printed cover, or for books without one a cloth-bound cover drawn from the book's colour, flower and title.
struct Cover: View {
    let book: Book
    let width: Double
    var plain = false  // too small for words

    var body: some View {
        let height = width * 1.5875  // as the printed covers
        let gold = Color(red: 0.95, green: 0.82, blue: 0.56)
        let shape = UnevenRoundedRectangle(topLeadingRadius: width * 0.02, bottomLeadingRadius: width * 0.02,
                                           bottomTrailingRadius: width * 0.045, topTrailingRadius: width * 0.045)
        ZStack {
            shape.fill(cloth)
            if let art = Self.art(book.code) {
                Image(nsImage: art).resizable().interpolation(.high).clipShape(shape)
            } else if plain {
                Flower(petals: petals).fill(gold.opacity(0.9), style: FillStyle(eoFill: true)).padding(width * 0.2).padding(.leading, width * 0.06)
            } else {
                VStack(spacing: 0) {
                    Flower(petals: petals).fill(gold.opacity(0.92), style: FillStyle(eoFill: true))
                        .frame(width: width * 0.4, height: width * 0.4)
                        .padding(.top, height * 0.11)
                    Spacer(minLength: 4)
                    Text(book.title)
                        .font(.system(size: width * 0.108, weight: .semibold, design: .serif))
                        .lineLimit(4).minimumScaleFactor(0.75)
                    if !book.subtitle.isEmpty {
                        Text(book.subtitle).font(.system(size: max(9, width * 0.066), design: .serif)).italic()
                            .lineLimit(2).opacity(0.85).padding(.top, 4)
                    }
                    Spacer(minLength: 4)
                    Text(extent).font(.system(size: max(9, width * 0.06), weight: .medium)).opacity(0.8)
                        .padding(.bottom, height * 0.065)
                }
                .multilineTextAlignment(.center)
                .foregroundStyle(Color(red: 1, green: 0.95, blue: 0.84))
                .padding(.leading, width * 0.14).padding(.trailing, width * 0.09)
                shape.inset(by: width * 0.045).stroke(gold.opacity(0.55), lineWidth: 1).padding(.leading, width * 0.055)
            }
            // The hinge of the spine.
            HStack(spacing: 0) {
                Color.black.opacity(Self.art(book.code) == nil ? 0.16 : 0.1).frame(width: width * 0.055)
                Color.white.opacity(0.12).frame(width: max(0.5, width * 0.008))
                Spacer(minLength: 0)
            }
            .clipShape(shape)
        }
        .frame(width: width, height: height)
        .environment(\.colorScheme, .dark)
    }

    private static var arts: [String: NSImage?] = [:]

    private static func art(_ code: String) -> NSImage? {
        if let known = arts[code] { return known }
        let image = LibraryFiles.file("covers/\(code).jpg").flatMap(NSImage.init(contentsOf:))
        arts[code] = .some(image)
        return image
    }

    private var extent: String {
        if book.code == "SB" { return "\(book.parts) cantos" }
        if book.code == "Cc" { return "\(book.parts) līlās" }
        let chapters = book.chapters.filter { $0.number != nil }.count
        return chapters > 1 ? "\(chapters) chapters" : ""
    }

    private var petals: Int { 8 + book.id % 5 * 2 }

    private var cloth: Color {
        let hex = Self.cloths[book.code] ?? Self.others[book.id % Self.others.count]
        return Color(red: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }

    private static let cloths = ["Bg": 0x9A3412, "SB": 0x1E3A5F, "Cc": 0x7A1F2B, "KB": 0x0F5257, "NoD": 0x5B2A5E, "NoI": 0x3F5A2A,
                                 "Iso": 0x8A5A12, "MM": 0x2F4858, "NBS": 0x6B2D3E, "GG": 0x45552B]
    private static let others = [0x37474F, 0x6D3B2E, 0x2C5547, 0x4A3A66, 0x7A4A1E, 0x274C66, 0x6A2F45]
}

/// Two rings of petals around a small centre; the even-odd fill leaves fine lines where they cross.
struct Flower: Shape {
    let petals: Int

    func path(in rect: CGRect) -> Path {
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        var out = Path()
        for (from, to, wide, turn) in [(0.46, 1.0, 0.30, 0.0), (0.16, 0.52, 0.15, 0.5)] {
            for i in 0..<petals {
                let angle = (Double(i) + turn) / Double(petals) * 2 * .pi
                let half = wide * radius * 8 / Double(petals) * 0.9
                var petal = Path()
                petal.move(to: CGPoint(x: 0, y: -from * radius))
                let middle = -(from + (to - from) * 0.45) * radius
                petal.addQuadCurve(to: CGPoint(x: 0, y: -to * radius), control: CGPoint(x: half * 1.6, y: middle))
                petal.addQuadCurve(to: CGPoint(x: 0, y: -from * radius), control: CGPoint(x: -half * 1.6, y: middle))
                out.addPath(petal, transform: CGAffineTransform(translationX: centre.x, y: centre.y).rotated(by: angle))
            }
        }
        out.addEllipse(in: CGRect(x: centre.x, y: centre.y, width: 0, height: 0).insetBy(dx: -radius * 0.09, dy: -radius * 0.09))
        return out
    }
}
