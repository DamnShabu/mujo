# OPSEC checklist

This document walks through the tactics in dzuma's "The OPSEC Iceberg Explained" video, tier by tier, and records for each one whether mujō already covers it, adds it in `nixos/security/opsec.nix`, or leaves it to you because it is a habit, a hardware choice, or a different operating system.

## At a glance

- **Added:** RAM-only logs, Tor Browser, `age` and `minisign`, `mujo-photo-anon` for camera-sensor fingerprints, and POST queries on the local SearXNG.
- **Already covered:** LUKS, Mullvad with a kill switch, an amnesic root, open-source software, a self-hosted search engine, a guest account, and a USB device allowlist.
- **Left to you:** Accounts, messengers, phones, payments, firmware, and alternative networks.

## What mujō adds

| Tactic (tier) | What changed | Trade-off |
| :--- | :--- | :--- |
| Avoid systemd's binary logs (3) | `security.mujo.opsec.volatileLogs`: the journal is `Storage=volatile` and `/var/log` (auditd, wtmp, btmp) is no longer bound to `/persist/system`, so logs live in RAM and are gone at power-off. | `journalctl -b -1` no longer exists after a crash. Set the option to `false` while debugging one. |
| Fingerprinting paradox / Tor Browser (2) | `tor-browser` is installed. Every Tor Browser user presents the same fingerprint, and its profile sits in the tmpfs home, so it is wiped at reboot as Tails would do. | It runs over Mullvad (Tor over VPN). Keep Brave for everyday logins and Tor Browser for what must not be tied to you. |
| Disable JavaScript (3) | Tor Browser's shield menu has a **Safest** level, which turns JavaScript off. | Many sites break. Use it per task. |
| age and minisign over PGP (3) | `age` and `minisign` are installed. | None. |
| PRNU sensor fingerprint (4) | `mat2` (`mujo-scrub`) removes tags but not the sensor noise. `mujo-photo-anon [-s PERCENT] PHOTO...` saves `NAME.anon.jpg` beside each photo: rotated upright, scaled to 50% (10 to 90), light Gaussian noise, JPEG quality 85, every tag stripped. The original is never changed. | It weakens the fingerprint but does not defeat a lab that holds other photos from your camera. For that, use a camera that is not tied to you. |
| SearXNG over POST (3) | `server.method: "POST"` in the local SearXNG, so queries from its web page stay out of URLs, browser history and `Referer` headers. | None. `pi`'s JSON `GET` requests still work. |

After the first switch with `volatileLogs` on, the old logs are still on disk in `/persist/system/var/log`. mujō does not delete them for you. To remove them, run `sudo rm -rf /persist/system/var/log`.

## Already covered

| Tactic (tier) | Where |
| :--- | :--- |
| Disk encryption without key escrow (1) | LUKS2 data volume, no recovery key ([storage model](storage-model.md)) |
| VPN with no logs (1) | Mullvad with lockdown mode and DNS blocking (`nixos/services/mullvad.nix`) |
| Open source over closed source (1) | The whole system is NixOS. Closed apps run as Flatpaks. |
| Password manager (1) | Self-hosted Vaultwarden |
| Pi-hole over NextDNS (3) | Mullvad's DNS filters ads and trackers inside the tunnel, with no third-party resolver account |
| Self-hosted search (3) | Local, socket-activated SearXNG through Mullvad (`nixos/services/searxng.nix`) |
| Prompts in shell history (3) | fish history is on the encrypted cache volume. A command that starts with a space is not saved. |
| Tails-style amnesia (3) | `/` is a tmpfs, and only declared state survives ([storage model](storage-model.md)) |
| Compartmentalized identities (3) | The `guest` account, wiped on logout, plus separate browsers |
| GrapheneOS USB rules (3) | usbguard blocks unknown USB devices except plain hubs, sticks and keyboards (`nixos/hosts/main/_usbguard.nix`) |
| GrapheneOS auto-reboot (3) | `mujo-sentry` wipes the data key on anomalies, and suspend after 10 idle minutes drops it ([physical security](physical-security.md)) |
| Eliminate metadata | `mujo-scrub` and the clipboard scrubber strip EXIF and document metadata; a shared machine ID, no DHCP hostname and IPv6 privacy addresses ([privacy model](privacy-model.md)) |

## Left to you

These are habits, accounts, hardware or a different OS, so no setting in this repository can do them:

- **Accounts and messaging (1 to 4):** Proton or Tuta mail split from your VPN provider; Signal over Telegram; self-hosted Matrix or XMPP with OMEMO over Tor.
- **Phishing (1):** Check domains before you type a password. A password manager that autofills only on the real domain helps.
- **Phones (2, 3):** GrapheneOS, with its duress PIN and USB-C blocking.
- **Payments (2, 3):** Monero, or Bitcoin without KYC exchanges.
- **Firmware (3):** me_cleaner and Libreboot only support older boards. The i9-14900K's Intel ME cannot be removed.
- **Hidden volumes (2):** VeraCrypt-style deniability. A duress password that destroys the LUKS header could be added to the lock screen, but one mistyped password would erase everything, so it was left out.
- **Whonix and Qubes (3, 4):** Different operating systems. Running Whonix VMs through `virt.nix` is possible, but this repository does not set it up.
- **VPN obfuscation (2, 4):** Shadowsocks, VLESS with Reality, Hysteria 2. Mullvad offers Shadowsocks and QUIC obfuscation in its app settings if your network blocks WireGuard.
- **Alternative networks (3, 5):** I2P, Yggdrasil, Reticulum, LoRa, DN42, sneakernet.

## Reference

| Area | Source | Settings |
| :--- | :--- | :--- |
| Volatile logs | `nixos/security/opsec.nix`, `nixos/core/impermanence.nix` | `security.mujo.opsec.volatileLogs = true`, `Storage = "volatile"`, `RuntimeMaxUse = "200M"` |
| Tools | `nixos/security/opsec.nix` | `security.mujo.opsec.tools = true`: `tor-browser`, `age`, `minisign`, `mujo-photo-anon` |
| Search | `nixos/services/searxng.nix` | `server.method: "POST"` |
