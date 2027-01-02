import SwiftUI

/// The page the app opens to: back to your book, and how everything works.
struct HomeView: View {
    @Environment(ReaderModel.self) private var model
    @AppStorage("welcome") private var opensHere = true

    private static let guide: [(image: String, title: String, text: String)] = [
        ("books.vertical", "Choose a book", "The Library holds every book, lecture, letter and magazine. While reading, press ⌘O to change books."),
        ("magnifyingglass", "Search for words", "Press ⌘F and type. Search one book or all of them, or type a verse such as SB 1.2.6 to go straight to it."),
        ("text.magnifyingglass", "Find a verse you half remember", "Press ⇧⌘F and type how it sounds or what it means. The spelling doesn’t have to be right."),
        ("link", "Follow references", "Click a reference such as Bg. 4.34 to read that verse. ⌥⌘← takes you back from anywhere."),
        ("highlighter", "Mark what matters", "Press ⌘D to bookmark a verse. Select text and press ⇧⌘H to highlight it, or ⇧⌘N to write a note."),
        ("textformat.size", "Make it comfortable", "Press ⌘+ and ⌘− for the size of the text. The View menu can hide the original script, synonyms or purports."),
    ]

    /// The pages the original opens with: how each name starts, what to call it here, and its picture.
    private static let intro: [(start: String, name: String, image: String)] = [
        ("Archival Edition", "Archival Edition", "seal"), ("Dedication", "Dedication", "heart"),
        ("Foreword", "Foreword", "text.quote"), ("VedaBase[TM] Contents", "Contents", "list.bullet"),
        ("Front Matter", "Front Matter", "doc.text"), ("Searching the", "Searching", "magnifyingglass"),
        ("What's New", "What’s New", "sparkles"), ("Bhaktivedanta Archives Mission", "Mission Statement", "flag"),
        ("Brief Statement", "About the Archives", "building.columns"), ("The Bhaktivedanta VedaBase", "License Agreement", "checkmark.shield"),
        ("32 Archival Spirit", "Newsletter", "newspaper"), ("34 Photo", "Photo Catalogues", "photo.on.rectangle"),
    ]

    var body: some View {
        let reading = Array(model.recent.filter { !model.isFinished($0) && $0.code != "VB" }.prefix(2))
        ScrollView {
            VStack(alignment: .leading, spacing: 38) {
                HStack(spacing: 20) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 92, height: 92).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Welcome to VedaBase").font(.system(.largeTitle, design: .serif, weight: .semibold)).accessibilityAddTraits(.isHeader)
                        Text("The books, lectures and letters of His Divine Grace A.C. Bhaktivedanta Swami Prabhupāda")
                            .font(.system(.title3, design: .serif)).foregroundStyle(.secondary)
                    }
                }
                if reading.isEmpty { introduction }  // someone new reads this first
                section(reading.isEmpty ? "Start here" : "Continue reading") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 290), spacing: 14)], spacing: 14) {
                        ForEach(reading.isEmpty ? Array(model.library.books.prefix(1)) : reading) { ContinueCard(book: $0) }
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 14)], spacing: 14) {
                    HomeTile("Library", "books.vertical", "⌘L") { model.showLibrary() }
                    HomeTile("Search", "magnifyingglass", "⌘F") { model.searchFocused = true }
                    HomeTile("Find a Verse", "text.magnifyingglass", "⇧⌘F") { model.showFinder() }
                    HomeTile("Bookmarks and Notes", "bookmark", "⇧⌘B") { model.showMarks() }
                }
                if !reading.isEmpty { introduction }
                section("How it works") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 28, alignment: .topLeading)], alignment: .leading, spacing: 22) {
                        ForEach(Self.guide, id: \.title) { item in
                            HStack(alignment: .top, spacing: 14) {
                                Image(systemName: item.image).font(.title2).foregroundStyle(.saffron).frame(width: 30).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.title).font(.headline)
                                    Text(item.text).foregroundStyle(.secondary).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                Toggle("Open VedaBase with this page", isOn: $opensHere)
                    .help("Otherwise it opens where you were reading. This page is always in the Help menu.")
            }
            .padding(.horizontal, 40).padding(.vertical, 36)
            .frame(maxWidth: 860, alignment: .leading).frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .toolbar { ToolbarItem(placement: .navigation) { BackButton() } }
        .navigationTitle("Welcome")
        .navigationSubtitle("")
    }

    @ViewBuilder private var introduction: some View {
        if let about = model.library.books.first(where: { $0.code == "VB" }) {
            section("Introduction") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 10)], spacing: 10) {
                    ForEach(Self.intro, id: \.start) { page in
                        if let chapter = about.chapters.first(where: { $0.name.hasPrefix(page.start) }) {
                            IntroTile(name: page.name, image: page.image) { model.open(chapter) }.help(chapter.name)
                        }
                    }
                }
            }
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.system(.title2, design: .serif, weight: .semibold)).accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

private struct HomeTile: View {
    let title, image, keys: String
    let action: () -> Void
    @State private var hovering = false

    init(_ title: String, _ image: String, _ keys: String, action: @escaping () -> Void) {
        (self.title, self.image, self.keys, self.action) = (title, image, keys, action)
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: image).font(.title2).foregroundStyle(.saffron)
                    Spacer()
                    Text(keys).font(.callout).foregroundStyle(.secondary)
                }
                Text(title).font(.headline).lineLimit(1)
            }
            .padding(14)
            .background(Color.primary.opacity(hovering ? 0.09 : 0.05), in: .rect(cornerRadius: 14))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
    }
}

private struct IntroTile: View {
    let name, image: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: image).foregroundStyle(.saffron).frame(width: 22)
                Text(name).lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).frame(height: 42)
            .background(Color.primary.opacity(hovering ? 0.09 : 0.05), in: .rect(cornerRadius: 11))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(name)
    }
}
