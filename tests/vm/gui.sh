#!/usr/bin/env bash
# The VM of run.sh with a screen nobody sees: virtio-gpu with virgl, rendered
# off-screen on the host's GPU. Drive it through the sockets in DIR:
#   DIR/qmp     QMP: screendump, send-key, input-send-event (usb-tablet clicks)
#   DIR/serial  ttyS0, root logged in
#   DIR/vnc     the screen, for a VNC viewer
#
#   bash tests/vm/gui.sh DIR
set -euo pipefail
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
dir=$(realpath "${1:?usage: gui.sh DIR}")
mkdir -p "$dir"
rm -f "$dir/qmp" "$dir/serial"
vm=$(nix build --impure --no-link --print-out-paths --expr "
  let f = builtins.getFlake \"$repo\";
  in (f.nixosConfigurations.main.extendModules {
       modules = [ $repo/tests/vm/disko-vm.nix $repo/tests/vm/gui-vm.nix ${MUJO_VM_MODULES:-} ];
     }).config.system.build.vmWithDisko
")
cd "$dir"
# egl-headless copies the GL frames into a surface only for another display:
# the VNC socket is what makes screendump work.
export QEMU_OPTS="-vga none -device virtio-vga-gl -display egl-headless,gl=on -vnc unix:$dir/vnc
  -qmp unix:$dir/qmp,server,nowait -serial unix:$dir/serial,server,nowait"
unset MUJO_VM_PW MUJO_VM_PWHASH
exec "$vm/bin/disko-vm"
