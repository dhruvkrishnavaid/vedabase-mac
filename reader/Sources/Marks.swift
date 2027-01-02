import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A bookmark or a highlight, with the reader's note if there is one.
struct Mark: Codable, Identifiable, Equatable {
    enum Colour: String, Codable, CaseIterable, Identifiable {
        case yellow, green, blue, pink
        var id: Self { self }
        var name: String { rawValue.capitalized }
        var color: NSColor {
            switch self {
            case .yellow: .systemYellow
            case .green: .systemGreen
            case .blue: .systemBlue
            case .pink: .systemPink
            }
        }
        /// For menus, which show no SwiftUI shapes.
        var dot: NSImage {
            NSImage(size: NSSize(width: 13, height: 13), flipped: false) { frame in
                color.setFill()
                NSBezierPath(ovalIn: frame).fill()
                return true
            }
        }
    }

    /// Marked text inside one block. Blocks count from the start of the book, and the text itself is kept,
    /// so a mark can be found again when a new library numbers its blocks differently.
    struct Piece: Codable, Equatable {
        var offset: Int
        var start: Int  // UTF-16
        var text: String
    }

    var id = UUID()
    let book: String  // code
    let ref: String?
    var colour: Colour?  // nil: a bookmark
    var pieces: [Piece]
    let excerpt: String  // what the list shows
    var note = ""
    var date = Date.now

    var isBookmark: Bool { colour == nil }
}

/// The reader's marks, in a file of their own in Application Support.
@MainActor @Observable
final class MarkStore {
    private(set) var all: [Mark] = []
    private(set) var problem: String?
    @ObservationIgnored private let file: URL
    @ObservationIgnored private var saving: Task<Void, Never>?

    init(_ library: Library, file: URL = .applicationSupportDirectory.appending(path: "VedaBase/Marks.json")) {
        self.file = file
        if let data = try? Data(contentsOf: file) {
            if let marks = try? JSONDecoder().decode([Mark].self, from: data) {
                all = marks
                repair(library)
            } else {
                // Never write over marks we can't read.
                let aside = file.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date.now.timeIntervalSince1970)).json")
                try? FileManager.default.moveItem(at: file, to: aside)
                problem = "Your bookmarks and notes couldn’t be read. They were kept in \(aside.path)."
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveNow() }
        }
    }

    subscript(id: Mark.ID?) -> Mark? { all.first { $0.id == id } }

    func add(_ mark: Mark) {
        all.append(mark)
        undo(mark.isBookmark ? "Add Bookmark" : "Highlight") { $0.remove(mark.id) }
        save()
    }

    func remove(_ id: Mark.ID) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        let mark = all.remove(at: i)
        undo(mark.isBookmark ? "Remove Bookmark" : "Remove Highlight") { $0.add(mark) }
        save()
    }

    func change(_ id: Mark.ID, _ edit: (inout Mark) -> Void) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        edit(&all[i])
        save()
    }

    private func undo(_ name: String, _ action: @escaping @MainActor (MarkStore) -> Void) {
        guard let manager = (NSApp.mainWindow ?? NSApp.windows.first { $0.canBecomeMain })?.undoManager else { return }
        manager.registerUndo(withTarget: self) { store in MainActor.assumeIsolated { action(store) } }
        if !manager.isUndoing, !manager.isRedoing { manager.setActionName(name) }
    }

    private func save() {
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { saveNow() }
        }
    }

    func saveNow() {
        guard saving != nil else { return }
        saving?.cancel()
        saving = nil
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(all).write(to: file, options: .atomic)
            problem = nil
        } catch {
            problem = "Your bookmarks and notes couldn’t be saved: \(error.localizedDescription)"
        }
    }

    /// Finds marks whose block now holds other text.
    private func repair(_ library: Library) {
        let books = Dictionary(uniqueKeysWithValues: library.books.map { ($0.code, $0.blocks) })
        let ids = all.flatMap { mark in mark.pieces.compactMap { piece in books[mark.book].map { $0.lowerBound + piece.offset } } }
        let now = Dictionary(library.hits(Set(ids)).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in all.indices {
            guard let range = books[all[i].book] else { continue }  // not in this library: keep it as it is
            for j in all[i].pieces.indices {
                let piece = all[i].pieces[j], hit = now[range.lowerBound + piece.offset]
                if let hit, hit.ref == all[i].ref, piece.isIn(hit.text) { continue }
                var found: Hit?
                func look(_ sql: String, _ bind: String) {
                    library.query("SELECT id, ref, text FROM block WHERE \(sql) AND id BETWEEN \(range.lowerBound) AND \(range.upperBound) ORDER BY id", bind: bind) { row in
                        if found == nil, row.string(2).contains(piece.text) { found = Hit(id: row.int(0), ref: row.optional(1), text: row.string(2)) }
                    }
                }
                if let ref = all[i].ref { look("ref = ?", ref) }
                if found == nil { look("instr(text, ?) > 0", piece.text) }
                guard let found else { continue }
                all[i].pieces[j].offset = found.id - range.lowerBound
                all[i].pieces[j].start = (found.text as NSString).range(of: piece.text).location
                save()
            }
        }
    }
}

extension Mark.Piece {
    func isIn(_ block: String) -> Bool {
        let block = block as NSString, length = (text as NSString).length
        return start + length <= block.length && block.substring(with: NSRange(location: start, length: length)) == text
    }
}

// MARK: Editing

/// A note, the highlight's colour, and a way to remove the mark.
struct MarkEditor: View {
    let store: MarkStore
    let id: Mark.ID
    let done: () -> Void
    @State private var note = ""
    @FocusState private var focused: Bool

    var body: some View {
        if let mark = store[id] {
            VStack(alignment: .leading, spacing: 12) {
                TextEditor(text: $note)
                    .font(.system(size: 15, design: .serif)).scrollContentBackground(.hidden).focused($focused)
                    .frame(width: 300, height: 120).padding(6)
                    .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 9))
                    .overlay(alignment: .topLeading) {
                        if note.isEmpty {
                            Text("Write a note").font(.system(size: 15, design: .serif)).foregroundStyle(.tertiary)
                                .padding(.leading, 11).padding(.top, 6).allowsHitTesting(false)
                        }
                    }
                    .accessibilityLabel("Note")
                HStack(spacing: 10) {
                    if !mark.isBookmark {
                        ForEach(Mark.Colour.allCases) { colour in
                            Button { store.change(id) { $0.colour = colour } } label: {
                                Circle().fill(Color(nsColor: colour.color)).frame(width: 20, height: 20)
                                    .overlay { Circle().stroke(Color.primary.opacity(mark.colour == colour ? 0.7 : 0), lineWidth: 2).padding(-3) }
                            }
                            .buttonStyle(.plain).help(colour.name).accessibilityLabel(colour.name)
                            .accessibilityAddTraits(mark.colour == colour ? .isSelected : [])
                        }
                    }
                    Spacer()
                    Button(mark.isBookmark ? "Remove Bookmark" : "Remove", role: .destructive) {
                        done()
                        store.remove(id)
                    }
                    Button("Done", action: done).keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
            .tint(.saffron)
            .onAppear {
                note = mark.note
                focused = true
            }
            .onChange(of: note) { _, text in store.change(id) { $0.note = text } }
        }
    }
}

// MARK: The list

/// Every bookmark, highlight and note, by book.
struct MarksView: View {
    @Environment(ReaderModel.self) private var model
    @State private var shown = Shown.all
    @State private var filter = ""
    @State private var exporting = false

    enum Shown: CaseIterable { case all, bookmarks, highlights, notes }

    var body: some View {
        let groups = groups
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Picker("Show", selection: $shown) {
                    Text("All").tag(Shown.all)
                    Text("Bookmarks").tag(Shown.bookmarks)
                    Text("Highlights").tag(Shown.highlights)
                    Text("With Notes").tag(Shown.notes)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer(minLength: 0)
                TextField("Filter", text: $filter).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
            }
            .frame(maxWidth: 820).padding(.horizontal, 32).padding(.vertical, 16)
            if let problem = model.marks.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    .textSelection(.enabled).frame(maxWidth: 820).padding(.horizontal, 32).padding(.bottom, 12)
            }
            Divider()
            if groups.isEmpty { empty } else { list(groups) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .textBackgroundColor))
        .navigationTitle("Bookmarks and Notes")
        .navigationSubtitle(model.marks.all.count == 1 ? "1 mark" : "\(model.marks.all.count) marks")
        .toolbar {
            ToolbarItem(placement: .navigation) { BackButton() }
            ToolbarItem(placement: .navigation) {
                Button("Library", systemImage: "books.vertical") { model.showLibrary() }.help("Library (⌘L)")
            }
            ToolbarItem {
                Button("Export…", systemImage: "square.and.arrow.up") { exporting = true }
                    .disabled(groups.isEmpty).help("Save what is listed as a document")
            }
        }
        .fileExporter(isPresented: $exporting, document: exporting ? RichText(text: document(groups)) : nil,
                      contentType: .rtf, defaultFilename: "VedaBase Notes") { _ in }
    }

    private struct Group: Identifiable {
        let book: Book
        let marks: [Mark]
        var id: Int { book.id }
    }

    private var groups: [Group] {
        let words = Library.fold(filter.trimmingCharacters(in: .whitespaces))
        let marks = model.marks.all.filter { mark in
            switch shown {
            case .all: true
            case .bookmarks: mark.isBookmark
            case .highlights: !mark.isBookmark
            case .notes: !mark.note.isEmpty
            }
        }
        let byBook = Dictionary(grouping: marks, by: \.book)
        return model.library.books.compactMap { book in
            let own = (byBook[book.code] ?? [])
                .filter { words.isEmpty || Library.fold("\(label($0, book)) \($0.excerpt) \($0.note)").contains(words) }
                .sorted { ($0.pieces[0].offset, $0.pieces[0].start) < ($1.pieces[0].offset, $1.pieces[0].start) }
            return own.isEmpty ? nil : Group(book: book, marks: own)
        }
    }

    private func label(_ mark: Mark, _ book: Book) -> String {
        model.library.label(book.blocks.lowerBound + mark.pieces[0].offset, mark.ref, quoted: false)
    }

    private func list(_ groups: [Group]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(groups) { group in
                    Text(group.book.title).font(.system(.title2, design: .serif, weight: .semibold))
                        .padding(.top, 18).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
                    ForEach(group.marks) { MarkCard(mark: $0, label: label($0, group.book)) }
                }
            }
            .frame(maxWidth: 820).padding(.horizontal, 32).padding(.bottom, 24).frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var empty: some View {
        if model.marks.all.isEmpty {
            ContentUnavailableView {
                Label("No Bookmarks or Notes", systemImage: "bookmark")
            } description: {
                Text("While reading, press ⌘D to bookmark a verse. Select text and press ⇧⌘H to highlight it, or ⇧⌘N to write a note.")
            }
        } else {
            ContentUnavailableView("Nothing Here", systemImage: "line.3.horizontal.decrease", description: Text("No marks match what you chose."))
        }
    }

    private func document(_ groups: [Group]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        func add(_ text: String, _ size: Double, bold: Bool = false, italic: Bool = false, before: Double = 0) {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacingBefore = before
            var font = NSFont(name: "Times New Roman", size: size) ?? .systemFont(ofSize: size)
            if bold { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
            if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            out.append(NSAttributedString(string: text + "\n", attributes: [.font: font, .paragraphStyle: style]))
        }
        for group in groups {
            add(group.book.title, 20, bold: true, before: 24)
            for mark in group.marks {
                add(label(mark, group.book), 13, bold: true, before: 14)
                add(mark.excerpt, 13)
                if !mark.note.isEmpty { add(mark.note, 13, italic: true, before: 4) }
            }
        }
        return out
    }
}

struct MarkCard: View {
    @Environment(ReaderModel.self) private var model
    let mark: Mark
    let label: String
    @State private var hovering = false
    @State private var editing = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button { model.open(mark) } label: {
                HStack(alignment: .top, spacing: 14) {
                    if let colour = mark.colour {
                        RoundedRectangle(cornerRadius: 2).fill(Color(nsColor: colour.color)).frame(width: 4)
                    } else {
                        Image(systemName: "bookmark.fill").foregroundStyle(.saffron).font(.callout).padding(.top, 2)
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        Text(label).font(.headline)
                        Text(mark.excerpt).font(.system(.body, design: .serif)).foregroundStyle(.secondary).lineSpacing(3).lineLimit(5)
                        if !mark.note.isEmpty {
                            Label { Text(mark.note).lineSpacing(3) } icon: { Image(systemName: "note.text").foregroundStyle(.saffron) }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            VStack(alignment: .trailing, spacing: 8) {
                Text(mark.date, format: .dateTime.day().month().year()).font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Button(mark.note.isEmpty ? "Add Note" : "Edit Note", systemImage: "square.and.pencil") { editing = true }
                        .popover(isPresented: $editing) { MarkEditor(store: model.marks, id: mark.id) { editing = false } }
                    Button("Remove", systemImage: "trash") { model.marks.remove(mark.id) }
                }
                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                .opacity(hovering || editing ? 1 : 0.35)
            }
        }
        .padding(16)
        .background(Color.primary.opacity(hovering ? 0.07 : 0.04), in: .rect(cornerRadius: 14))
        .onHover { hovering = $0 }
    }
}

struct RichText: FileDocument {
    static let readableContentTypes: [UTType] = [.rtf]
    let data: Data

    init(text: NSAttributedString) {
        data = text.rtf(from: NSRange(location: 0, length: text.length), documentAttributes: [:]) ?? Data()
    }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.featureUnsupported) }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
