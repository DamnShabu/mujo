{pkgs, ...}: {
  hardware.cpu.intel.updateMicrocode = true;
  # Only this CPU's microcode (CPUID 0xB0671, Raptor Lake B0: 13th/14th-gen
  # i9/i7 K) in the initrd: 242 KiB instead of every Intel CPU's, 16 MiB per
  # generation on /boot. A CPU with another signature gets no early update;
  # drop this override when swapping to one.
  hardware.cpu.intel.microcodePackage = pkgs.runCommand "microcode-intel-b0671" {} ''
    mkdir $out
    ${pkgs.iucode-tool}/bin/iucode_tool -tr -s 0xb0671 \
      --write-earlyfw=$out/intel-ucode.img ${pkgs.microcode-intel}/intel-ucode.img
  '';
  # The 14900K's two 6.0 GHz cores (cpu8-9, cpu10-11 with their hyperthreads)
  # have degraded: cpu8 miscomputes under stress-ng --verify within seconds
  # (SIGFPE, corrupt zlib data) while cpu2 passes 9 minutes. Cap them at the
  # 5.7 GHz the other P-cores run at. Drop this once the CPU is replaced.
  systemd.tmpfiles.rules = map (c: "w /sys/devices/system/cpu/cpu${toString c}/cpufreq/scaling_max_freq - - - - 5700000") [8 9 10 11];

  # The board ships the i9-14900K at PL1 = PL2 = 253 W, which holds it at
  # 90-100 C under sustained load no matter what the fans do (they already reach
  # 100% by 70 C). Cap sustained power at Intel's 125 W base; PL2 (253 W, ~2.4 s)
  # still covers bursts. Raise this if the cooler keeps up and you want the speed.
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="powercap", KERNEL=="intel-rapl:0", ATTR{constraint_0_power_limit_uw}="125000000"
  '';

  # v4l2loopback used to be listed here too, left over from OBS's virtual
  # camera. Nothing put its module package in boot.extraModulePackages, so
  # systemd-modules-load failed on it every boot and the system came up
  # "degraded". If a virtual camera is ever needed again, use
  # programs.obs-studio.enableVirtualCamera, which ships the module with it.
  boot.kernelModules = ["coretemp"];

  # all/default (security/network.nix) are 0, but eno1 came up with 1:
  # name it. The firewall drops ICMPv6 redirects anyway.
  boot.kernel.sysctl."net.ipv6.conf.eno1.accept_redirects" = 0;

  # amdgpu: only RX 9060 XT (Navi44) blobs; a different GPU needs its files added
  nixpkgs.overlays = [
    (final: prev: {
      linux-firmware =
        final.runCommand "linux-firmware-${prev.linux-firmware.version}" {
          inherit (prev.linux-firmware) meta;
        } ''
          mkdir -p "$out/lib/firmware/amdgpu" "$out/lib/firmware/intel"
          src="${prev.linux-firmware}/lib/firmware"
          dst="$out/lib/firmware"
          for entry in \
            mediatek \
            'mt7*' \
            rtl_nic \
            rtl_bt \
            rtlwifi \
            rtw88 \
            rtw89 \
            regulatory.db \
            regulatory.db.p7s; do
            for path in "$src"/$entry; do
              if [ -e "$path" ] || [ -L "$path" ]; then
                cp -a "$path" "$dst/"
              fi
            done
          done
          chmod -R u+w "$dst"
          rm -rf "$dst/mediatek/mt7996"
          for entry in \
            'gc_12_0_0_*' \
            'psp_14_0_2_*' \
            'smu_14_0_2*' \
            'sdma_7_0_0*' \
            'dcn_4_0_1*' \
            'vcn_5_0_0*'; do
            for path in "$src/amdgpu"/$entry; do
              if [ -e "$path" ] || [ -L "$path" ]; then
                cp -a "$path" "$dst/amdgpu/"
              fi
            done
          done
          for entry in 'ibt-*'; do
            for path in "$src/intel"/$entry; do
              if [ -e "$path" ] || [ -L "$path" ]; then
                cp -a "$path" "$dst/intel/"
              fi
            done
          done
          find "$dst" -xtype l -delete
          # Patterns stay quoted: under stdenv's nullglob a bare one vanished, amdgpu got no blobs (black screen).
          for f in psp_14_0_2_sos psp_14_0_2_ta smu_14_0_2 dcn_4_0_1_dmcub gc_12_0_0_pfp gc_12_0_0_me \
            gc_12_0_0_mec gc_12_0_0_rlc gc_12_0_0_uni_mes gc_12_0_0_mes sdma_7_0_0 vcn_5_0_0; do
            [ -e "$dst/amdgpu/$f.bin" ] || { echo "missing amdgpu/$f.bin" >&2; exit 1; }
          done
          [ -n "$(find "$dst/intel" -name 'ibt-*' -print -quit)" ] || { echo "no intel/ibt-* firmware" >&2; exit 1; }
        '';
    })
  ];
}
