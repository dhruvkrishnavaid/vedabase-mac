"""Convert Folio's RTF export into the reader's SQLite database.

Usage: python3 -I reader/convert.py source/export.rtf reader/library.db [the library before this one]
With the library before this one, readers keep their places although paragraphs were added in between.
"""
import bisect, collections, mmap, multiprocessing, pathlib, re, sqlite3, sys, unicodedata

# The VedaBase fonts put Sanskrit letters on these Latin-1 codes ("Balaram" layout).
DIACRITICS = dict(zip("äéüåèìëïöòçñùàÿÄÉÜÅÈÌËÏÖÒÇÑÙÀß", "āīūṛṝṅṇñṭḍśṣḥṁḷĀĪŪṚṜṄṆÑṬḌŚṢḤṀḶ"))
DIACRITICS["û"] = "l\u0310"  # l with candrabindu, as in imāl̐ lokān
# One book also uses the older "Sanskrit-Times" layout.
SANSKRIT_TIMES = dict(zip(b"\x80\x81\x83\x85\x88\x89\x8a\x8d\x8f\x90\x98\x99\xae\xb5\xf1", "āḍḥīṁñṇṛśṣṭūŚṬñ"))

# In the script fonts the codes are glyphs, so the app must draw them with the same font. Indevr text stays as it
# is; the other fonts are moved to private ranges so the app can tell them apart (see scriptRuns in Page.swift).
INDEVR, RM_DEVANAGARI, BENGALI, BENGALI_NUMERALS = 48, 49, 26, 92
SCRIPTS = {"devanagari": {INDEVR, RM_DEVANAGARI}, "bengali": {BENGALI, BENGALI_NUMERALS}}
# Folio's export spells out these codes, which are ligatures in the script fonts.
SPELLED = [("(r)", 0xAE), ("(c)", 0xA9), ("(tm)", 0x99), ("1/2", 0xBD), ("3/4", 0xBE), ("1/4", 0xBC), ("...", 0x85)]


def cp1252(c):
    return bytes([c]).decode("cp1252", "ignore") or chr(c)


PLAIN = {c: cp1252(c) for c in range(128, 256)}
TABLES = collections.defaultdict(lambda: {c: DIACRITICS.get(t, t) for c, t in PLAIN.items()}, {
    INDEVR: PLAIN, 18: {**PLAIN, **SANSKRIT_TIMES},
    BENGALI: {c: chr(0xF000 + c) for c in range(33, 256)},
    BENGALI_NUMERALS: {c: chr(0xF100 + c) for c in range(33, 256)},
    RM_DEVANAGARI: {c: chr(0xF200 + c) for c in range(33, 256)},
})

KINDS = {9: "verse", 1452: "verse", 1356: "verse", 2304: "uvaca", 1962: "synonyms", 2087: "translation", 2045: "translation",
         1713: "translation", 2348: "quote", 2314: "quote", 1453: "quote", 1357: "quote", 478: "quote", 1420: "quote",
         2027: "ending", 489: "heading", 2014: "number", 900: "subheading", 938: "subheading", 1957: "subheading",
         473: "subheading", 474: "subheading", 2047: "subheading"}
PARAS = {"row", "picture", 463, 462, 2074, 2340, None, 761, 1456, 190, 657, 1475, 1522, 1529, 1568, 1559, 1160, 791, 1000, 1105, 1676, 468, 479, 137, 1060}
KINDS.update({484: "subheading", 897: "subheading", 2362: "quote"})
# Small print: "Audio", the number of a recording, "SYNONYMS". The original has links under "Audio", but not the recordings.
LABELS = {236, 655, 984, 1110, 1122, 2015, 1970, 2043, 612}
NAMED = {"text", "synonyms", "translation", "purport", "englishsynonyms", "sutra", "audio"}  # the app writes these over a verse itself
LINKS = 134  # a line of a table of contents
ANCHOR = re.compile(r"\S*(VB|VedaBase(?=25))(20)?(25)?\s*")  # where a link in the old program leads; it never showed them

GREAT, TEACHINGS, TALKS = "Scriptures", "Studies and teachings", "Talks and short books"
# (code, title, subtitle, shelf); the small books follow the order of the export.
BOOKS = [
    ("Bg", "Bhagavad-gītā As It Is", "The song of God", GREAT),
    ("SB", "Śrīmad-Bhāgavatam", "The Bhāgavata Purāṇa", GREAT),
    ("Cc", "Śrī Caitanya-caritāmṛta", "The life of Lord Caitanya", GREAT),
]
SMALL = [
    ("TLC", "Teachings of Lord Caitanya", "", TEACHINGS),
    ("NoD", "The Nectar of Devotion", "Bhakti-rasāmṛta-sindhu", TEACHINGS),
    ("NoI", "The Nectar of Instruction", "Śrī Upadeśāmṛta", GREAT),
    ("EJ", "Easy Journey to Other Planets", "", TALKS),
    ("CAT", "Civilization and Transcendence", "", TALKS),
    ("TYS", "Kṛṣṇa Consciousness", "The Topmost Yoga System", TALKS),
    ("KB", "Kṛṣṇa", "The Supreme Personality of Godhead", GREAT),
    ("PQPA", "Perfect Questions, Perfect Answers", "", TALKS),
    ("TLK", "Teachings of Lord Kapila", "The Son of Devahūti", TEACHINGS),
    ("TQK", "Teachings of Queen Kuntī", "", TEACHINGS),
    ("KRP", "Kṛṣṇa, the Reservoir of Pleasure", "", TALKS),
    ("SSR", "The Science of Self-Realization", "", TEACHINGS),
    ("PoP", "The Path of Perfection", "", TEACHINGS),
    ("LCFL", "Life Comes from Life", "", TALKS),
    ("PoY", "The Perfection of Yoga", "", TALKS),
    ("BBD", "Beyond Birth and Death", "", TALKS),
    ("OWK", "On the Way to Kṛṣṇa", "", TALKS),
    ("RTW", "Renunciation Through Wisdom", "", TEACHINGS),
    ("RV", "Rāja-vidyā", "The King of Knowledge", TALKS),
    ("EK", "Elevation to Kṛṣṇa Consciousness", "", TALKS),
    ("MG", "Kṛṣṇa Consciousness, the Matchless Gift", "", TALKS),
    ("MoG", "Message of Godhead", "", TALKS),
    ("LoB", "Light of the Bhāgavata", "", TEACHINGS),
    ("Iso", "Śrī Īśopaniṣad", "", GREAT),
    ("JSD", "The Journey of Self-Discovery", "", TEACHINGS),
    ("LON", "The Laws of Nature", "An Infallible Justice", TALKS),
    ("TTP", "Transcendental Teachings of Prahlāda Mahārāja", "", TALKS),
    ("SC", "A Second Chance", "The Story of a Near-Death Experience", TEACHINGS),
    ("MM", "Mukunda-mālā-stotra", "", GREAT),
    ("NBS", "Nārada-bhakti-sūtra", "", GREAT),
    ("DWT", "Dharma", "The Way of Transcendence", TALKS),
    ("TQE", "The Quest for Enlightenment", "", TEACHINGS),
    ("BID", "Beyond Illusion and Doubt", "", TEACHINGS),
    ("DS", "Dialectic Spiritualism", "", TEACHINGS),
    ("GG", "Gītār Gān", "", GREAT),
]
# The rest of the VedaBase, one volume for each collection: (number in the export, code, title, subtitle, shelf).
WORDS, EARLY, OTHERS = "Lectures and letters", "More from Śrīla Prabhupāda", "Ācāryas, magazines and devotees"
ARCHIVE = [
    ("06", "LEC", "Lectures and Conversations", "1966–1977", WORDS),
    ("08", "LET", "Letters", "1947–1977", WORDS),
    ("09", "LSE", "Letters from Secretaries", "And ISKCON officers", WORDS),
    ("18", "MUS", "Music and Purports", "Songs Śrīla Prabhupāda recorded", WORDS),
    ("07", "REC", "Recordings by Subject", "And by verse", WORDS),
    ("17", "CHR", "Chronology", "Where the recordings were made", WORDS),
    ("11", "EAR", "Early Books and Essays", "Before 1969", EARLY),
    ("13", "BTP", "Back to Godhead", "1944–1960", EARLY),
    ("12", "DIA", "Diaries", "", EARLY),
    ("14", "CMP", "Compilations", "From Śrīla Prabhupāda's words", EARLY),
    ("33", "P78", "Pre-1978 Editions", "The first printings", EARLY),
    ("10", "DOC", "Legal Documents", "And other special papers", EARLY),
    ("16", "ACH", "Writings of Past Ācāryas", "", OTHERS),
    ("24", "SNG", "Songs, Prayers and Verses", "", OTHERS),
    ("15", "BTG", "Back to Godhead Magazine", "1966–2025", OTHERS),
    ("19", "VP", "Śrī Vyāsa-pūjā", "1969–2024", OTHERS),
    ("22", "BIO", "Biographies", "Śrīla Prabhupāda's life", OTHERS),
    ("25", "DEV", "Writings by Devotees", "", OTHERS),
    ("20", "SCI", "Science", "From the Vedic viewpoint", OTHERS),
    ("29", "ICJ", "ISKCON Communications Journal", "", OTHERS),
    ("21", "CK", "Cookbooks", "", OTHERS),
    ("27", "STG", "Study Guides", "", OTHERS),
    ("23", "HB", "Handbooks", "", OTHERS),
    ("26", "PAM", "Pamphlets", "", OTHERS),
    ("28", "EDP", "BBT Editorial Policies", "", OTHERS),
    ("01", "REV", "Book Reviews", "", OTHERS),
    ("30", "GLO", "Glossary", "", OTHERS),
    ("31", "DIS", "Śrīla Prabhupāda's Disciples", "And his address book", OTHERS),
    ("00", "VB", "About the VedaBase", "Front matter, contents and licence", OTHERS),
]
# In the archive nearly every style is body text.
ARCHIVE_KINDS = {**{k: v for k, v in KINDS.items() if v != "number"}, **dict.fromkeys(
    (4, 5, 6, 7, 8, 441, 484, 489, 520, 876, 883, 884, 885, 888, 891, 894, 895, 897, 898, 899, 900, 920, 972, 2014, 359), "subheading"),
    **dict.fromkeys((1422, 2334, 2340, 2345), "quote"), 2088: "translation"}
BYLINES = {886, 887, 960, 961}
# The pictures that stand in the export, by collection, in their order there. pictures.py saves them.
PICTURES = {"11": ["Verse, bhumir apo.png", "Verse, yasyasti bhaktir.png", "Verse, tribhir guna-mayair.png", "Verse, na jayate.png", "Verse, yat karosi.png"],
            "19": ["Srila Prabhupada.png"],
            "33": ["Srila Prabhupada (Bhagavad-gita 1972).png", "1-04 Bhaktisiddhanta Sarasvati.png", "1-05 Gaura Kisora.png", "1-06 Bhaktivinode.png", "1-07 Panca-tattva.jpg"]}
TOKEN = re.compile(rb"\\'([0-9a-fA-F]{2})|\\([a-z]+)(-?\d+)? ?|\\([^a-z])|([{}])|([^\\{}\r\n]+)|[\r\n]+")


NOTE = "\n\u2217 "  # starts a footnote


def repair(script, text, *_):
    for spelled, code in SPELLED:
        if script == "bengali":
            text = text.replace("".join(chr(0xF000 + ord(c)) for c in spelled), chr(0xF000 + code))
        else:
            text = text.replace(spelled, PLAIN[code])
    if script == "bengali":
        # The danda ending a line lost its font switch: alone, this code is never a letter.
        text = re.sub(r"(?<=\s)\uf0f9(?=\s|$)", "\uf1f9", text)
    return text


def paragraphs(data):
    """Yield (style, [(text, italic, bold, hidden)]); style is a key of SCRIPTS if all of it is in those fonts.
    Footnotes come at the end of their paragraph, each on a line that starts with NOTE."""
    state = dict(b=0, i=0, v=0, f=0, skip=False, note=False)
    stack, runs, notes, style, fonts = [], [], [], None, set()
    row = False  # inside a row of a table: its cells become one paragraph with tabs between them

    def put(raw):
        if state["skip"]:
            return
        font = state["f"]
        text = raw.decode("latin-1").translate(TABLES[font])
        if state["note"]:
            notes.append((text, bool(state["i"]), bool(state["b"]), False))
            return
        if text.strip() and not state["v"]:
            fonts.add(font)
        key = (bool(state["i"]), bool(state["b"]), bool(state["v"]))
        if runs and runs[-1][1:] == key:
            runs[-1] = (runs[-1][0] + text, *key)
        else:
            runs.append((text, *key))

    for t in TOKEN.finditer(data):
        code, word, num, symbol, brace, text = t.groups()
        if code:
            put(bytes.fromhex(code.decode()))
        elif text:
            put(text)
        elif brace == b"{":
            stack.append(dict(state))
        elif brace == b"}":
            if stack:
                state = stack.pop()
        elif symbol:
            if symbol == b"*":
                state["skip"] = True
            elif symbol in b"\\{}":
                put(symbol)
            elif symbol == b"~":
                put(b"\xa0")
        elif word == b"footnote":
            state["skip"], state["note"] = False, True
            notes.append((NOTE, False, False, False))
        elif state["note"] and word in (b"par", b"pard", b"s"):
            if word == b"par":
                put(b"\n")
        elif word == b"pict":
            state["skip"] = True  # the picture itself, as digits
            yield "picture", []
        elif word == b"trowd":
            row = True
        elif word == b"row":
            row = False
            yield "row", runs + notes
            runs, notes = [], []
            fonts.clear()
        elif word == b"par" and row:
            put(b"\n")
        elif word == b"par":
            # Style 9 is transliteration, where a few stray script characters are a slip.
            script = next((k for k, v in SCRIPTS.items() if fonts & v and (style != 9 or fonts <= v)), None)
            yield (script or style), ([(repair(script, *r), *r[1:]) for r in runs] if script else runs) + notes
            runs, notes = [], []
            fonts.clear()
        elif word == b"pard":
            style = None
        elif word == b"s":
            style = int(num or 0)
        elif word in (b"b", b"i", b"v"):
            state[word.decode()] = 0 if num == b"0" else 1
        elif word == b"f":
            state["f"] = int(num or 0)
        elif word == b"line":
            put(b"\n")
        elif word == b"tab":
            put(b"  " if row else b"\t")
        elif word == b"cell":
            put(b"\t")


def flatten(runs, hidden=False):
    """Return (plain text, [[start, length, flags]]) with UTF-16 offsets; flags: 1 italic, 2 bold."""
    text, spans, pos = "", [], 0
    for t, i, b, v in runs:
        if v and not hidden:
            continue
        n = len(t.encode("utf-16-le")) // 2
        if i or b:
            spans.append([pos, n, int(i) | int(b) << 1])
        text, pos = text + t, pos + n
    text = text.rstrip()
    end = len(text.encode("utf-16-le")) // 2
    return text, [[a, min(n, end - a), f] for a, n, f in spans if a < end]


def without_notes(runs):
    return runs[:next((i for i, r in enumerate(runs) if r[0].startswith(NOTE)), len(runs))]


def fold(s):
    return "".join(c for c in unicodedata.normalize("NFD", s) if not unicodedata.combining(c))


def english(s):
    """Common English spellings of words with diacritics, so 'krishna' finds Kṛṣṇa."""
    out = set()
    for w in re.findall(r"\w+", s):
        if not w.isascii():
            x = w.lower()
            for a, b in (("ṛ", "ri"), ("ś", "sh"), ("ṣ", "sh")):
                x = x.replace(a, b)
            x = fold(x)
            out.update({x, re.sub(r"c(?!h)", "ch", x)})
    return " ".join(sorted(out))


def sound(s):
    """How a verse sounds, spelled loosely, so 'karmanye vadhikaraste' finds karmaṇy evādhikāras te.
    Finder.swift does the same to what is typed: keep the two alike."""
    out = ""
    for w in re.findall(r"\w+", fold(s.lower().replace("ṁ", "n").replace("l\u0310", "l"))):
        for a, b in SOUNDS:
            w = re.sub(a, b, w)
        out += w
    return re.sub(r"(.)\1+", r"\1", out)


SOUNDS = [("ee", "i"), ("oo", "u"), ("ou|au", "o"), ("ai", "e"), ("x", "ks"), ("jn", "gy"), ("sh", "s"), ("ph", "f"),
          ("([kgcjtdb])h", r"\1"), ("h(?![aeiou])", ""), ("ri|ru", "r"), ("[wb]", "v"), ("y", "i"), ("z", "j"), ("q", "k"), ("m", "n")]
STRONG_MARKS = re.compile("[āīūṛṝṅṇṭḍśṣḥṁ]", re.I)


def index_verses(db):
    """One row for each verse, and for each verse quoted in a purport or essay, to find them by sound or by meaning."""
    db.executescript("""
        DROP TABLE IF EXISTS verse; DROP TABLE IF EXISTS sounds; DROP TABLE IF EXISTS meaning; DROP TABLE IF EXISTS word;
        CREATE TABLE verse(id INTEGER PRIMARY KEY, first INTEGER, last INTEGER, quoted INTEGER, sound TEXT,
                           quotes INTEGER);  -- how often the other books and purports quote it
        CREATE VIRTUAL TABLE sounds USING fts5(sound, content='', tokenize='trigram');
        CREATE VIRTUAL TABLE meaning USING fts5(translation, synonyms, content='', tokenize="porter unicode61 remove_diacritics 2");
        CREATE TABLE word(text TEXT PRIMARY KEY, count INTEGER) WITHOUT ROWID;
    """)
    last = db.execute("SELECT max(last) FROM chapter JOIN book ON book.id=book WHERE code=?", (SMALL[-1][0],)).fetchone()[0]
    verses, now = [], None  # [first, last, quoted, {kind: text}]
    for id, ref, kind, text in db.execute("SELECT id, ref, kind, text FROM block WHERE id<=? ORDER BY id", (last,)):
        text = text.split(NOTE)[0]
        if kind == "quote":
            kind = "verse" if len(STRONG_MARKS.findall(text)) > len(text) / 30 else "translation"
            verses.append([id, id, 1, {kind: text}])
        elif kind in ("verse", "synonyms", "translation") or ref and kind == "number":
            new = now is None or ref != now[0] or ref is None and kind == "verse" and len(now[1][3]) > 1
            if new:
                now = (ref, [id, id, 0, {}])
                verses.append(now[1])
            now[1][1] = id
            if kind != "number":
                now[1][3][kind] = now[1][3].get(kind, "") + "\n" + text
        elif ref is None:
            now = None
    verses = [v for v in verses if v[3]]
    heards = [sound(re.sub(r"[\[(][^\])]*[\])]", "", v[3].get("verse", ""))) for v in verses]  # without "[Bg. 18.66]"
    pieces = lambda s: {s[i:i + 20] for i in range(len(s) - 19)}
    sources = collections.defaultdict(set)  # piece of a quote: the rows quoting it
    for i, v in enumerate(verses):
        if v[2]:
            for piece in pieces(heards[i]):
                sources[piece].add(i)
    words = collections.Counter()
    for id, ((first, last, quoted, texts), heard) in enumerate(zip(verses, heards), 1):
        translation = texts.get("translation", "")
        shared = collections.Counter(i for p in pieces(heard) for i in sources.get(p, ()))
        quotes = 0 if quoted else sum(n >= 20 for n in shared.values())  # more than a shared refrain
        db.execute("INSERT INTO verse VALUES(?,?,?,?,?,?)", (id, first, last, quoted, heard, quotes))
        db.execute("INSERT INTO sounds(rowid,sound) VALUES(?,?)", (id, heard))
        translation += " " + english(translation)
        # Only the English side of "dharma-kṣetre—in the place of pilgrimage;"
        meanings = " ".join(re.findall(r"—([^;—]*)", texts.get("synonyms", "")))
        db.execute("INSERT INTO meaning(rowid,translation,synonyms) VALUES(?,?,?)", (id, translation, meanings))
        words.update(re.findall(r"[^\W\d_]{3,}", fold(translation).lower()))
    db.executemany("INSERT INTO word VALUES(?,?)", words.items())
    db.execute("INSERT INTO sounds(sounds) VALUES('optimize')")
    db.execute("INSERT INTO meaning(meaning) VALUES('optimize')")
    print("verses to find:", id, "words:", len(words))


class Converter:
    """Collects books, chapters and blocks from the paragraphs of the export."""

    def __init__(self):
        self.books = []  # [(code, title, subtitle, shelf), [chapter]]
        self.unknown, self.odd, self.kept = collections.Counter(), collections.Counter(), collections.Counter()
        self.part = self.verse = None
        self.fresh = True  # the next text opens a table of contents
        self.translations = []  # [(line of the contents, the translations under it)]

    def start_book(self, book):
        self.finish()
        self.books.append((book, []))
        self.part = self.verse = None
        self.fresh = True

    def finish(self):
        """The old program opened a chapter's translations over its contents. Here they follow it, as a chapter."""
        if self.translations:
            contents, seen = self.books[-1][1][-1]["blocks"], ""
            self.add_chapter(None, TRANSLATIONS)
            for line, text in self.translations:
                self.books[-1][1][-1]["blocks"] += [(None, "subheading", line, [])] + [(None, "para", t, []) for t in text.split("\n") if t.strip()]
                seen += plain(text)
            for i, (ref, kind, text, spans) in enumerate(contents):
                if kind == "link" and NOTE in text and plain(text.split(NOTE, 1)[1]) in seen:
                    contents[i] = (ref, kind, text.split(NOTE)[0], spans)
            self.translations = []

    def start_chapter(self, title):
        self.finish()
        self.fresh = False
        (code, book_title, *_), chapters = self.books[-1]
        title = re.sub(rf"^{code}\b:?\s*", "", " ".join(title.split()), flags=re.I).rstrip("—").strip()
        if code == "LoB" and title.startswith("verse "):  # each verse is its own chapter there; join them
            if not chapters or chapters[-1]["name"] != "Verses":
                self.add_chapter(None, "Verses")
            self.verse = "LoB " + title.split()[1]
            return
        part = re.match(r"(Ādi|Madhya|Antya) (?=\d)", title)
        if part:
            self.part = part[1] + "-līlā"
        m = re.match(r"(?:\w+ )?(?:Chapter )?(?:\d+\.)?(\d+)\s*(?::|—|$)\s*(.*)", title)
        number, name = (int(m[1]), m[2] or f"Chapter {m[1]}") if m else (None, re.sub(r"^\d+ ", "", title))
        last = chapters[-1] if chapters else None
        if not last or (last["part"], last["number"], last["name"]) != (self.part, number, name):
            self.add_chapter(number, name)

    def add_chapter(self, number, name):
        self.books[-1][1].append({"part": self.part, "number": number, "name": name, "blocks": []})
        self.verse = None

    def add(self, style, runs):
        code, chapters = self.books[-1][0][0], self.books[-1][1]
        if style in (4, 5, 6, 7, 2354):  # notes on headings are lists of links in the old program
            runs = without_notes(runs)
        if style in (2354, 7):
            # Grouped texts read "Bg 11.26, Bg 11.27, Bg 11.26–27"; the last part names the group.
            label = flatten(runs, hidden=True)[0].split(",")[-1].strip()
            if re.match(r"[^\d]{1,14}[\d.]*\d[ab]?(\D\d+[ab]?)?$", label):
                self.verse = re.sub(r":|\b(verse|mantra|Vs|Text)\b ?", "", label).replace("  ", " ")
                return
            if not label:
                return
            self.verse, style = None, 900
        if style == 4 or style == 386:
            self.finish()
            self.part, self.fresh = flatten(runs, hidden=True)[0].strip().replace("—", ": "), True
            return
        if style in (5, 6):
            title = flatten(runs, hidden=True)[0].strip()
            if title:
                self.start_chapter(title)
            return
        # Folio's export marks much as hidden that the old program showed.
        unseen = all(v or not t.strip() for t, _, _, v in runs)
        text, spans = flatten(runs, hidden=True)
        if style == 1 or not text.strip() or unseen and ANCHOR.fullmatch(text.split()[-1]):
            return
        if self.fresh or not chapters:
            self.finish()
            self.add_chapter(None, self.books[-1][0][1])
            self.fresh = False
        chapter = chapters[-1]
        blocks = chapter["blocks"]
        if text.startswith("AaPaSTae_"):
            style = "devanagari"  # SB 10.41.15 has lost its font
        kind = style if style in SCRIPTS else "row" if style == "row" else KINDS.get(style, "para")
        if style == LINKS:
            line, *under = text.split(NOTE, 1)
            line = re.sub(r"^\s*(•\s*)?", "", line).strip()
            if line.startswith("Translations") and under:
                above = next((t.split(NOTE)[0] for _, k, t, _ in reversed(blocks) if k == "link"), chapter["name"])
                self.translations.append((above, under[0]))
                under = []
            blocks.append((None, "link", NOTE.join([line] + under), []))
            return
        if style in LABELS or style == 2047 and unseen:
            if self.verse and plain(text) in NAMED - {"audio"}:
                return
            kind = "label"
        if style == 2087 and unseen and text.startswith("Text "):
            kind = "para"  # the Bhagavad-gītā again, under the Bengali of the Gītār Gān
        if kind in SCRIPTS and NOTE in text:
            text, spans = text.split(NOTE)[0], []  # the script fonts can't show it
        if kind in ("heading", "subheading"):
            name = plain(re.sub(r"^\s*-?\s*chapter\s+\w+\b\s*-?[:\s]*", "", without_notes([(text, 0, 0, 0)])[0][0], flags=re.I))
            opening = all(k in ("label", "subheading") for _, k, _, _ in blocks)
            if not name or blocks and plain(blocks[-1][2]) == plain(text):
                return
            if not unseen and blocks and blocks[-1][1] == "subheading" and plain(blocks[-1][2]).endswith(plain(text)):
                blocks.pop()  # "NoI Preface", hidden, over "Preface"
            if kind == "heading" and not blocks or opening and style == 489:  # "- Chapter 1 -\nTitle": the app shows the number itself
                first, *rest = text.strip().split("\n", 1)
                if rest and not re.fullmatch(r"\W*(chapter|canto|mantra|verse|text|part|appendix)\b.{0,24}", first.strip(), re.I):
                    self.kept[first.strip()] += 1
                    rest = [re.sub(r"(:|\b(?:the|of|and))\s*\n", r"\1 ", text.strip()).replace("\n", " – ")]
                blocks.insert(0, (None, "heading", re.sub(r"^\d+\. ", "", " ".join((rest or [first])[0].split())), []))
                return
            if opening and name == plain(chapter["name"]):
                return
            kind = "subheading" if unseen or len(text) < 120 else "para"  # some books set body text in the heading style
        if style not in KINDS and style not in PARAS and style not in SCRIPTS and style not in LABELS:
            self.unknown[style] += 1
        if kind not in SCRIPTS:
            self.odd.update(c for c in text if ord(c) > 126 and c not in KNOWN)
        blocks.append((self.verse, kind, text, spans))


TRANSLATIONS = "Translations"
EDITION = 3  # count up when paragraphs are added or taken out: the app then moves the places it saved (see moved)
KNOWN = set("".join(DIACRITICS.values())) | set("—–‘’“”…•\xa0")


VERSES = re.compile(r"(Text|Mantra|Purport|Synonyms|Translation)\b|.*\d\.\d+(, 19\d\d)?$", re.I)  # too small for a chapter
TOPS, CHAPTER_LEVELS, LONG = {2, 3, 386, 359}, (1134, 6, 7, 489, 900, 897), 400
LETTER = 1134


def plain(s):
    return "".join(c for c in fold(s).lower() if c.isalnum())


def title(s):
    """"Morning Walk\\n–\\nApril 1, 1975" on one line."""
    s = re.sub(r"\s*\n\s*([—–-]\s*\n\s*)?", " – ", re.sub(r"^(Letter to: |Back to Godhead Magazine\s+(?=#))", "", s.strip()))
    s = re.sub(r"\s*–?\s*—?\s*\((?=\d{4}\D)", " (", re.sub(r"([,:;—–]) – ", r"\1 ", s)).replace("_", "–")
    return " ".join(s.split()).strip(" –—") or s.strip()


def letter(s):
    """"Gargamuni – Tokyo – August 23, 1970", without the rest of the address."""
    lines = [l.strip() for l in s.split("\n") if l.strip(" —–-")]
    dates = [l for l in lines[1:] if re.search(r"\d", l) and re.search(r"19[4-7]\d|[-/ ]7\d$", l)]
    return title("\n".join(dict.fromkeys(lines[:2] + (dates or lines[2:])[-1:])))


def split(items, levels=CHAPTER_LEVELS):
    """Cut the paragraphs of one part into chapters at its highest level of headings, and long chapters again below that."""
    level = next((i for i, l in enumerate(levels) if sum(i[0] == l and not VERSES.match(i[2]) for i in items) > (l not in (1134, 6, 7))), None)
    if level is None:
        return [(None, items)]
    out = [(None, [])]
    for item in items:
        # A heading right after another one, as a temple above its first offering, opens the same chapter.
        if item[0] == levels[level] and not VERSES.match(item[2]):
            out.append((letter(item[2]) if item[0] == LETTER else title(item[2]), [item] if item[0] == LETTER else []))
        else:
            out[-1][1].append(item)
    done = []
    for name, part in out:
        pieces = split(part, levels[level + 1:]) if len(part) > LONG else [(None, part)]
        for sub, piece in pieces:
            done.append((" · ".join(x for x in (sub, name) if x) or None, piece))
    return done


def archive(src, number):
    """Read one collection of the archive into a volume. Its headings become parts and chapters."""
    book = next(b for b in ARCHIVE if b[0] == number)
    pictures = iter(PICTURES.get(number, ()))
    parts, top, year, ref = [(None, [])], None, None, None
    about = number == "00"  # the beginning of the VedaBase, and the two collections that are only lists
    for style, runs in paragraphs(b"".join(collection(src, n) for n in ("00", "32", "34")) if about else collection(src, number)):
        if style == "picture":
            parts[-1][1].append((style, None, next(pictures), "picture", []))
            continue
        unseen = all(v or not t.strip() for t, _, _, v in runs)
        seen = plain("".join(t for t, _, _, v in runs if not v))
        # Folio's export marks much as hidden that the old program showed, but some of it is the same title again.
        runs = [r for r in runs if not (r[3] and not unseen and len(plain(r[0])) > 9 and (plain(r[0]) == seen or r[0].count(r[0][:20]) > 1))]
        heading = style in TOPS or style in CHAPTER_LEVELS or style in (4, 920, 1135, 2354)
        under = [r for r in runs[len(without_notes(runs)):]] if heading else []
        if heading:
            runs = without_notes(runs)
        text, spans = flatten(runs, hidden=True)
        if heading and unseen:
            text = re.sub(r"(VB|VedaBase(?=25))(20)?25$", "", text)
        if about and style == 1:
            style = 2
        if not text.strip() or style == 1 or unseen and ANCHOR.fullmatch(text.split()[-1]):
            continue
        if style == 920 and re.match(r"19\d\d Corr", text):
            year, ref = text.split()[0], None
            parts.append((year, []))
        elif style in TOPS or style == 4:
            if style in TOPS:
                top = name = re.sub(r"^(19\d\d) – .*", r"\1", title(text))  # lectures: without the year's cities
            elif year:
                name = f"{title(text)} {year}"
            else:
                name = " · ".join(x for x in (top, title(text)) if x)
            parts.append((name, [] if name != top or name == title(text) else [(900, None, title(text), "subheading", [])]))
            ref = None
        elif style == 2354:
            # "SB 4.29.1a, SB 4.29.2a, SB 4.29.1a-2a, 1974"
            labels = [x for x in text.split(",") if x.strip() and not re.match(r"\s*19\d\d", x)] or [""]
            label = re.sub(r"[-,\s]+19\d\d.*$|:", "", " ".join(labels[-1].split()))
            ref = label if re.search(r"\d[ab]?$|\.invo$", label) and len(label) < 24 else None
        else:
            if style in (6, LETTER, 1135, 489, 441):
                ref = None
            if text.strip() == "Audio":
                style = 236
            if style == 1135:
                style = LETTER
            kind = style if style in SCRIPTS else ARCHIVE_KINDS.get(style, "para")
            if style == "row":
                kind = "row"
            elif style == LINKS:
                kind, text, spans = "link", re.sub(r"^\s*(•\s*)?", "", text), []
            elif style in LABELS and len(text) < 60:
                if ref and plain(text) in NAMED - {"audio"}:
                    continue
                kind = "label"
            elif style == LETTER:
                kind, text, spans = "heading", re.sub(r"\s*\n[\s—–-]*", "\n", text.strip()), []
            elif number == "31" and style == 1105 and re.search(r"   \n|   ", text):  # name, place, month, year
                text, spans = "\t".join(re.sub(r"\s+(?=(19)?\d\d$)", " ", x) for x in re.split(r"\s*\n\s*|\s{3}(?!(?:19)?\d\d$)", text.strip()) if x), []
                text = re.sub(r"\t(?!(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec))([^\t]*\D) ((?:19)?\d\d)$", r"\t\1\t\2", text)  # no month
            if kind in SCRIPTS:
                text, spans = text.split(NOTE)[0], []
            if style in BYLINES:
                spans = [[0, len(text.encode("utf-16-le")) // 2, 1]]
            if kind == "subheading" and ref and re.fullmatch(re.escape(ref[:ref.rfind(".") + 1]) + r"\d+", text.strip()):
                ref = text.strip()  # one verse of the Brahma-saṁhitā has its label in the text
            parts[-1][1].append((style, ref, text, kind, spans))
        note = flatten(under, hidden=True)[0].strip() if under else ""
        if note:
            parts[-1][1].append((None, ref, note, "para", []))
    chapters, empty = [], []  # empty: titles of parts with nothing in them, as of an edition over its first book
    for part, items in parts:
        if part and not items:
            empty.append(part)
            continue
        above, count = [], len(chapters)  # above: headings with nothing under them
        cut = [(None, items)] if about else split(items)
        for at, (name, items) in enumerate(cut):
            blocks = [(ref, kind, text, spans) for _, ref, text, kind, spans in items]
            heading = blocks.pop(0)[2] if blocks and blocks[0][1] == "heading" else None
            i = next((i for i, x in enumerate(blocks[:4]) if x[1] != "label"), 0)
            named = name or (part if at == 0 else None)
            if blocks and named and blocks[i][1] == "subheading":  # the visible twin of a hidden heading
                a, b = plain(named), plain(blocks[i][2])
                if b and (b in a or a in b):
                    twin = blocks.pop(i)[2]
                    heading = heading or (title(twin) if len(b) >= len(a) else None)
                    if a == b:
                        name = title(twin)  # the better spelled of the two
            if not blocks and not heading:
                above += [name] if name else []
                if not above or at < len(cut) - 1:
                    continue
                name = above.pop()  # the last heading has nothing under it either
            name = name or part or book[2]
            above = [x for x in above if plain(x) not in plain(name)]
            if len(above) < 3 and len(" · ".join(above + [name])) < 120:
                name = " · ".join(above + [name])
            else:
                blocks = [(None, "subheading", x, []) for x in above] + blocks
            above = []
            short = name if len(name) < 120 else name[:110].rsplit(" ", 1)[0].rstrip(" ,.–·—") + "…"
            chapters.append({"part": part, "number": None, "name": short, "blocks": [(None, "heading", heading or name, [])] + blocks})
        if len(chapters) > count:
            shown = plain("".join([part or ""] + [b[2] for b in chapters[count]["blocks"][:3]]))
            chapters[count]["blocks"][1:1] = [(None, "subheading", x, []) for x in empty if plain(x) not in shown and not re.fullmatch(r"19\d\d", x)]
            empty = []
    chapters[-1]["blocks"] += [(None, "subheading", x, []) for x in empty]
    return [(book[1:], chapters)], collections.Counter(), collections.Counter()


# Pictures the export leaves out without a trace, and the chapters they open: (volume, part, chapter, file).
COVERS = [
    ("SCI", "Origins Magazine", "", "Origins.png"),
    ("SCI", "Consciousness: The Missing Link", "", "Consciousness, the Missing Link.png"),
    ("SCI", "Vedic Cosmography and Astronomy", "", "Vedic Cosmography and Astronomy.png"),
    ("DEV", "Coming Back", "", "Coming Back.png"),
    ("PAM", "The Krishna Consciousness – Movement", "", "The Krishna Consciousness Movement Is Authorized.png"),
    ("BTP", "", "", "Back to Godhead 1944-1960.png"),
    ("EAR", "Ethical Problems", "", "Sajjana-tosani 1955, pages 2.jpg"),
    ("EAR", "Ethical Problems", "", "Sajjana-tosani 1955, pages 1.jpg"),
    ("EAR", "Ethical Problems", "", "Sajjana-tosani 1955, cover.jpg"),
    ("EAR", "Divinity of Lord Caitanya", "", "Lord Caitanya.png"),
    ("CMP", "The Renounced Order of Life", "Acceptance of Sannyāsa", "Acceptance of Sannyasa.png"),
    ("CK", "", "Savouries", "Recipe photo.png"),
]


def add_covers(books, folder):
    for code, part, name, file in COVERS:
        if list(pathlib.Path(folder).glob("*/" + file)):
            chapters = next(chapters for book, chapters in books if book[0] == code)
            chapter = next(c for c in chapters if (c["part"] or "").startswith(part) and name in c["name"])
            # The photo belongs to one recipe of its chapter.
            at = next((i for i, b in enumerate(chapter["blocks"]) if code == "CK" and b[2].startswith("Eggplants lend a certain")), 1)
            chapter["blocks"].insert(at, (None, "picture", file, []))


def targets(chapters):
    """Where the lines of the tables of contents lead: {(chapter, block): (chapter, block)}, counted from 0."""
    bare = lambda s: re.sub(r"^(\d+|chapter\w*?\d+|appendix\d*)(?=\D)", "", plain(s))
    places, sections, verses, out = collections.defaultdict(list), {}, {}, {}
    for c, ch in enumerate(chapters):
        name = ch["name"].split(" · ")[0]
        for key in {plain(ch["name"]), plain(name), bare(re.sub(r"^\w+ [\d.]+\w*\s*[:—–-]", "", name))}:
            places[key].append((c, 0))
        for piece in ch["name"].split(" · ") + [ch["name"].split(": ", 1)[-1]]:  # the first chapter of a section
            sections.setdefault((ch["part"], bare(piece)), (c, 0))
        for i, (ref, kind, text, _) in enumerate(ch["blocks"]):
            if kind in ("heading", "subheading"):
                places[bare(text.split(NOTE)[0])].append((c, i))
            if ref:
                verses.setdefault((ch["part"], ref.split()[-1]), (c, i))
    for c, ch in enumerate(chapters):
        line = ""
        for i, (_, kind, text, _) in enumerate(ch["blocks"]):
            if kind != "link":
                continue
            text = text.split(NOTE)[0]
            if text.startswith("Translations"):
                after = chapters[c + 1]["blocks"] if c + 1 < len(chapters) and chapters[c + 1]["name"] == TRANSLATIONS else []
                found = [(c + 1, j) for j, b in enumerate(after) if b[1] == "subheading" and b[2] == line]
            else:
                line = text
                found = [x for x in places.get(plain(text)) or places.get(bare(text)) or [] if x != (c, 0) and chapters[x[0]]["name"] != TRANSLATIONS]
                verse = re.match(r"(?:verse|mantra|text|sūtra)?\s*(\d+(?:\.\d+)*)\b", text, re.I)
                if not found and bare(text):
                    found = [x for x in [sections.get((ch["part"], bare(text)))] if x and x != (c, 0)]
                if not found and verse and (ch["part"], verse[1]) in verses:
                    found = [verses[ch["part"], verse[1]]]
                found = [x for x in found if chapters[x[0]]["part"] == ch["part"]] or found
            if found:
                out[c, i] = min(found, key=lambda x: (x < (c, i), x))
    return out


def moved(old, db):
    """Where the paragraphs of an older library are now, for the places readers left: each row holds up to the next one."""
    before = sqlite3.connect(f"file:{old}?mode=ro", uri=True)
    span = "SELECT min(first), max(last) FROM chapter JOIN book ON book.id=book WHERE code=?"
    db.execute("CREATE TABLE moved(code TEXT, first INTEGER, shift INTEGER)")  # both count from the start of the book
    for code, in before.execute("SELECT code FROM book").fetchall():
        (a, b), (c, d) = before.execute(span, (code,)).fetchone(), db.execute(span, (code,)).fetchone()
        at = collections.defaultdict(list)
        for id, text in db.execute("SELECT id, text FROM block WHERE id BETWEEN ? AND ?", (c, d)):
            at[text].append(id - c)
        now = shift = 0
        for id, text in before.execute("SELECT id, text FROM block WHERE id BETWEEN ? AND ?", (a, b)).fetchall():
            places = at.get(text, ())
            i = bisect.bisect_left(places, now)
            if i < len(places) and places[i] - now < 5000:
                now = places[i] + 1
                if now - 1 - (id - a) != shift or id == a:
                    shift = now - 1 - (id - a)
                    db.execute("INSERT INTO moved VALUES(?,?,?)", (code, id - a, shift))


def collection(src, number):
    """The bytes of the top-level collection that begins with this number, as "02   Bhagavad-gītā As It Is"."""
    with open(src, "rb") as f:
        m = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
        marks = [g.start() for g in re.finditer(rb"\\pard \\s1 ", m)] + [len(m)]
        found = [k for k, p in enumerate(marks[:-1]) if flatten(next(paragraphs(m[p:p + 2000]))[1])[0].startswith(number + "  ")]
        assert len(found) == 1, f"collection {number} found {len(found)} times"
        first = 0 if number == "00" else found[0]  # the title page and the contents come before it
        return m[marks[first]:marks[found[0] + 1]]


def volume(src, i):
    """Read one of the collections of books: 0-2 are the first BOOKS, 3 is the collection of small books."""
    out = Converter()
    data = collection(src, f"{i + 2:02}")
    if i < len(BOOKS):
        out.start_book(BOOKS[i])
    small = iter(SMALL)
    for style, runs in paragraphs(data):
        if style == 386 and i == len(BOOKS):  # a book title
            if flatten(runs, hidden=True)[0].strip():
                out.start_book(next(small))
        elif out.books:
            out.add(style, runs)
    out.finish()
    assert i < len(BOOKS) or next(small, None) is None, f"found only {len(out.books)} small books"
    if out.kept:
        print("two-line headings kept whole:", dict(out.kept))
    return out.books, out.unknown, out.odd


# How the captions of the 1972 edition's plates begin in the export; some plates have theirs in the picture.
PLATES = {"1-04": "Śrīla Bhaktisiddhānta", "1-05": "Śrīla Gaura Kiśora", "1-06": "Śrīla Bhaktivinode", "1-07": "Lord Śrī Kṛṣṇa Caitanya",
          "1-12": "Vyāsadeva meditating", "1-13": "After respectfully", "1-14": "Lord Śrī Kṛṣṇa appeared",
          "1-15": "Lord Śrī Kṛṣṇa, the Personality", "1-17": "Without knowing",
          **{f"2-{i:02}": f"PLATE {n}" for i, n in enumerate("ONE TWO THREE FOUR FIVE SIX SEVEN EIGHT NINE TEN ELEVEN THIRTEEN FOURTEEN".split(), 4)}}


def plates(src, folder):
    """A chapter with the pictures of the 1972 First Canto, saved by pictures.py."""
    files = sorted(p.name for p in pathlib.Path(folder).glob("[12]-*") if "page" not in p.name and "Jacket" not in p.name)
    if not files:
        return None
    lines = []
    with open(src, "rb") as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as m:
        for mark, before, after in ((b"and foremost scholar and devotee", 1500, 6000), (b"PLATE ONE", 500, 30000)):
            at = m.rfind(mark)
            data = m[m.find(b"\\pard", at - before):at + after]
            lines += [flatten(runs, hidden=True)[0].strip() for _, runs in paragraphs(data)]
    blocks = []
    for name in files:
        if name[:2] not in {b[2][:2] for b in blocks if b[1] == "picture"}:
            title = {"1": "Part One: Chapters 1–7", "2": "Part Two: Chapters 8–12"}[name[0]]
            blocks.append((None, "subheading", title, []))
        blocks.append((None, "picture", name, []))
        start = PLATES.get(name[:4])
        if not start:
            continue
        i = next(i for i, line in enumerate(lines) if line == start or not start.startswith("PLATE") and line.startswith(start))
        if start.startswith("PLATE"):
            end = next(j for j in range(i + 1, len(lines)) if re.match(r"PLATE |Plate \d+ [Mm]issing|\(Part", lines[j]))
            blocks += [(None, "para", line, []) for line in lines[i + 1:end] if line]
        else:
            blocks.append((None, "para", re.sub(r"\s*\n\s*", " ", lines[i]), []))
    return {"part": "Pictures", "number": None, "name": "Plates from the 1972 Edition", "blocks": blocks}


def main(src, dst, old=None, pictures=pathlib.Path(__file__).parent.parent / "pictures"):
    with multiprocessing.Pool() as pool:
        rest = pool.starmap_async(archive, [(src, n) for n, *_ in ARCHIVE], chunksize=1)
        volumes = pool.starmap(volume, [(src, i) for i in range(len(BOOKS) + 1)], chunksize=1)
        books = [book for v in volumes for book in v[0]]
        rest = [book for v in rest.get() for book in v[0]]
        texts = [b[2] for _, chapters in books + rest for ch in chapters for b in ch["blocks"]]
        spellings = dict(zip(texts, pool.map(english, texts, chunksize=5000)))
    gallery = plates(src, pathlib.Path(pictures) / "Srimad-Bhagavatam 1972")
    if gallery:
        books[1][1].append(gallery)
        add_covers(rest, pictures)
    unknown, odd = (sum((v[k] for v in volumes), collections.Counter()) for k in (1, 2))
    db = sqlite3.connect(dst)
    db.executescript("""
        DROP TABLE IF EXISTS link; DROP TABLE IF EXISTS moved;
        DROP TABLE IF EXISTS book; DROP TABLE IF EXISTS chapter; DROP TABLE IF EXISTS block; DROP TABLE IF EXISTS search;
        CREATE TABLE book(id INTEGER PRIMARY KEY, code TEXT, title TEXT, subtitle TEXT, shelf TEXT);
        CREATE TABLE chapter(id INTEGER PRIMARY KEY, book INTEGER, part TEXT, number INTEGER, name TEXT,
                             first INTEGER, last INTEGER);  -- its range of block ids
        CREATE TABLE block(id INTEGER PRIMARY KEY, ref TEXT, kind TEXT, text TEXT, spans TEXT);
        CREATE TABLE link(block INTEGER PRIMARY KEY, target INTEGER);  -- lines of the tables of contents
        CREATE VIRTUAL TABLE search USING fts5(text, english, content='', tokenize="unicode61 remove_diacritics 2");
    """)
    row = 0
    for b, (book, chapters) in enumerate(books + rest, 1):
        db.execute("INSERT INTO book VALUES(?,?,?,?,?)", (b, *book))
        for ch in chapters:
            if ch["name"] == book[1] and ch["number"] is None and len(chapters) > 1:
                named = ch["blocks"][0][2] if ch["blocks"] and ch["blocks"][0][1] == "heading" else "Front matter"
                ch["name"] = "Contents" if any(b[1] == "link" for b in ch["blocks"]) else named
            if ch["blocks"] and ch["blocks"][0][1] != "heading":
                ch["blocks"].insert(0, (None, "heading", ch["name"], []))
        chapters = [ch for ch in chapters if ch["blocks"]]
        links, starts = targets(chapters), []
        for ch in chapters:
            starts.append(row + 1)
            first = row + 1
            for ref, kind, text, spans in ch["blocks"]:
                row += 1
                db.execute("INSERT INTO block VALUES(?,?,?,?,?)",
                           (row, ref, kind, text, " ".join(str(n) for s in spans for n in s)))
                # The name of a lecture or letter is often all one remembers of it.
                shown = kind not in SCRIPTS and kind not in ("number", "picture") and (kind != "heading" or b > len(books))
                if shown and ch["name"] != TRANSLATIONS and not (kind == "label" and plain(text) in NAMED):
                    db.execute("INSERT INTO search(rowid,text,english) VALUES(?,?,?)", (row, text, spellings.get(text) or english(text)))
            db.execute("INSERT INTO chapter(book,part,number,name,first,last) VALUES(?,?,?,?,?,?)",
                       (b, ch["part"], ch["number"], ch["name"], first, row))
        db.executemany("INSERT INTO link VALUES(?,?)", ((starts[c] + i, starts[x] + y) for (c, i), (x, y) in links.items()))
    db.execute("CREATE INDEX block_ref ON block(ref) WHERE ref IS NOT NULL")
    db.execute("CREATE INDEX block_kind ON block(kind)")
    db.execute("INSERT INTO search(search) VALUES('optimize')")
    index_verses(db)
    db.execute(f"PRAGMA user_version={EDITION}")
    if old:
        moved(old, db)
    db.commit()
    db.execute("VACUUM")

    for r in db.execute("""SELECT k.code, k.title, count(*), sum(last-first+1),
            (SELECT count(DISTINCT ref) FROM block WHERE id BETWEEN min(c.first) AND max(c.last))
            FROM book k JOIN chapter c ON c.book=k.id GROUP BY k.id"""):
        print("%-5s %-50s chapters=%d blocks=%d verses=%d" % r)
    print("kinds:", dict(db.execute("SELECT kind,count(*) FROM block GROUP BY kind")))
    print("lines of contents:", db.execute("SELECT count(*) FROM block WHERE kind='link'").fetchone()[0],
          "that lead somewhere:", db.execute("SELECT count(*) FROM link").fetchone()[0])
    print("unmapped styles:", dict(unknown), "\nunusual characters:", dict(odd))


if __name__ == "__main__":
    main(*sys.argv[1:])
