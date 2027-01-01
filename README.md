# Link

**Link** is a Direct-only remote desktop host: a Tailscale-free fork of [LewisOrton/tailremote](https://github.com/LewisOrton/tailremote) v2.5.0. Connect from any modern browser over a trusted LAN or an encrypted private overlay such as WireGuard, ZeroTier, EasyTier, NetBird, or Headscale. No account, relay service, or viewer app is required.

Repository: https://github.com/anyoneliush/Link

## What changed from upstream

- **Direct Network is the only transport.** It is enabled by default on a fresh install and listens on TCP `7444` unless configured otherwise.
- **Tailscale is fully removed** from the macOS, Windows, and Linux hosts, native UIs, Web viewer, CLI, tests, and TailRTC engine.
- **No Tailscale installation, CLI calls, Serve configuration, HTTPS certificates, tailnet DNS, peer list, relay wake, or Tailscale-only peer-address filtering.**
- **New `lk` CLI** for local service status management and remote discovery/connection.
- **Link branding throughout:** `Link.app`, `Link.exe`, `link-host`, `lk`, `_link._tcp` local discovery, and `Link-2.5.0-direct-*` release artifacts.
- Historical release notes in `CHANGELOG.md` and upstream attribution links are kept as history.

## Quick start

1. Connect the host and viewer to the same trusted LAN or encrypted overlay.
2. Install/launch Link on the computer you want to control and grant screen-capture and input permissions.
3. Copy the share URL from the Link window, or run `lk status`.
4. Open the URL in a browser. The bootstrap path sets an HttpOnly session cookie and redirects to `/`.

Direct Network uses plain HTTP. **Never expose the Direct port to the public internet or use it on untrusted Wi-Fi.** See [SECURITY.md](SECURITY.md).

## `lk` CLI

Local service management:

```sh
lk                         # Running: print status; stopped: start the background service
lk gui                     # Open/focus the control window for the running service
lk start                   # Start the background service (no window)
lk stop                    # Stop the local host
lk restart                 # Restart the background service
lk status                  # Running state, Direct URLs, displays, permissions, sessions
```

Remote discovery and connection:

```sh
lk ls [--json] [--timeout 5]
lk cc <client-id|name|host[:port]|url> [--print] [--port N]
lk wkc <client-id|name|mac>   # wkc = wake client
```

Each Link device creates a stable 8-character hexadecimal **client ID** (`clientId`, stored once in `settings.json`). `lk status` prints the local ID; `lk ls` shows it as the first column (`ID  CLIENT  ADDRESS  MAC`), and `--json` includes `"id"`.

`lk ls` browses `_link._tcp` (plus the legacy `_tailremote._tcp` during migration) with Bonjour/mDNS and shows each client's ID, name, reachable address, and LAN wake MAC. On macOS it also sends raw mDNS queries on point-to-point Direct interfaces (for example EasyTier or WireGuard `utun`) that the system mDNSResponder does not browse, and merges those responses with the Bonjour results. Each host advertises all of its active Direct IPv4 addresses in the TXT record. `lk ls` and `lk cc` first restrict candidates to addresses in the **same subnet as one of this Mac's Direct interfaces** — for example EasyTier `10.0.0.0/24` or ZeroTier `10.10.10.0/24` — so a remote LAN address reachable only through another overlay router is not chosen as the primary path. Candidates are verified by an actual Link HTTP response, in local-interface preference order. Only when a client has no same-subnet candidate at all does it fall back to other reachable addresses. Wake data is cached locally so `lk wkc <client-id|name>` can work after a client goes offline. Client ID is only an identifier, not authentication.

`lk cc <client>` asks a running Link GUI on the target for interactive approval: the target shows a macOS notification with **同意 / 拒绝**, and the CLI waits for approval before opening a browser with a single-use grant. A headless/older host has no interactive approval, so `lk cc` falls back to opening the login page. Use `--print` to print the plain base URL without sending a notification.

The background host is the primary process: `lk start` launches it headless and it keeps serving Direct/Web/CLI after the control window is closed. The GUI window is an on-demand dashboard (`lk gui`); closing it only stops polling, not the service. `lk` with no arguments starts the headless service when stopped and otherwise just prints status. `lk stop` stops the service completely.

On macOS, the Direct access token is one-time: a successful token login (`http://host:port/?token=XXXXXX`, the legacy `/t/` alias, or the login page) immediately rotates and persists a new six-character token. Login creates a separate random HttpOnly session cookie. A session stays valid indefinitely while its live remote connection sends heartbeats; after disconnect the same cookie can resume within five minutes, then expires. Host restart clears all sessions. An optional `directNetwork.password` in `settings.json` is a persistent password accepted through the login page/POST only; it never goes in a URL and never rotates the one-time token. Token or password both issue a fresh random session. HTTPS is not implemented yet, so a fixed password is only appropriate on an already encrypted overlay such as EasyTier/ZeroTier, not plain Wi-Fi/LAN. Windows/Linux still use the previous reusable-token implementation. `lk wkc` accepts a cached/discovered client ID or name, or a raw MAC address, and sends a LAN Wake-on-LAN magic packet. Direct Network configuration, virtual displays, and updates remain in the Link app/Web UI; they are not part of the minimal `lk` CLI.

The fork temporarily disables Link's update checker (the inherited upstream `updates.tailremote.com` manifest advertises the original TailRemote app); the titlebar version is display-only until a Link-owned manifest exists. The macOS **Start Service** card header is just the title (plus enable switch) with the version on the titlebar right; the address picker below shows one `LAN/TUN · IP` label and chooses the address to display/copy. A gear button in the action row opens the settings popover: the top section has a uniform default port, persistent-password set/clear controls, and the Remote Unlock / Launch at Login switches; below, each interface row has its own port field and enabled/disabled switch. The footer was removed: version/update is in the titlebar and only a display error message remains in the body. Only enabled interfaces are bound and advertised, each on its own port (`directNetwork.interfacePorts[name]`, falling back to `directNetwork.port`); separating the window width also keeps the QR badge next to the left address column. Interface labels distinguish `LAN` from `TUN` (utun/feth/wg/ZeroTier/EasyTier/etc). Loopback is kept only for local diagnostics; it is never advertised. The web login page has a masked password field (`type=password`) and a separate six-cell one-time code form; either credential authenticates.
Below the share card, the GUI lists online Link clients discovered over mDNS, one row per device with a **Connect** button. The displayed address is chosen from this Mac's perspective (the local interface's matching subnet first), not the peer's first advertised address; if several local-reachable addresses exist, click the address to switch and the chosen one is probed first on Connect. Connect works even when this Mac has not granted Screen Recording/Accessibility and uses the same target-side approval flow as `lk cc`, then opens the single-use grant URL in the browser.

## Build from source

### macOS

Requires Xcode Command Line Tools (Swift 5.10+) and CMake. Deployment target: macOS 13.

```sh
ARCH=arm64 ./tailrtc/scripts/build_mbedtls_min.sh   # use x86_64 on Intel / for Intel cross-build
ARCH=arm64 ./macos/build.sh --release               # produces macos/.build/Link.app
```

`ARCH=x86_64` cross-builds the Intel app on Apple Silicon as well. A local build is ad-hoc signed. For distribution with your own Developer ID certificate and notarization profile, use `ARCH=... NOTARY_PROFILE=<profile> ./macos/release.sh`.

### Windows

```powershell
.\windows\build.ps1 -Architecture x64
```

See [windows/README.md](windows/README.md) for Link.exe, lk.exe, and installer outputs.

### Linux (Wayland)

```sh
./tailrtc/scripts/build_mbedtls_min.sh
cmake -S linux -B linux/build -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build linux/build
ctest --test-dir linux/build --output-on-failure
```

See [linux/README.md](linux/README.md) for `link-host`, `lk`, Wayland support, and package outputs.

## Credits and license

The original TailRemote and TailRTC projects are created by Lewis Orton. This fork keeps the upstream AGPL-3.0 license and third-party notices; see [LICENSE](LICENSE) and [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
