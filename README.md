# TailRemote Direct

A **Direct-only fork** of [LewisOrton/tailremote](https://github.com/LewisOrton/tailremote), based on v2.5.0 (`1ee59df`). Tailscale is removed from the macOS, Windows, and Linux hosts, the native UIs, the CLI, the tests, and the shared TailRTC transport engine.

Use TailRemote over a trusted LAN or an encrypted private overlay such as WireGuard, ZeroTier, EasyTier, NetBird, or Headscale. A browser on the same network is the only viewer needed.

## What changed

- **Direct Network is the only transport.** It is enabled by default on a fresh install and listens on TCP `7444` unless configured otherwise.
- **No Tailscale installation, CLI calls, Serve configuration, HTTPS certificates, tailnet DNS, or Tailscale account are needed.**
- **No Tailscale peer list, peer status, relay wake, or reverse-control-by-peer-ID features.** Native device discovery is removed; Wake-on-LAN accepts an explicit MAC address on the local LAN.
- **TailRTC no longer enforces Tailscale-only peer address ranges.** ICE/STUN accepts ordinary LAN, VPN, and loopback addresses.
- **Web viewers and the Direct share card remain.** File transfer, clipboard, audio, display control, virtual displays, and Remote Unlock remain platform features of the host.
- Removed: Tailscale-only source files, tests, UI strings, and documentation. Historical release notes are kept as history and may mention features that no longer exist.

## Quick start

1. Connect the host and viewer to the same trusted LAN or encrypted overlay.
2. Install/launch the host on the computer you want to control and grant the requested screen-capture and input permissions.
3. Copy the share URL from the host or print it with `tailremote status`.
4. Open the URL in a modern browser. The one-time bootstrap path sets an HttpOnly session cookie and redirects to `/`.

Direct Network is plain HTTP. **Do not expose the Direct port to the public internet or use it on untrusted Wi-Fi.** Put it inside WireGuard or another encrypted overlay when crossing untrusted networks. See [SECURITY.md](SECURITY.md).

## Build from source

### macOS

Requires Xcode Command Line Tools (Swift 5.10+) and CMake. The deployment target is macOS 13.

```sh
ARCH=x86_64 ./tailrtc/scripts/build_mbedtls_min.sh   # use arm64 on Apple Silicon
ARCH=x86_64 ./macos/build.sh --release
open macos/.build/TailRemote.app
```

A local build is ad-hoc signed. For a distributable signed/notarized app, use your own Developer ID Application certificate and notarization profile:

```sh
ARCH=x86_64 NOTARY_PROFILE=tailremote ./macos/release.sh
```

### Windows

```powershell
.\windows\build.ps1 -Architecture x64
```

See [windows/README.md](windows/README.md).

### Linux (Wayland)

```sh
./tailrtc/scripts/build_mbedtls_min.sh
cmake -S linux -B linux/build -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build linux/build
ctest --test-dir linux/build --output-on-failure
```

See [linux/README.md](linux/README.md).

## CLI examples

```sh
tailremote start
tailremote status
tailremote direct on --port 7444
tailremote direct rotate-token
tailremote direct off
tailremote wake AA:BB:CC:DD:EE:FF
```

`status` prints one or more Direct URLs, one per active interface. Clients on another interface can replace the host address while keeping the port and token.

## Credits and license

TailRemote and TailRTC are created by Lewis Orton. This fork keeps the upstream AGPL-3.0 license and third-party notices; see [LICENSE](LICENSE) and [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
