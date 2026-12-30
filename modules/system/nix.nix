{
  config,
  lib,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.microDesktop;
  # Written by `system-upgrade --flake` for a private repository.
  accessTokensFile = "/var/lib/system-upgrade/access-tokens.conf";

  # Boehm GC settings for the Nix evaluator, applied to the two units below
  # that run a full evaluation unattended (system-upgrade, nix-search-index).
  # They trade some evaluation CPU for a lower peak heap, which suits jobs that
  # already run at Nice 19 inside a 25% MemoryHigh.
  #
  # - GC_INITIAL_HEAP_SIZE (32 MiB): Nix otherwise grows its heap up front to
  #   a quarter of RAM, capped at 384 MiB, before it has evaluated anything.
  # - GC_FREE_SPACE_DIVISOR (default 3): collect more often rather than grow
  #   the heap.
  # - GC_FORCE_UNMAP_ON_GCOLLECT: return freed heap pages to the kernel after
  #   each collection, where otherwise they stay mapped and resident.
  #
  # Measured with `nix-instantiate '<nixpkgs/nixos>' -A system` on a 2 GB VM:
  # 599 MB peak by default, 548 MB with all three
  # (lowendspirit.com, "Shrinking NixOS RAM footprint").
  # Set per unit rather than in environment.variables, which reaches login
  # shells and not systemd services.
  evalGcEnvironment = mapAttrs (_: mkDefault) {
    GC_FORCE_UNMAP_ON_GCOLLECT = "1";
    GC_FREE_SPACE_DIVISOR = "8";
    GC_INITIAL_HEAP_SIZE = toString (32 * 1024 * 1024);
  };
in
{
  config = {
    environment = {
      etc = {
        "nix/nixpkgs-config.nix" = {
          text = lib.mkDefault ''
            {
              allowUnfree = true;
            }
          '';
        };
      };
      systemPackages = with pkgs; [
        (writeShellScriptBin "profile-upgrade" ''
          nix profile upgrade --all --impure
        '')
      ];
    };

    nix = {
      # A token saved by `system-upgrade --flake`. `!` ignores a missing file.
      # First, so that an access-tokens line from the configuration wins.
      extraOptions = mkBefore ''
        !include ${accessTokensFile}
      '';
      settings = {
        # max-jobs defaults to "auto" (one slot per hardware thread — 48 on
        # this box), and Nix's scheduler fills every slot it has with zero
        # regard for memory: it only tracks CPU availability. That is fine
        # for ordinary compiles but not for `nix flake check -L` and
        # nixosTests, which the system-features list below allows to run
        # (kvm, nixos-test, big-parallel) — each is a qemu guest holding
        # several GiB of its own, and enough of them scheduled at once has
        # driven this machine past its 125 GiB RAM and 78 GiB swap combined,
        # tripping the swap-based oomd kill in system/memory.nix against
        # whatever cgroup happened to be carrying the most swap (observed:
        # the editor hosting the job, not the job itself). Capping
        # concurrency here bounds the worst case instead of relying on
        # MemoryHigh throttling and the oomd kill to catch it after the
        # fact. Lower than the 48 the hardware could otherwise fill,
        # bounded so that even an unlucky run stacked with several VM tests
        # stays well inside RAM before swap enters the picture at all.
        max-jobs = mkDefault 8;
        # Free space on demand, not just on the weekly gc timer.
        #
        # system-upgrade below rebuilds daily from nixpkgs-unstable, so
        # the store can gain many gigabytes between two runs of a weekly
        # collector. When the root filesystem actually reached 100% the
        # failure was not graceful: nix started taking SIGBUS on its mmap
        # of the store database, systemd-coredump could not write the
        # dumps ("No space left on device"), and the machine hung hard
        # with no shutdown sequence in the journal. min-free/max-free let
        # the daemon collect garbage mid-build, which is the only thing
        # that runs between weekly GCs.
        max-free = 80 * 1024 * 1024 * 1024; # ...then free up to 80 GiB
        min-free = 20 * 1024 * 1024 * 1024; # collect below 20 GiB free
        # nixos-micro-desktop.cachix.org is this project's own cache, filled
        # by .github/workflows/ci.yml with only what cache.nixos.org cannot
        # serve: the patched fcitx5, the trimmed linux-firmware copy, and the
        # NixOS system derivations. It only helps a machine whose nixpkgs is
        # the revision CI built; any other builds those paths locally, as it
        # did before.
        #
        # Adding a substituter is a trust decision: whoever holds this cache's
        # signing key can put any store path on any machine running this
        # module, the power cache.nixos.org already has. The keypair is
        # generated and held by Cachix, so no private key lives in this
        # repository; CI pushes with an auth token alone. Priority 42 sits
        # behind cache.nixos.org (40) and nix-community (41). Same key as
        # `nixConfig` in flake.nix; keep them equal.
        extra-substituters = [ "https://nixos-micro-desktop.cachix.org?priority=42" ];
        extra-trusted-public-keys = [
          "nixos-micro-desktop.cachix.org-1:Azi3atXTHyECtU/pvC6nvWDoF1BeTuczu8RT3+Yt7ds="
        ];
        use-xdg-base-directories = true;
      };
    };

    nixosCommon = {
      nix = {
        enable = true;
        # Covers child builds too, not just the daemon, because each build gets a
        # child cgroup of the daemon's unit. It throttles, and fails no build.
        memoryHigh = mkDefault "40%";
        trustedUsers = [
          cfg.username
          "@wheel"
        ];
      };

      # `system-upgrade`, and the daily run of it. A rebuild was measured holding
      # its whole memory ceiling (25% of RAM) throughout, 1.9 GB on an 8 GB laptop
      # with another 1–2.8 GB pushed to swap. Started while the session needs that
      # memory, it makes the session swap too, once for 1h42m. So a run is skipped
      # unless that share of RAM is available, and otherwise waits until the
      # machine has been awake for a while, not to land on what a login starts.
      upgrade = {
        enable = true;
        flake = if cfg.upgradeFlake == null then "/etc/nixos" else cfg.upgradeFlake;
        elevate = "pkexec";
        conditions = {
          minAvailableMemoryPercent = mkDefault 25;
          settleMinutes = mkDefault 20;
          skipOnMetered = mkDefault true;
        };
        prelude = ''
          TOKEN_FILE=${lib.escapeShellArg accessTokensFile}
          PATH=${
            makeBinPath [
              pkgs.findutils
              pkgs.gnugrep
            ]
          }:$PATH
        ''
        + builtins.readFile ./system-upgrade.sh;
      };

      # lz4 rather than zstd: cheap decompression matters more than ratio when CPU
      # is the scarce resource. vm.swappiness is in memory.nix.
      zswap = {
        enable = mkDefault (cfg.swapSizeGiB > 0);
        compressor = mkDefault "lz4";
        swappiness = null;
      };
    };

    nixpkgs = {
      config = {
        allowBroken = true;
        allowUnfree = true;
        allowUnfreePredicate = _: true;
      };
    };

    services = {
      packagekit = {
        backends = {
          nix-profile = {
            appstream = {
              enable = mkDefault true;
            };
            enable = mkDefault cfg.enablePackageKit;
          };
        };
      };
    };

    system = {
      autoUpgrade = {
        enable = mkDefault false;
      };
      stateVersion = cfg.stateVersion;
    };

    systemd = {
      services = {
        # ── Resource guards ───────────────────────────────────────
        #
        # memory.nix already keeps an out-of-memory event from selecting the
        # compositor. This is the same idea on the two axes it does not cover:
        # CPU and I/O. The offender it is aimed at is this module's own scheduled
        # rebuild — a `nixos-rebuild switch` against nixpkgs-unstable can
        # substitute or build several gigabytes without warning, and the
        # resulting page-cache eviction is felt as a session that stops
        # repainting long before anything is close to being OOM-killed.
        #
        # MemoryHigh rather than MemoryMax throughout: this should throttle
        # reclaim, not fail the build.
        nix-daemon = {
          # Build scratch goes to /var/tmp, not /tmp.
          #
          # boot.nix puts /tmp on tmpfs, and tmpfs pages are charged to whoever
          # allocated them — so an unpacked source tree under /tmp counts
          # against the MemoryHigh below, and reclaiming it pushes that tree
          # into the zswap pool. That is one part of the system compressing
          # into RAM exactly what another part is standing by to compress
          # onto a disk that has room. These two settings have to move
          # together.
          environment.TMPDIR = mkDefault "/var/tmp";
          serviceConfig = {
            CPUWeight = mkDefault 50;
            IOWeight = mkDefault 50;
            # MemoryHigh is nixosCommon.nix.memoryHigh, below.
          };
        };

        nix-optimise = {
          # Nice and the idle CPU class keep it off the processor, and the idle
          # I/O class would keep it off the disk — but only under BFQ, which
          # NVMe does not run (see system/hardware.nix). What a person at the
          # machine actually feels is the page cache: the pass reads every file
          # in the store, ~100 GB on a well-used desktop, and on a machine with
          # a few GB of RAM that evicts every editor, browser and library the
          # session had cached, so the desktop faults back in from disk for the
          # next hour. Page cache is charged to the cgroup that read it, so a
          # MemoryHigh here makes the pass recycle its own cache instead of
          # everyone else's; the process itself needs well under 100 MB.
          #
          # The bandwidth cap is blk-throttle, which holds under any scheduler,
          # and bounds the bursts: a measured pass averaged about 25 MB/s, so it
          # costs little time. "/nix/store" rather than a device node, so it
          # follows whatever disk the store is on.
          serviceConfig = {
            MemoryHigh = mkDefault "512M";
            IOReadBandwidthMax = mkDefault "/nix/store 50M";
          };
        };

        # The unit itself is nixosCommon.upgrade's, below. NVMe runs without BFQ
        # (system/hardware.nix), so IOWeight alone means nothing there. These caps
        # are blk-throttle, which holds under any scheduler: a measured rebuild
        # wrote 2–21 GB, in bursts that otherwise take the whole device. As root,
        # nix builds in this unit's own cgroup rather than the daemon's, so they
        # apply to the builds too. On a slower disk (eMMC) they never bind.
        system-upgrade = {
          environment = evalGcEnvironment;
          serviceConfig = {
            IOReadBandwidthMax = mkDefault "/nix/store 100M";
            IOWriteBandwidthMax = mkDefault "/nix/store 100M";
          };
        };

        # The software centre's offline search index, from the nix-profile
        # PackageKit backend enabled above. Every rebuild is a full evaluation
        # of nixpkgs, measured at 14 CPU-minutes inside 2m21s — six of eight
        # threads — and 2.4 GB at peak. Nothing waits on it (search reads
        # whatever index already exists), so it gets the CPU only when nothing
        # else wants it, and the same 25% memory ceiling as system-upgrade, so
        # that its evaluation is what gets pushed into swap rather than the
        # session. The idle I/O class binds only under BFQ (system/hardware.nix);
        # the job reads about 100 MB, so it carries no bandwidth cap.
        #
        # Guarded like thermald in system/hardware.nix: on its own this would
        # define a unit with no ExecStart, which systemd refuses.
        nix-search-index = mkIf config.services.packagekit.backends.nix-profile.enable {
          environment = evalGcEnvironment;
          serviceConfig = {
            CPUWeight = mkDefault "idle";
            IOSchedulingClass = mkDefault "idle";
            MemoryHigh = mkDefault "25%";
            Nice = mkDefault 19;
          };
        };
      };

      timers = {
        # The backend starts the index 5 minutes after every boot, which is the
        # middle of logging in. Its timer is monotonic, and monotonic timers
        # pause in suspend, so unlike system-upgrade it never fires on resume and
        # moving the boot offset is enough. 30–45 minutes also puts it after a
        # boot-time upgrade (conditions.settleMinutes, then a few minutes' work)
        # has usually finished. mkForce because the backend sets OnBootSec at
        # normal priority.
        nix-search-index = mkIf config.services.packagekit.backends.nix-profile.enable {
          timerConfig = {
            OnBootSec = mkForce "30min";
            RandomizedDelaySec = mkDefault "15min";
          };
        };
      };

      user = {
        services = {
          # User profile upgrade service. It upgrades what the nix-profile
          # PackageKit backend installs, so it goes with that backend.
          nix-profile-upgrade = mkIf cfg.enablePackageKit {
            after = [ "network-online.target" ];
            description = "Upgrade user nix profile";
            # config.nix.package, not pkgs.nix: a host may run Determinate Nix, whose
            # nix.conf holds public keys that upstream Nix rejects as invalid.
            path = [
              config.nix.package
              pkgs.gitMinimal
            ];
            serviceConfig = {
              ExecStart = "${config.nix.package}/bin/nix profile upgrade --all";
              Restart = "on-failure";
              RestartSec = "120s";
              Type = "oneshot";
            };
            wants = [ "network-online.target" ];
          };
        };
        timers = {
          nix-profile-upgrade = mkIf cfg.enablePackageKit {
            description = "Upgrade user nix profile timer";
            timerConfig = {
              OnCalendar = "hourly";
              Persistent = true;
              Unit = "nix-profile-upgrade.service";
            };
            wantedBy = [ "timers.target" ];
          };
        };
      };
    };
  };
}
