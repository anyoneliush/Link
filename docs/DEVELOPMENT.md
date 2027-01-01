# Link Development, Packaging & Testing

Link is the Direct-only, Tailscale-free fork of TailRemote. The shipped executable and app are **Link** and the CLI is **lk**. Some legacy environment-variable names (for example `TAILREMOTE_SETTINGS_PATH` and `TAILREMOTE_UI_TEST`) are retained so existing CI and test harnesses continue to work.

## Build from source

### macOS

Requires Xcode Command Line Tools (Swift 5.10+) and CMake. Deployment target: macOS 13.

```sh
ARCH=arm64 ./tailrtc/scripts/build_mbedtls_min.sh   # or x86_64 for Intel
ARCH=arm64 ./macos/build.sh --release
# output: macos/.build/Link.app ; CLI executable: Link.app/Contents/MacOS/Link
```

When the app is launched from `/Applications` or `~/Applications`, it also installs or updates the `lk` shell wrapper automatically in the first writable existing CLI location (`/usr/local/bin`, `~/.local/bin`, or `/opt/homebrew/bin`); an existing unrelated `lk` is never overwritten. The wrapper is the same service-first script written by `install.sh`.

On Apple Silicon, `ARCH=x86_64` cross-compiles the Intel build. `./macos/install.sh` installs to `~/Applications/Link.app` and writes a small `lk` launcher in `/usr/local/bin`, `/opt/homebrew/bin`, or `~/.local/bin` when writable. With no arguments the launcher prints status if Link is already running, or starts the headless background service when stopped. Use `lk gui` to open the optional control window and `lk stop` to stop the service.

Local settings live under `~/Library/Application Support/Link/`. For isolated tests, override the settings path with `TAILREMOTE_SETTINGS_PATH` (internal compatibility environment variable).

### Local development signing (macOS)

The mini development checkout carries an untracked `.signing/` directory with a project-local keychain (`link-dev.keychain-db`) holding a self-signed code-signing certificate and key named **Link Local Development** (SHA-1 `37:5E:0A:41:C9:49:04:7C:EE:B2:60:08:70:7F:29:4E:82:3E:AC:BF`), its password file (`p12-password.txt`), the public certificate and a PKCS#12 bundle. This directory is in `.gitignore`; never commit the private key, p12 or password.

`macos/build.sh` automatically unlocks this keychain, adds it to the user keychain search list if needed, and uses the Link Local Development identity when present (so both debug and release builds share a stable designated requirement: `identifier "com.anyoneliush.link" and certificate root = H"375e0a41c949047ceeb26008707f294e823eacbf"`). No `SIGN_IDENTITY` override is required. The installed `/Applications/Link.app` must be re-signed once with this identity (and macOS permissions granted once more); future rebuilds with the same certificate keep TCC permissions. A user-level trust-root change is not required for `codesign --sign`/`codesign --verify` on this setup.


### Windows

Requires CMake 3.24+ and Visual Studio 2022 Build Tools. See [windows/README.md](../windows/README.md):

```powershell
.\windows\build.ps1 -Architecture x64
```

Outputs include `Link.exe`, `lk.exe`, `LinkSetup.exe`, and `dist/Link-<version>-windows-x64*.{zip,exe}`.

For an unsigned MinGW-w64 cross build on macOS without a Windows VM, run `./windows/release-mingw.sh` (or `./windows/build-mingw.sh` for binaries only). See [windows/README.md](../windows/README.md). The native MSVC build remains the signed release path.

### Linux (Wayland)

See [linux/README.md](../linux/README.md). Install build dependencies with CMake/Ninja, Wayland, DRM, PipeWire, OpenSSL, PAM, and the optional portal/EIS libraries, then:

```sh
./tailrtc/scripts/build_mbedtls_min.sh
cmake -S linux -B linux/build -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build linux/build
ctest --test-dir linux/build --output-on-failure
```

The host executable is `link-host`; `lk` is installed as its CLI symlink. Packages are named `link-*.pkg.tar.zst` (Arch) and `link_<version>_<arch>.deb` (Debian/Ubuntu).

## macOS packaging & notarization

A signed distribution requires an Apple `Developer ID Application` certificate and notarization credentials:

```sh
xcrun notarytool store-credentials <profile> \
  --apple-id <apple-id> --team-id <TEAM_ID> --password <app-specific-password>

ARCH=arm64 ./tailrtc/scripts/build_mbedtls_min.sh
ARCH=arm64 NOTARY_PROFILE=<profile> ./macos/release.sh
```

Outputs are written to `macos/dist/` as `Link-<version>-<arch>.dmg`, `.zip`, and `.tar.xz`. Ad-hoc local builds are for testing only. The fork's own ad-hoc release artifacts should be built in a clean directory; for each architecture run `build_mbedtls_min.sh`, `macos/build.sh --release`, then package `macos/.build/Link.app` as `Link-<version>-direct-<arch>.zip/.dmg` and record SHA-256 checksums.

## CLI discovery / connection checks

```sh
lk status
lk ls --json --timeout 3
lk cc <client-id|name|host:port|url> --print
lk wkc <client-id|name|mac>
```

Each device persists a random 8-hex-character `clientId` in `settings.json`. It is printed by `lk status`, advertised in the `id` mDNS TXT field, cached with wake data, and accepted by `lk cc`/`lk wkc`.

`lk ls` uses Bonjour/mDNS (`_link._tcp`, plus legacy `_tailremote._tcp` service entries during migration), reads the host's full comma-separated `addresses` TXT list, and ranks candidates by whether they share a subnet with a local Direct interface (netmask-aware, in local-interface preference order). On macOS, `DirectHostBrowser` also starts a raw QU mDNS fallback for point-to-point Direct interfaces such as EasyTier or WireGuard `utun`, parses the returned PTR/SRV/TXT/A records, and merges them with Bonjour results; this covers hosts that mDNSResponder will not browse. The Windows host publishes all active Direct IPv4 addresses, their port map, and its stable `clientId` in the TXT record. `lk ls` verifies candidates by requesting `/` and requiring a 200 Link landing page. It does not fall back to a remote LAN range reachable through a third overlay node when same-subnet candidates exist. Wake data is cached for `lk wkc`. Access tokens are never advertised and client ID is not authentication.

Direct authentication (macOS implementation, scheme A):

- `GET /?token=<code>` (canonical; legacy `/t/<code>` and `/T/<code>` aliases) or `POST /api/auth` with `{"token":"..."}` accepts the current one-time token, rotates it immediately, persists it, and redirects/issues a random `link_session` cookie.
- Sessions live in host memory and are independent of the token. Browsers POST `/api/session/heartbeat` while a remote WebRTC connection is active; no fixed session lifetime applies while heartbeats continue. When heartbeats stop, the session can be reused for five minutes, then expires. Manual token rotation, disabling Direct, and host restart clear sessions.
- `lk cc` (without `--print`) calls `POST /api/connect/request`, which makes a running Link GUI show a macOS notification with **同意 / 拒绝**. `GET /api/connect/status?request=...` waits for approval; approval yields a single-use grant that `lk cc` opens as `/?token=<grant>`. The grant is independent of the rotating token. Headless mode or denied notification permission returns unavailable, so `lk cc` falls back to the login page.
- The GUI refreshes `DirectHostBrowser.discover` on a utility queue (filtering this client's ID) and renders `OnlineDevicesView` below the share card: one row per online client with the locally reachable address and Connect. `LinkCLI.connectionAddressCandidates` applies the local-subnet candidate order; when several candidates exist the address is a pop-up menu and the selected one is probed first. Connect resolves the same reachable per-address port, calls `LinkCLI.requestInteractiveApproval`, then opens the granted URL. Neither the list nor the outbound connect path checks local Screen Recording/Accessibility state; only the local share card is hidden while permissions are missing.
- Launch headless service through LaunchServices (`open -g -a Link.app --args --headless`), never by spawning the bundle binary as a child of SSH/Terminal. Direct child launches make TCC attribute Screen Recording/Accessibility to `sshd-keygen-wrapper`/the shell, so granted Link.app permissions appear missing even though the certificate/designated requirement is unchanged. `lk start` uses LaunchServices for this reason.
- Temporary fork guard: `AppUpdater.temporarilyDisabled = true` blocks automatic/manual update checks from `AppUpdater.shared`, hides the update command in the status menu, and makes the titlebar version display-only. Do not re-enable until `manifestURL` points to a Link-owned release feed; upstream `updates.tailremote.com` currently serves TailRemote 2.5.1 and would replace this fork.
- The direct card title is `direct.title` ("启动服务" / "Start Service") and its subtitle stays visible in both enabled and disabled states to avoid header layout shift. `AppDelegate` sets `UNUserNotificationCenter.current().delegate = self`; without that, foreground macOS notification banners for approval are suppressed even when authorization exists. Notification authorization is requested on launch, on app activation (`applicationDidBecomeActive`), and before posting; if the user denied it, it must be re-enabled in System Settings → Notifications → Link.
- Optional persistent password: `directNetwork.password` in `settings.json` is accepted by `POST /api/auth` (same one-field login as the token), never by a URL, never rotates the token/token, and remains valid until changed. Test fixture uses `Test@Passw0rd-42` without exposing it in status/token JSON. HTTPS is still not implemented.
- Per-interface port/password control: `directNetwork.disabledInterfaces` stores disabled interface names and `directNetwork.interfacePorts` maps interface names to individual ports (falling back to `directNetwork.port`). The card's address dropdown only chooses which enabled `LAN/TUN · IP` to display; the gear popover has the uniform default port and password controls at the top, then each interface row with its own port field and enabled/disabled switch. `DirectNetwork.listeningInterfaces` filters active interfaces; `HostHTTPServer.configureDirect` binds a separate `TailHTTPServer` per enabled IPv4 address on its effective port (plus loopback on the default port for tests/diagnostics) and restarts only the changed listeners. The mDNS TXT `ports` map (`ip:port,...`) carries per-address ports; `lk ls/cc` parse it and probe the port for each candidate. Interface classification labels overlay/virtual links (`utun`, `feth`, `wg`, ZeroTier, EasyTier) as `TUN`; physical `en*` links remain `LAN`. The window width is 372; the left column has a 198pt minimum so `LAN · 192.168.211.30` and the Chinese copy button fit fully, the copy button may compress its title for longer locales, and the QR badge is paired directly beside the left column with only a few points of trailing space.

## End-to-end tests

With a virtual display active on macOS, run the visual input fixture on the host:

```sh
swift tests/e2e/input-fixture.swift
```

On the viewer machine (Chrome + Node.js 22+):

```sh
HEADED=1 node tests/e2e/viewer.mjs "$HOST_URL/display/virtual" --fixture
```

## Credits

Link is a fork of [TailRemote](https://github.com/LewisOrton/tailremote) by Lewis Orton; original TailRTC/TailRemote copyrights and AGPL-3.0 notices are retained.

- Service-first model: the app binary is the host service. `lk start` launches it with `--headless`; opening the app/`lk gui` sends LaunchServices reopen to that same process, which shows the control window without creating another host. Closing the window leaves the service/host running. Bare `lk` (via the installed wrapper) starts headless when stopped and prints status when running; `lk gui` opens the window.
- Startup avoids peer-discovery jitter: the first `DirectHostBrowser.discover` runs before the first window is created (in the presentation task, outside UI-test mode), and the empty OnlineDevicesView reserves one row of height. The initial window is laid out with the discovered device list already populated; later 4-second refreshes only update in place.
- Remote Unlock and Launch at Login are settings-popover rows (NSSwitch). The footer bar is removed; the version/update button lives at the titlebar trailing edge and a display error label sits at the end of the body stack. Version `direct.title` is renamed to Start Service and the subtitle stays visible in both enabled and disabled states.
