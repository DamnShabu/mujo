{
  # VMs that share the host GPU: virtio-gpu with 3D acceleration renders the
  # guest on the host's amdgpu (virglrenderer: virgl for GL, Venus for Vulkan),
  # so host and guest use the card at the same time. No passthrough, so no
  # IOMMU (devices.nix keeps it off). Linux guests use Mesa's drivers; Windows
  # guests need vgpu3d (github:fastchain/vgpu3d), see /etc/mujo/win11-3d.xml.
  #
  # Session libvirt (qemu:///session) only: VMs run as the user, and the user is
  # deliberately not in the "libvirtd" group, which would be root-equivalent.
  # The system libvirtd still runs: it links UEFI firmware into /run/libvirt,
  # which the session daemon finds through /var/lib/qemu/firmware.
  flake.nixosModules.virt = {
    config,
    lib,
    pkgs,
    ...
  }: let
    inherit (config.preferences.user) home;
    # The GPU QEMU renders on; the jail below exposes only this node of /dev/dri.
    renderNode = "pci-0000:03:00.0-render";

    # QEMU in a bubblewrap jail, used as the domains' <emulator>. A guest that
    # escapes into QEMU (through virglrenderer, a device model, ...) lands in a
    # process that has no network (passt, outside the jail, does networking),
    # sees no home directory but the VM's own files, and of /dev only KVM and
    # the render node. Not --unshare-pid: libvirt pins vCPUs by the thread IDs
    # QEMU reports, which must be host IDs. --die-with-parent: libvirt tracks
    # and kills bwrap, so QEMU must die with it.
    qemuJail = pkgs.writeShellScriptBin "qemu-jail" ''
      rt="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
      # Mesa finds GPUs by scanning /dev/dri for renderD*, so the node keeps its
      # real name; the by-path link is what the domain XML names.
      node=$(readlink -f /dev/dri/by-path/${renderNode})
      exec ${pkgs.bubblewrap}/bin/bwrap \
        --unshare-user --unshare-ipc --unshare-net --unshare-uts --unshare-cgroup-try \
        --die-with-parent --new-session \
        --ro-bind /nix/store /nix/store \
        --ro-bind /run/opengl-driver /run/opengl-driver \
        --ro-bind /run/libvirt/nix-ovmf /run/libvirt/nix-ovmf \
        --ro-bind-try /etc/localtime /etc/localtime \
        --ro-bind /sys /sys \
        --proc /proc \
        --dev /dev \
        --dev-bind /dev/kvm /dev/kvm \
        --dev-bind "$node" "$node" \
        --symlink "../$(basename "$node")" /dev/dri/by-path/${renderNode} \
        --tmpfs /tmp \
        --bind ${home}/.local/share/libvirt/images ${home}/.local/share/libvirt/images \
        --bind ${home}/.config/libvirt/qemu ${home}/.config/libvirt/qemu \
        --bind "$rt/libvirt" "$rt/libvirt" \
        -- ${config.virtualisation.libvirtd.qemu.package}/bin/qemu-system-x86_64 "$@"
    '';
  in {
    virtualisation.libvirtd = {
      enable = true;
      # x86 only: no other targets, no ARM/RISC-V/LoongArch edk2 images (~290 MiB).
      # No capstone (debug-log disassembler), brltty (braille display), or rutabaga
      # (gfxstream; 3D here is virglrenderer) (-66 MiB). Rebuilds qemu.
      qemu.package =
        (pkgs.qemu_kvm.override {
          capstoneSupport = false;
          brlttySupport = false;
          rutabagaSupport = false;
        }).overrideAttrs (o: {
          postFixup =
            (o.postFixup or "")
            + ''
              rm $out/share/qemu/edk2-{aarch64,arm,riscv,loongarch64}-* $out/share/qemu/firmware/60-edk2-{aarch64,arm,riscv64,loongarch64}.json
            '';
        });
    };
    # Cloud Hypervisor driver unused (QEMU only); its unit kept cloud-hypervisor (-15 MiB).
    systemd.services.virtchd.enable = false;
    # No Xen guests (QEMU/KVM only): drops xen and OVMF-xen. An overlay so
    # virt-manager's libvirt-python shares it (-130 MiB).
    nixpkgs.overlays = [(_: prev: {libvirt = prev.libvirt.override {enableXen = false;};})];
    programs.virt-manager.enable = true;
    # Windows 11 refuses to install without a TPM. Here, not in
    # libvirtd.qemu.swtpm: that only reaches the system daemon's PATH.
    environment.systemPackages = [
      pkgs.swtpm
      qemuJail
      # libvirt runs `passt` from PATH for <backend type="passt"/>. passt maps
      # the guest's gateway address to the host's loopback by default, which
      # handed the guest every 127.0.0.1 service (SPICE, adb, OpenRGB, ...).
      # DNS goes to the resolver the host itself uses: the guest's DNS server is
      # a fake address (198.18/15 is reserved for benchmarks, so never real;
      # link-local 169.254 is never routed) that passt forwards, ports 53 and
      # 853 only, to resolved's upstream (Mullvad's, read at VM start). Not to
      # the 127.0.0.53 stub: passt reaches loopback only with the gateway map.
      (pkgs.writeShellScriptBin "passt" ''
        dns=$(${pkgs.gawk}/bin/awk '/^nameserver/ {print $2; exit}' /run/systemd/resolve/resolv.conf)
        exec ${pkgs.passt}/bin/passt --no-map-gw \
          --dns-forward 198.18.0.53 --dns 198.18.0.53 ''${dns:+--dns-host "$dns"} "$@"
      '')
      # Linked clone of the win11 VM: a qcow2 overlay on the read-only, debloated
      # win11-base.qcow2, so a clone costs only what it writes. virt-clone copies
      # the domain (new UUID, MAC, NVRAM); each clone gets a fresh TPM, which is
      # why the base must stay free of BitLocker.
      (pkgs.writeShellApplication {
        name = "win-clone";
        # libvirt's qemu has qemu-img; qemu-utils would be a second qemu (-28 MiB)
        runtimeInputs = [config.virtualisation.libvirtd.qemu.package pkgs.virt-manager];
        text = ''
          name=''${1:?usage: win-clone NAME}
          dir="$HOME/.local/share/libvirt/images"
          qemu-img create -q -f qcow2 -b "$dir/win11-base.qcow2" -F qcow2 "$dir/$name.qcow2"
          virt-clone --connect qemu:///session --original win11 --name "$name" \
            --file "$dir/$name.qcow2" --preserve-data \
            || { rm -f "$dir/$name.qcow2"; exit 1; }
        '';
      })
    ];

    # Client for the Sunshine streaming host inside the Windows VM (the
    # portForward entries in the XML below). Flatpak like the other GUI apps;
    # ~/.var/app is persisted already.
    services.flatpak.packages = ["com.moonlight_stream.Moonlight"];

    programs.dconf.profiles.user.databases = [
      {
        settings."org/virt-manager/virt-manager/connections" = {
          uris = ["qemu:///session"];
          autoconnect = ["qemu:///session"];
        };
      }
    ];

    # Venus runs the guest's Vulkan in a separate virgl_render_server, which
    # libvirt's seccomp sandbox (always spawn=deny) forbids it to start. The
    # domains switch QEMU's filter on themselves, with spawn allowed (the
    # -sandbox qemu:arg in the XML below).
    hjem.users.${config.preferences.user.name}.files.".config/libvirt/qemu.conf".text = ''
      seccomp_sandbox = 0
      # libvirt raises RLIMIT_CORE to unlimited by default; the hardened hard
      # limit is 0, so the raise fails and QEMU never starts. No core dumps.
      max_core = 0
    '';

    # Domain XML, UEFI vars, TPM state and disk images are user data: encrypted
    # volume. Not all of ~/.config/libvirt: qemu.conf above lives beside them.
    persistence.data.directories = [
      ".config/libvirt/qemu"
      ".config/libvirt/storage"
      ".config/libvirt/secrets"
      ".local/share/libvirt"
    ];

    # A console back on win11 when Moonlight cannot reach it:
    #   virt-xml -c qemu:///session win11 --add-device --graphics spice,listen=socket
    # vgpu3d's docs/examples/WIN11_3D.xml, adapted to session libvirt: disks
    # under the persisted images dir, user-mode network (no "default" network
    # in the session), the RX 9060 XT's render node, no hardcoded emulator.
    environment.etc."mujo/win11-3d.xml".text = ''
      <domain type="kvm" xmlns:qemu="http://libvirt.org/schemas/domain/qemu/1.0">
        <name>win11</name>
        <metadata>
          <libosinfo:libosinfo xmlns:libosinfo="http://libosinfo.org/xmlns/libvirt/domain/1.0">
            <libosinfo:os id="http://microsoft.com/win/11"/>
          </libosinfo:libosinfo>
        </metadata>
        <memory unit="GiB">16</memory>
        <!-- Shared memory: Venus blob resources map guest pages on the host. -->
        <memoryBacking>
          <source type="memfd"/>
          <access mode="shared"/>
        </memoryBacking>
        <vcpu placement="static">12</vcpu>
        <!-- vCPUs on 6 P-cores (host 4-15, both threads); everything else of
             QEMU, including the Venus render servers, on the rest (P-cores
             0-3 and the E-cores). Windows schedules badly across mixed cores. -->
        <cputune>
          ${lib.concatMapStrings (v: ''<vcpupin vcpu="${toString v}" cpuset="${toString (v + 4)}"/>'') (lib.range 0 11)}
          <emulatorpin cpuset="0-3,16-31"/>
        </cputune>
        <!-- Secure Boot capable but no keys enrolled: Windows 11 setup is
             satisfied and test signing (vgpu3d is test-signed) still works. -->
        <os firmware="efi">
          <type arch="x86_64" machine="q35">hvm</type>
          <firmware>
            <feature enabled="no" name="enrolled-keys"/>
            <feature enabled="yes" name="secure-boot"/>
          </firmware>
          <loader secure="yes"/>
        </os>
        <features>
          <acpi/>
          <apic/>
          <hyperv mode="custom">
            <relaxed state="on"/>
            <vapic state="on"/>
            <spinlocks state="on" retries="8191"/>
            <vpindex state="on"/>
            <runtime state="on"/>
            <synic state="on"/>
            <stimer state="on"><direct state="on"/></stimer>
            <reset state="on"/>
            <frequencies state="on"/>
            <tlbflush state="on"/>
            <ipi state="on"/>
          </hyperv>
          <vmport state="off"/>
          <smm state="on"/>
        </features>
        <cpu mode="host-passthrough" check="none" migratable="on">
          <topology sockets="1" dies="1" cores="6" threads="2"/>
        </cpu>
        <clock offset="localtime">
          <timer name="rtc" tickpolicy="catchup"/>
          <timer name="pit" tickpolicy="delay"/>
          <timer name="hpet" present="no"/>
          <timer name="hypervclock" present="yes"/>
        </clock>
        <pm>
          <suspend-to-mem enabled="no"/>
          <suspend-to-disk enabled="no"/>
        </pm>
        <devices>
          <!-- QEMU in its jail (qemu-jail above), never the bare binary. -->
          <emulator>/run/current-system/sw/bin/qemu-jail</emulator>
          <!-- SATA and e1000e so setup runs without drivers; after installing
               virtio-win-guest-tools, switch to virtio (bus="virtio",
               cache="none" io="native") as the win11 VM has. -->
          <disk type="file" device="disk">
            <driver name="qemu" type="qcow2" discard="unmap"/>
            <source file="${home}/.local/share/libvirt/images/win11.qcow2"/>
            <target dev="sda" bus="sata"/>
            <boot order="2"/>
          </disk>
          <disk type="file" device="cdrom">
            <driver name="qemu" type="raw"/>
            <source file="${home}/.local/share/libvirt/images/Win11_x64.iso"/>
            <target dev="sdb" bus="sata"/>
            <readonly/>
            <!-- First: Windows setup boots only on a keypress, else falls through to the disk. -->
            <boot order="1"/>
          </disk>
          <controller type="usb" model="qemu-xhci" ports="15"/>
          <tpm model="tpm-crb">
            <backend type="emulator" version="2.0"/>
          </tpm>
          <interface type="user">
            <!-- passt, outside QEMU's jail, with the loopback map off (passt above). -->
            <backend type="passt"/>
            <!-- Sunshine (Moonlight host) in the guest, reachable from this PC
                 only: passt binds the host's 127.0.0.1, never the LAN. Inbound
                 only; the guest still sees none of the host's loopback. -->
            <portForward proto="tcp" address="127.0.0.1">
              <range start="47984"/>
              <range start="47989" end="47990"/>
              <range start="48010"/>
            </portForward>
            <portForward proto="udp" address="127.0.0.1">
              <range start="47998" end="48000"/>
            </portForward>
            <model type="e1000e"/>
          </interface>
          <channel type="unix">
            <target type="virtio" name="org.qemu.guest_agent.0"/>
          </channel>
          <channel type="spicevmc">
            <target type="virtio" name="com.redhat.spice.0"/>
          </channel>
          <input type="tablet" bus="usb"/>
          <input type="keyboard" bus="usb"/>
          <!-- SPICE first; egl-headless renders on the GPU, SPICE ships frames.
               For installing only: once Sunshine and the Virtual Display
               Driver run in the guest, win11 drops SPICE (graphics, the
               spicevmc channel, audio type="none") and is used via Moonlight;
               win-clone copies win11, so clones have no SPICE either. -->
          <!-- On a Unix socket: on TCP the unauthenticated console was open to
               every local process, the guest's own network included. No
               clipboard or file transfer: a guest that writes the host's
               clipboard is one paste away from a host terminal. -->
          <graphics type="spice">
            <listen type="socket"/>
            <clipboard copypaste="no"/>
            <filetransfer enable="no"/>
          </graphics>
          <graphics type="egl-headless">
            <gl rendernode="/dev/dri/by-path/pci-0000:03:00.0-render"/>
          </graphics>
          <video>
            <model type="virtio" heads="1" primary="yes">
              <acceleration accel3d="yes"/>
            </model>
          </video>
          <sound model="ich9"/>
          <audio id="1" type="spice"/>
          <memballoon model="virtio"/>
          <rng model="virtio">
            <backend model="random">/dev/urandom</backend>
          </rng>
        </devices>
        <!-- libvirt has no XML for blob/hostmem/venus yet. -->
        <qemu:commandline>
          <!-- Venus hands the guest every host Vulkan device; without this,
               llvmpipe (CPU, "62 GB VRAM") shows up beside the Radeon. -->
          <qemu:env name="VK_DRIVER_FILES" value="/run/opengl-driver/share/vulkan/icd.d/radeon_icd.x86_64.json"/>
          <qemu:arg value="-global"/><qemu:arg value="virtio-vga-gl.blob=true"/>
          <qemu:arg value="-global"/><qemu:arg value="virtio-vga-gl.hostmem=4G"/>
          <qemu:arg value="-global"/><qemu:arg value="virtio-vga-gl.venus=true"/>
          <!-- QEMU's seccomp filter, minus the two parts Venus needs: spawning
               virgl_render_server, and its setpgid (elevateprivileges; no gain
               in the jail: no capabilities, no-new-privs, one mapped uid).
               libvirt's own seccomp_sandbox stays 0 (qemu.conf) because it
               always denies spawn; its trailing -sandbox off is a no-op, as
               a seccomp filter cannot be removed once QEMU installs it. -->
          <qemu:arg value="-sandbox"/>
          <qemu:arg value="on,obsolete=deny,elevateprivileges=allow,spawn=allow,resourcecontrol=deny"/>
        </qemu:commandline>
      </domain>
    '';
  };
}
