# Privacy and metadata minimization

This document explains what network traffic and identifiers leave a mujō machine, how DNS, VPN, search, and updates are wired, and how logs and crash dumps are kept from leaking local secrets.

## At a glance

- **Minimal unique entropy:** mujō suppresses DHCP hostnames, LLMNR, mDNS, and MAC-derived IPv6 IDs instead of spoofing unusual identifiers that stand out or break local networks.
- **Mullvad kill switch:** All internet traffic routes through Mullvad with lockdown mode enabled, while LAN access stays open for local services.
- **Local search proxy:** The `pi` agent searches the web through a socket-activated local SearXNG container that stops after 10 minutes of idle time.
- **No secret-leaking logs:** Journal size is capped at 200 MB, `sudo` skips I/O transcripts, and persistent core dumps are disabled.

## Minimal unique entropy

mujō aims to minimize unique entropy rather than spoof aggressively. Rotating MAC addresses on every wired connection or spoofing unusual values often makes a device stand out more on a network while breaking DHCP reservations. Instead, mujō suppresses unnecessary broadcasts and identifiers: hostnames in DHCP, LLMNR, mDNS, and MAC-derived IPv6 interface IDs.

On `main`, networking uses `systemd-networkd` over wired Ethernet. Because `networkd` has no per-network `stable` MAC policy, the wired NIC uses its factory MAC on the local LAN; NetworkManager `stable` and `stable-ssid` MAC rules are configured only for hosts that enable NetworkManager.

## What leaves the machine

```mermaid
flowchart LR
    Apps["Apps and browser"] --> VPN["Mullvad tunnel"]
    Pi["pi coding agent"] --> VPN
    Pi --> Searx["Local SearXNG"]
    Searx --> VPN
    Flatpak["Flatpak updater"] --> VPN
    VPN --> Net["Internet and DNS"]
    VPN --> Vendors["Model vendors"]
    VPN --> Search["Search engines"]
```

- **Mullvad VPN:** Configured with auto-connect and lockdown mode (a kill switch that blocks internet traffic outside the tunnel even when disconnected or with the daemon stopped). LAN access stays enabled for local Moonlight streaming and LAN Minecraft.
- **DNS:** While Mullvad is active, the Mullvad daemon manages DNS and blocks ads, trackers, and malware. DNS-over-TLS in `systemd-resolved` defaults to off so it does not conflict with Mullvad during tunnel transitions. LLMNR and MulticastDNS are disabled.
- **SearXNG:** The `pi` agent's `web_search` tool queries a socket-activated rootless Podman SearXNG instance on `127.0.0.1:8888` (isolated with `pasta --no-map-gw`, stopping after 10 idle minutes). Queries still leave the machine to upstream search engines through Mullvad; Wikipedia, Wikidata, and OSM engines stay disabled so no `contact_url` User-Agent is sent.
- **Flatpak and Nix updates:** A weekly Flatpak timer updates apps, runtimes, and Mesa GL extensions from `dl.flathub.org`. Nix itself sends no usage telemetry; system rebuilds fetch closures from configured substituters.
- **Telemetry and AI tools:** `geoclue2` is disabled. There is no global analytics opt-out variable, and `pi` sends prompts and code to its configured model vendors, so treat agent sessions as attributable. Brave (`brave-origin`) has no managed profile or sandbox, but managed policies turn off P3A, the stats ping, Web Discovery and metrics reporting, and limit WebRTC to the public interface so sites never see the LAN address.

## Network-layer controls

| Control | Active on `main` | Behavior |
|---|---|---|
| DHCP hostname | Yes | Suppressed on IPv4 and IPv6 |
| IPv6 temporary addresses | Yes | Enabled via `tempAddresses` and privacy extensions |
| IPv6 interface IDs | Yes | RFC 7217 `stable-privacy` instead of MAC-derived IDs |
| LLMNR and mDNS | Yes | Disabled in `systemd-resolved` |
| DNS-over-TLS | Off by default | Enable only on hosts without Mullvad |
| Machine ID | Yes | `/etc/machine-id` is the same shared value on every install (Whonix's), not persisted; DHCP DUIDs use the MAC instead |
| iwd Wi-Fi MAC | When iwd is on | `AddressRandomization = "network"`: a stable per-network MAC, never the factory one |
| NetworkManager MAC and connectivity | Inactive | `stable` / `stable-ssid` MACs and connectivity checks off when NM is enabled |

## Files you share

Photos, PDFs, office documents and media carry metadata that can name or locate you: GPS coordinates and camera serials in EXIF, author names and revision history in documents. `mujo-scrub FILE...` (or **Open With > Remove metadata** in the file manager) runs `mat2` and saves `NAME.cleaned.EXT` beside each original, which it never modifies. `exiftool FILE` shows what a file still carries.

It also happens automatically on copy. The `mujo-scrub-clipboard` user service watches the clipboard: when files are copied (a file manager's **Copy**), it writes scrubbed copies to `$XDG_RUNTIME_DIR/mujo-scrubbed` (RAM only, pruned after 6 hours, gone at logout) and swaps the clipboard over to them, so pasting into a browser upload, chat or mail sends the clean file. Originals are never modified. Files over 256 MiB, unsupported formats and folders pass through unchanged.

- **Not covered:** drag and drop (Wayland hands the drop directly to the target app, so nothing in between can rewrite it), browser **Choose file** dialogs, and raw image data copied from inside an app.
- **Side effect:** pasting into the file manager also yields the clean copy. Run `mujo-scrub-clipboard off` to pause it for the session, and `on` to resume it. Set `security.mujo.privacy.scrubClipboard = false` to disable it.

## Browser user agent

mujō does not spoof Brave's user agent. Brave already sends Chromium's reduced user agent, the same frozen string as every Chrome user on Linux. A custom string would no longer match what the browser reveals through Client Hints, JavaScript APIs and its TLS handshake, and that mismatch is itself a rare, trackable signal. Shields' default fingerprinting protection randomizes canvas, audio and WebGL readouts per site instead.

## Logs, sudo, and crash dumps

Unencrypted `/persist/system` logs must not capture decrypted secrets:

- **RAM-only logs:** The journal is volatile (`Storage = "volatile"`, `RuntimeMaxUse = "200M"`) and `/var/log` is no longer persisted, so no log reaches the unencrypted disk. Set `security.mujo.opsec.volatileLogs = false` to get persistent logs back while debugging a crash.
- **No sudo I/O transcripts:** `sudo` omits `log_input` and `log_output` so passwords or tokens entered under `sudo` are never written to `/var/log/sudo-io`.
- **No persistent core dumps:** `systemd-coredump` uses `Storage = "none"` and PAM sets hard `core = 0`.

## Reference

| Area | Source | Settings |
|---|---|---|
| Network privacy | `nixos/security/privacy.nix` | `SendHostname = false`, `tempAddresses = "default"`, `IPv6PrivacyExtensions = "yes"`, `addr_gen_mode = 2`, `LLMNR = "no"`, `MulticastDNS = "no"`, `security.mujo.privacy.dnsOverTls = false` |
| Wired networking | `nixos/hosts/main/_networking.nix` | `systemd-networkd` configuration for `main` |
| Mullvad VPN | `nixos/services/mullvad.nix` | `auto_connect = true`, `lockdown_mode = true`, `allow_lan = true`, `block_ads`, `block_trackers`, `block_malware` |
| SearXNG search | `nixos/services/searxng.nix`, `nixos/apps/pi-searxng-search.ts` | Rootless Podman on `127.0.0.1:8888`, `--network pasta:--no-map-gw`, 10 min idle stop |
| Flatpak updates | `nixos/apps/flatpak.nix` | Weekly `nix-flatpak` update timer against `dl.flathub.org` |
| Machine ID | `nixos/security/privacy.nix`, `nixos/core/impermanence.nix` | `security.mujo.privacy.genericMachineId = true`, `DUIDType = "link-layer"` |
| AI tools and browser | `nixos/apps/pi.nix`, `nixos/apps/brave-origin.nix` | `pi` agent config; `brave-origin` with `/etc/brave/policies/managed/mujo-privacy.json` |
| Journal and geolocation | `nixos/hosts/main/_hardware-and-services.nix` | `SystemMaxUse = "200M"`, `geoclue2` disabled |
| Metadata scrubbing | `nixos/apps/metadata-scrub.nix` | `mujo-scrub` wrapper around `mat2`, `exiftool`, "Remove metadata" desktop entry, `mujo-scrub-clipboard` service (`security.mujo.privacy.scrubClipboard = true`) |
| Sudo and core dumps | `nixos/security/users.nix`, `nixos/security/storage.nix` | No `log_input`/`log_output`, `Storage = "none"`, PAM hard `core = 0` |
