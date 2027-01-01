{
  config,
  lib,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.microDesktop;

  # Firmware trees for hardware this desktop will never run on. linux-firmware
  # is 1.8 GB unpacked (769 MB after the zstd pass NixOS applies) and is the
  # single largest thing in the closure — larger than the kernel, its modules
  # and every GTK library combined. Roughly half of it is for datacenter NICs
  # and phone SoCs.
  #
  # Every GPU tree stays (amdgpu, nvidia, radeon, i915, xe), and so does every
  # wifi and bluetooth tree. Note that Qualcomm's *wifi* firmware lives in
  # separate top-level directories (ath10k, ath11k, ath12k, qca) which are
  # kept — `qcom` below is only the SoC platform firmware for phones, SBCs and
  # Windows-on-ARM laptops, none of which can run this x86_64 config.
  firmwareExclusions = [
    "bnx2x" # 2.6M  — Broadcom NetXtreme II server NICs
    "cxgb4" # 4.6M  — Chelsio T4/T5 datacentre NICs
    "dpaa2" # 15M   — NXP DPAA2 embedded networking
    "liquidio" # 4.9M  — Cavium LiquidIO datacentre NICs
    "mellanox" # 107M  — Mellanox datacentre NICs
    "netronome" # 141M  — Netronome SmartNICs
    "qcom" # 462M  — Qualcomm SoCs: phones, SBCs, Windows-on-ARM
    "qed" # 21M   — QLogic FastLinQ datacentre NICs
    # mrvl/ is the one tree worth splitting: the rest of it is Marvell
    # wifi/bluetooth for laptops and Chromebooks.
    "mrvl/prestera" # 72M — Marvell Prestera datacentre switch ASICs
  ];
in
{
  config = {
    boot = {
      kernel = {
        sysctl = {
          # GPU utilisation on Intel is published through the i915/xe PMU, and
          # those are system-wide perf events. The kernel default of 2 refuses
          # them to any process without CAP_PERFMON, so every unprivileged GPU
          # monitor — mission-center (shipped in desktop/common.nix), nvtop,
          # intel_gpu_top — reports zero or near-zero GPU load on Intel
          # hardware no matter what the GPU is actually doing.
          #
          # That failure is worth fixing precisely because it is silent and
          # indistinguishable from an idle GPU: it invites the conclusion that
          # hardware acceleration is broken and sends people rebuilding a
          # graphics stack that was working the whole time. Measured on Kaby
          # Lake here, the desktop drew ~11% of the render engine while the
          # monitor showed nothing.
          #
          # A capability wrapper would be the narrower fix and does not work:
          # mission-center execs its gatherer by absolute store path, so
          # nothing in /run/wrappers/bin is ever consulted.
          #
          # 0 rather than -1 — raw tracepoints and kernel-address profiling
          # stay restricted, and this lifts only the CPU-event restriction
          # that level 1 adds. It does widen what an unprivileged local
          # process can measure about the rest of the machine, timing side
          # channels being the realistic concern, so a system with untrusted
          # local users should put this back to 2.
          "kernel.perf_event_paranoid" = mkDefault 0;
        };
      };
    };

    # ── Closure trims ─────────────────────────────────────────────
    nixosCommon.firmware.exclude = firmwareExclusions;

    nixpkgs.overlays = [
      (_final: prev: {
        # Ship one mbrola voice per language instead of all of them: 644 MB
        # down to 260 MB, and the 644 MB version is the second largest thing on
        # the system.
        #
        # Nothing here asked for this. NixOS turns on services.speechd for any
        # graphical desktop (services/misc/graphical-desktop.nix), speechd's
        # espeak-ng module links mbrola, and mbrola pulls its full voice
        # database. No screen reader is installed by default, so on a stock
        # install every byte of it is unreachable — but speechd stays enabled so
        # that installing Orca from the software centre still works.
        #
        # This is nixpkgs' own fix for the same problem; see
        # nixos/modules/profiles/installation-device.nix.
        mbrola-voices = prev.mbrola-voices.override {
          languages = [ "*1" ];
        };
      })
    ];

    hardware = {
      bluetooth = {
        enable = mkDefault true;
      };
      enableRedistributableFirmware = mkDefault true;
      graphics = {
        enable = true;
        extraPackages = with pkgs; [
          intel-media-driver
          intel-vaapi-driver
          ocl-icd
          vulkan-loader
        ];
      };
      sane = {
        enable = mkDefault cfg.enableScanning;
        extraBackends = with pkgs; [
          sane-airscan
          sane-backends
        ];
      };
      sensor = {
        iio = {
          enable = mkDefault true;
        };
      };
    };

    powerManagement = {
      enable = mkDefault true;
      powertop = {
        enable = mkDefault false;
      };
    };

    services = {
      # bpftune dynamically overrides swappiness/watermarks at runtime,
      # which conflicts with the swap sysctls tuned in system/memory.nix.
      # Disabled until per-sysctl exclusion is supported upstream.
      bpftune = {
        enable = mkDefault false;
      };
      colord = {
        enable = mkDefault true;
      };
      fprintd = {
        enable = mkDefault cfg.enableFingerprint;
        package = mkDefault pkgs.fprintd-tod;
        tod = {
          driver = mkDefault pkgs.libfprint-2-tod1-goodix;
          enable = mkDefault cfg.enableFingerprint;
        };
      };
      # services.fstrim lives in system/storage.nix: whether a timer-driven
      # trim is wanted at all follows from the root filesystem's discard mount
      # option, which follows from microDesktop.rootFilesystem.
      fwupd = {
        enable = mkDefault true;
      };
      journald = {
        # The size cap is nixosCommon.slim's (nix.nix).
        settings.Journal.SystemMaxFileSize = mkDefault "64M";
      };
      kmscon = {
        config = {
          hwaccel = mkDefault true;
        };
        enable = mkDefault true;
      };
      libinput = {
        enable = mkDefault true;
      };
      power-profiles-daemon = {
        enable = mkDefault true;
      };
      # Intel's thermal daemon, which exists to walk the package back from its
      # trip points by lowering RAPL limits and clocks *before* the hardware
      # has to. Without it the only thing between a boosting CPU and its
      # thermal ceiling is the ceiling itself, and the hardware's response to
      # hitting it — PROCHOT — is an abrupt clamp rather than a taper.
      #
      # On a thin chassis whose firmware leaves PL1 at PL2 (no sustained-power
      # step-down), that produces a sawtooth: the part boosts to its turbo
      # ceiling, reaches the trip point in milliseconds, gets clamped, cools,
      # boosts again. Measured on a 15 W-class i7-8550U here at roughly four
      # package throttle transitions per second under ordinary desktop load,
      # for hours. A compositor's render thread that lands inside one of those
      # clamp windows misses its frame deadline, which is felt as stutter
      # under load — and, because the GPU is genuinely idle throughout, reads
      # as a missing acceleration path rather than as a power problem.
      #
      # This complements power-profiles-daemon above rather than competing
      # with it: PPD picks the governor and energy-performance preference,
      # thermald manages the thermal envelope those run inside. Fedora and
      # Ubuntu both ship the pair.
      #
      # --adaptive (what the module passes when configFile is null) uses the
      # firmware's own DPTF tables where the machine has them and falls back
      # to thermald's built-in model where it does not.
      thermald = {
        enable = mkDefault true;
      };
      udev = {
        # I/O scheduler selection, which is really about making IOWeight= mean
        # something.
        #
        # BFQ is the only multi-queue scheduler that implements io.weight, so
        # the IOWeight= settings on nix-daemon and system-upgrade (system/nix.nix)
        # and on the compositor units are decorative on any device running
        # mq-deadline — which is what SATA SSDs and eMMC fall back to. NixOS's
        # own nix-optimise unit has the same problem: its IOSchedulingClass=idle
        # is honoured by BFQ and ignored by mq-deadline.
        #
        # NVMe is left at "none" on purpose. Its queue depth makes starvation
        # unlikely and BFQ's single-queue serialization costs real throughput
        # there; the tradeoff that makes sense on a SATA link does not on four
        # PCIe lanes. IOWeight= is a no-op on those devices, knowingly.
        extraRules = ''
          ACTION=="add|change", SUBSYSTEM=="block", KERNEL=="nvme[0-9]n[0-9]", ATTR{queue/scheduler}="none"
          ACTION=="add|change", SUBSYSTEM=="block", KERNEL!="nvme[0-9]n[0-9]", ATTR{queue/rotational}=="0", ATTR{queue/scheduler}=="?*", ATTR{queue/scheduler}="bfq"
        '';
      };
      udisks2 = {
        enable = mkDefault true;
      };
      upower = {
        enable = mkDefault true;
      };
    };

    systemd = {
      services = {
        # thermald is Intel-only: on anything else it fails its own cpuid
        # check and exits, which would leave a failed unit on every AMD
        # machine this module installs on. ExecCondition makes systemd skip
        # the unit instead — an exit in 1..254 marks the start as "condition
        # not met" rather than as a failure, so the unit stays clean and
        # `systemctl --failed` stays empty.
        #
        # Guarded on services.thermald.enable because this attribute set is
        # merged whether or not the upstream module produced a unit; on its
        # own it would define a service with an ExecCondition and no
        # ExecStart, which systemd refuses.
        thermald = mkIf config.services.thermald.enable {
          serviceConfig = {
            ExecCondition = "${pkgs.gnugrep}/bin/grep -q GenuineIntel /proc/cpuinfo";
          };
        };
      };
    };
  };
}
