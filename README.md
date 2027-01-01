# Halo 3

Native 64-bit port of Halo 3 for Linux, Windows, Android, and Apple Silicon Macs. The port builds the C++ game source with a clean-room Xbox 360 SDK replacement, converts `.map` files at load time, and renders with Metal on macOS and Vulkan on the other platforms.

> No game assets or Microsoft XDK files are included. Supply your own retail Xbox 360 Halo 3 disc (ISO or extracted folder with `default.xex` and `maps/`), plus an optional Halo 3: ODST Disc 2 ISO for the 13 multiplayer DLC maps.

## Installation

Download builds from the [Releases](https://github.com/summers-aaron/halo-3/releases) page, or install via [RecompLauncher](https://recomplauncher.com) (Easy Setup handles disc and ODST DLC import automatically).

| Platform | Package | Notes |
|---|---|---|
| Linux | `install-linux.sh` / AppImage / Flatpak / `.tar.gz` | Use `APPIMAGE_EXTRACT_AND_RUN=1` if FUSE is unavailable |
| Windows | `Halo3-Setup.msi` / `Halo3-Windows-Portable.zip` | Hold `Shift` at launch to reopen first-time setup |
| Android | `Halo3-Android-arm64.apk` | Import your retail disc from the in-app setup screen |
| macOS | [Halo 3.app](#macos-on-apple-silicon) | Apple Silicon, macOS 13+, Metal with Performance shaders |

Linux quick install (supports `--from-file PATH`, `--version TAG`, and `--uninstall`):

```bash
curl -fLO https://github.com/summers-aaron/halo-3/releases/latest/download/install-linux.sh && bash install-linux.sh
```

## Configuration & CLI

Settings save to `halo3.ini` (`~/.config/halo3/` on Linux, `%APPDATA%\Halo3\` on Windows, `~/Library/Application Support/Halo3/` on macOS, or alongside the executable in portable mode).

- `F1` (menus) / `Esc` (in-game): Settings
- `Home` / `` ` ``: Guide
- `F10` toggles Performance / Original shaders when both packs are supported

Linux and Windows launchers support the following options. Run with `--help` for the complete list.

| Flag | Description |
|---|---|
| `--iso PATH` / `--disc PATH` | Retail `.iso` or extracted disc directory (`HALO3_DISC`) |
| `--data PATH` | Saves, profiles, `dlc/`, and caches (`~/.local/share/halo3` or `%LOCALAPPDATA%\halo3`) |
| `--res WxH` | Render resolution |
| `--window-mode MODE` | `windowed`, `borderless`, or `fullscreen` |
| `--fps N` | Frame rate cap (30-240 or uncapped; simulation runs at 30 Hz) |
| `--players 1..4` / `--coop-4p` | Local split-screen and 4-player Campaign co-op |
| `--live URL` / `--lan` | Online server URL or System Link LAN |

## Building from Source

### Container Build

Uses `podman` or `docker` with a pinned Debian 11 / LLVM 22 / MinGW-w64 / Odin / AppImage / Flatpak / WiX toolchain. Pass `CLEAN=1` for a fresh build; run Linux and Windows targets sequentially.

```bash
./port/build/container/build.sh linux    # build-pc/lin64/probe/halo3_probe
./port/build/container/build.sh windows  # build-pc/win64/probe/halo3_probe.exe
./port/build/container/build.sh release  # build-pc/dist/ (AppImage, Flatpak, MSI, ZIP)
```

### Native Build

Requires `clang`, `lld`, `cmake`, `ninja`, `odin`, `gawk`, `inkscape`, and `mingw-w64` (Windows cross-builds).

```bash
cmake -S port/build -B build-pc/lin64 -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE=port/build/toolchains/x86_64-linux-gnu.cmake
ninja -C build-pc/lin64
bash port/app/link_linux.sh
```

For Windows, use `x86_64-windows-msvc.cmake`, `build-pc/win64`, and `bash port/app/link_windows.sh`. Android toolchains and packaging scripts live under `port/build/toolchains/` and `port/packaging/android/`.

### macOS on Apple Silicon

Requires macOS 13+ on Apple Silicon. Unzip `Halo3-macOS-arm64-preview.zip`, move **Halo 3.app** to Applications, and open it (for locally signed preview builds, approve once via **System Settings → Privacy & Security → Open Anyway**). Select your Halo 3 ISO or extracted disc folder (plus optional ODST Disc 2 ISO for the 13 Mythic maps) in the launcher; hold `Shift` on launch to reopen setup.

To build from source, install Xcode Command Line Tools, LLVM 22 (`llvm-config` on `PATH` ahead of Apple Clang), CMake 3.24+, Ninja, Odin, Python 3, FreeType, and Inkscape (or `resvg-py`). Build the bundled static OpenSSL 3.5.10 and place the 38-map [Performance shader pack](port/shaders/performance/README.md#building-the-pack) at `tmp/work/performance-shaders/halo3_shaders_performance.pack`:

```sh
export PATH="/path/to/llvm-22/bin:$PATH"
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
bash port/packaging/macos/build-openssl.sh "/path/to/openssl-3.5.10.tar.gz"
port/tools/check_shader_pack_freshness.sh --require-pack

cmake -S port/build -B build-pc/macos -G Ninja \
  --toolchain "$PWD/port/build/toolchains/aarch64-apple-darwin.cmake" \
  -DCMAKE_OSX_SYSROOT="$SDKROOT" -DCMAKE_BUILD_TYPE=Release
cmake --build build-pc/macos --target halo3_app
open "build-pc/macos/Halo 3.app"
```

Run `bash port/packaging/macos/distribute.sh preview build-pc/macos` to create a locally signed ZIP and SHA-256 checksum in `build-pc/macos/dist/`. The app also supports `--setup`, `--play`, `--prepare --iso FILE [--odst-dlc FILE]`, and standard `HALO3_*` environment variables (`HALO3_WINDOW_MODE`, `HALO3_RESOLUTION`, `HALO3_FPS`, `HALO3_VSYNC`).

### Shader Packs

```bash
odin build port/tools/shaderpack -o:speed -out:build-pc/shaderpack

# Original shaders (translated from retail Xenos microcode)
build-pc/shaderpack --xenos --xenos-abi 5 --all \
  --executable /path/to/default.pe --maps-dir /path/to/maps \
  --out halo3_shaders_xenos.pack
```

Pass `--performance` (requires `dxc` and `spirv-val`) to compile the Performance shader pack from `port/shaders/performance/`.

## Repository Layout

| Directory | Description |
|---|---|
| `source/` | Halo 3 game and Blam! engine C++ source |
| `third_party/` | Middleware and console libraries (`havok`, `bink`, `zlib`, `recastnavigation`, `xdk`) |
| `port/app/` | Final linkers, PC features (mouse UI, high-Hz interpolation, bots, Guide, HD logos), menu assets |
| `port/sdk/` | Clean-room Xbox 360 SDK replacement (Vulkan/Metal, audio, Bink, input, kernel, networking, VMX, XAM, XHV) |
| `port/data/` | Load-time `.map` endian swapper, texture untiler/transcoder, and HD fonts |
| `port/shaders/` | Shader pack loader, Xenos SPIR-V ABI header, and Performance HLSL source (`performance/`) |
| `port/build/` | CMake/Ninja build, cross-toolchains, stage-1 linker, symbol tables, and container scripts |
| `port/packaging/` | Desktop launchers, AppImage/Flatpak/MSI packaging, Android APK, and macOS bundle |
| `port/tools/` | Native Odin/C++ tools (shaderpack, microcode translator, XISO/XEX/DLC extractors, fonts, icons, navmesh) |
| `recomplauncher.json` | RecompLauncher integration manifest |

---

Started from a 100% byte-matching decompilation of retail Xbox 360 Halo 3 (`4D5307E6`).
