# VedaBase for Mac

Two apps, both in [Releases](https://github.com/dhruvkrishnavaid/vedabase-mac/releases):

- **VedaBase**: the Windows Bhaktivedanta VedaBase in a `VedaBase.app` with Wine inside.
- **VedaBase Reader**: a native reader for Apple Silicon Macs with macOS 15 or later. It comes without books and asks for your library.

## VedaBase Reader

### Make a library

The books are the Bhaktivedanta Book Trust's, so they aren't here. You need your own copy of VedaBase 2003, and Xcode.

1. In VedaBase, export the whole infobase as RTF to `C:`, then save it as `source/export.rtf`. Copy VedaBase's `Fonts` folder to `source/Fonts`.
2. Optional, for the plates of the 1972 *Śrīmad-Bhāgavatam*: `python3 -I reader/pictures.py "Bhaktivedanta Vedabase 2003.nfo" pictures`
3. `cd reader && python3 -I convert.py ../source/export.rtf library.db`
4. Optional: put covers in `reader/covers`, named by book code (`Bg.jpg`).
5. `bash build.sh`

This makes `reader/build/VedaBase Library`, the folder the app asks for, and `reader/build/VedaBase Reader.app` with the same books already inside.

### Build the dmg

`bash reader/package.sh` makes `dist/VedaBase-Reader.dmg` without books. Add `--with-books` for a copy of your own with them inside.

## VedaBase with Wine

1. Put the Windows installer files in `source/`.
2. Unpack [Wine for macOS](https://github.com/Gcenx/macOS_Wine_builds) (built with wine-devel 11.23) into `build/wine/`.
3. Install VedaBase into a Windows 7 Wine prefix at `build/prefix`, with the files at the root of `C:`.
4. Run `bash package.sh`. The result is `dist/VedaBase.dmg`.

`launcher.sh` is the app's entry point: on first start it copies the prefix to `~/Library/Application Support/VedaBase`.

## Release with GitHub Actions

Push a tag such as `v2` and `.github/workflows/dmg.yml` builds both dmgs and publishes them, with the text in `release-notes.md`. VedaBase takes Wine and the installed VedaBase from the `v1` release, so keep that release. Run the workflow by hand to get a test build without publishing.
