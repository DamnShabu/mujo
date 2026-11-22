# The VM with a screen, for the login and lock screens (tests/vm/gui.sh). The
# GPU and the control sockets are in gui.sh's QEMU_OPTS: disko.tests.extraConfig
# merges shallowly, and disko-vm.nix already sets virtualisation.qemu.options.
{
  disko.tests.extraConfig.virtualisation.graphics = true;
}
