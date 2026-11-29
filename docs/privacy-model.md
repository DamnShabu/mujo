# Privacy & Metadata Minimization Model

This document describes what network traffic and identifiers leave a mujō machine, how DNS, VPN, search, and updates are wired, and how logs and crash dumps are kept from leaking local secrets.

## 1. Philosophy: Minimal Unique Entropy

Mujō aims to **minimize unique entropy** rather than spoof aggressively. Spoofing unusual values (or rotating MAC addresses on every wired connection) often makes a device stand out more on a network while breaking DHCP reservations. Instead, mujō suppresses unnecessary broadcasts and identifiers — hostnames in DHCP, LLMNR/mDNS, and MAC-derived IPv6 interface IDs (`nixos/security/privacy.nix`).

On `main`, networking uses `systemd-networkd` over wired Ethernet (`nixos/hosts/main/_networking.nix`). Because `networkd` has no per-network `stable` MAC policy, the wired NIC uses its factory MAC on the local LAN; the NetworkManager `stable` / `stable-ssid` rules in `nixos/security/privacy.nix` are present only for hosts that enable `networking.networkmanager.enable`.

## 2. What Leaves the Machine

```mermaid
flowchart LR
    subgraph Host["Mujō Host"]
        Apps["Apps & Brave Origin"]
        Pi["pi coding agent\n(apps/pi.nix)"]
        Searx["SearXNG podman\n127.0.0.1:8888"]
        Flatpak["flatpak-update timer\n(weekly)"]
        Resolved["systemd-resolved\n(LLMNR/mDNS off)"]
    end

    VPN["Mullvad Tunnel\n(lockdown_mode = true,\nad/tracker/malware DNS block)"]

    Apps --> VPN
    Pi -->|"prompts & code"| VPN
    Pi -->|"web_search"| Searx
    Searx -->|"pasta --no-map-gw"| VPN
    Flatpak --> VPN
    Resolved --> VPN

    VPN -->|"relays & Mullvad DNS"| Net["Internet"]
    VPN -->|"model APIs"| Vendors["Model Vendors"]
    VPN -->|"metasearch"| Search["Upstream Engines"]
    VPN -->|"runtimes & Mesa"| Flathub["dl.flathub.org"]
```

- **Mullvad VPN (`nixos/services/mullvad.nix`):** Configured with `auto_connect = true` and `lockdown_mode = true` (kill switch: no internet traffic leaves outside the tunnel even when disconnected or with the daemon stopped). `allow_lan = true` stays on for local Moonlight and LAN Minecraft.
- **DNS (`nixos/security/privacy.nix`, `nixos/services/mullvad.nix`):** While Mullvad is active, the Mullvad daemon manages DNS and enables `block_ads`, `block_trackers`, and `block_malware`. `security.mujo.privacy.dnsOverTls` defaults to `false` so `systemd-resolved` does not conflict with Mullvad during tunnel transitions. `LLMNR` and `MulticastDNS` are disabled (`no`).
- **SearXNG (`nixos/services/searxng.nix`):** `pi`'s `web_search` tool (`nixos/apps/pi-searxng-search.ts`) queries a socket-activated rootless Podman SearXNG instance on `127.0.0.1:8888` (`--network pasta:--no-map-gw`, stopping after 10 idle minutes). Queries still leave the machine to upstream search engines through Mullvad; Wikipedia, Wikidata, and OSM engines stay disabled so no `contact_url` User-Agent is sent.
- **Flatpak & Nix updates (`nixos/apps/flatpak.nix`):** `nix-flatpak` runs a weekly auto-update timer against `dl.flathub.org` to keep apps, runtimes, and Mesa GL extensions current. Nix itself sends no usage telemetry; system rebuilds fetch closures from configured substituters.
- **Telemetry & AI tools (`nixos/apps/pi.nix`, `nixos/hosts/main/_hardware-and-services.nix`):** `geoclue2` is disabled. There is no global analytics opt-out variable, and `pi` sends prompts and code to its configured model vendors — treat agent sessions as attributable. `brave-origin` (`nixos/apps/brave-origin.nix`) is installed without a declaratively managed profile or sandbox.

## 3. Network-Layer Controls (`nixos/security/privacy.nix`)

| Control | Active on `main` (`networkd`) | Setting |
|---|---|---|
| DHCP hostname | Yes | `dhcpV4Config.SendHostname = false`, `dhcpV6Config.SendHostname = false` |
| IPv6 temporary addresses | Yes | `networking.tempAddresses = "default"`, `IPv6PrivacyExtensions = "yes"` |
| IPv6 interface IDs | Yes | `addr_gen_mode = 2` (RFC 7217), `IPv6LinkLocalAddressGenerationMode = "stable-privacy"`, `Token = "prefixstable"` |
| LLMNR & mDNS | Yes | `services.resolved.settings.Resolve`: `LLMNR = "no"`, `MulticastDNS = "no"` |
| DNS-over-TLS | Off by default | `security.mujo.privacy.dnsOverTls = false` (enable only without Mullvad) |
| NM MAC & connectivity | Inactive (`networkmanager.enable = false`) | `wifi.macAddress = "stable-ssid"`, `ethernet.macAddress = "stable"`, `[connectivity] enabled=false` |

## 4. Logs, Sudo, and Crash Dumps

To keep decrypted secrets out of unencrypted `/persist/system` logs:

- **Bounded journal:** `services.journald.settings.Journal.SystemMaxUse = "200M"` (`nixos/hosts/main/_hardware-and-services.nix`).
- **No sudo I/O transcripts:** `nixos/security/users.nix` omits `log_input` and `log_output` so passwords or tokens entered under `sudo` are never written to `/var/log/sudo-io`.
- **No persistent core dumps:** `nixos/security/storage.nix` sets `Storage = "none"` on `systemd-coredump` and PAM hard `core = 0`.
