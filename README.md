# Deluge macOS app

This is a native-feeling macOS `.app` built from the current Deluge `develop`
source, not a web wrapper and not Vertex. It uses Deluge's GTK3 UI with the
existing `menubar_osx.py` integration, adapted to modern `gtk-mac-integration`
through a small compatibility shim.

## Layout

- `deluge-src/` — current Deluge source (`develop` branch)
- `runtime/gtkosx_application.py` — compatibility shim for modern GI-based gtk-mac-integration
- `runtime/deluge_launcher.c` — native launcher that embeds Python while keeping the `Deluge.app` bundle identity
- `build-app.sh` — rebuilds `dist/Deluge.app`
- `sign-app.sh` — signs every bundled Mach-O file, then seals the app
- `package-dmg.sh` — signs a staging copy and builds the DMG-only release artifact
- `patch-minos.py` — lowers the Info.plist and Mach-O deployment target to macOS 15.0
- `dist/Deluge-macOS-arm64.dmg` / `dist/Deluge-macOS-x86_64.dmg` — release artifacts
- `dist/SHA256SUMS` — checksums for the release artifacts

## Build-time prerequisites

These are only needed to **rebuild** the app. The released DMGs bundle the
runtime, so the target Mac needs neither Homebrew nor Xcode.

Homebrew dependencies:

```sh
brew install python@3.15 pygobject3 gtk+3 gtk-mac-integration \
  libtorrent-rasterbar adwaita-icon-theme gettext dylibbundler
```

Xcode command line tools are also required:

```sh
xcode-select --install
```

## Build

The default deployment target is macOS 15.0. `patch-minos.py` rewrites both
`Info.plist` and the bundled Mach-O load commands, so the built app runs on
Sequoia 15.x. Override only if you intentionally need a different minimum:

```sh
cd "deluge-macos"
MACOSX_MIN=15.0 ./build-app.sh
```

For an Intel build from this Apple Silicon Mac, install an x86_64 Homebrew
under Rosetta, then:

```sh
cd "deluge-macos"
BREW_PREFIX=/path/to/intel/homebrew arch -x86_64 zsh ./build-app.sh ~/deluge-x86/Deluge.app
DMG="$PWD/dist/Deluge-macOS-x86_64.dmg" ./package-dmg.sh ~/deluge-x86/Deluge.app
```

The build script creates a bundled Python venv, installs the cloned Deluge
source into it, builds the built-in plugin eggs, copies the Deluge source into
the bundle for GPL compliance, bundles the Homebrew Python/GTK/libtorrent
runtime into `Contents/Frameworks`, compiles the native launcher, writes an
`Info.plist` with `.torrent` and `magnet:` handlers, and ad-hoc signs the app.

Homebrew is only needed when building. The resulting app does not use
`/opt/homebrew` on the target machine. ARM64 and x86_64 builds are separate:
build the x86_64 app with an Intel Homebrew under Rosetta and pass its prefix
as `BREW_PREFIX`.

## Run

```sh
open -a dist/Deluge.app
```

You can also pass torrent files, URLs, or magnet links:

```sh
open -a dist/Deluge.app some.torrent
open "magnet:?xt=urn:btih:..."
```

The app starts in standalone mode by default, meaning the torrent engine runs
inside the app. Its config is isolated at:

```
~/Library/Application Support/org.deluge.macos/deluge
```

Override that with `DELUGE_CONFIG_HOME` if needed.

Because macOS grants local-network access per app bundle, launch with
`open -a` or Finder. Running the executable directly from a shell can cause
remote daemon connections to fail with `No route to host`.

## Remote daemon

To use a remote daemon instead of the built-in standalone engine:

1. Open **Deluge → Preferences** (`Cmd+,`).
2. Select **Interface**.
3. Under **Application Mode**, choose **Thin Client** and restart.
4. Open **Deluge → Connection Manager** (`Cmd+M`).
5. Click **Add** and enter the remote host, port `58846`, username and password.
6. Select the host and click **Connect**.

The remote daemon must be Deluge 2.x-compatible; Deluge 2.x clients cannot
talk to Deluge 1.x daemons. Credentials come from the daemon's `auth` file,
usually `~/.config/deluge/auth` on the daemon machine, with entries like:

```text
username:password:10
```

An existing client's saved hosts are stored in:

```text
~/.config/deluge/hostlist.conf
```

They can be copied into the app's isolated config if you do not want to
retype them. To avoid exposing port `58846` publicly, use an SSH tunnel:

```sh
ssh -L 58846:127.0.0.1:58846 user@remote-host
```

Then connect to `127.0.0.1:58846`.

## Plugins

The daemon only reports which plugins are enabled; Deluge 2.x does not
download GTK UI plugin code from the daemon. For a thin client, the matching
UI plugin components must also exist locally. This app bundles all current
built-in plugin eggs and enables the ones the connected daemon reports.

If the working client already has saved plugin state, copy the `enabled_plugins`
list from its `gtk3ui.conf` into:

```text
~/Library/Application Support/org.deluge.macos/deluge/gtk3ui.conf
```

Core-only plugins such as `ltConfig` have no GTK menu item and are expected to
remain daemon-side only.

## Test bundle

A distributable test bundle is created at:

```text
dist/Deluge-macOS-arm64.dmg
dist/Deluge-macOS-x86_64.dmg
```

Create the ARM64 DMG with:

```sh
./package-dmg.sh
```

Create the x86_64 DMG from the Intel build with:

```sh
DMG="$PWD/dist/Deluge-macOS-x86_64.dmg" ./package-dmg.sh /path/to/x86_64/Deluge.app
```

Each DMG contains only `Deluge.app`. Use the DMG matching the target Mac and
macOS 15.0 or newer (verified on Sequoia 15.x). Python, GTK, GObject
introspection, and libtorrent are bundled, so the target machine does not need
Homebrew. No saved hosts or passwords are included.

Verify a downloaded artifact from this checkout with:

```sh
shasum -a 256 -c dist/SHA256SUMS
```

The app is ad-hoc signed. On another Mac, Gatekeeper may require Control-click
→ Open, or the app must be re-signed with a local ad-hoc identity.

## Automatic upstream release builds

GitHub Actions workflows keep this repo in sync with upstream releases:

- `.github/workflows/check-upstream.yml` polls `deluge-torrent/deluge` on the
  first of each month. When the latest upstream tag has no matching
  `macos-<tag>` release here, it triggers the build workflow.
- `.github/workflows/build-release.yml` builds ARM64 on `macos-15` and x86_64
  on `macos-15-intel`, applies `patches/libtorrent-2.1-compat.patch` when the
  source does not already contain the fix, packages both DMGs, and publishes
  them with `SHA256SUMS` under a release named `macos-<tag>`.
- `.github/workflows/keepalive.yml` runs weekly and creates an empty commit
  only when the previous keepalive commit is more than 45 days old. This keeps
  GitHub from disabling the scheduled release check after 60 days of inactivity.

The Intel leg pins `homebrew/core` to `a266bdb1` (2026-08-27) through
`scripts/install-brew-deps.sh`. Homebrew 7 no longer publishes new Intel macOS
bottles, but that commit still has x86_64 Sequoia bottles on the CDN. It uses
Python 3.14; the ARM64 leg continues to use current Homebrew formulas and
Python 3.15. The source patch from the local PR branch is applied to either
tag automatically.

You can also start a build manually from the Actions tab with
`workflow_dispatch` by supplying an upstream tag.

## Notes

- This is ad-hoc signed for local use. It is not notarized, so distributing it
  to other machines will require a Developer ID signature and notarization.
- Runtime GTK/libtorrent libraries are copied into the app and rewritten to
  `@executable_path`, so target machines do not need Homebrew.
- The native launcher embeds Python instead of executing Homebrew's
  `Python.app` helper. This keeps macOS showing the Deluge application menu
  (not a Python menu) and attributes local-network permission to `Deluge.app`.
  It also sets `PYTHONDONTWRITEBYTECODE=1` so Python cannot invalidate the
  code signature by writing `__pycache__` files into the bundle.
- `sign-app.sh` signs loose `.so`/`.dylib` files as well as nested bundles.
  `codesign --deep` alone does not re-sign extension modules after their
  dependency paths are rewritten, which macOS kills at `dlopen` time.
- `deluge-src/` includes small compatibility patches for libtorrent 2.1.x:
  removed session settings and renamed encryption-level enums are handled
  gracefully while keeping compatibility with older libtorrent releases.
- Deluge is GPL-3.0-or-later; the bundle includes `DELUGE-LICENSE.txt` and a
  source copy under `Contents/Resources/source/`.
