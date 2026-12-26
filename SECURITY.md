# Security Policy

## Security Model

**Link** is a Direct-only fork of TailRemote. Tailscale integration (install detection, CLI execution, Serve HTTPS, tailnet identity lookup, peer discovery, relayed wake, and Tailscale-specific peer filtering) has been removed.

- **Transport**: the web UI, authentication, signaling, and file-transfer control requests are served over **plain HTTP** on the Direct Network listener (default `0.0.0.0:7444`). Media uses WebRTC DTLS/SRTP, but signaling is not protected against an active on-path attacker. Use Direct Network only on a trusted LAN or inside an encrypted overlay such as WireGuard, ZeroTier, EasyTier, Headscale, or NetBird. Never port-forward the Direct listener to the public internet.
- **Authentication**: a host-generated short access code (six Crockford characters, 30 bits from the system CSPRNG) bootstraps an HttpOnly session cookie. The token is transmitted in the bootstrap URL and is only as private as the HTTP transport. Rotate the token after exposing a share URL or when changing networks. Per-source-IP backoff is an in-memory abuse control, not a substitute for network isolation.
- **Network boundary**: the Direct listener binds all IPv4 interfaces. Use a host firewall, an encrypted overlay, or the Direct Network switch in the app to restrict reachability. The loopback management API on `127.0.0.1:17581` requires a per-launch local key (`X-Link-Local`); it is not reachable from remote hosts.
- **Local discovery (`lk ls`)**: Bonjour/mDNS on `_link._tcp` advertises the numeric client ID, device name, OS, all active Direct IPv4 addresses, the primary Direct port, and a LAN MAC/broadcast pair for Wake-on-LAN on the local network. It deliberately does not advertise the access token. The stable 8-hex-character client ID is an identifier, not a secret or an authentication factor. `lk ls` caches the wake data in `clients.json` beside the local settings; the file is private (`0600`). The CLI also queries the legacy `_tailremote._tcp` type during migration. `lk cc` performs no authentication; it prefers addresses in the same subnet as a local Direct interface, probes them for an actual Link HTTP response, and opens or prints the URL, leaving access-code entry to the browser.
- **Bare `lk` invocation**: if another Link process is running, the CLI process reports status and exits without raising a GUI window. If Link is not running, normal GUI launch starts the app and host.
- **Authorized viewers**: anyone who can reach the host and possesses the current Direct token can view and control it. There is no secondary account approval, peer-name verification, or tailnet ACL. Treat the access URL as a password.
- **Privileged input (Remote Unlock)**: optional on macOS and Windows. It is separate from the Direct transport and is not enabled by default. Keep OS signature/notarization and installer integrity controls in place when using it.

## Out of Scope

- Direct HTTP transport and the short access code are intentional design choices for private LAN/VPN use; reports that simply demonstrate plaintext capture or token guessing without a reproducible boundary bypass are expected limitations. See the network guidance above.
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
