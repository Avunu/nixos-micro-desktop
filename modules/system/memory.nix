{
  config,
  lib,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.microDesktop;

  # Below this much RAM, microDesktop.transparentHugepages = "auto" leaves
  # THP off. MemTotal, in KiB, so it sits under what the firmware and kernel
  # keep back from the nominal size: every 8 GB machine stays under it, and
  # every 12 GB machine is over it. See the option for the reasoning.
  thpMadviseMinKiB = 10 * 1024 * 1024;

  # The "auto" half that cannot be decided at evaluation time. The kernel
  # boots with THP off, so a small machine never pays for the reserve. This
  # turns it back on where RAM is plentiful enough that the reserve no longer
  # matters. Writing the sysfs file stops or starts khugepaged and makes the
  # kernel recompute min_free_kbytes either way (start_stop_khugepaged() →
  # set_recommended_min_free_kbytes() in mm/khugepaged.c), so this ends up
  # where `transparent_hugepage=madvise` on the command line would.
  thpAutoScript = pkgs.writeShellScript "transparent-hugepage-auto" ''
    total=0
    while read -r key value _; do
      if [ "$key" = MemTotal: ]; then
        total=$value
        break
      fi
    done < /proc/meminfo
    if [ "$total" -ge ${toString thpMadviseMinKiB} ]; then
      echo madvise > /sys/kernel/mm/transparent_hugepage/enabled
    fi
  '';

  # Attributes runaway `shmem` growth back to the process holding it.
  #
  # Sessions were being destroyed by global OOM kills in which ~100% of
  # RAM was accounted to `shmem` while no process had a large RSS. That
  # shape means leaked memfd / Wayland-shm / SysV segments: the pages are
  # charged to the shared-memory pool, not to any task's RSS, so `top`,
  # `ps` and `systemd-cgtop` all show a machine with plenty of free
  # memory right up until the OOM killer fires. Nothing in userspace maps
  # shmem back to its allocator, so sample it here and, only once it
  # crosses a threshold, dump the fd holders. Costs a few ms per run and
  # stays silent unless something is actually wrong.
  shmemWatchdogScript = pkgs.writeShellApplication {
    name = "shmem-watchdog";
    runtimeInputs = with pkgs; [
      coreutils
      gawk
      gnugrep
    ];
    text = ''
      threshold=''${SHMEM_WARN_PERCENT:-35}

      total=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
      shmem=$(awk '/^Shmem:/{print $2}' /proc/meminfo)
      pct=$(( shmem * 100 / total ))

      if [ "$pct" -lt "$threshold" ]; then
        exit 0
      fi

      echo "shmem is $pct% of RAM ($(( shmem / 1024 )) MiB) — over ''${threshold}% threshold."
      echo "Shared-memory pages are not counted in RSS; listing fd holders and RssShmem instead."

      # Column 1 is the count of memfd/shm descriptors the process holds
      # open, column 2 its RssShmem (the part it currently has mapped).
      # A large fd count with a small RssShmem is the leak signature:
      # buffers allocated and abandoned without ever being unmapped.
      for p in /proc/[0-9]*; do
        pid=''${p#/proc/}

        # readlink per fd rather than parsing `ls -l`: fd targets are
        # attacker-influenced strings (a file named "memfd:..." would
        # forge a match) and disappear mid-scan as processes run.
        fds=0
        for fd in "$p"/fd/*; do
          target=$(readlink "$fd" 2>/dev/null) || continue
          case "$target" in
            /memfd:* | /dev/shm/* | /SYSV*) fds=$(( fds + 1 )) ;;
          esac
        done

        rss=$(awk '/^RssShmem:/{print $2}' "$p/status" 2>/dev/null || true)
        if [ "$fds" -gt 0 ] || [ "''${rss:-0}" -gt 0 ]; then
          printf '%6s fds  %9s kB RssShmem  pid=%-8s %s\n' \
            "$fds" "''${rss:-0}" "$pid" \
            "$(cat "$p/comm" 2>/dev/null || echo '?')"
        fi
      done | sort -rn | head -25

      echo "tmpfs usage (a full tmpfs is shmem too, and is the easy case):"
      df -h -t tmpfs || true
    '';
  };
in
{
  config = {
    boot = {
      kernelParams = [
        # Memory allocation profiling (CONFIG_MEM_ALLOC_PROFILING) is on by
        # default in the NixOS kernel: every allocation site in the kernel is
        # tagged and counted, for /proc/allocinfo. That costs about 6 MB of
        # tracking tables plus a little work on every kernel allocation, all
        # for a debugging aid. "never" rather than 0, because 0 only stops the
        # counting and the tables are already allocated by then. The sysctl.
        # prefix is required: bare `mem_profiling=` is not a kernel parameter,
        # and the kernel passes it to init without any effect.
        "sysctl.vm.mem_profiling=never"
        # KFENCE, a sampling memory-safety debugger. Its 2 MB pool is
        # reserved at boot whether or not anything ever trips it.
        "kfence.sample_interval=0"
        # Boot with THP off under every setting except "madvise". See
        # thpAutoScript above for how "auto" turns it back on.
        "transparent_hugepage=${if cfg.transparentHugepages == "madvise" then "madvise" else "never"}"
      ];
      kernel = {
        sysctl = {
          # Stop the kernel compacting memory speculatively in the background.
          # Compaction exists to produce contiguous high-order pages, and with
          # transparent hugepages off or limited to madvise, almost nothing
          # here asks for them, so proactive compaction is CPU and page
          # migration spent on a supply nobody is drawing from. On-demand
          # compaction still happens when an allocation actually needs it.
          "vm.compaction_proactiveness" = mkDefault 0;
          # Same reasoning, applied to reclaim. After a fragmentation event the
          # kernel temporarily raises the watermarks (by 150% at the default
          # 15000) so that kswapd reclaims extra memory, giving compaction
          # whole pageblocks to rebuild. On a desktop that shows up as bursts
          # of reclaim and swap-out that nothing asked for, and it is the same
          # supply of high-order pages compaction_proactiveness = 0 stops
          # producing.
          "vm.watermark_boost_factor" = mkDefault 0;
          "vm.dirty_background_ratio" = mkDefault 5; # Start background writeback early
          "vm.dirty_ratio" = mkDefault 10; # default; elevated values increase unreclaimable memory pressure
          # zswap benefits from eager swapping: a page sent to swap lands in
          # its RAM-resident compressed pool first (boot.zswap,
          # below), which is nearly as cheap as not
          # swapping at all, and only spills to the disk swap partition once
          # that pool fills. 100 favors swap over reclaim and avoids OOM
          # before the pool is exhausted.
          "vm.swappiness" = mkDefault 100;
          "vm.vfs_cache_pressure" = mkDefault 50; # Keep inodes/dentries cached longer for SQLite
        };
      };
      # A compressed pool in RAM in front of the swap partition. lz4 rather than
      # zstd: cheap decompression matters more than ratio when CPU is the scarce
      # resource. A changed value is sure to apply only after a reboot: NixOS sets
      # it in the running kernel too, but one switch late (boot.kernel.sysfs).
      zswap = {
        enable = mkDefault (cfg.swapSizeGiB > 0);
        compressor = mkDefault "lz4";
        maxPoolPercent = mkDefault 20;
      };
    };

    systemd = {
      # ── Out-of-memory policy ──────────────────────────────────────
      #
      # Losing the compositor means losing every open window, so an OOM
      # event must never be allowed to select it. By default it is
      # exactly what gets selected: systemd gives user@.service an
      # OOMScoreAdjust of 100 and its children inherit 200, while
      # dockerd/containerd set themselves to -500 and sshd to -1000. The
      # kernel therefore ranks the compositor as *more* disposable than
      # the container runtime, and when memory runs out it kills the
      # compositor, its unit has OOMPolicy=stop, the session ends and the
      # display manager drops back to the greeter. That is the "it logged
      # itself out" symptom, and it is a scoring bug rather than a memory
      # bug: the session dies even when the process that exhausted memory
      # is an unrelated background app.
      #
      # Two layers, covering different failure shapes:
      #
      #   1. systemd-oomd (here) watches per-cgroup PSI pressure and swap
      #      usage and kills the worst-offending *application* early,
      #      while the machine is still responsive. NixOS enables the
      #      daemon by default but ships no ManagedOOM* policy at all, so
      #      out of the box it monitors nothing and never acts — which is
      #      why the kernel OOM killer got there first and spent four
      #      minutes killing eighteen processes before reaching niri.
      #   2. OOMScoreAdjust/ManagedOOMPreference on the compositor unit
      #      (see the per-shell modules), for when the kernel OOM killer
      #      runs anyway — oomd cannot help against an allocation spike
      #      faster than its polling interval.
      oomd = {
        enable = mkDefault true;
        # ManagedOOMMemoryPressure=kill on -.slice.
        enableRootSlice = mkDefault true;
        # ...and on user.slice plus every slice inside the user manager,
        # so a runaway app is killed in preference to the session.
        enableUserSlices = mkDefault true;
      };

      services = {
        shmem-watchdog = {
          description = "Attribute runaway shared-memory growth to a process";
          serviceConfig = {
            ExecStart = lib.getExe shmemWatchdogScript;
            Type = "oneshot";
            User = "root";
          };
        };

        transparent-hugepage-auto = mkIf (cfg.transparentHugepages == "auto") {
          before = [ "sysinit.target" ];
          description = "Enable transparent hugepages when RAM allows";
          serviceConfig = {
            ExecStart = thpAutoScript;
            RemainAfterExit = true;
            Type = "oneshot";
          };
          unitConfig.DefaultDependencies = false;
          wantedBy = [ "sysinit.target" ];
        };

        # Lower the floor under the whole user session.
        #
        # systemd ships user@.service with OOMScoreAdjust=100, and a
        # process may only *raise* its oom_score_adj without
        # CAP_SYS_RESOURCE. The per-user manager runs unprivileged, so
        # 100 becomes a hard floor for every unit inside the session: a
        # user-level unit asking for anything lower is silently clamped
        # back up, with no error and no log line. Protecting the
        # compositor is therefore impossible from inside the session and
        # has to be done here, where PID 1 applies it with privilege.
        #
        # restartIfChanged, because restarting user@1000.service tears
        # down the running session — precisely the outcome this whole
        # change exists to prevent. The new floor applies at the next
        # login rather than mid-switch.
        "user@" = {
          overrideStrategy = "asDropin";
          restartIfChanged = false;
          serviceConfig.OOMScoreAdjust = -900;
        };
      };

      slices = {
        # ManagedOOMSwap=kill: when swap crosses SwapUsedLimit (90% by
        # default) oomd kills the cgroup with the highest swap usage.
        # This is the earliest trustworthy signal available here: the
        # zswap pool in front of the disk swap partition (see
        # system/nix.nix) is what fills first under real pressure,
        # minutes ahead of the kernel's own OOM reaction — the same
        # dynamic that previously made zram's fill level the leading
        # indicator, before this module switched to zswap. The NixOS
        # oomd module only wires up the pressure-based knobs, so set the
        # swap one directly.
        "-".sliceConfig.ManagedOOMSwap = mkDefault "kill";

        # Every GUI app (a code editor, a browser, anything launched onto
        # the desktop) lands in app.slice, same as nix-daemon.service gets
        # MemoryHigh below it. Without a cap here the first sign of trouble
        # is the global 90% swap-kill above picking whichever app cgroup
        # happens to be carrying a runaway job — observed when a `nix
        # flake check -L` run (evaluation plus several parallel NixOS VM
        # tests, unbounded by max-jobs) ballooned inside a VS Code scope
        # and oomd killed the editor rather than the job. MemoryHigh only
        # throttles reclaim — pushing the offending app into the zswap
        # pool, same as the nix-daemon case — so a heavy but finite job
        # slows down instead of taking the whole session's swap budget
        # with it before the hard kill ever has to choose a victim.
        #
        # That last sentence used to be true unconditionally; under zswap
        # it only holds up to a point. Per cgroup-v2.rst, memory.zswap.current
        # "is also considered when checking the memory.max limit" — a page
        # pushed into the zswap pool is still compressed RAM, and it never
        # leaves app.slice's memory.current the way a page swapped to zram
        # used to. Reclaim under MemoryHigh can therefore thrash instead of
        # making room: the slice keeps re-hitting its ceiling, PSI pressure
        # climbs, and oomd's pressure kill (enableUserSlices above) ends up
        # killing the very editor scope this was meant to protect — observed
        # with VS Code's own test-suite runs, not just a stray `nix flake
        # check`.
        #
        # MemoryZSwapMax bounds how much of that compressed pool app.slice
        # may hold before overflow spills to the real disk swap partition
        # (system/nix.nix) instead — which, being genuine disk-backed
        # swap, *does* leave memory.current again. 15%, under the 20%
        # system-wide zswap.max_pool_percent, leaves headroom for other
        # slices while giving a large burst somewhere to go besides
        # thrashing against MemoryHigh. MemoryHigh moves up alongside it —
        # 70% was calibrated to zram's looser accounting and is now a
        # harder ceiling than intended for the same workload.
        "app".sliceConfig = {
          MemoryHigh = mkDefault "85%";
          MemoryZSwapMax = mkDefault "15%";
        };
      };

      timers = {
        shmem-watchdog = {
          timerConfig = {
            OnBootSec = "10min";
            OnUnitActiveSec = "5min";
            Unit = "shmem-watchdog.service";
          };
          wantedBy = [ "timers.target" ];
        };
      };

      user = {
        # Keep applications the preferred OOM victims.
        #
        # This must be stated explicitly rather than left at the default.
        # When DefaultOOMScoreAdjust is unset the user manager derives it
        # from its own oom_score_adj, so dropping user@.service to -900
        # above would otherwise drag every application down to roughly
        # -800 with it — protecting chrome and code exactly as much as the
        # compositor and re-creating the original bug in a worse form,
        # with the kernel forced to look at system daemons instead.
        #
        # Pinning it to +300 keeps that separation fixed: applications sit
        # 1200 points above the compositor regardless of what the manager's
        # own value is. Session infrastructure that must not be a first
        # choice opts out individually in the per-shell modules.
        settings.Manager.DefaultOOMScoreAdjust = 300;
      };
    };
  };
}
