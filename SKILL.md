---
name: link-direct
description: Install, configure, start, inspect, and troubleshoot this Direct-only Link fork over a trusted LAN or encrypted private overlay.
---

# Link Direct Agent Skill

This repository is a **Direct-only fork** of Link. The native host on macOS, Windows, and Linux no longer installs, talks to, or configures Tailscale. Do not install Tailscale or enable Tailscale Serve to make this fork work.

## Principles

- Reply in the user's language. Check the OS, architecture, and (on Linux) the Wayland session first.
- Direct Network is the only transport. It defaults to TCP `7444` and binds all interfaces.
- Direct Network uses plain HTTP and a short access token. Use it only on a trusted LAN or inside an encrypted overlay such as WireGuard, ZeroTier, EasyTier, Headscale, or NetBird. Never expose the Direct port to the public internet.
- A browser is the only viewer required. No account, relay service, or Tailscale subscription is needed.

## Install and start

- Builds in this fork come from this repository. For release binaries, verify the SHA-256 checksum and the platform code signature before installing. Do not install an outdated upstream package expecting Tailscale-free behavior.
- macOS: install `Link.app`, grant Screen Recording and Accessibility, open the app, and copy the Direct share URL. Build instructions are in `README.md`.
- Windows: run the portable executable or installer, keep the Direct firewall rule scoped to the trusted network, and copy the Direct share URL.
- Linux: install the package for the active Wayland compositor, enable the user service if the package provides one, and copy the Direct share URL from `lk status`.
- Video, audio, and input stay peer-to-peer between the browser and the host over the selected LAN or encrypted overlay.

## Handoff

- Show `lk status` or the app's LAN / VPN card. It lists one Direct URL per active interface; use an address reachable from the viewer's network.
- Each device has a stable 8-character hexadecimal client ID shown by `lk status` and in the first column of `lk ls`. List nearby Link clients with `lk ls [--json]`, then connect with `lk cc <client-id>` (name and host:port also work). `lk cc` asks the target's running Link GUI for interactive approval and shows a macOS notification with **同意 / 拒绝**; approval opens the browser with a one-time grant without consuming the rotating token. Headless/older hosts fall back to the browser login page. Use `lk cc <client-id> --print` to print the base URL only without sending a notification. Wake a previously listed or discovered client with `lk wkc <client-id>` (name or raw MAC also work).
- The web login page has one input for either the current one-time token or an optional persistent password (`settings.json` → `directNetwork.password`). Passwords are POST-only and never accepted in a URL; use them only over an encrypted overlay until HTTPS exists.
- In the macOS GUI Start Service card, use the address picker to choose the `LAN/TUN · IP` shown/copied, and the gear button below to open the settings popover. The top section has the uniform default port and persistent-password controls; each interface row below has its own port field and enabled/disabled switch.
- Below the share card, the macOS GUI lists discovered online clients (one row each) with a **Connect** button. The row shows the address selected from this Mac's reachable candidates; click the address to switch when there are multiple. This outbound quick-connect uses the same target approval flow as `lk cc` and stays usable even when this Mac lacks Screen Recording/Accessibility permissions.
- The background service is primary: `lk` with no arguments starts it headless when stopped and otherwise prints status; `lk gui` opens the optional control window; closing the window leaves the service running. `lk start` starts the headless service; `lk stop` stops it.
- Review the screen from the host if possible. If browser ICE stalls, make sure the viewer can reach the host's overlay address and that host firewall rules allow TCP `7444` plus the ephemeral WebRTC UDP traffic.
- The Direct token is one-time and rotates automatically after a token login; manual rotation from the Link app/Web UI also invalidates all sessions and pending approvals. `/t/<code>` and `?token=<code>` are the old/current bootstrap forms; current UI links use `?token=`.
- Optional Remote Unlock is separate from Direct networking; only enable it with a properly signed/installed build and the user's approval.

## Troubleshooting

1. Run `lk status` and read the `Direct`, `Displays`, permissions, and `Action required` sections.
2. Check the selected overlay is connected on both ends and that the host address in the share URL belongs to the overlay, not a physical interface.
3. Check the host firewall allows inbound TCP on the configured Direct port and WebRTC UDP.
4. If the browser is configured with an HTTP proxy, add the overlay subnet to its bypass list or use a temporary SSH port-forward to `127.0.0.1:7444`.
5. For latency or throughput, compare `ping`, `zerotier-cli peers`, `easytier-cli peer`, and `wg show` on the overlay rather than changing Link first.
6. Ask before changing firewall, proxy, VPN, or router settings. Redact tokens, addresses, and device names from public reports.

## CLI reference

```sh
lk start
lk status
lk stop
lk ls [--json] [--timeout N]
lk cc <client-id|name|host[:port]|url> [--print]
lk wkc <client-id|name|mac>
```
