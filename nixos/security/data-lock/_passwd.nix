# passwd changes the login and the data's LUKS password together, and /persist/passwd.
# Imported by data-lock.nix.
{
  config,
  lib,
  pkgs,
  ...
}: let
  user = config.persistence.user;
  device = "/dev/btrfs_vg/data";
in {
  # The data's password is the login password, always: passwd changes
  # both, and /persist/passwd (hashedPasswordFile), which a boot reads
  # back into the tmpfs /etc/shadow. Only while the data is open: the new
  # key goes in with the volume key from the dm table, the old ones out.
  # unix is required instead of sufficient so the rule after it runs,
  # with the new password pam_unix set.
  # /persist/passwd is on the unencrypted disk and has the volume's
  # password: whoever holds the SSD guesses against this hash, not the LUKS
  # argon2id (1 GiB, t=11). yescrypt cost 11 is ~0.6 s a guess here (the
  # default 5 is ~30 ms), paid by sudo and the lock screen once each. Both
  # pam_unix (/etc/shadow) and the persisted copy use it.
  # ponytail: still offline-crackable for a weak password; encrypting the
  # root volume is what takes the hash off plain disk.
  security.pam.services.passwd = let
    pamExec = "${config.security.pam.package}/lib/security/pam_exec.so";
    unixOrder = config.security.pam.services.passwd.rules.password.unix.order;
    rounds = 11;
  in {
    enableGnomeKeyring = true;
    rules.password.unix.control = lib.mkForce "required";
    rules.password.unix.settings.rounds = lib.mkForce rounds;
    rules.password.mujo-data-open = {
      order = unixOrder - 100;
      control = "requisite";
      modulePath = pamExec;
      # seteuid: as root, not the real uid (passwd is setuid, run by the user)
      args = [
        "stdout"
        "seteuid"
        (toString (pkgs.writeShellScript "mujo-passwd-check" ''
          [ "$PAM_USER" = ${user} ] || exit 0
          [ -e /dev/mapper/data ] && ! ${pkgs.lvm2}/bin/dmsetup info data | ${pkgs.gnugrep}/bin/grep -q SUSPENDED && exit 0
          echo "the data is locked: unlock it first, its password changes too"
          exit 1
        ''))
      ];
    };
    rules.password.mujo-data-key = {
      order = unixOrder + 50;
      control = "required";
      modulePath = pamExec;
      args = [
        "stdout"
        "seteuid"
        "expose_authtok"
        (toString (pkgs.writeShellScript "mujo-passwd-sync" ''
          set -eu
          PATH=${lib.makeBinPath [pkgs.coreutils pkgs.cryptsetup pkgs.lvm2 pkgs.jq pkgs.mkpasswd]}
          [ "$PAM_USER" = ${user} ] || exit 0
          # pam_exec ends the password with a NUL
          pw=$(tr -d '\0')
          umask 077
          vk=$(mktemp /run/mujo-vk.XXXXXX)
          trap 'rm -f "$vk"' EXIT
          hex=$(dmsetup table --showkeys data | cut -d' ' -f5)
          case $hex in
            :*) echo "the data was opened with its key in the keyring: log out and in, then run passwd again"; exit 1 ;;
          esac
          printf %s "$hex" | tr a-f A-F | basenc --base16 -d > "$vk"
          # Password slots only: a slot a token names (systemd-cryptenroll's
          # TPM2, FIDO2, recovery key) is not this password's, and stays.
          old=$(cryptsetup luksDump --dump-json-metadata ${device} |
            jq -r '[.tokens[].keyslots[]] as $t | .keyslots | keys - $t | .[]')
          printf %s "$pw" | cryptsetup luksAddKey -q --volume-key-file "$vk" ${device} /dev/stdin
          # The hash first: a failure after this leaves the old slots too,
          # never a volume whose password the login no longer knows.
          printf %s "$pw" | mkpasswd -m yescrypt -R ${toString rounds} -s > /persist/passwd.new
          chown 0:0 /persist/passwd.new
          mv /persist/passwd.new /persist/passwd
          for k in $old; do cryptsetup luksKillSlot -q ${device} "$k"; done
        ''))
      ];
    };
  };
}
