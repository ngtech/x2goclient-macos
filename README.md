# X2Go Client for macOS (Apple Silicon / macOS 26+)

Standalone, patched macOS `arm64` build of **X2Go Client (`4.1.2.4`)** with **native `nxproxy`/`nxcomp` (`3.5.99.27`)**, built with Homebrew and packaged as a self-contained `.dmg`.

## What This Repository Fixes

The last official macOS X2Go Client binary (`4.1.2.2`, February 2020) is Intel-only and fails on modern macOS (Sequoia / Tahoe / macOS 26+) due to multiple compatibility bugs. This fork applies:

1. **X2Go Bug #1639 — Port `65536` / `Error binding localhost` (`src/onmainwindow.cpp`)**
   - Replaces the broken `QTcpSocket::connectToHost()` check in `ONMainWindow::isServerRunning(int port)` with direct BSD `socket()` + `bind()` checks on `127.0.0.1` and `::1` (`IPV6_V6ONLY`) without `SO_REUSEADDR`.
   - Rejects invalid port numbers (`<= 0` or `> 65535`).
2. **macOS 26.4+ XQuartz `/var/run/com.apple.launchd.../org.xquartz` socket parsing (`patches/nx-libs-macos-var-run-display.patch`)**
   - Patches `nxcomp/src/Loop.cpp` and `nxcomp/src/Auth.cpp` in `ArcticaProject/nx-libs` (`3.5.99.27`) to recognize `/var/run/com.apple.launchd` and `/private/var/run/com.apple.launchd` as local launchd Unix domain sockets instead of attempting DNS lookup.
   - Fixes a libc++ `::bind` overload ambiguity in `Loop.cpp` for modern Clang.
3. **macOS Local Network & Bundle Metadata (`res/osxbundle/Info.plist`)**
   - Adds `CFBundleIdentifier` (`org.x2go.x2goclient`), `CFBundleName` (`X2Go Client`), `NSHighResolutionCapable` (`true`), and `NSLocalNetworkUsageDescription` so macOS properly prompts for Local Network access when connecting to LAN servers.
4. **XQuartz tool discovery (`src/onmainwindow.cpp`)**
   - Includes `/opt/X11/bin` in the macOS `PATH` passed to `nxproxy` so `xauth` is found cleanly.
5. **Native Apple Silicon (`arm64`) & Self-Contained Packaging (`scripts/build-macos-dmg.sh`)**
   - Compiles `nxcomp`, `nxproxy`, and `x2goclient` natively for `arm64`.
   - Bundles Qt frameworks and all non-system dylibs into `x2goclient.app/Contents/Frameworks` using `macdeployqt` and `dylibbundler`.
   - Audits all Mach-O binaries with `otool -L` to ensure zero references to `/opt/homebrew`, `/opt/local`, `/usr/local`, or build directories.
   - Ad-hoc codesigns the bundle and packages `dist/X2GoClient-<version>-macos-arm64.dmg`.

## Runtime Requirements

The resulting `.dmg` / `.app` is **standalone** (does not require Homebrew or MacPorts to run). The only external runtime requirement is:

- **[XQuartz](https://www.xquartz.org/)** installed on the Mac.

> **Note:** Because the app is ad-hoc signed, on first launch macOS may prompt you to allow it in **System Settings → Privacy & Security → Open Anyway**, or run:
> ```bash
> xattr -dr com.apple.quarantine /Applications/x2goclient.app
> ```

## Install via Homebrew

```bash
brew tap ngtech/tap
brew trust --tap ngtech/tap   # Required on Homebrew 7+
brew install --cask ngtech/tap/x2goclient
```

XQuartz is installed automatically as a cask dependency. See the note above if macOS Gatekeeper prompts on first launch.

## Building the DMG

### Build Dependencies (Homebrew)

```bash
brew install qt@5 libssh libx11 libxpm openssl@3 jpeg-turbo libpng autoconf automake libtool pkgconf dylibbundler
```

### Build Command

```bash
./scripts/build-macos-dmg.sh
```

Output:
- `build/x2goclient/x2goclient.app`
- `dist/X2GoClient-4.1.2.4-macos-arm64.dmg`

## Upstream Sources

- **X2Go Client:** `git://code.x2go.org/x2goclient.git` (`4.1.2.4`)
- **nx-libs (`nxcomp` / `nxproxy`):** https://github.com/ArcticaProject/nx-libs (tag `3.5.99.27`)
