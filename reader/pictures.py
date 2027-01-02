"""Save the pictures inside a VedaBase 2003 .nfo, most of which Folio's RTF export leaves out.

Usage: python3 -I reader/pictures.py "Bhaktivedanta Vedabase 2003.nfo" pictures
The pictures are BBT's, so they stay out of the repository.
"""
import mmap, pathlib, struct, subprocess, sys

PAGE = 4096
SB, OTHER, MAGAZINE = "Srimad-Bhagavatam 1972", "Covers and portraits", "Sajjana-tosani 1955"
# By the page they start on.
NAMES = {
    121604: (MAGAZINE, "Sajjana-tosani 1955, cover"),
    121620: (MAGAZINE, "Sajjana-tosani 1955, pages 1"),
    121664: (MAGAZINE, "Sajjana-tosani 1955, pages 2"),
    102212: (OTHER, "Acceptance of Sannyasa"),
    154153: (OTHER, "Back to Godhead 1944-1960"),
    137267: (OTHER, "Coming Back"),
    87351: (OTHER, "Consciousness, the Missing Link"),
    104840: (OTHER, "Lord Caitanya"),
    156540: (OTHER, "Origins"),
    156740: (OTHER, "Recipe photo"),
    137825: (OTHER, "Srila Prabhupada (Bhagavad-gita 1972)"),
    148538: (OTHER, "The Krishna Consciousness Movement Is Authorized"),
    146629: (OTHER, "Vedic Cosmography and Astronomy"),
    100490: (OTHER, "Vedic Cosmography and Astronomy (cropped)"),
    139321: (SB, "1-00 Cover"),
    139463: (SB, "1-01 Jacket"),
    139546: (SB, "1-02 Copyright page"),
    139567: (SB, "1-03 Srila Prabhupada"),
    138236: (SB, "1-04 Bhaktisiddhanta Sarasvati"),
    138965: (SB, "1-05 Gaura Kisora"),
    138588: (SB, "1-06 Bhaktivinode"),
    139668: (SB, "1-07 Panca-tattva"),
    139728: (SB, "1-08 Plate 1, the snake"),
    139838: (SB, "1-09 Plate 2, the Kazi"),
    139946: (SB, "1-10 Plate 3, Sudarsana-cakra"),
    140064: (SB, "1-11 Plate 4, Jagannatha"),
    140139: (SB, "1-12 Vyasadeva meditating"),
    140188: (SB, "1-13 Suta and the sages"),
    140254: (SB, "1-14 Vasudeva and Devaki"),
    140301: (SB, "1-15 Krsna and Balarama"),
    140372: (SB, "1-16 Plate 5, Krsna and the cows"),
    140475: (SB, "1-17 The bird cage"),
    140553: (SB, "2-00 Cover"),
    140626: (SB, "2-01 Jacket"),
    140680: (SB, "2-02 Copyright page"),
    140696: (SB, "2-03 Srila Prabhupada"),
    140533: (SB, "2-04 Plate 1, Pariksit in the womb"),
    140766: (SB, "2-05 Plate 2, Queen Kunti"),
    140805: (SB, "2-06 Plate 3, Mother Yasoda"),
    140834: (SB, "2-07 Plate 4, Bhismadeva"),
    140872: (SB, "2-08 Plate 5, Bhismadeva and the Lord"),
    140899: (SB, "2-09 Plate 6, Arjuna's chariot"),
    140929: (SB, "2-10 Plate 7, the chariot wheel"),
    140958: (SB, "2-11 Plate 8, the gopis"),
    140989: (SB, "2-12 Plate 9, searching for Krsna"),
    141025: (SB, "2-13 Plate 10, the sacrifice"),
    141065: (SB, "2-14 Plate 11, leaving Hastinapura"),
    141119: (SB, "2-15 Plate 13, entering Dvaraka"),
    141160: (SB, "2-16 Plate 14, the palaces"),
    141185: (SB, "2-17 Dvaraka today"),
}


def pieces(nfo, page, slot=0):
    """A long item is a chain of pieces. Each page lists where its items start, last in the page first."""
    while True:
        b = nfo[page * PAGE:(page + 1) * PAGE]
        starts = struct.unpack_from(f"<{slot + 1}H", b, 20)
        at, end = starts[slot] & 0xFFF, starts[slot - 1] & 0xFFF if slot else PAGE
        more = starts[slot] & 0x4000
        if starts[slot] & 0x2000:
            at += 6  # link to the piece before
        if more:
            page, slot = struct.unpack_from("<IH", b, at)
            at += 6
        yield b[at:end]
        if not more:
            return


def bitmap(data):
    """A Windows bitmap file from the bare bitmap Folio stores."""
    header = struct.unpack_from("<I", data)[0]
    if header == 12:
        bits, used, entry = struct.unpack_from("<H", data, 10)[0], 0, 3
    else:
        bits, used, entry = struct.unpack_from("<H", data, 14)[0], struct.unpack_from("<I", data, 32)[0], 4
    colours = (used or 1 << bits if bits <= 8 else 0) * entry
    return b"BM" + struct.pack("<IHHI", 14 + len(data), 0, 0, 14 + header + colours) + data


def main(src, dst):
    count = 0
    with open(src, "rb") as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as nfo:
        for page in range(1, len(nfo) // PAGE):
            at = page * PAGE
            if nfo[at] != 6 or nfo[at + 16:at + 18] != b"\1\0" or nfo[at + 21] & 0x20:
                continue  # a picture starts alone on its page
            start = nfo[at + 28:at + 32]
            jpeg = start.startswith(b"\xff\xd8\xff")
            if not jpeg and start not in (b"\1\0\x0c\0", b"\1\0\x28\0"):
                continue
            folder, name = NAMES.get(page, ("Unnamed", str(page)))
            data = b"".join(pieces(nfo, page))
            path = pathlib.Path(dst, folder, name + (".jpg" if jpeg else ".bmp"))
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data if jpeg else bitmap(data[2:]))
            if not jpeg:
                subprocess.run(["sips", "-s", "format", "png", path, "--out", path.with_suffix(".png")], check=True, capture_output=True)
                path.unlink()
            count += 1
    print(count, "pictures")


if __name__ == "__main__":
    main(*sys.argv[1:])
