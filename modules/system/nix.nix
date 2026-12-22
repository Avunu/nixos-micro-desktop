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
  systemUpgradeScript = pkgs.writeShellApplication {
    name = "system-upgrade";
    runtimeInputs = with pkgs; [
      coreutils
      findutils
      gitMinimal
      gnugrep
      jq
      nix
      nixos-rebuild
    ];
    text = ''
      TOKEN_FILE=${lib.escapeShellArg accessTokensFile}
    ''
    + builtins.readFile ./system-upgrade.sh
    + (
      if cfg.upgradeFlake == null then
        ''
          LOCK_FILE="/etc/nixos/flake.lock"
          BEFORE=""
          if [ -f "$LOCK_FILE" ]; then
            BEFORE=$(sha256sum "$LOCK_FILE")
          fi

          ${lib.getExe pkgs.nix} flake update --flake /etc/nixos

          AFTER=""
          if [ -f "$LOCK_FILE" ]; then
            AFTER=$(sha256sum "$LOCK_FILE")
          fi

          if [ "$BEFORE" != "$AFTER" ]; then
            ${lib.getExe pkgs.nixos-rebuild} switch --flake /etc/nixos
          else
            echo "Flake lock unchanged, skipping rebuild" >&2
          fi
        ''
      else
        ''
          # Tracking a published flake: there is no local lock to update, so
          # the cheap "did anything move" test is the flake's own revision.
          # --refresh on both calls: without it nix trusts a fetched tarball
          # for tarball-ttl (an hour), and a push would wait out the cache.
          FLAKE=${lib.escapeShellArg cfg.upgradeFlake}
          STATE=/var/lib/system-upgrade/last-revision
          REV=$(${lib.getExe pkgs.nix} flake metadata --refresh --json "''${FLAKE%%#*}" \
            | ${lib.getExe pkgs.jq} -r '.revision // .locked.rev // .locked.narHash // empty')
          LAST=$(cat "$STATE" 2>/dev/null || true)

          if [ -n "$REV" ] && [ "$REV" = "$LAST" ] \
              && [ "$(readlink -f /run/current-system)" = "$(cat "$STATE.system" 2>/dev/null || true)" ]; then
            echo "$FLAKE unchanged at $REV, skipping rebuild" >&2
            exit 0
          fi

          ${lib.getExe pkgs.nixos-rebuild} switch --refresh --flake "$FLAKE"

          # Only after a successful switch, so a failed one is retried.
          mkdir -p "$(dirname "$STATE")"
          printf '%s\n' "$REV" > "$STATE"
          readlink -f /run/current-system > "$STATE.system"
        ''
    );
  };

  # Hold a background job until the machine has been awake for a while.
  #
  # A calendar timer fires the moment it notices a missed run: on resume, which
  # it always catches up on, and at boot when Persistent=true. A laptop is
  # usually asleep or off at the scheduled hour, so that is most days, and
  # either way it is when someone has just sat down and is opening their work.
  # RandomizedDelaySec does not cover the resume case: systemd adds it to the
  # scheduled time or to the manager's own startup, whichever is later, so
  # after a night asleep it expired hours ago.
  # Measured on an 8 GB laptop: the daily rebuild started two seconds into a
  # resume and held 1.9 GB of RAM and 1.9 GB of swap for the next 8 minutes.
  #
  # So this waits until the later of boot and the last resume is at least $1
  # minutes ago. sleep.target is StopWhenUnneeded, so its last deactivation is
  # the most recent resume — but a due timer fires a moment *before* it stops,
  # so a sleep.target that is still active means "resuming right now". The
  # clock is re-read every minute, so a suspend mid-wait starts the count over.
  waitUntilSettled = pkgs.writeShellApplication {
    name = "wait-until-settled";
    runtimeInputs = [
      pkgs.coreutils
      config.systemd.package
    ];
    text = ''
      settle=$(( ''${1:-0} * 60 ))
      announced=""
      while :; do
        now=$(date +%s)
        read -r up _ < /proc/uptime
        since=$(( now - ''${up%.*} ))
        if systemctl -q is-active sleep.target; then
          since=$now
        else
          resumed=$(systemctl show -P InactiveEnterTimestamp --timestamp=unix sleep.target)
          resumed=''${resumed#@}
          if [ -n "$resumed" ] && [ "$resumed" -gt "$since" ] && [ "$resumed" -le "$now" ]; then
            since=$resumed
          fi
        fi

        left=$(( since + settle - now ))
        if [ "$left" -le 0 ]; then
          exit 0
        fi
        if [ -z "$announced" ]; then
          echo "Awake $(( (now - since) / 60 )) min since boot or resume; waiting $(( (left + 59) / 60 )) more before starting" >&2
          announced=1
        fi
        sleep $(( left < 60 ? left : 60 ))
      done
    '';
  };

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
        systemUpgradeScript
      ];
    };

    nix = {
      # A token saved by `system-upgrade --flake`. `!` ignores a missing file.
      # First, so that an access-tokens line from the configuration wins.
      extraOptions = mkBefore ''
        !include ${accessTokensFile}
      '';
      gc = {
        automatic = mkDefault true;
        dates = mkDefault "weekly";
        options = mkDefault "--delete-older-than 7d";
        # NixOS defaults this one to 0 while giving nix-optimise 30 minutes, so
        # when both catch up at once — Persistent timers fire on the first boot
        # after a missed run, and on a laptop that is most weeks — the collector
        # and the optimiser start in the same second, alongside everything else
        # that boot is catching up on. A spread keeps them apart.
        randomizedDelaySec = mkDefault "45min";
      };
      # Store deduplication, moved off the interactive path.
      #
      # What it saves is not in question: a Nix store carries a great many
      # byte-identical files across generations and packages, and no compression
      # ratio touches a duplicate, so this and the root-filesystem zstd in
      # system/storage.nix save different things and neither substitutes for
      # the other. The question is only when it runs.
      #
      # auto-optimise-store (set below until now) ran it inline: every
      # substituted path hashed and hard-linked before nix would call the build
      # done, while someone was waiting. system-upgrade below rebuilds daily
      # from nixpkgs-unstable, so that was happening on every upgrade, in the
      # foreground, on a desktop someone is using. The timer does the same work
      # when nobody is typing.
      #
      # The honest counter-argument: inline optimisation hashes files it has
      # just written, so they are still in page cache, whereas nix-store
      # --optimise walks the whole store cold. This trades more total I/O for
      # I/O that happens at a better time. It also leaves the store
      # un-deduplicated between passes — which is what the min-free floor below
      # is there to survive, and why the cadence is weekly rather than monthly.
      optimise = {
        automatic = mkDefault true;
        dates = mkDefault [ "weekly" ];
      };
      settings = {
        auto-optimise-store = mkDefault false;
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
        experimental-features = [
          "nix-command"
          "flakes"
          "cgroups"
        ];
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
        substituters = [
          "https://cache.nixos.org?priority=40"
          "https://nix-community.cachix.org?priority=41"
          "https://nixos-micro-desktop.cachix.org?priority=42"
        ];
        trusted-public-keys = [
          "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
          "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
          "nixos-micro-desktop.cachix.org-1:Azi3atXTHyECtU/pvC6nvWDoF1BeTuczu8RT3+Yt7ds="
        ];
        trusted-users = [
          "root"
          cfg.username
          "@wheel"
        ];
        use-cgroups = true;
        use-xdg-base-directories = true;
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
            enable = mkDefault true;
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
            # Covers child builds too, not just the daemon, because
            # settings.use-cgroups above puts each build in its own child
            # cgroup of this unit.
            MemoryHigh = mkDefault "40%";
            # Scoped to this unit deliberately. memory.nix runs oomd across the
            # user slices so a runaway app dies before the session does; adding
            # a pressure trigger here means a build storm is answered by
            # killing the build rather than by killing anything of the user's.
            ManagedOOMMemoryPressure = mkDefault "kill";
            ManagedOOMMemoryPressureLimit = mkDefault "80%";
          };
        };

        # NixOS schedules nix-optimise politely already (Nice = 19, idle CPU
        # and I/O classes) but also gates it on ConditionACPower, at normal
        # priority — so mkDefault loses silently here and the weekly pass
        # simply never runs on a laptop that is usually unplugged. mkForce is
        # load-bearing.
        #
        # The value is the empty string, not false. systemd reads
        # ConditionACPower=false as "hold only if at least one AC connector is
        # known and all of them are disconnected" — that is *battery only*,
        # which would invert the intent rather than remove it. An empty
        # assignment resets the condition list, which is what "run regardless
        # of power state" actually looks like.
        nix-optimise = {
          unitConfig = {
            ConditionACPower = mkForce "";
          };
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

        system-upgrade = {
          after = [ "network-online.target" ];
          path = with pkgs; [
            nix
            gitMinimal
            networkmanager
          ];
          restartIfChanged = false;
          # Wait for a quiet hour rather than land on a busy one.
          #
          # A rebuild here costs up to its MemoryHigh below (25% of RAM) and was
          # measured holding exactly that for its whole run — 1.9 GB on an 8 GB
          # laptop, with another 1–2.8 GB pushed to swap. Started while the
          # session already needs that memory, it does not just run slowly: it
          # makes the session swap too, for as long as it runs (once, 1h42m).
          # So the condition below skips the run unless at least this share of
          # RAM is available — the same 25% the unit is allowed to use. The
          # timer is daily, so a skipped run is not retried until the next
          # day's (`systemctl start system-upgrade` runs it by hand); a
          # machine that is never that idle still upgrades at boot.
          #
          # ...though not *at* boot, nor at resume: a run that passes the memory
          # check then waits until the machine has been awake for
          # UPGRADE_SETTLE_MINUTES (see waitUntilSettled above), so it does not
          # land on the burst of apps and sync jobs that every login brings.
          # The memory check stays ahead of the wait on purpose. Checked after
          # it, a machine whose session is always busy by then would fail it
          # every time and never upgrade, which is exactly the case the
          # boot-time run exists for. The metered check comes after, because it
          # is about the connection the download will actually use.
          environment = evalGcEnvironment // {
            UPGRADE_MIN_AVAILABLE_PERCENT = mkDefault "25";
            UPGRADE_SETTLE_MINUTES = mkDefault "20";
          };
          serviceConfig = {
            Environment = "HOME=/root";
            # Skip gracefully (result=condition, no restart) while the machine
            # is too busy or on a metered connection, after waiting for it to
            # settle (see above). Type=oneshot leaves the start timeout off, so
            # the wait cannot time the unit out.
            ExecCondition = pkgs.writeShellScript "check-upgrade-conditions" ''
              total=0
              avail=0
              while read -r key value _; do
                case $key in
                  MemTotal:) total=$value ;;
                  MemAvailable:) avail=$value ;;
                esac
              done < /proc/meminfo
              want=''${UPGRADE_MIN_AVAILABLE_PERCENT:-0}
              have=$(( total > 0 ? avail * 100 / total : 100 ))
              if [ "$have" -lt "$want" ]; then
                echo "Only $have% of memory available (want $want%), skipping system upgrade until the machine is less busy" >&2
                exit 1
              fi

              # A broken wait should cost the delay, not the upgrade.
              ${lib.getExe waitUntilSettled} "''${UPGRADE_SETTLE_MINUTES:-0}" || true

              if ${pkgs.networkmanager}/bin/nmcli -g GENERAL.METERED dev show 2>/dev/null | grep -qi "yes"; then
                echo "Network connection is metered, skipping system upgrade" >&2
                exit 1
              fi
            '';
            ExecStart = lib.getExe systemUpgradeScript;
            Restart = "on-failure";
            RestartSec = "120s";
            Type = "oneshot";
            User = "root";
            # Tighter than nix-daemon's: this runs unprompted, on a timer, while
            # someone is using the machine. A full flake evaluation transiently
            # costs hundreds of megabytes on its own, before any build starts.
            CPUWeight = mkDefault 20;
            IOWeight = mkDefault 20;
            # IOWeight only means something under BFQ, and NVMe runs "none"
            # (system/hardware.nix). These caps are blk-throttle, which holds
            # under any scheduler: a measured rebuild wrote 2–21 GB, in bursts
            # that otherwise take the whole device. As root, nix builds in this
            # unit's own cgroup rather than the daemon's, so they apply to the
            # builds too. On a slower disk (eMMC) they never bind.
            IOReadBandwidthMax = mkDefault "/nix/store 100M";
            IOWriteBandwidthMax = mkDefault "/nix/store 100M";
            MemoryHigh = mkDefault "25%";
            Nice = mkDefault 19;
          };
          unitConfig = {
            Description = "Update flake inputs and switch NixOS configuration";
            StartLimitBurst = 5;
            StartLimitIntervalSec = 300;
          };
          wants = [ "network-online.target" ];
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
        system-upgrade = {
          timerConfig = {
            # A default, so a host can move it without mkForce.
            OnCalendar = mkDefault "daily";
            Persistent = true;
            Unit = "system-upgrade.service";
          };
          wantedBy = [ "timers.target" ];
        };

        # The backend starts the index 5 minutes after every boot, which is the
        # middle of logging in. Its timer is monotonic, and monotonic timers
        # pause in suspend, so unlike system-upgrade it never fires on resume and
        # moving the boot offset is enough. 30–45 minutes also puts it after a
        # boot-time upgrade (UPGRADE_SETTLE_MINUTES, then a few minutes' work)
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
          # User profile upgrade service
          nix-profile-upgrade = {
            after = [ "network-online.target" ];
            description = "Upgrade user nix profile";
            path = with pkgs; [
              nix
              gitMinimal
            ];
            serviceConfig = {
              ExecStart = "${pkgs.nix}/bin/nix profile upgrade --all";
              Restart = "on-failure";
              RestartSec = "120s";
              Type = "oneshot";
            };
            wants = [ "network-online.target" ];
          };
        };
        timers = {
          nix-profile-upgrade = {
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
