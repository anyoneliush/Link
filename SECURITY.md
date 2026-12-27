# Security Policy

## Security Model

**Link** is a Direct-only fork of TailRemote. Tailscale integration (install detection, CLI execution, Serve HTTPS, tailnet identity lookup, peer discovery, relayed wake, and Tailscale-specific peer filtering) has been removed.

- **Transport**: the web UI, authentication, signaling, and file-transfer control requests are served over **plain HTTP** on the Direct Network listener (default `0.0.0.0:7444`). Media uses WebRTC DTLS/SRTP, but signaling is not protected against an active on-path attacker. Use Direct Network only on a trusted LAN or inside an encrypted overlay such as WireGuard, ZeroTier, EasyTier, Headscale, or NetBird. Never port-forward the Direct listener to the public internet.
- **Authentication (macOS)**: a host-generated short access token (six Crockford characters, 30 bits from the system CSPRNG) is one-time. Successful token use (`?token=`, legacy `/t/`, or login POST) rotates and persists a fresh token, so an old link or captured token cannot be replayed. An optional persistent `directNetwork.password` is accepted only by login POST (never by a URL), can be reused, and does not rotate the token. The password is stored in plaintext in the `0600` settings file; because Direct transport is still plain HTTP, it is only appropriate inside an encrypted overlay and is exposed to an on-path attacker on plain LAN/Wi-Fi. Login (token or password) creates a separate random 256-bit HttpOnly `link_session` cookie; credentials are never stored in the cookie. A session remains valid while a live remote connection heartbeats; after disconnect it can resume within five minutes and then expires. Host restart invalidates all sessions. Interactive approval by the running host GUI is an independent authentication path and issues a one-time grant that does not consume the rotating token. HTTPS is not implemented yet. Per-source-IP backoff is an in-memory abuse control, not a substitute for network isolation. Windows/Linux still use the previous reusable-token implementation.
- **Network boundary**: by default the Direct listeners bind all active IPv4 interfaces; the GUI gear/network-settings popover can disable individual interfaces. Use a host firewall or an encrypted overlay for additional isolation. The loopback management API on `127.0.0.1:17581` requires a per-launch local key (`X-Link-Local`); it is not reachable from remote hosts.
- **Per-interface listeners (macOS GUI)**: the gear network-settings popover contains the uniform default port, password controls, and each interface's own port field plus switch for `directNetwork.disabledInterfaces`; the host binds a separate listener on each enabled interface's IPv4 address and configured port (plus loopback on the default port for local diagnostics) and advertises only enabled addresses with a matching `ports` TXT map. Disabling an interface removes its listener and share URL. A configured password is shown only in the private `0600` settings file and never in status JSON or URLs.
- **Local discovery (`lk ls`)**: Bonjour/mDNS on `_link._tcp` advertises the numeric client ID, device name, OS, all active Direct IPv4 addresses, the primary Direct port, and a LAN MAC/broadcast pair for Wake-on-LAN on the local network. It deliberately does not advertise the access token. The stable 8-hex-character client ID is an identifier, not a secret or an authentication factor. `lk ls` caches the wake data in `clients.json` beside the local settings; the file is private (`0600`). The CLI also queries the legacy `_tailremote._tcp` type during migration. `lk cc` performs no authentication; it prefers addresses in the same subnet as a local Direct interface, probes them for an actual Link HTTP response, and opens or prints the URL, leaving access-code entry to the browser.
- **Bare `lk` invocation**: if another Link process is running, the CLI process reports status and exits without raising a GUI window. If Link is not running, normal GUI launch starts the app and host.
- **Authorized viewers**: anyone who can reach the host and possesses the current one-time Direct token, an approved grant, or a live session cookie can view and control it while authorized. Interactive approval requires a person at the host to press **同意**; notification permissions and a foreground/accessory GUI process are required. Sessions are plain cookies over HTTP and can be stolen by an on-path LAN attacker; use only a trusted LAN or encrypted overlay until HTTPS is implemented.
- **Privileged input (Remote Unlock)**: optional on macOS and Windows. It is separate from the Direct transport and is not enabled by default. Keep OS signature/notarization and installer integrity controls in place when using it.

## Out of Scope

- Direct HTTP transport and the short rotating access token are intentional design choices for private LAN/VPN use; reports that simply demonstrate plaintext capture or token guessing without a reproducible boundary bypass are expected limitations. Fixed-password mode is deferred until encrypted transport exists. See the network guidance above.
- Removal of Tailscale is intentional; the absence of Tailscale ACLs, peer discovery, or Tailscale Wake-on-LAN relay is not a vulnerability.
- Authorized viewer actions (input, clipboard, file upload/download, display changes, or triggering an available signed update) are expected behavior.
- Transferred files intentionally do not receive Mark-of-the-Web/quarantine attributes.

## Privacy and External Requests

No telemetry or analytics SDK is included. The host retains the upstream update-check endpoint `https://updates.tailremote.com/latest.json`, verifying any downloaded artifact against its manifest hash and platform signature where available; self-built/ad-hoc Link builds are not intended to auto-update from upstream releases. Non-English web UI language packs may be fetched on demand from `https://dl.tailremote.com` and cached locally, exposing the normal request metadata (IP address, user agent, and origin) to that CDN. Media and input are exchanged directly between the viewer browser and the host over the selected LAN or overlay. `lk ls` sends standard mDNS queries on the local network only.

## Supported Versions

Security fixes are applied to the latest release of this fork. Older versions are not supported.

## Reporting a Vulnerability

Do not publish exploit details or attach memory dumps containing private data in public issues. Use GitHub private vulnerability reporting on the fork repository, or contact the repository owner privately. Include the affected commit, platform, Direct Network configuration, and a reproducible description with sensitive values redacted.

## Release Integrity

Official releases should be built from a reviewed commit with pinned dependencies, clear build logs, SHA-256 checksums, and platform code signing/notarization. Self-built ad-hoc binaries do not have a verified publisher identity and should not be used for unattended production access.
