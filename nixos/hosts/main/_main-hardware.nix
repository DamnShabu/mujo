{
  pkgs,
  lib,
  ...
}: {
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

  # CoolerControl: fan and pump curves. Its root daemon serves the API and the
  # same web UI the Qt GUI wraps on http://localhost:11987 only; the first login
  # forces a change of the default password, so do that before anything else.
  # The daemon by hand rather than programs.coolercontrol, which also installs
  # that GUI: qtwebengine, 425 MiB of the system closure.
  systemd.packages = [pkgs.coolercontrol.coolercontrold];
  systemd.services.coolercontrold = {
    wantedBy = ["multi-user.target"];
    environment.CC_SERVICE_DIR = "/run/systemd/system";
    # Root daemon, root's own web API: loopback only, even if a config
    # change ever binds it wider, and a read-only view of the rest.
    serviceConfig = {
      IPAddressDeny = "any";
      IPAddressAllow = "localhost";
      ProtectHome = true;
      PrivateTmp = true;
      ProtectKernelLogs = true;
      ProtectControlGroups = true;
      ProtectClock = true;
      ProtectHostname = true;
      RestrictNamespaces = true;
      RestrictRealtime = true;
      RestrictSUIDSGID = true;
      LockPersonality = true;
      SystemCallArchitectures = "native";
    };
  };
  # AUXTIN4 is an unconnected input that spikes to 127 C, which aborts fan
  # calibration. coolercontrold honours lm-sensors `ignore` (read at startup).
  environment.etc."sensors.d/nct6798.conf".text = ''
    chip "nct6798-*"
      ignore temp7
  '';
  # The board ships the i9-14900K at PL1 = PL2 = 253 W, which holds it at
  # 90-100 C under sustained load no matter what the fans do (they already reach
  # 100% by 70 C). Cap sustained power at Intel's 125 W base; PL2 (253 W, ~2.4 s)
  # still covers bursts. Raise this if the cooler keeps up and you want the speed.
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="powercap", KERNEL=="intel-rapl:0", ATTR{constraint_0_power_limit_uw}="125000000"
  '';
  assertions = [
    {
      assertion = lib.versionAtLeast pkgs.coolercontrol.coolercontrold.version "4.0.0";
      message = ''
        coolercontrold ${pkgs.coolercontrol.coolercontrold.version} predates 4.0.0, which fixed
        CVE-2026-5208/5300/5301/5302: unauthenticated API access, command
        injection, and any website driving the root daemon via CORS.
      '';
    }
  ];
  persistence.directories = [
    # Config, password hash and TLS key.
    {
      directory = "/etc/coolercontrol";
      mode = "0700";
    }
    "/var/lib/coolercontrol"
  ];

  boot.kernelParams = ["video=DP-1:1920x1080@165" "video=HDMI-A-1:1920x1080@60"];
  # v4l2loopback used to be listed here too, left over from OBS's virtual
  # camera. Nothing put its module package in boot.extraModulePackages, so
  # systemd-modules-load failed on it every boot and the system came up
  # "degraded". If a virtual camera is ever needed again, use
  # programs.obs-studio.enableVirtualCamera, which ships the module with it.
  # nct6775: the board's Super-I/O (NCT6798D) fans and sensors. It has no
  # modalias, so nothing autoloads it; without it CoolerControl sees no
  # motherboard fans. This board isn't in the driver's ASUS WMI list, so it
  # uses direct port I/O: if `journalctl -k` shows an ACPI resource conflict,
  # it needs acpi_enforce_resources=lax.
  boot.kernelModules = ["coretemp" "cpuid" "nct6775"];

  # all/default (security/network.nix) are 0, but eno1 came up with 1:
  # name it. The firewall drops ICMPv6 redirects anyway.
  boot.kernel.sysctl."net.ipv6.conf.eno1.accept_redirects" = 0;
}
