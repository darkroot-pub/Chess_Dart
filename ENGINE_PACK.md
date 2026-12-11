# External Stockfish engine pack

The APK used to bundle the Stockfish engine (`lib/arm64-v8a/libstockfish.so`
from the `stockfish` pub plugin — engine code plus the NNUE networks embedded
in it). That single library was most of the APK size. It is now downloaded
**after install**, so the APK stays small and the engine (~tens of MB,
downloaded and verified once) lives in the app's private storage.

## How the app uses it

- **First launch** (supported device, no pack installed): the splash screen
  shows the download screen (`lib/screens/download/engine_download_screen.dart`).
  The user can download now or tap **Continue without engine** — online play,
  tournaments and puzzles still work; vs-AI, analysis and hints need the pack.
  The screen reappears on later launches until the pack is installed.
- **Settings ▸ Offline engine** (`_EnginePackTile` in
  `lib/screens/settings/settings_screen.dart`): shows installed
  version/size and opens the same screen to **download, update or remove**
  the pack.
- **In a vs-AI game** with no pack, the error bar offers **Download engine**
  instead of a pointless retry, then retries automatically.
- `EnginePackService` (`lib/services/engine_pack/engine_pack_service.dart`)
  fetches `manifest.json` from the GitHub release, downloads the `.so` for
  the device ABI with progress + cancel, verifies **size and SHA-256**, and
  only then installs it under `getApplicationSupportDirectory()/engine/`.
  (Never shared/`/sdcard` storage — Android will not load native code from
  there.) Installed version/hash/size are kept in shared preferences.
- `EngineService` loads that file by absolute path via FFI
  (`lib/services/stockfish_service/engine_service.dart`, bridge adapted from
  the `stockfish` package: `stockfish_init`/`stockfish_main`/
  `stockfish_stdin_write`/`stockfish_stdout_read`, with the engine loop and
  stdout polling in isolates). If a bundled `libstockfish.so` is ever present
  (local dev builds), it is used as a fallback.
- **Updates:** if `manifest.json` has a higher `version` than the installed
  pack, the download screen offers an update. Bump the pack version (below)
  to ship a new engine.

Published for **arm64-v8a** (modern phones) and **armeabi-v7a** (old 32-bit
phones), both Android 6+ (API 23; the app's `minSdk` is 23). There is
deliberately **no x86_64/emulator build and no iOS build** — the manifest's
`engines` map keys the download by the device ABI (`Abi.androidArm64` /
`Abi.androidArm`), and unsupported devices are told so on the download screen.

## Publishing a new engine pack (maintainer)

1. Push your app changes to `main` as usual (the normal APK workflow builds
   the slim APK — no engine inside). That is the only APK build.
2. GitHub ▸ **Actions ▸ DarkChess engine pack ▸ Run workflow**:
   - `version`: integer for the new pack (start at `1`, then `2`, …). This
     becomes release tag `engine-v<version>`, which is the URL the app
     downloads from by default.
   - `stockfish_version`: the pub.dev `stockfish` package version to build
     (default `1.8.1`).
3. The workflow (`.github/workflows/engine-pack.yml`) does **not** build the
   app again. It downloads the stockfish package archive directly from pub.dev
   (the real source), compiles only `libstockfish.so` with the Android
   NDK/CMake using the package's own `android/CMakeLists.txt` (which also
   downloads the NNUE networks it embeds), strips it, writes `manifest.json`
   (SHA-256 + size from the actual file), and publishes both as assets of the
   `engine-v<N>` GitHub Release. Re-running with the same version replaces
   the release assets.
4. Verify the release has **all three** assets:
   `libstockfish-arm64-v8a.so`, `libstockfish-armeabi-v7a.so` and
   `manifest.json` (manifest uploaded last, so downloads never see a
   half-updated pair).
5. Test a fresh install: first launch shows the download screen, the engine
   downloads, verifies, and vs-AI works offline afterwards.

⚠️ Ship order matters: publish the engine-pack release **before** (or with)
distributing an APK that expects it, otherwise first-launch downloads fail
with HTTP 404 (the user can still skip and retry from Settings later).

## Configuration

Defaults point at `darkroot-pub/Chess_Dart` release `engine-v1`. Override at
build time without code changes:

```
flutter build apk --release \
  --dart-define=ENGINE_PACK_TAG=engine-v2 \
  # or a full mirror URL:
  --dart-define=ENGINE_PACK_BASE_URL=https://example.com/engine-v2
```

## Troubleshooting

- **"Downloaded engine failed its checksum check"** — truncated/corrupted
  download (or a release asset was replaced without updating
  `manifest.json`). Download again; if it persists, re-run the engine-pack
  workflow for that version so file + manifest are regenerated together.
- **Engine downloaded but "could not start"** — the `.so` does not match the
  device ABI/OS (x86 emulators and iOS are unsupported by design), or it was
  built for a newer Android API. Check logcat for `Engine init failed`.
- **Remove a broken pack:** Settings ▸ Offline engine ▸ Remove downloaded
  engine, then download again.
- **Size saving:** the workflow's summary prints the `.so` byte size — that
  is removed from every APK, minus the one-time download on the device.
