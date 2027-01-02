# VedaBase for Mac

Wraps the Windows Bhaktivedanta VedaBase in a `VedaBase.app` with Wine inside, shipped as a `.dmg`. Download it from Releases.

## Build

1. Put the Windows installer files in `source/`.
2. Unpack [Wine for macOS](https://github.com/Gcenx/macOS_Wine_builds) (built with wine-devel 11.23) into `build/wine/`.
3. Install VedaBase into a Windows 7 Wine prefix at `build/prefix`, with the files at the root of `C:`.
4. Run `bash package.sh`. The result is `dist/VedaBase.dmg`.

`launcher.sh` is the app's entry point: on first start it copies the prefix to `~/Library/Application Support/VedaBase`.

## Release with GitHub Actions

Push a tag such as `v2` and `.github/workflows/dmg.yml` builds the `.dmg` and publishes it. It takes Wine and the installed VedaBase from the `v1` release, so keep that release. Run the workflow by hand to get a test build without publishing.
