{
  config,
  lib,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.microDesktop;
in
{
  config = {
    boot = {
      consoleLogLevel = mkDefault 0;
      initrd = {
        # Every disk controller this desktop might install to, because
        # nothing generates a hardware-configuration.nix for it: the
        # installer ISO loads every driver and sees the disk, then the
        # installed initrd has only these plus NixOS's defaults (ahci, nvme,
        # sd_mod, mmc_block, USB HID) — and with the controller's driver
        # missing, stage 1 times out on /dev/disk/by-partlabel/disk-main-*
        # for a disk that is right there. Detecting the hardware at install
        # time is not an option: the install is offline, and a different
        # module list is a different initrd, which the ISO does not carry.
        # Only the listed modules and their dependencies land in the initrd.
        availableKernelModules = [
          "ahci"
          "ehci_pci"
          "nvme"
          "uhci_hcd"
          # Intel VMD (Volume Management Device), on by default on many
          # Intel workstations and laptops: the NVMe drive sits in a PCI
          # domain only vmd exposes, so without it nvme never sees the disk
          # (a Dell C620 workstation with a WD SN5100 behind VMD did exactly
          # that).
          "vmd"
          # eMMC: mmc_block (a NixOS default) needs a host controller driver
          # to have anything to talk to.
          "sdhci_pci"
          "sdhci_acpi"
          # USB-attached disks.
          "usb_storage"
          "uas"
          # Virtual machines (qemu/KVM, Proxmox, libvirt).
          "virtio_pci"
          "virtio_blk"
          "virtio_scsi"
        ];
        # fbcon is built into the kernel (not a loadable module), so it
        # must not be listed here — doing so breaks the modules-shrunk
        # initrd build. The framebuffer console is configured via the
        # `fbcon=vc:2-12` kernel parameter below.
        systemd = {
          tpm2.enable = mkDefault true;
        };
      };
      kernelPackages = mkDefault pkgs.linuxPackages_latest;
      kernelParams = [
        # Nothing here consumes kernel audit records: no auditd, no AppArmor.
        # Without this, kauditd runs anyway and buffers them for nobody.
        "audit=0"
        "boot.shell_on_fail"
        "console=tty0"
        # Framebuffer console on VTs 2-12, leaving VT 1 out as before. The
        # range has to reach 12: bootvine draws on tty12, and a VT outside
        # it gets the dummy console, so bootvine ran and drew to nothing.
        "fbcon=vc:2-12"
        # Note: i915.enable_guc removed - not all Intel GPUs support GuC/HuC
        # Add it per-device in local flake if needed (Gen9+ with firmware support)
        "i915.modeset=1"
        "i915.enable_fbc=1" # Framebuffer compression for power savings
        "loglevel=3"
        "mem_sleep_default=deep"
        # The soft- and hard-lockup detectors. The hard one keeps a perf
        # counter firing an NMI on every CPU every few seconds, which holds
        # cores out of their deep idle states. That costs battery, and the
        # only return is a backtrace after a kernel hang. powertop flags it
        # for the same reason. Hardware watchdog drivers (iTCO_wdt and the
        # like) are separate and unaffected.
        "nmi_watchdog=0"
        "nowatchdog"
        "pcie_aspm.policy=powersupersave"
        "quiet"
        "rd.systemd.show_status=false"
        "systemd.show_status=false"
        "rd.udev.log_level=3"
        # transparent_hugepage= lives in system/memory.nix, set from
        # microDesktop.transparentHugepages.
        "udev.log_priority=3"
      ];
      loader = mkMerge [
        (mkIf (cfg.bootMode == "uefi") {
          efi = {
            canTouchEfiVariables = mkDefault true;
          };
          systemd-boot = {
            configurationLimit = mkDefault 10;
            enable = mkDefault true;
          };
        })
        (mkIf (cfg.bootMode == "legacy") {
          grub = {
            enable = mkDefault true;
          };
        })
        ({ timeout = mkDefault 2; })
      ];
      # "splash" on the kernel command line comes from the plymouth module
      # itself, so it is not listed here.
      plymouth = {
        enable = mkDefault (cfg.bootSplash == "plymouth");
      };
      # boot.supportedFilesystems lives in system/storage.nix: which drivers
      # and tools are worth carrying follows from microDesktop.rootFilesystem.
      swraid = {
        enable = mkDefault false;
      };
      # /tmp on tmpfs. The root filesystem carries transparent zstd
      # compression under either microDesktop.rootFilesystem, so every
      # short-lived temp file written there would be compressed on the way in
      # and decompressed on the way out, and then discarded. That is the worst
      # case for those settings. It also makes the SQLITE_TMPDIR="/tmp" in
      # desktop/common.nix mean what its comment says.
      #
      # Paired with systemd.services.nix-daemon.environment.TMPDIR="/var/tmp"
      # in system/nix.nix: tmpfs pages are charged to the cgroup that allocated
      # them, so build scratch left on /tmp would count against nix-daemon's
      # memory ceiling. The two settings have to move together.
      tmp = {
        cleanOnBoot = mkDefault true;
        useTmpfs = mkDefault true;
      };
    };

    # Both splashes are chosen through microDesktop.bootSplash. bootvine's own
    # module wires it into the initrd and into stage 2.
    services = {
      bootvine = {
        enable = mkDefault (cfg.bootSplash == "bootvine");
        # Defaults to services.kmscon.enable, which is on here (hardware.nix).
        # Inside kmscon, bootvine 0.5.0 left greetd hanging as it handed the
        # console over: no greeter until display-manager.service was restarted
        # by hand. Drawn on the kernel console, as before, kmscon has no part
        # in that switch.
        kmscon.enable = mkDefault false;
      };
    };

    console = {
      keyMap = mkDefault "us";
      # No console.packages: it used to carry terminus_font, which was never
      # loaded. console.font is not set anywhere here, and services.kmscon
      # (see system/hardware.nix) replaces the kernel VT console outright, so
      # the consolefonts were installed on every machine and read by nothing.
    };
  };
}
