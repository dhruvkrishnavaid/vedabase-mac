import Foundation

/// A mention of a verse in running text: "Bg. 4.34", "Śrīmad-Bhāgavatam (1.2.6)", "Cc. Madhya 8.128".
struct Reference {
    let range: NSRange  // UTF-16
    let block: Int  // where it leads
}

/// Finds mentions of verses that are in the library. Anything else stays plain text.
final class References {
    private struct Verse { let first, last, block: Int }

    private let library: Library
    /// Verses by everything before their own number: "SB 1.2." holds 6, and 18-19 as one.
    private lazy var verses: [String: [Verse]] = {
        var out: [String: [Verse]] = [:]
        library.query("SELECT ref, min(id) FROM block WHERE ref IS NOT NULL GROUP BY ref") { row in
            let ref = row.string(0)
            guard let cut = ref.lastIndex(where: { $0 == "." || $0 == " " }) else { return }
            let numbers = ref[ref.index(after: cut)...].split { !$0.isNumber }.compactMap { Int($0) }
            guard let first = numbers.first, let last = numbers.last else { return }
            out[String(ref[...cut]), default: []].append(Verse(first: first, last: last, block: row.int(1)))
        }
        return out
    }()

    init(_ library: Library) { self.library = library }

    private static let names: [(code: String, pattern: String)] = [
        ("Bg", #"bhagavad[- ]?g[īi]t[āa](?: as it is)?|b\.?g|g[īi]t[āa]"#),
        ("SB", #"(?:[śs]r[īi]mad[- ]?)?bh[āa]gavatam|s\.?b|bh[āa]g"#),
        ("Cc", #"(?:(?:(?:[śs]r[īi] )?caitanya[- ]?carit[āa]m[ṛr]i?ta|c\.?c)[.,]?\s?[(\[]?\s?)?([āa]di|madhya|antya)(?:[- ]?l[īi]l[āa])?"#),
        ("Bs", #"brahma[- ]?sa[ṁṃm]hit[āa]|b\.?s"#),
        ("Iso", #"(?:[śs]r[īi] )?[īi][śs]h?opani[ṣs]h?ad|[īi][śs]o"#),
        ("NoI", #"nectar of instruction|noi"#),
    ]
    private static let number = #"\d+(?:[.:]\d+){0,2}"#
    private static let range = #"(?:\s?[-–—]\s?\d+(?![.:]?\d))?"#  // "-14" in "2.13-14"
    private static let named = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}-])(?:"# + names.map { "(\($0.pattern))" }.joined(separator: "|")
            + #")[.,:]?\s?[(\[]?\s?(?:(?:text|verse|mantra)\s)?("# + number + ")" + range + #"(?![.:]?\d|\s+(?:mantras|verses|texts|pages))"#,
        options: .caseInsensitive)
    /// More verses of the same book: "(Bg. 4.34, 9.11 and 18.66)".
    private static let more = try! NSRegularExpression(
        pattern: #"(?:\s?[,;&]\s?(?:and\s)?|\s(?:and|or)\s)(\d+(?:\.\d+){1,2})"# + range + #"(?![.:]?\d)"#)
    /// A verse of the book it stands in: "(2.13)".
    private static let bare = try! NSRegularExpression(pattern: #"(?<=[(\[])(\d+(?:\.\d+){1,2})"# + range + #"(?=[)\],;])"#)

    func find(in text: String, of book: Book) -> [Reference] {
        guard text.utf8.contains(where: { (48...57).contains($0) }) else { return [] }
        let string = text as NSString
        var out: [Reference] = []

        func add(_ range: NSRange, _ number: NSRange, _ code: String, _ lila: String?) {
            let path = string.substring(with: number).split { !$0.isNumber }.compactMap { Int($0) }
            if let block = block(code, lila, path) { out.append(Reference(range: range, block: block)) }
        }
        /// The verses listed after one that ends at `end`.
        func list(from end: Int, _ code: String, _ lila: String?) {
            var end = end
            while let next = Self.more.firstMatch(in: text, options: .anchored, range: NSRange(location: end, length: string.length - end)) {
                let number = next.range(at: 1)
                end = next.range.upperBound
                add(NSRange(location: number.location, length: end - number.location), number, code, lila)
            }
        }

        Self.named.enumerateMatches(in: text, range: NSRange(location: 0, length: string.length)) { match, _, _ in
            guard let match else { return }
            // One group for each book, and one more for the part of the Caitanya-caritāmṛta.
            var group = 1, code = "", lila: String?
            for name in Self.names {
                if match.range(at: group).location != NSNotFound { code = name.code }
                group += 1
                if name.code == "Cc" {
                    if code == "Cc" {
                        let typed = Library.fold(string.substring(with: match.range(at: group)))
                        lila = ["Ādi", "Madhya", "Antya"].first { Library.fold($0) == typed }
                    }
                    group += 1
                }
            }
            add(match.range, match.range(at: group), code, lila)
            list(from: match.range.upperBound, code, lila)
        }
        if book.code == "Bg" || book.code == "SB" {
            Self.bare.enumerateMatches(in: text, range: NSRange(location: 0, length: string.length)) { match, _, _ in
                guard let match, string.substring(with: match.range(at: 1)).split(separator: ".").count == (book.code == "Bg" ? 2 : 3),
                      !out.contains(where: { NSIntersectionRange($0.range, match.range).length > 0 }) else { return }
                add(match.range, match.range(at: 1), book.code, nil)
                list(from: match.range.upperBound, book.code, nil)
            }
        }
        return out
    }

    private func block(_ code: String, _ lila: String?, _ path: [Int]) -> Int? {
        let long = code == "SB" ? 3 : code == "Iso" || code == "NoI" ? 1 : 2
        if path.count == long, let last = path.last {
            let stem = (lila ?? code) + " " + path.dropLast().map { "\($0)." }.joined()
            // The main edition comes before the early ones, which number their verses the same way.
            return verses[stem]?.filter { $0.first <= last && last <= $0.last }.map(\.block).min()
        }
        // "SB 10.14" is a chapter.
        guard code == "SB", path.count == 2, let book = library.books.first(where: { $0.code == code }) else { return nil }
        return book.chapters.first { $0.number == path[1] && $0.shortPart == "Canto \(path[0])" }?.blocks.lowerBound
    }
}
