{...}: {
  flake.nixosModules.security-kernel = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.security.mujo;
    # Protocols and filesystems this desktop never uses, which an unprivileged
    # user namespace (Flatpak, browsers) can still get autoloaded with one
    # socket() or mount() call: the usual home of userns LPEs. `install
    # ... false` refuses an explicit modprobe too, unlike `blacklist`.
    # nix-mineral's own list is off (kernel-modules.enable = false in mineral.nix).
    # firewire: DMA-capable, and the IOMMU is off. bluetooth: only while hardware.bluetooth is off.
    deniedModules =
      [
        "dccp"
        "sctp"
        "rds"
        "tipc"
        "n_hdlc"
        "ax25"
        "netrom"
        "x25"
        "rose"
        "decnet"
        "econet"
        "af_802154"
        "ipx"
        "appletalk"
        "psnap"
        "p8022"
        "p8023"
        "can"
        "atm"
        "openvswitch"
        "l2tp_core"
        "cramfs"
        "freevxfs"
        "jffs2"
        "hfs"
        "hfsplus"
        "vivid"
        "firewire_core"
        "firewire_ohci"
        "firewire_sbp2"
      ]
      ++ lib.optionals (!config.hardware.bluetooth.enable) ["bluetooth" "btusb"];
  in {
    config = lib.mkIf (cfg.enable && cfg.kernel.enable) {
      boot.extraModprobeConfig =
        lib.concatMapStrings (m: "install ${m} ${pkgs.coreutils}/bin/false\n") deniedModules
        + "options nf_conntrack nf_conntrack_helper=0\n";

      boot = {
        # Kernel memory initialization and allocator hardening.
        #
        # page_poison=1 used to head this list. It defeated the two lines below
        # it: when page poisoning is requested, mem_debugging_and_hardening_init()
        # (mm/mm_init.c) logs "CONFIG_PAGE_POISONING is on, will take precedence
        # over init_on_alloc and init_on_free" and switches both off. What ran
        # instead was the debugging feature: every freed page memset to 0xaa and
        # every allocated page scanned back for that pattern -- an extra full
        # read of each page on the allocation path (amdgpu's GTT/TTM pages
        # included) on top of the write, while init_on_alloc never ran at all.
        # init_on_free alone already guarantees freed memory holds no stale data.
        kernelParams = [
          "slab_nomerge"
          "init_on_alloc=1"
          "init_on_free=1"
          "hash_pointers=always"
        ];

        kernel.sysctl = {
          # Hide kernel pointers in /proc and elsewhere from unprivileged users
          "kernel.kptr_restrict" = 2;

          # Restrict kernel ring buffer (dmesg) to processes with CAP_SYSLOG / CAP_SYS_ADMIN
          "kernel.dmesg_restrict" = 1;

          # Disable unprivileged eBPF to prevent speculative execution / side-channel attacks
          "kernel.unprivileged_bpf_disabled" = 1;

          # Enable BPF JIT constant blinding to mitigate JIT spraying
          "net.core.bpf_jit_harden" = 2;

          # Restrict ptrace attachment: processes can only ptrace their own descendants (PR_SET_PTRACER)
          "kernel.yama.ptrace_scope" = 1;

          # Restrict opening of FIFOs and regular files in world-writable sticky directories
          "fs.protected_fifos" = 2;
          "fs.protected_regular" = 2;
          "fs.protected_symlinks" = 1;
          "fs.protected_hardlinks" = 1;

          # Restrict Magic SysRq key to SAK only
          "kernel.sysrq" = 4;

          # Maximize userland ASLR entropy (x86_64 64-bit / 32-bit compat)
          "vm.mmap_rnd_bits" = 32;
          "vm.mmap_rnd_compat_bits" = 16;

          # Restrict auto-loading of TTY line disciplines to prevent privilege escalation via unused drivers
          "dev.tty.ldisc_autoload" = 0;

          # Disable kexec to prevent live replacement of the running kernel
          "kernel.kexec_load_disabled" = 1;

          # No function tracer: root-level malware hooks it to hide itself.
          "kernel.ftrace_enabled" = 0;

          # BPF runs in the interpreter, not the JIT -- no attacker-shaped
          # native code in kernel memory. Unprivileged BPF is off anyway, so
          # this only slows systemd's cgroup filters, which are tiny.
          "net.core.bpf_jit_enable" = 0;

          # Panic after 100 oopses, not 10000 (nix-mineral's compatibility
          # preset): repeated oopses are how a kernel exploit retries a
          # race. warn_limit stays 0 until amdgpu's WARN rate is known:
          # with panic=-1 the limit reboots the machine.
          "kernel.oops_limit" = 100;
        };
      };
    };
  };
}
