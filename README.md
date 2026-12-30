# VedaBase for Mac

Wraps the Windows Bhaktivedanta VedaBase in a `VedaBase.app` with Wine inside, shipped as a `.dmg`. Download it from Releases.

## Build

1. Put the Windows installer files in `source/`.
2. Unpack [Wine for macOS](https://github.com/Gcenx/macOS_Wine_builds) (built with wine-devel 11.23) into `build/wine/`.
3. Install VedaBase into a Windows 7 Wine prefix at `build/prefix`, with the files at the root of `C:`.
4. Run `bash package.sh`. The result is `dist/VedaBase.dmg`.

`launcher.sh` is the app's entry point: on first start it copies the prefix to `~/Library/Application Support/VedaBase`.
