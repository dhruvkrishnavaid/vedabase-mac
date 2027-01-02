import SwiftUI

/// Find a verse in any book from what you remember of it.
struct FindVerseView: View {
    @Environment(ReaderModel.self) private var model
    @FocusState private var focused: Bool
    @State private var selected = 0

    private static let examples = ["karmanye vadhikaraste", "soul changes bodies like old clothes", "yada yada hi dharmasya",
                                   "offer me a leaf or a flower", "more humble than grass", "यदा यदा हि धर्मस्य"]

    var body: some View {
        @Bindable var model = model
        let found = model.found
        VStack(spacing: 0) {
            VStack(spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "text.magnifyingglass").font(.title2).foregroundStyle(.secondary)
                    TextField("Type what you remember of the verse", text: $model.remembered)
                        .textFieldStyle(.plain).font(.system(size: 21, design: .serif)).focused($focused)
                        .onKeyPress(.return) {  // onSubmit doesn't fire here beside the sidebar's search field
                            guard found.indices.contains(selected) else { return .ignored }
                            model.open(found[selected])
                            return .handled
                        }
                        .onKeyPress(.downArrow) { move(1) }
                        .onKeyPress(.upArrow) { move(-1) }
                    if !model.remembered.isEmpty {
                        Button("Clear", systemImage: "xmark.circle.fill") { model.remembered = "" }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16).frame(height: 52)
                .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 14))
                .overlay { RoundedRectangle(cornerRadius: 14).stroke(Color.saffron.opacity(focused ? 0.6 : 0), lineWidth: 1.5) }
                HStack {
                    Picker("I remember", selection: $model.rememberedBy) {
                        Text("Anything").tag(Remembered.anything)
                        Text("How It Sounds").tag(Remembered.verse)
                        Text("What It Means").tag(Remembered.meaning)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer()
                    BookFilter()
                }
            }
            .frame(maxWidth: 820).padding(.horizontal, 32).padding(.top, 20).padding(.bottom, 14)
            Divider().opacity(found.isEmpty ? 0 : 1)
            if found.isEmpty { empty } else { results(found) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .textBackgroundColor))
        .navigationTitle("Find a Verse")
        .navigationSubtitle(model.rememberedBooks.isEmpty ? "In all books" : "In \(model.rememberedBooks.count) of \(model.library.verseBooks.count) books")
        .toolbar {
            ToolbarItem(placement: .navigation) { BackButton() }
            ToolbarItem(placement: .navigation) {
                Button("Library", systemImage: "books.vertical") { model.showLibrary() }.help("Library (⌘L)")
            }
        }
        .task(id: [AnyHashable(model.remembered), AnyHashable(model.rememberedBy), AnyHashable(model.rememberedBooks)]) {
            try? await Task.sleep(for: .milliseconds(160))
            if !Task.isCancelled {
                model.findVerse()
                selected = 0
            }
        }
        .task {
            // The field can't take focus while the screen is still sliding in.
            try? await Task.sleep(for: .milliseconds(300))
            focused = true
        }
    }

    private func move(_ by: Int) -> KeyPress.Result {
        guard model.found.indices.contains(selected + by) else { return .ignored }
        selected += by
        return .handled
    }

    private func results(_ found: [Found]) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                Color.clear.frame(height: 18).id("top")
                LazyVStack(spacing: 10) {
                    ForEach(Array(found.enumerated()), id: \.element.id) { i, verse in
                        VerseCard(verse: verse, selected: i == selected).id(verse.id)
                    }
                }
                .frame(maxWidth: 820).padding(.horizontal, 32).padding(.bottom, 18).frame(maxWidth: .infinity)
            }
            .onChange(of: selected) { _, i in
                if found.indices.contains(i) { withAnimation(.smooth(duration: 0.2)) { scroll.scrollTo(found[i].id) } }
            }
            .onChange(of: found.first?.id) { _, _ in scroll.scrollTo("top", anchor: .top) }
        }
    }

    @ViewBuilder private var empty: some View {
        if model.searched.isEmpty {
            VStack(spacing: 18) {
                Text("A few words are enough, in Sanskrit, Bengali or English.\nSpelling doesn’t have to be right.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 10)], spacing: 10) {
                    ForEach(Self.examples, id: \.self) { example in
                        Button { model.remembered = example } label: {
                            Text(example).font(.system(.body, design: .serif)).lineLimit(1)
                                .frame(maxWidth: .infinity).padding(.vertical, 10)
                                .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 10)).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: 560)
                Text("Put words in \"quotes\" to keep them together. Put - before a word to leave it out.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 32).padding(.top, 36)
        } else {
            ContentUnavailableView {
                Label("No Verse Found", systemImage: "text.magnifyingglass")
            } description: {
                Text(model.rememberedBooks.isEmpty ? "Try other words, or only the part you are surest of."
                     : "Try other words, or look in all books.")
            } actions: {
                if !model.rememberedBooks.isEmpty { Button("Look in All Books") { model.rememberedBooks = [] } }
            }
        }
    }
}

struct BookFilter: View {
    @Environment(ReaderModel.self) private var model

    var body: some View {
        let books = model.library.verseBooks
        let chosen = model.rememberedBooks
        Menu {
            Button("All Books") { model.rememberedBooks = [] }
            Divider()
            ForEach(books.filter { $0.shelf == books[0].shelf }) { toggle($0) }
            Menu("Other Books") { ForEach(books.filter { $0.shelf != books[0].shelf }) { toggle($0) } }
        } label: {
            Label(chosen.isEmpty ? "All Books" : chosen.count == 1 ? model.library.book(chosen.first!).title : "\(chosen.count) Books",
                  systemImage: "books.vertical")
        }
        .fixedSize()
    }

    private func toggle(_ book: Book) -> some View {
        Toggle(book.title, isOn: Binding(get: { model.rememberedBooks.contains(book.id) },
                                         set: { model.rememberedBooks.toggle(book.id, $0) }))
    }
}

struct VerseCard: View {
    @Environment(ReaderModel.self) private var model
    let verse: Found
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        let book = model.library.book(containing: verse.blocks.lowerBound)
        VStack(alignment: .leading, spacing: 10) {
            Button { model.open(verse) } label: {
                HStack(alignment: .top, spacing: 16) {
                    Cover(book: book, width: 50, plain: true)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(model.library.label(verse.blocks.lowerBound, verse.ref, quoted: verse.quoted)).font(.headline)
                        if !verse.verse.isEmpty {
                            marked(verse.verse, model.finder.heard(verse, model.searched))
                                .font(.system(.body, design: .serif)).italic().lineSpacing(3).lineLimit(8)
                        }
                        if !verse.translation.isEmpty {
                            marked(verse.translation.replacingOccurrences(of: "\n", with: " "), model.finder.meant(verse, model.searched))
                                .font(.system(.body, design: .serif)).foregroundStyle(.secondary).lineSpacing(3).lineLimit(6)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if !verse.also.isEmpty { also.padding(.leading, 66) }
        }
        .padding(16)
        .background(Color.primary.opacity(hovering ? 0.07 : 0.04), in: .rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).stroke(Color.saffron.opacity(selected ? 0.7 : 0), lineWidth: 1.5) }
        .onHover { hovering = $0 }
    }

    /// The other places that have this verse.
    private var also: some View {
        HStack(spacing: 8) {
            Text("Also in").foregroundStyle(.secondary)
            ForEach(verse.also.prefix(3)) { other in
                Button(name(other)) { model.open(other) }.buttonStyle(.link).lineLimit(1)
            }
            if verse.also.count > 3 {
                Menu("\(verse.also.count - 3) more") {
                    ForEach(verse.also.dropFirst(3)) { other in Button(name(other)) { model.open(other) } }
                }
                .menuStyle(.button).buttonStyle(.plain).foregroundStyle(.saffron).fixedSize()
            }
        }
        .font(.callout)
    }

    private func name(_ other: Found) -> String {
        if let ref = other.ref { return ref }
        return model.library.book(containing: other.blocks.lowerBound).title
    }

    private func marked(_ text: String, _ isMatch: @escaping (String) -> Bool) -> Text {
        var out = AttributedString(text)
        text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { word, range, _, _ in
            if let word, isMatch(word), let r = Range(range, in: out) {
                out[r].backgroundColor = Color.saffron.opacity(0.22)
                out[r].foregroundColor = .primary
            }
        }
        return Text(out)
    }
}
