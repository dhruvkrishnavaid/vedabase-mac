# VedaBase for Mac

A native Mac app for reading Bhaktivedanta VedaBase, for Apple Silicon and macOS 15 or later. Download it from [Releases](https://github.com/dhruvkrishnavaid/vedabase-mac/releases).

Version 2 takes over from version 1, which ran the Windows VedaBase in Wine. It has the 38 books and the rest of the archive: lectures and conversations, letters, Back to Godhead, the Vyāsa-pūjā books, the writings of past ācāryas and more, with the tables, contents pages and pictures of the original. Readers can bookmark, highlight and add notes, and click a reference such as "Bg. 4.34" to open the verse.

The library includes the original's database of Śrīla Prabhupāda's disciples: some 4,700 people's names, with the place and date of their initiation. Keep that in mind before giving it to anyone. The original's sound recordings were never part of it; only their labels are.

Releases have the whole library inside. The text, covers and pictures are the Bhaktivedanta Book Trust's, so they are not in git, and this repository stays private unless the BBT agrees to a public release. The program's own licence (in the library, under About the VedaBase) doesn't allow passing on copies or changed versions.

## Make a library

You need your own copy of VedaBase 2003, and Xcode.

1. In VedaBase, export the whole infobase as RTF to `C:`, then save it as `source/export.rtf`. Copy VedaBase's `Fonts` folder to `source/Fonts`.
2. Optional, for the plates of the 1972 *Śrīmad-Bhāgavatam* and the other pictures (six more are in the RTF itself; save them in `pictures/Exported by Folio` under the names in `PICTURES` in `convert.py`): `python3 -I reader/pictures.py "Bhaktivedanta Vedabase 2003.nfo" pictures`
3. `cd reader && python3 -I convert.py ../source/export.rtf library.db`. When paragraphs were added or taken out since the last release, count up `EDITION` in `convert.py` and add the released `library.db` under another name as a third argument, so that readers keep their places.
4. Optional: put covers in `reader/covers`, named by book code (`Bg.jpg`).
5. `bash build.sh`

This makes `reader/build/VedaBase Library`, the folder the app asks for, and `reader/build/VedaBase.app` with the same books already inside.

## Build the dmg

`VERSION=2.2 bash reader/package.sh --with-books` makes `dist/VedaBase-2.2-with-books.dmg`. Without `--with-books` the app comes empty and asks for a library folder.

Push a tag such as `v2.2` and `.github/workflows/dmg.yml` builds the dmg with the library inside and publishes it, with the text in `release-notes.md`. Run the workflow by hand to test the build without publishing.

### Update the library

The workflow takes the library from the release named `library`. After making a new one:

```bash
ditto -c -k --keepParent "reader/build/VedaBase Library" VedaBase-Library.zip
gh release upload library VedaBase-Library.zip --clobber
```

## Version 1, with Wine

1. Put the Windows installer files in `source/`.
2. Unpack [Wine for macOS](https://github.com/Gcenx/macOS_Wine_builds) (built with wine-devel 11.23) into `build/wine/`.
3. Install VedaBase into a Windows 7 Wine prefix at `build/prefix`, with the files at the root of `C:`.
4. Run `bash package.sh`. The result is `dist/VedaBase.dmg`.

`launcher.sh` is the app's entry point: on first start it copies the prefix to `~/Library/Application Support/VedaBase`.
