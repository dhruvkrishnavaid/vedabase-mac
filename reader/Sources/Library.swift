import Foundation
import SQLite3

enum Kind: String, CaseIterable {
    case heading, subheading, number, devanagari, bengali, uvaca, verse, synonyms, translation, para, quote, ending, picture
    case label  // small print: "Audio", the number of a recording
    case link  // a line of a table of contents
    case row  // of a table, with tabs between its cells
}

struct Span { let start, length, flags: Int }  // UTF-16 offsets; flags: 1 italic, 2 bold

struct Block: Identifiable {
    let id: Int
    let ref: String?
    let kind: Kind
    let text: String
    let spans: [Span]
    var target: Int?  // the block that a line of a table of contents leads to
}

/// One verse with everything under it, or a single paragraph outside the verses.
struct Passage: Identifiable {
    let id: Int  // id of its first block
    let ref: String?
    var blocks: [Block]
}

struct Chapter: Identifiable, Hashable {
    let id: Int
    let book: Int
    let part: String?  // "Canto 1: Creation"
    let number: Int?
    let name: String
    let blocks: ClosedRange<Int>

    /// "Canto 1" for "Canto 1: Creation"
    var shortPart: String? { part?.split(separator: ":").first.map(String.init) }
}

struct Book: Identifiable, Hashable {
    let id: Int
    let code, title, subtitle, shelf: String
    let chapters: [Chapter]
    let sections: [Section]  // the chapters by part, in order

    struct Section: Identifiable, Hashable {
        let id: Int
        let part: String?
        var chapters: [Chapter]

        /// A part with one chapter of the same name, which needs no opening and closing.
        var isOnlyItsTitle: Bool { chapters.count == 1 && chapters[0].name == part }
    }

    init(id: Int, code: String, title: String, subtitle: String, shelf: String, chapters: [Chapter]) {
        (self.id, self.code, self.title, self.subtitle, self.shelf, self.chapters) = (id, code, title, subtitle, shelf, chapters)
        sections = chapters.reduce(into: []) { out, chapter in
            if let last = out.last, last.part == chapter.part {
                out[out.count - 1].chapters.append(chapter)
            } else {
                out.append(Section(id: chapter.id, part: chapter.part, chapters: [chapter]))
            }
        }
    }

    // Magazines have thousands of chapters: don't compare them all.
    static func == (a: Book, b: Book) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var blocks: ClosedRange<Int> { chapters[0].blocks.lowerBound...chapters[chapters.count - 1].blocks.upperBound }
    var parts: Int { sections.count { $0.part != nil } }

    /// "2.13" for "Bg 2.13"; "Ādi 1.1" stays.
    func number(_ ref: String) -> String { ref.hasPrefix(code + " ") ? String(ref.dropFirst(code.count + 1)) : ref }

    /// A part without the book's own name before it: "#3, June 1994", not "ISKCON Communications Journal – #3, June 1994".
    func short(_ part: String) -> String {
        guard part.hasPrefix(title) else { return part }
        let rest = part.dropFirst(title.count).drop { " –—-·:,".contains($0) }
        return rest.isEmpty ? part : String(rest)
    }

    func chapter(at block: Int) -> Chapter { chapters.last { $0.blocks.lowerBound <= block } ?? chapters[0] }
}

struct Hit: Identifiable {
    let id: Int
    let ref: String?
    let text: String
}

/// Ids of the passages matching a search, by book and kind. Texts are read only for what is on screen.
struct Matches {
    var books: [Int: [Kind: [Int]]] = [:]
    func count(in book: Int) -> Int { books[book]?.values.reduce(0) { $0 + $1.count } ?? 0 }
    var total: Int { books.keys.reduce(0) { $0 + count(in: $1) } }
}

final class Library {
    static let shared = Library()
    private var db: OpaquePointer?
    let books: [Book]
    /// The books whose verses Find a Verse knows.
    private(set) lazy var verseBooks: [Book] = {
        var last = 0
        query("SELECT max(last) FROM verse") { last = $0.int(0) }
        return books.filter { $0.blocks.lowerBound <= last }
    }()

    private init() {
        guard let file = LibraryFiles.file("library.db"),
              sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            fatalError("Opened the reader without a library")
        }
        var chapters: [Int: [Chapter]] = [:]
        Self.query(db, "SELECT id, book, part, number, name, first, last FROM chapter ORDER BY id") { row in
            chapters[row.int(1), default: []].append(Chapter(
                id: row.int(0), book: row.int(1), part: row.optional(2), number: row.optional(3).flatMap { Int($0) },
                name: row.string(4), blocks: row.int(5)...row.int(6)))
        }
        var list: [Book] = []
        Self.query(db, "SELECT id, code, title, subtitle, shelf FROM book ORDER BY id") { row in
            guard let own = chapters[row.int(0)] else { return }
            list.append(Book(id: row.int(0), code: row.string(1), title: row.string(2), subtitle: row.string(3),
                             shelf: row.string(4), chapters: own))
        }
        books = list
    }

    func book(_ id: Int) -> Book { books.first { $0.id == id } ?? books[0] }

    func book(containing block: Int) -> Book { books.first { $0.blocks.contains(block) } ?? books[0] }

    /// "Bhagavad-gītā As It Is 2.13", or the book and chapter for text outside the numbered verses.
    func label(_ block: Int, _ ref: String?, quoted: Bool) -> String {
        let book = book(containing: block)
        if let ref { return (quoted ? "Quoted in " : "") + book.title + " " + book.number(ref) }
        let chapter = book.chapter(at: block)
        return book.title + " · " + chapter.name
    }

    func passages(in chapter: Chapter) -> [Passage] {
        var out: [Passage] = []
        let range = chapter.blocks
        var targets: [Int: Int] = [:]
        Self.query(db, "SELECT block, target FROM link WHERE block BETWEEN \(range.lowerBound) AND \(range.upperBound)") { targets[$0.int(0)] = $0.int(1) }
        Self.query(db, "SELECT id, ref, kind, text, spans FROM block WHERE id BETWEEN \(range.lowerBound) AND \(range.upperBound)") { row in
            let n = row.string(4).split(separator: " ").compactMap { Int($0) }
            let spans = stride(from: 0, to: n.count - 2, by: 3).map { Span(start: n[$0], length: n[$0 + 1], flags: n[$0 + 2]) }
            let block = Block(id: row.int(0), ref: row.optional(1), kind: Kind(rawValue: row.string(2)) ?? .para,
                              text: row.string(3), spans: spans, target: targets[row.int(0)])
            if let ref = block.ref, out.last?.ref == ref {
                out[out.count - 1].blocks.append(block)
            } else {
                out.append(Passage(id: block.id, ref: block.ref, blocks: [block]))
            }
        }
        return out
    }

    /// Counts up when paragraphs are added to the library.
    private(set) lazy var edition: Int = {
        var out = 0
        query("PRAGMA user_version") { out = $0.int(0) }
        return out
    }()

    /// Where a place in a book is now that was saved with the library before this one. Both count from the start of the book.
    func moved(_ offset: Int, in code: String) -> Int {
        var shift = 0
        query("SELECT shift FROM moved WHERE code = ? AND first <= \(offset) ORDER BY first DESC LIMIT 1", bind: code) { shift = $0.int(0) }
        return max(0, offset + shift)
    }

    // MARK: Search

    /// The kind of every block, by id.
    private lazy var kinds: [Kind] = {
        var out = [Kind](repeating: .para, count: (books.last?.blocks.upperBound ?? 0) + 1)
        for kind in Kind.allCases {
            Self.query(db, "SELECT id FROM block WHERE kind = ?", bind: kind.rawValue) { out[$0.int(0)] = kind }
        }
        return out
    }()

    /// Words match in any order; the last one may be unfinished.
    func search(_ text: String) -> Matches {
        let words = Self.words(text)
        var out = Matches()
        guard words.joined().count > 1 else { return out }
        let match = words.enumerated()
            .map { "\"\($1)\"" + ($0 == words.count - 1 ? "*" : "") }.joined(separator: " AND ")
        var i = 0
        var found: [Kind: [Int]] = [:]
        Self.query(db, "SELECT rowid FROM search WHERE search MATCH ? ORDER BY rowid", bind: match) { row in
            let id = row.int(0)
            while id > books[i].blocks.upperBound {
                if !found.isEmpty { out.books[books[i].id] = found; found = [:] }
                i += 1
            }
            found[kinds[id], default: []].append(id)
        }
        if !found.isEmpty { out.books[books[i].id] = found }
        return out
    }

    func hits(_ ids: some Collection<Int>) -> [Hit] {
        var out: [Int: Hit] = [:]
        Self.query(db, "SELECT id, ref, text FROM block WHERE id IN (\(ids.map(String.init).joined(separator: ",")))") { row in
            out[row.int(0)] = Hit(id: row.int(0), ref: row.optional(1), text: row.string(2))
        }
        return ids.compactMap { out[$0] }
    }

    // MARK: References

    struct Place {
        let book: Book
        let block: Int
        let label: String
    }

    /// Finds a typed reference: "2.13", "sb 1.2.6", "cc madhya 8.128", or a chapter such as "nod 4" or "sb 3.25".
    /// Without a book name it means the current chapter's book.
    func locate(_ text: String, from current: Chapter) -> Place? {
        let typed = Self.fold(text).replacingOccurrences(of: ":", with: " ")
        guard let digit = typed.firstIndex(where: \.isNumber) else { return nil }
        let numbers = typed[digit...].split(separator: ".", omittingEmptySubsequences: false).map { Int($0.trimmingCharacters(in: .whitespaces)) }
        let path = numbers.compactMap { $0 }
        guard path.count == numbers.count, path.count <= 3 else { return nil }

        var book = book(current.book)
        var lila: String?
        for word in typed[..<digit].split(whereSeparator: { !$0.isLetter }) {
            if let part = ["Ādi", "Madhya", "Antya"].first(where: { Self.fold($0) == word }) {
                lila = part
                book = books.first { $0.code == "Cc" } ?? book
            } else if let named = books.first(where: { Self.fold($0.code) == word }) {
                book = named
            } else if word == "gita" {
                book = books[0]
            } else {
                return nil
            }
        }
        if book.code == "Cc" {
            lila = lila ?? (current.book == book.id ? current.part?.split(separator: "-").first.map(String.init) : nil) ?? "Ādi"
        }

        // A verse: everything before the last number names its chapter.
        let stem = (lila ?? book.code) + " " + path.dropLast().map { "\($0)." }.joined()
        var verse: Place?
        // The early editions in the archive number their verses the same way.
        let own = "id BETWEEN \(book.blocks.lowerBound) AND \(book.blocks.upperBound)"
        Self.query(db, "SELECT ref, min(id) FROM block WHERE ref >= ?1 AND ref < ?1 || ':' AND +\(own) GROUP BY ref", bind: stem) { row in
            let rest = row.string(0).dropFirst(stem.count)
            let range = rest.split { !$0.isNumber }.compactMap { Int($0) }
            // Grouped texts ("1.16-18") match any verse inside.
            if !rest.contains("."), let lo = range.first, let hi = range.last, lo <= path.last!, path.last! <= hi, row.int(1) < verse?.block ?? .max {  // "4.29.1" comes before "4.29.1b"
                verse = Place(book: book, block: row.int(1), label: "\(book.title) \(book.number(row.string(0)))")
            }
        }
        if let verse { return verse }

        let part = path.count == 2 ? "Canto \(path[0])" : lila.map { $0 + "-līlā" }
        guard path.count == 1 || (path.count == 2 && book.code == "SB"),
              let chapter = book.chapters.first(where: { $0.number == path.last && (part == nil || $0.shortPart == part) })
        else { return nil }
        let name = [chapter.shortPart, "Chapter \(path.last!)"].compactMap { $0 }.joined(separator: ", ")
        return Place(book: book, block: chapter.blocks.lowerBound, label: "\(book.title), \(name)")
    }

    // MARK: Matching

    static func words(_ text: String) -> [String] {
        fold(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    /// Ranges of the words in `text` that the query matched, including English spellings (krishna = Kṛṣṇa).
    static func matches(of query: [String], in text: String) -> [Range<String.Index>] {
        guard !query.isEmpty else { return [] }
        var out: [Range<String.Index>] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { word, range, _, _ in
            guard let word else { return }
            let lower = word.lowercased()
            let plain = fold(lower)
            var english = lower
            for (a, b) in [("ṛ", "ri"), ("ś", "sh"), ("ṣ", "sh")] { english = english.replacingOccurrences(of: a, with: b) }
            english = fold(english)
            for (i, q) in query.enumerated() {
                let hit = i == query.count - 1 ? plain.hasPrefix(q) || english.hasPrefix(q) : plain == q || english == q
                if hit { out.append(range); break }
            }
        }
        return out
    }

    // MARK: SQLite

    struct Row {
        let stmt: OpaquePointer?
        func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(stmt, i)) }
        func optional(_ i: Int32) -> String? { sqlite3_column_text(stmt, i).map { String(cString: $0) } }
        func string(_ i: Int32) -> String { optional(i) ?? "" }
    }

    func query(_ sql: String, bind: String? = nil, each: (Row) -> Void) { Self.query(db, sql, bind: bind, each: each) }

    private static func query(_ db: OpaquePointer?, _ sql: String, bind: String? = nil, each: (Row) -> Void) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return assertionFailure(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        if let bind { sqlite3_bind_text(stmt, 1, bind, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        while sqlite3_step(stmt) == SQLITE_ROW { each(Row(stmt: stmt)) }
    }
}
