import Foundation

/// Finds a verse from what someone remembers of it: how it sounds, roughly spelled, or what it means.
struct Found: Identifiable {
    let id: Int  // row in the verse table
    let blocks: ClosedRange<Int>
    let quoted: Bool  // quoted in a purport or essay, not a verse of the book itself
    let sound: String
    let quotes: Int  // how often other passages quote it
    var score = 0.0
    var verse = "", translation = ""
    var ref: String?
    var bySound = false, byMeaning = false  // what matched
    var also: [Found] = []  // the same verse elsewhere
    var isSource: Bool { !quoted && ref != nil }
}

enum Remembered: Hashable { case anything, verse, meaning }

final class Finder {
    private let library: Library
    private let count: Int
    private lazy var vocabulary: [(text: [Character], count: Int)] = {
        var out: [([Character], Int)] = []
        library.query("SELECT text, count FROM word") { out.append((Array($0.string(0)), $0.int(1))) }
        return out
    }()

    init(_ library: Library) {
        self.library = library
        var n = 0
        library.query("SELECT max(id) FROM verse") { n = $0.int(0) }
        count = n
    }

    /// Best matches first. "Quoted words" must appear together in the translation; -word leaves verses out.
    func find(_ typed: String, by remembered: Remembered = .anything, in books: Set<Int> = []) -> [Found] {
        var text = typed.applyingTransform(.toLatin, reverse: false) ?? typed  // Devanagari and Bengali too
        for quote in ["\u{201C}", "\u{201D}"] { text = text.replacingOccurrences(of: quote, with: "\"") }
        var required: Set<Int>?
        var excluded: Set<Int> = []
        for match in text.matches(of: #/"([^"]+)"/#) {
            let rows = Set(rows("meaning", "translation : \"\(Library.words(String(match.1)).joined(separator: " "))\""))
            required = required?.intersection(rows) ?? rows
        }
        for match in text.matches(of: #/(?:^|\s)-(\w+)/#) {
            excluded.formUnion(rows("meaning", "translation : \"\(Library.words(String(match.1)).joined())\""))
            excluded.formUnion(rows("sounds", "\"\(Self.sound(String(match.1)))\""))
        }
        text = text.replacing(#/(?:^|\s)-\w+/#, with: " ")

        // By row: how well each verse fits, by sound and by meaning.
        var scores: [Int: Double] = [:]
        var heard: Set<Int> = [], meant: Set<Int> = []
        let allowed = { (row: Int) in !excluded.contains(row) && required?.contains(row) != false }
        let ranges = books.isEmpty ? nil : books.map { library.book($0).blocks }
        if remembered != .meaning {
            for (row, score) in bySound(text, allowed, ranges) where score > 0.5 {
                scores[row] = score
                heard.insert(row)
            }
        }
        if remembered != .verse {
            for (row, score) in byMeaning(text, allowed, ranges) where score > 0.3 {
                let other = scores[row] ?? 0
                scores[row] = max(other, score) + 0.1 * min(other, score)
                meant.insert(row)
            }
        }
        guard let best = scores.values.max() else { return [] }
        let top = scores.filter { $0.value > best * 0.55 }.sorted { ($0.value, -$0.key) > ($1.value, -$1.key) }.prefix(90)
        var found = load(top.map(\.key))
        for i in found.indices {
            found[i].bySound = heard.contains(found[i].id)
            found[i].byMeaning = meant.contains(found[i].id)
            // The verse itself before the places that quote it, and well-known verses before obscure ones.
            found[i].score = scores[found[i].id]! + (found[i].isSource ? 0.05 + min(0.15, 0.03 * log2(Double(1 + found[i].quotes))) : 0)
        }
        found.sort { ($0.score, -$0.id) > ($1.score, -$1.id) }

        var out: [Found] = []
        for verse in found {
            if let i = out.firstIndex(where: { Self.same($0, verse) }) {
                if verse.isSource, !out[i].isSource {
                    var source = verse
                    source.also = out[i].also + [out[i]]
                    source.also[source.also.count - 1].also = []
                    out[i] = source
                } else {
                    out[i].also.append(verse)
                }
            } else if out.count < 40 {
                out.append(verse)
            }
        }
        return out
    }

    private static func same(_ a: Found, _ b: Found) -> Bool {
        let (short, long) = a.sound.count < b.sound.count ? (a.sound, b.sound) : (b.sound, a.sound)
        if !short.isEmpty { return short.count > 24 && long.contains(short) }
        // Prose books often give only the translation.
        let x = Set(content(a.translation)), y = Set(content(b.translation))
        return min(x.count, y.count) > 4 && Double(x.intersection(y).count) > 0.7 * Double(min(x.count, y.count))
    }

    // MARK: Marking matches

    /// Tells which words of a verse sound like what was typed.
    func heard(_ verse: Found, _ typed: String) -> (String) -> Bool {
        guard verse.bySound else { return { _ in false } }
        let heard = Array(Self.sound(typed.applyingTransform(.toLatin, reverse: false) ?? typed))
        return { word in
            let word = Array(Self.sound(word))
            return word.count > 1 && Self.alignment(word, heard) > 0.7
        }
    }

    /// Tells which words of a translation mean what was typed.
    func meant(_ verse: Found, _ typed: String) -> (String) -> Bool {
        guard verse.byMeaning else { return { _ in false } }
        let words = Self.content(typed)
        let stems = Set(words.flatMap { Self.alike($0).union([$0]) }.map(Self.stem))
        return { stems.contains(Self.stem(Library.fold($0))) }
    }

    // MARK: Sound

    private func bySound(_ text: String, _ allowed: (Int) -> Bool, _ ranges: [ClosedRange<Int>]?) -> [(Int, Double)] {
        let heard = Array(Self.sound(text).unicodeScalars.map(Character.init))
        guard heard.count >= 5 else { return [] }
        let parts = Set((0...heard.count - 3).map { String(heard[$0..<$0 + 3]) })
        var scores = [Float](repeating: 0, count: count + 1)
        var total: Float = 0
        for part in parts {
            let rows = rows("sounds", "\"\(part)\"")
            let rare = Float(log(Double(count + 1) / Double(rows.count + 1)))
            total += rare
            for row in rows { scores[row] += rare }
        }
        let top = best(scores, 120, allowed, ranges)
        return texts(of: top).map { row, sound in
            // Letters in the right order count for more than scattered ones.
            (row, 0.65 * Self.alignment(heard, Array(sound)) + 0.35 * Double(scores[row] / max(total, 1)))
        }
    }

    private func texts(of rows: [Int]) -> [(Int, String)] {
        var out: [(Int, String)] = []
        library.query("SELECT id, sound FROM verse WHERE id IN (\(Self.list(rows)))") { out.append(($0.int(0), $0.string(1))) }
        return out
    }

    /// The best stretch of `text` for all of `typed`, from 0 to 1.
    private static func alignment(_ typed: [Character], _ text: [Character]) -> Double {
        var row = [Int](repeating: 0, count: text.count + 1)
        var best = 0
        for a in typed {
            var diagonal = 0
            for (j, b) in text.enumerated() {
                let score = max(0, diagonal + (a == b ? 2 : -1), row[j] - 1, row[j + 1] - 1)
                diagonal = row[j + 1]
                row[j + 1] = score
                best = max(best, score)
            }
        }
        return Double(best) / Double(2 * typed.count)
    }

    /// Spells a verse the way it sounds. The same as sound() in convert.py.
    static func sound(_ text: String) -> String {
        var s = text.lowercased().precomposedStringWithCanonicalMapping
        for (a, b) in [("ṁ", "n"), ("ṃ", "n"), ("m\u{310}", "n"), ("l\u{310}", "l"), ("r\u{325}", "r")] { s = s.replacingOccurrences(of: a, with: b) }
        s = Library.fold(s)
        var out = ""
        for word in s.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" }) {
            var w = String(word)
            for (a, b) in sounds { w = a.stringByReplacingMatches(in: w, range: NSRange(w.startIndex..., in: w), withTemplate: b) }
            out += w
        }
        return out.reduce(into: "") { if $0.last != $1 { $0.append($1) } }
    }

    private static let sounds: [(NSRegularExpression, String)] = [
        ("ee", "i"), ("oo", "u"), ("ou|au", "o"), ("ai", "e"), ("x", "ks"), ("jn", "gy"), ("sh", "s"), ("ph", "f"),
        ("([kgcjtdb])h", "$1"), ("h(?![aeiou])", ""), ("ri|ru", "r"), ("[wb]", "v"), ("y", "i"), ("z", "j"), ("q", "k"), ("m", "n"),
    ].map { (try! NSRegularExpression(pattern: $0), $1) }

    // MARK: Meaning

    private func byMeaning(_ text: String, _ allowed: (Int) -> Bool, _ ranges: [ClosedRange<Int>]?) -> [(Int, Double)] {
        let words = Self.content(text)
        guard !words.isEmpty else { return [] }
        var scores = [Float](repeating: 0, count: count + 1)
        var total: Float = 0
        for word in words {
            var found: [Int: Float] = [:]
            func look(_ word: String, _ weight: Float) {
                for row in rows("meaning", "translation : \"\(word)\"") { found[row] = max(found[row] ?? 0, weight) }
                for row in rows("meaning", "synonyms : \"\(word)\"") { found[row] = max(found[row] ?? 0, weight * 0.6) }
            }
            look(word, 1)
            if found.isEmpty, let near = corrected(word) { look(near, 0.8) }
            let rare = Float(log(Double(count + 1) / Double(found.count + 1)))
            for other in Self.alike(word) { look(other, 0.7) }
            total += rare
            for (row, weight) in found { scores[row] += rare * weight }
        }
        let meant = words.map { Set(Self.alike($0).union([$0]).map(Self.stem)) }
        let top = best(scores, 120, allowed, ranges)
        return load(top).map { verse in
            let have = Library.words(verse.translation).map(Self.stem)
            // Remembered words that stand near each other in the verse.
            let places = meant.map { stems in have.indices.filter { stems.contains(have[$0]) } }
            let near = zip(places, places.dropFirst()).filter { a, b in a.contains { i in b.contains { (-4...8).contains($0 - i) } } }.count
            let close = words.count > 1 ? Double(near) / Double(words.count - 1) : 0.5
            return (verse.id, 0.85 * Double(scores[verse.id] / max(total, 1)) + 0.15 * close - min(0.05, Double(have.count) / 2000))
        }
    }

    /// The words worth searching for.
    static func content(_ text: String) -> [String] {
        let words = Library.words(text)
        let kept = words.filter { $0.count > 1 && !small.contains($0) }
        return (kept.isEmpty ? words : kept).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private static let small = Set("""
        a about all also am an and any are as at be because been being but by can did do does for from had has have he her \
        him his how i if in into is it its just may me my of on one or our shall she should so some such than that the their \
        them then there these they this those thou thy to unto up upon us verse was we were what when where which who whom \
        whose why will with would you your
        """.split(separator: " ").map(String.init))

    /// Different words the translations use for the same thing.
    private static let groups = """
        die death dead dying perish slain destroyed mortal
        kill slay slain destroy annihilate
        born birth appear advent
        abandon renounce relinquish quit leave forsake reject
        soul self atma spirit
        surrender shelter refuge submit
        god lord godhead supreme almighty
        duty occupation obligation prescribed
        religion religious dharma
        anger angry wrath
        desire lust want wish hanker
        offer give present sacrifice
        remember remembrance think meditate mind
        fear afraid fearful
        happy happiness pleasure joy bliss
        sad sorrow distress misery lament grief suffering unhappy
        fruit result
        body bodies bodily
        clothes garments dress
        fire flame burn
        sword weapon weapons cut pierce
        wise learned intelligent sober
        foolish fool ignorant rascal
        teacher guru master spiritual preceptor acarya
        devotee bhakta servant
        devotion devotional bhakti service
        chant chanting sing recite glorify
        name names holy
        world universe cosmos earth
        demon demons asura demoniac
        illusion maya bewildered deluded
        equal equally same alike
        friend wellwisher dear
        enemy foe
        rain cloud clouds rainfall
        wind air breeze
        boat ship ocean
        lotus flower
        water jala
        path way road
        mother father parents
        eat eating food grains
        cow cows calf
        protect protection deliver save
        sin sinful sins impious
        free liberated liberation freedom released
        peace peaceful tranquil
        always constantly eternally eternal forever
        greed greedy avarice
        attachment attached attraction
        money wealth riches opulence
        woman wife women
        king ruler emperor
        humble humility lower
        tree trees banyan
        proud pride honor respect
        sky space ether
        child boy son
        """.split(separator: "\n").map { $0.split(separator: " ").map(String.init) }

    private static func alike(_ word: String) -> Set<String> {
        Set(groups.filter { $0.contains { akin($0, word) } }.flatMap { $0 }).subtracting([word])
    }

    /// The same word with another ending.
    static func akin(_ a: String, _ b: String) -> Bool { a == b || stem(a) == stem(b) }

    static func stem(_ word: String) -> Substring {
        for end in endings where word.utf8.count - end.utf8.count >= 3 && word.hasSuffix(end) { return word.dropLast(end.count) }
        return word[...]
    }

    private static let endings = ["ations", "ation", "ings", "ing", "ness", "ies", "ied", "ed", "es", "ly", "s", "e", "y"]

    /// The nearest word the translations use, for a misspelled one.
    private func corrected(_ word: String) -> String? {
        let typed = Array(word)
        guard typed.count > 3 else { return nil }
        let limit = typed.count > 6 ? 2 : 1
        var best: (distance: Int, count: Int, text: [Character])?
        for (text, count) in vocabulary where abs(text.count - typed.count) <= limit {
            let d = Self.distance(typed, text)
            if d <= limit, best.map({ (d, -count) < ($0.distance, -$0.count) }) ?? true { best = (d, count, text) }
        }
        return best.map { String($0.text) }
    }

    /// Edits between two words; two swapped letters are one edit.
    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var older: [Int] = [], old = Array(0...b.count)
        for i in 1...a.count {
            var row = [i]
            for j in 1...max(1, b.count) {
                var d = min(old[j] + 1, row[j - 1] + 1, old[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { d = min(d, older[j - 2] + 1) }
                row.append(d)
            }
            (older, old) = (old, row)
        }
        return old[b.count]
    }

    // MARK: Rows

    private func rows(_ table: String, _ match: String) -> [Int] {
        var out: [Int] = []
        library.query("SELECT rowid FROM \(table) WHERE \(table) MATCH ?", bind: match) { out.append($0.int(0)) }
        return out
    }

    private lazy var starts: [Int] = {  // first block of each verse, by row
        var out = [Int](repeating: 0, count: count + 1)
        library.query("SELECT id, first FROM verse") { out[$0.int(0)] = $0.int(1) }
        return out
    }()

    private func best(_ scores: [Float], _ n: Int, _ allowed: (Int) -> Bool, _ ranges: [ClosedRange<Int>]?) -> [Int] {
        let highest = scores.max() ?? 0
        guard highest > 0 else { return [] }
        let kept = scores.indices.filter { row in
            scores[row] > highest * 0.4 && allowed(row) && ranges?.contains { $0.contains(starts[row]) } != false
        }
        return Array(kept.sorted { scores[$0] > scores[$1] }.prefix(n))
    }

    private static func list(_ rows: [Int]) -> String { rows.map(String.init).joined(separator: ",") }

    private func load(_ rows: [Int]) -> [Found] {
        var out: [Int: Found] = [:]
        library.query("SELECT id, first, last, quoted, sound, quotes FROM verse WHERE id IN (\(Self.list(rows)))") { row in
            out[row.int(0)] = Found(id: row.int(0), blocks: row.int(1)...row.int(2), quoted: row.int(3) == 1, sound: row.string(4), quotes: row.int(5))
        }
        library.query("""
            SELECT v.id, b.kind, b.text, b.ref FROM verse v JOIN block b ON b.id BETWEEN v.first AND v.last
            WHERE v.id IN (\(Self.list(rows))) AND b.kind IN ('verse', 'translation', 'quote') ORDER BY b.id
            """) { row in
            let id = row.int(0), text = row.string(2)
            let english = row.string(1) == "translation" || (row.string(1) == "quote" && out[id]?.sound.isEmpty == true)
            let path = english ? \Found.translation : \Found.verse
            if let old = out[id]?[keyPath: path] { out[id]?[keyPath: path] = old.isEmpty ? text : old + "\n" + text }
            out[id]?.ref = row.optional(3)
        }
        return rows.compactMap { out[$0] }
    }
}
