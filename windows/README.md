# Link for Windows

Install via the single-file `Link-<version>-windows-x64-setup.exe` installer (or extract the portable `.zip` and run `Link.exe` in the signed-in desktop session). The `lk.exe` CLI manages the host from a terminal. Connect clients over a trusted LAN or an encrypted VPN / private overlay and share one of the Direct Network addresses shown in the panel. The native Win32 panel uses the Windows system libraries. The tray menu opens the panel or quits the host.

Self-update is temporarily disabled in this fork: the upstream update manifest still advertises the original TailRemote app. Background checks, `lk update`, the update API, and the panel/tray update controls are all blocked until Link has its own feed.

The Direct Network card has a gear button that opens a native Win32 settings popover with Basics (port and access token), System (Remote unlock and Launch at login), and Network (listening interfaces) tabs. The Windows host does not have a persistent Direct password or per-interface port/disable settings yet, so its Network tab is read-only and shows the global port plus each interface's status.

## Command-line build

Use PowerShell, CMake 3.24+, Visual Studio 2022 C++ Build Tools with the target architecture and a recent Windows 10/11 SDK. The IDE is optional. The build script verifies downloaded SDKs and headers and writes intermediate files under `LocalAppData/LinkBuild`.

```powershell
.\windows\build.ps1 -Architecture x64
```

No MSYS2, MinGW, or FFmpeg toolchain is required - hardware encoding uses native Windows Media Foundation directly with zero third-party DLLs, and media transport uses the in-tree C TailRTC core.

The host advertises hardware H.265 (HEVC Main Level 5.2) alongside H.264 when a low-latency hardware HEVC encoder is verified at startup, and selects the requested or preferred codec at session startup. It samples encoders available on the capture adapter, tests other adapters when the local choices miss the frame deadline, and falls back to H.264 (with software Media Foundation as last resort) when hardware HEVC is unavailable. The browser can receive WASAPI loopback audio via TailOpus (in-tree RFC 6716 CELT encoder). Encoder availability depends on the GPU driver and installed media components. Windows N editions require the appropriate media components. Desktop Duplication provides the main capture path. The optional monitor/window capture fallback uses Windows Graphics Capture interop available from Windows 10 version 1903. In Display, choose a supported physical resolution or match the viewer's pixel dimensions. Windows keeps the current DPI scaling. Restore returns to the original mode, and closing the last viewer restores temporary changes after a three-second grace period. Virtual displays are supported via 1-click guided installation of the open-source Windows Virtual Display Driver (with Cloudflare R2 mirror and SHA-256 verification).

## Tests

Pass `-UnitTests` (or `-Tests`) when building to compile the Windows CTest unit test suite, then run `ctest` from the build directory:

```powershell
.\windows\build.ps1 -Architecture x64 -UnitTests
ctest --test-dir "$env:LOCALAPPDATA\LinkBuild\build-x64" -C Release --output-on-failure
```

Pass `-HttpTests` to build `link-http-test.exe` for the raw TCP HTTP contract suite in `tests/windows/test_http_contract.py`.

To run the native Win32 panel UI smoke test in an interactive Windows session, run `tests/gui/windows_ui_smoke.ps1`.

## Cross-compiling on macOS (experimental, unsigned)

With Homebrew `mingw-w64`, CMake, and Python 3 on macOS, the Windows x64 host can be cross-compiled without a Windows VM:

```sh
./windows/build-mingw.sh
./windows/release-mingw.sh
```

`build-mingw.sh` builds Windows x64 Mbed TLS, compiles `Link.exe`, `lk.exe`, and `LinkSetup.exe` into `~/Library/Caches/LinkWindowsBuild/build-x64`, and copies the original Web assets. `release-mingw.sh` also creates `dist/Link-2.0.0-windows-x64.zip`, `dist/Link-2.0.0-windows-x64-setup.exe`, and `SHA256SUMS.txt`. Override the version, cache, or output with `--version`, `--cache`, and `--output-dir`.

The cross build links the GCC and winpthread runtimes statically and applies a cached compatibility copy of MinGW's `windows.foundation.h` (MinGW-w64 14 duplicates the `IReference<unsigned char>` specialization) plus small WinRT/Media Foundation compatibility headers. The resulting `Link.exe` is larger than the MSVC build. It is unsigned, and runtime behavior still needs validation on a real Windows machine; tests and the native release/signing flow remain Windows/MSVC-only.
