# Placeholder replaced by the installer with hardware-configuration and disk/LUKS settings.
{lib, ...}: {
  disko.devices.disk.main.device = lib.mkDefault "/dev/vda";
}
