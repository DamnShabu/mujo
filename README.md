# mujō

A ready-made Linux desktop built on [NixOS](https://nixos.org): a clean tiling desktop (Niri with the yami shell), privacy and security settings switched on out of the box, and your personal files kept on an encrypted drive.

- **The system resets every time you boot.** Anything that changed outside your home folder (stray config, leftover files, malware that tried to dig in) is gone after a restart.
- **Your files stay, encrypted.** Your home folder lives on an encrypted volume that only your password opens. Without it, a stolen laptop or a pulled-out drive shows nothing.
- **One password does everything:** it logs you in and unlocks your files.

> mujō is a personal project. It works on the author's machines and on regular x86_64 PCs, but it isn't a polished distribution with support. Back up anything you care about before installing.

## What you need

- A 64-bit PC (Intel or AMD) with a disk of **at least 64 GB**. **The whole disk gets erased.**
- A USB stick (2 GB or more).
- An internet connection. A network cable is easiest; Wi-Fi works too.
- Preferably a PC that starts in **UEFI** mode (almost every PC from the last ten years). Older "legacy BIOS" PCs work too, with fewer security features.
- NVIDIA graphics cards are untested (they'd use the basic open-source driver). AMD and Intel graphics work.

## Install

### 1. Make a bootable USB stick

1. Download the **NixOS minimal ISO** (64-bit Intel/AMD) from <https://nixos.org/download/#nixos-iso>.
2. Write it to the USB stick with a tool like [balenaEtcher](https://etcher.balena.io) or [Ventoy](https://www.ventoy.net). This erases the stick.

### 2. Start the PC from the stick

1. Plug the stick in and turn the PC on. Open the boot menu (usually **F12**, **F11**, **F8** or **Esc** right at power-on) and pick the USB stick.
2. If the PC refuses to start from the stick, enter the firmware setup (usually **Del** or **F2**) and turn **Secure Boot off** for now. You can turn it back on after installing (see [Secure Boot](#secure-boot)).
3. You'll land at a text prompt (`[nixos@nixos:~]$`).

### 3. Connect to the internet

- **Network cable:** nothing to do.
- **Wi-Fi:** run `sudo systemctl start wpa_supplicant`, then `wpa_cli`, and in it:
  ```
  add_network
  set_network 0 ssid "YOUR-WIFI-NAME"
  set_network 0 psk "YOUR-WIFI-PASSWORD"
  enable_network 0
  quit
  ```

Check with `ping -c 2 nixos.org`.

### 4. Run the installer

```bash
sudo bash -c "$(curl -fsSL https://raw.githubusercontent.com/DamnShabu/mujo/main/nixos/hosts/generic/install.sh)"
```

It opens right away. While you answer the first questions, it downloads the rest in the background, ready-made from this project's cache (`mujo-cache.cachix.org`), so nothing has to be compiled.

The installer guides you through 11 short steps:

1. **Checks** your PC and the internet connection.
2. **Welcome.** Confirm you want to continue.
3. **Disk.** Pick the disk to install on. The USB stick and small disks are hidden.
4. **Account.** Pick a username and a password.
   **Choose the password carefully:** it's your login *and* the key to your files. **It can't be recovered.** If you forget it, your files are lost.
5. **Confirm.** Type the disk's name (e.g. `nvme0n1`) to confirm it may be erased.
6. – 11. **Sit back.** It sets up the disk, downloads the system with a progress bar, and installs it. Most of the time is the download (about 3 GB), so it depends on your connection.

When it says **INSTALLATION COMPLETE**, choose **Yes** to restart and pull out the USB stick.

**Just want to look?** `--demo` walks through every screen with a fake disk and changes nothing. It runs on any Linux machine with Nix:
`bash -c "$(curl -fsSL https://raw.githubusercontent.com/DamnShabu/mujo/main/nixos/hosts/generic/install.sh)" _ --demo`

(With Nix flakes you can also start it as `sudo nix --extra-experimental-features 'nix-command flakes' run --accept-flake-config github:DamnShabu/mujo#install`; that waits for all downloads before the first screen.)

## First start

1. The desktop starts behind a **lock screen**. Type your password: it logs you in and opens your encrypted files.
2. "Guest" on the lock screen opens a separate guest account with no access to your files. Its files are wiped when it logs out.
3. **Wi-Fi** on the installed system: open a terminal and run `iwctl`. In it, `device list` shows your Wi-Fi device's name (often `wlan0`); then `station wlan0 connect "YOUR-WIFI-NAME"`.

## Everyday use

**Change your password:** run `passwd` while you're logged in (your files must be unlocked). It changes the login and the file encryption together.

**Change the system:** the whole system is described by the files in `~/nixconf`. Edit them, then apply:

```bash
nh os switch ~/nixconf
```

If a change breaks something, restart and pick an earlier version in the boot menu (hold **Space** while the PC starts).

**Install a program for good:** add it to the configuration in `~/nixconf` (e.g. `environment.systemPackages` in a module) and run `nh os switch ~/nixconf`. Most programs installed any other way disappear at the next restart, because the system resets.

## Secure Boot

Secure Boot makes the PC refuse to start anything that isn't signed by *your* keys. The installer prepares everything; the last step happens in the firmware, once:

1. Start the installed system and unlock it once. Your Secure Boot keys are created then.
2. Restart into the firmware setup (usually **Del** or **F2**). In one visit:
   - clear / reset the **Secure Boot keys** (this is called "Setup Mode"; the wording differs per vendor),
   - turn **Secure Boot on**,
   - set a **firmware setup password** and turn off starting from USB, so nobody can simply switch it off again.
3. Save and restart. The PC enrolls your keys by itself on this start.
4. Check it in a terminal: `mujo-secureboot status` should say **ENABLED (Enforcing)**.

If the PC won't start afterwards, turn Secure Boot off in the firmware again. Everything else keeps working.

Legacy BIOS PCs can't use Secure Boot.

## Troubleshooting

- **The installer stopped with an error.** The last lines of the log are shown on screen; the full log is in `/tmp/mujo-install.log` on the USB system. Nothing was half-installed in a way that matters: fix the cause (usually the internet connection) and run the install command again.
- **Forgot the password.** There's no way back in: the files are encrypted with it. Reinstall and restore from your backup.
- **Black screen or no picture after installing.** Restart and choose an earlier version in the boot menu (hold **Space** while the PC starts), or reinstall.

## For tinkerers

- `AGENTS.md` is the technical reference: commands, design rules, where everything lives.
- `docs/` holds the security, storage and privacy design documents.
- The installed system is the `generic` configuration (`nixos/hosts/generic/`); this repo's author's own PC is `main`.

<details>
<summary>Installing by hand, without the guided installer</summary>

From a copy of this repo on the NixOS USB system (`git clone https://github.com/DamnShabu/mujo nixconf && cd nixconf`):

```bash
# 1. Your username, this PC's hardware, and no store-verify key yet
#    (an unsigned fresh install would otherwise stop at boot; see docs/physical-security.md §2c).
echo "<username>" > nixos/core/username
# Edit nixos/hosts/generic/_machine.nix: hardware config (nixos-generate-config --show-hardware-config)
# plus disko.devices.disk.main.device = "/dev/disk/by-id/…";
rm -f nixos/security/store-verify.pub
git add -A

# 2. Partition, format and mount the disk (it asks for the encryption password).
sudo nix --extra-experimental-features 'nix-command flakes' \
  run github:nix-community/disko -- --mode destroy,format,mount --flake .#generic

# 3. Login password.
nix-shell -p mkpasswd --run 'mkpasswd -m yescrypt -R 11 -s' | sudo tee /mnt/persist/passwd >/dev/null
sudo chmod 600 /mnt/persist/passwd

# 4. Put the repo on the encrypted volume as ~/nixconf.
sudo mkdir -p /tmp/userdata
sudo mount -t btrfs -o subvol=userdata,noatime,compress=zstd:1 /dev/mapper/data /tmp/userdata
sudo install -d -o 1000 -g 100 -m 700 /tmp/userdata/home/user
sudo cp -a . /tmp/userdata/home/user/nixconf
sudo chown -R 1000:100 /tmp/userdata/home/user/nixconf
sudo umount /tmp/userdata

# 5. Install, then restart.
sudo nixos-install --flake .#generic --root /mnt --no-root-passwd
```

</details>
