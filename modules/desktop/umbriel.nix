{
  config,
  lib,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.microDesktop;

  # Umbriel is the compositor for noctalia unless windowManager picks niri.
  usesUmbriel = cfg.compositor == "umbriel";

  tomlFormat = pkgs.formats.toml { };

  # Umbriel resolves `[include]`/`[include.optional]` relative to the
  # declaring file, and — unlike niri's include semantics — the file that
  # declares the include always wins over anything it includes. So the
  # Nix-managed settings below live in their own file that gets included,
  # while the small, always-preserved config.toml is the includer: any
  # setting a user adds there directly beats the generated file, mirroring
  # what niri's custom.kdl does (see niri.nix) even though the mechanics run
  # in the opposite direction.
  umbrielSettings = {
    layout = {
      # niri had only one layout; keep this explicit since the scrolling
      # strip is the one behavior this migration must not regress.
      mode = "scrolling";
      gap = 16;
      struts = {
        left = 0;
        right = 0;
        top = 0;
        bottom = 0;
      };
      scrolling = {
        center_focused = "never";
      };
    };

    # Approximates niri's `focus-ring { width 4; } border { off; }`: umbriel
    # always draws a border at border_width, so making the unfocused color
    # fully transparent leaves a ring visible only on the focused window.
    # Umbriel's title bar is where the close button comes from for windows
    # that do not draw their own. mode "on" follows each app's request:
    # windows asking for server-side decorations (most of them, given
    # prefer_no_csd) get a bar with minimize, maximize and close, while an
    # app that draws its own headerbar keeps it and gets no second bar.
    # "forced" would also bar the client-decorated ones. For one app that
    # draws its own decorations without a close button, add a window rule:
    #   [[window_rule]]
    #   match.app_id = "^example$"
    #   title_bar = "forced"
    appearance = {
      border_width = 4;
      title_bar = {
        mode = "on";
        buttons = [
          "minimize"
          "maximize"
          "close"
        ];
      };
    };

    colors = {
      border = {
        unfocused = "#00000000";
      };
    };

    input = {
      keyboard = {
        layout = "";
        variant = "";
        options = "";
        repeat_rate = 25;
        repeat_delay = 600;
        track_layout = "global";
      };
      touchpad = {
        tap = true;
        natural_scroll = true;
      };
      cursor = {
        theme = "";
        size = 24;
      };
    };

    # niri's default: resting the pointer in the top-left corner toggles the
    # overview, with no delay. Umbriel's corners default to 500 ms; 0 matches
    # niri. Corners stay inactive over fullscreen windows and while the
    # launcher (an exclusive-keyboard layer) is open.
    #
    # Top-right opens the window spread, the expose-style grid of every
    # window. It keeps umbriel's 500 ms default delay: a title bar's close
    # button sits near this corner, and an instant trigger would open the
    # spread whenever the pointer passed through on the way to close a
    # window. Until the spread ships (umbriel v1.0.0, or the 2026-12-04
    # snapshot), the corner opens the workspace overview instead.
    hot_corners = {
      top_left = {
        enabled = true;
        delay_ms = 0;
        action = "overview-toggle";
      };
      top_right = {
        enabled = true;
        delay_ms = 500;
        action = if umbrielIsV1 then "overview-toggle spread" else "overview-toggle";
      };
    };

    # Every chord niri bound is declared here explicitly. Umbriel loads its
    # built-in keymap only when no config file exists at all; once
    # ~/.config/umbriel/config.toml exists, the active binds are exactly the
    # ones the config files declare. So this table is the whole keymap: a
    # chord left out here (Mod+Period, Mod+V) is not bound and reaches the
    # focused app.
    #
    # Action syntax: the action name, then space-separated arguments, as in
    # `spawn ghostty` or `window-modify-primary-extent -0.1` (see `umbriel
    # msg --help`). Umbriel ignores a bind whose action does not parse, with
    # only a warning, so run `umbriel config validate` after changing these.
    #
    # Umbriel repeats spawn binds while the key is held, so the launcher and
    # panel toggles set repeat = false to stop them from flickering.
    keybinds = {
      # Apps and session
      "Mod+Ctrl+R" = {
        action = "spawn restart-shell";
        repeat = false;
      };
      "Mod+T" = {
        action = "spawn ghostty";
        repeat = false;
      };
      "Print" = {
        action = "spawn noctalia msg screenshot-region";
        repeat = false;
      };

      # Focus navigation
      "Mod+H" = "window-focus-left";
      "Mod+Left" = "window-focus-left";
      "Mod+L" = "window-focus-right";
      "Mod+Right" = "window-focus-right";
      "Mod+J" = "window-focus-down";
      "Mod+Down" = "window-focus-down";
      "Mod+K" = "window-focus-up";
      "Mod+Up" = "window-focus-up";
      "Mod+Home" = "column-focus-first";
      "Mod+End" = "column-focus-last";
      "Mod+I" = "workspace-previous";
      "Mod+Page_Up" = "workspace-previous";
      "Mod+U" = "workspace-next";
      "Mod+Page_Down" = "workspace-next";

      # Move columns/windows
      "Mod+Ctrl+H" = "column-move-left";
      "Mod+Ctrl+Left" = "column-move-left";
      "Mod+Ctrl+L" = "column-move-right";
      "Mod+Ctrl+Right" = "column-move-right";
      "Mod+Ctrl+J" = "window-move-down";
      "Mod+Ctrl+Down" = "window-move-down";
      "Mod+Ctrl+K" = "window-move-up";
      "Mod+Ctrl+Up" = "window-move-up";
      "Mod+Ctrl+Home" = "column-move-to-first";
      "Mod+Ctrl+End" = "column-move-to-last";
      "Mod+Ctrl+I" = "column-move-to-workspace-previous";
      "Mod+Ctrl+Page_Up" = "column-move-to-workspace-previous";
      "Mod+Ctrl+U" = "column-move-to-workspace-next";
      "Mod+Ctrl+Page_Down" = "column-move-to-workspace-next";

      # Column/window sizing
      "Mod+Equal" = "window-modify-primary-extent +0.1";
      "Mod+Minus" = "window-modify-primary-extent -0.1";
      "Mod+Shift+Equal" = "window-modify-secondary-extent +0.1";
      "Mod+Shift+Minus" = "window-modify-secondary-extent -0.1";
      "Mod+R" = "window-cycle-primary-extent";

      # Window state. Mod+F/Mod+Shift+F are deliberately swapped from
      # umbriel's own suggested convention (fullscreen/maximize) to match
      # niri's (maximize/fullscreen).
      "Mod+Q" = {
        action = "window-close";
        repeat = false;
      };
      "Mod+F" = "window-toggle-maximize";
      "Mod+Shift+F" = "window-toggle-fullscreen";
      "Mod+C" = "column-center";

      # Overview. Mod+O is niri's (and umbriel's built-in) overview key. The
      # spread overview on Mod+Shift+O is added in umbrielV1Keybinds below.
      "Mod+O" = {
        action = "overview-toggle";
        repeat = false;
      };

      # Alt+Tab switcher, as Noctalia documents it for umbriel. `hold`
      # commits the selection when Alt is released (Noctalia detects the
      # release itself); a quick tap returns to the previous window. The
      # switcher lists windows most-recently-used first, which
      # ensureNoctaliaMru (further down in this file) seeds into Noctalia's
      # settings.
      "Alt+Tab" = "spawn noctalia msg window-switcher hold";
      "Alt+Shift+Tab" = "spawn noctalia msg window-switcher hold reverse";
      # Closest equivalent to niri's always-expel; umbriel merges consume
      # and expel into one bidirectional action.
      "Mod+Shift+Period" = "window-consume-or-expel-right";

      # Monitor (output) focus/move
      "Mod+Shift+H" = "output-focus-left";
      "Mod+Shift+Left" = "output-focus-left";
      "Mod+Shift+L" = "output-focus-right";
      "Mod+Shift+Right" = "output-focus-right";
      "Mod+Shift+J" = "output-focus-down";
      "Mod+Shift+Down" = "output-focus-down";
      "Mod+Shift+K" = "output-focus-up";
      "Mod+Shift+Up" = "output-focus-up";
      "Mod+Shift+Ctrl+H" = "column-move-to-output-left";
      "Mod+Shift+Ctrl+Left" = "column-move-to-output-left";
      "Mod+Shift+Ctrl+L" = "column-move-to-output-right";
      "Mod+Shift+Ctrl+Right" = "column-move-to-output-right";
      "Mod+Shift+Ctrl+J" = "column-move-to-output-down";
      "Mod+Shift+Ctrl+Down" = "column-move-to-output-down";
      "Mod+Shift+Ctrl+K" = "column-move-to-output-up";
      "Mod+Shift+Ctrl+Up" = "column-move-to-output-up";

      # Workspace move
      "Mod+Shift+I" = "workspace-move-up";
      "Mod+Shift+Page_Up" = "workspace-move-up";
      "Mod+Shift+U" = "workspace-move-down";
      "Mod+Shift+Page_Down" = "workspace-move-down";

      # System
      "Mod+Shift+E" = {
        action = "session-quit";
        repeat = false;
      };
      "Mod+Shift+P" = {
        action = "dpms-off";
        repeat = false;
      };
      "Mod+Shift+Slash" = {
        action = "cheatsheet-open";
        repeat = false;
      };

      # Keyboard backlight
      "Mod+Alt+XF86MonBrightnessDown" = {
        action = "spawn brightnessctl '--device=*::kbd_backlight' set 5%-";
        allow_when_locked = true;
      };
      "Mod+Alt+XF86MonBrightnessUp" = {
        action = "spawn brightnessctl '--device=*::kbd_backlight' set +5%";
        allow_when_locked = true;
      };

      # Noctalia IPC. brightness-up/down take `[target] [step]`, so they are
      # called bare (current monitor, default step) instead of passing a
      # step that would be read as the target.
      "Mod+Alt+L" = {
        action = "spawn noctalia msg session lock";
        repeat = false;
      };
      "Mod+Alt+N" = {
        action = "spawn noctalia msg nightlight-toggle";
        allow_when_locked = true;
      };
      "Mod+Comma" = {
        action = "spawn noctalia msg settings-toggle";
        repeat = false;
      };
      "Mod+N" = {
        action = "spawn noctalia msg panel-toggle control-center";
        repeat = false;
      };
      "Mod+Space" = {
        action = "spawn noctalia msg panel-toggle launcher";
        repeat = false;
      };
      "Mod+X" = {
        action = "spawn noctalia msg panel-toggle session";
        repeat = false;
      };

      # Media keys
      "XF86AudioLowerVolume" = {
        action = "spawn noctalia msg volume-down 3";
        allow_when_locked = true;
      };
      "XF86AudioMicMute" = {
        action = "spawn noctalia msg mic-mute";
        allow_when_locked = true;
      };
      "XF86AudioMute" = {
        action = "spawn noctalia msg volume-mute";
        allow_when_locked = true;
      };
      "XF86AudioRaiseVolume" = {
        action = "spawn noctalia msg volume-up 3";
        allow_when_locked = true;
      };
      "XF86MonBrightnessDown" = {
        action = "spawn noctalia msg brightness-down";
        allow_when_locked = true;
      };
      "XF86MonBrightnessUp" = {
        action = "spawn noctalia msg brightness-up";
        allow_when_locked = true;
      };
    }
    // optionalAttrs umbrielIsV1 umbrielV1Keybinds;
  };

  # Binds whose actions first shipped in umbriel v1.0.0. An older umbriel
  # drops an unknown action with a warning banner at every login, so these
  # are written only once the installed package has them, and nixpkgs
  # moving to v1.0.0 turns them on with no edit here.
  #
  # nixpkgs versions umbriel as `0-unstable-YYYY-MM-DD` snapshots until it
  # packages a release, so a snapshot counts from 2026-12-04, the day
  # `overview-toggle spread` landed upstream (commit 653d790f).
  umbrielVersion = config.programs.umbriel.package.version;
  umbrielIsV1 =
    if hasPrefix "0-unstable-" umbrielVersion then
      removePrefix "0-unstable-" umbrielVersion >= "2026-12-04"
    else
      versionAtLeast umbrielVersion "1.0.0";

  umbrielV1Keybinds = {
    # The spread: every window from every workspace in one flat grid.
    "Mod+Shift+O" = {
      action = "overview-toggle spread";
      repeat = false;
    };
  };

  umbrielGeneratedToml = tomlFormat.generate "umbriel-generated.toml" umbrielSettings;

  # Make sure an existing config.toml includes umbriel-generated.toml. Noctalia
  # (or the user) may create config.toml before this module ever runs, and
  # writing the include only when the file was missing left the generated
  # settings unloaded on such machines. This edits only the `files` array
  # of the `[include]` table, putting the generated file first so later
  # includes (noctalia.toml) and config.toml itself still override it, and
  # leaves the rest of the file alone. A file that already names
  # umbriel-generated.toml is not touched.
  ensureUmbrielInclude = pkgs.writeShellScript "umbriel-ensure-include" ''
    set -eu
    conf="$1"
    entry='"umbriel-generated.toml"'

    if [ ! -f "$conf" ]; then
      printf '%s\n' '[include]' "files = [$entry]" > "$conf"
      exit 0
    fi

    if ${pkgs.gnugrep}/bin/grep -q 'umbriel-generated\.toml' "$conf"; then
      exit 0
    fi

    tmp="$(mktemp "$conf.XXXXXX")"
    ${pkgs.gawk}/bin/awk -v entry="$entry" '
      function header(line) { return line ~ /^[ \t]*\[/ }
      {
        if (header($0)) {
          # Leaving [include] without a files key: add one at its end.
          if (inInclude && !done) { print "files = [" entry "]"; done = 1 }
          inInclude = ($0 ~ /^[ \t]*\[[ \t]*include[ \t]*\][ \t]*(#.*)?$/)
          if (inInclude) seen = 1
        } else if (inInclude && !done && $0 ~ /^[ \t]*files[ \t]*=[ \t]*\[/) {
          if ($0 ~ /=[ \t]*\[[ \t]*\]/) sub(/\[[ \t]*\]/, "[" entry "]")
          else sub(/\[/, "[" entry ", ")
          done = 1
        }
        print
      }
      END {
        if (inInclude && !done) { print "files = [" entry "]"; done = 1 }
        # No [include] table at all. Appending it after [include.optional]
        # is valid TOML: a super-table may be defined after its sub-table.
        if (!seen) { print ""; print "[include]"; print "files = [" entry "]" }
      }
    ' "$conf" > "$tmp"
    cp -p "$conf" "$conf.bak"
    mv "$tmp" "$conf"
  '';

  # Noctalia keeps its settings in its state directory, which nothing else in
  # this module manages. Its Alt+Tab switcher orders windows by workspace and
  # screen layout unless shell.window_switcher.mru is true; with it on, the
  # first Alt+Tab goes to the window used last, as on most desktops. The key
  # is seeded only when it is absent, so turning MRU off in Noctalia's own
  # settings survives later rebuilds.
  ensureNoctaliaMru = pkgs.writeShellScript "noctalia-ensure-mru" ''
    set -eu
    conf="$1"

    if [ ! -f "$conf" ]; then
      printf '%s\n' '[shell.window_switcher]' 'mru = true' > "$conf"
      exit 0
    fi

    if ${pkgs.gawk}/bin/awk '
      /^[ \t]*\[/ { insec = ($0 ~ /^[ \t]*\[[ \t]*shell\.window_switcher[ \t]*\]/); next }
      insec && /^[ \t]*mru[ \t]*=/ { found = 1 }
      END { exit (found ? 0 : 1) }
    ' "$conf"; then
      exit 0
    fi

    # The key is missing: add it under the table, or create the table when the
    # file does not have one yet.
    tmp="$(mktemp "$conf.XXXXXX")"
    ${pkgs.gawk}/bin/awk '
      /^[ \t]*\[/ {
        print
        if ($0 ~ /^[ \t]*\[[ \t]*shell\.window_switcher[ \t]*\]/) {
          print "mru = true"
          seen = 1
        }
        next
      }
      { print }
      END {
        if (!seen) {
          print ""
          print "[shell.window_switcher]"
          print "mru = true"
        }
      }
    ' "$conf" > "$tmp"
    chmod --reference="$conf" "$tmp"
    mv "$tmp" "$conf"
  '';
in
{
  config = mkIf usesUmbriel {
    environment = {
      variables = {
        XDG_CURRENT_DESKTOP = "umbriel";
        XDG_SESSION_DESKTOP = "umbriel";
      };
    };

    programs = {
      # Package/portalPackage default to nixpkgs' umbriel and
      # xdg-desktop-portal-umbriel, same "defaults to nixpkgs'" pattern as
      # programs.niri.
      umbriel = {
        enable = mkDefault true;
      };
    };

    # Route portal requests to xdg-desktop-portal-umbriel. common.nix writes
    # /etc/xdg/xdg-desktop-portal/portals.conf with default=gnome;kde;gtk,
    # and xdg-desktop-portal reads /etc/xdg before the share/ directory that
    # holds the backend's own umbriel-portals.conf. So without this file the
    # backend never started: ScreenCast, Screenshot, GlobalShortcuts and
    # InputCapture all went to xdg-desktop-portal-gnome, which cannot work
    # without Mutter (ScreenCast reported version 0, i.e. screen sharing
    # was unavailable). An <XDG_CURRENT_DESKTOP>-portals.conf in the same
    # directory takes precedence over portals.conf.
    #
    # A desktop-specific file replaces portals.conf rather than merging with
    # it, so the per-interface choices from common.nix's `common` are
    # repeated here (reading them through config.xdg.portal.config would
    # recurse): keep them in step. Only the fallback list and the four
    # interfaces umbriel's backend implements differ.
    xdg = {
      portal = {
        config = {
          umbriel = {
            default = [
              "umbriel"
              "gtk"
            ];
            "org.freedesktop.impl.portal.Access" = "gtk";
            "org.freedesktop.impl.portal.FileChooser" = "gtk";
            "org.freedesktop.impl.portal.Notification" = "gtk";
            "org.freedesktop.impl.portal.OpenURI" = "gtk";
            "org.freedesktop.impl.portal.Secret" = "gnome-keyring";
            "org.freedesktop.impl.portal.Settings" = "gnome";
            "org.freedesktop.impl.portal.GlobalShortcuts" = "umbriel";
            "org.freedesktop.impl.portal.InputCapture" = "umbriel";
            "org.freedesktop.impl.portal.ScreenCast" = "umbriel";
            "org.freedesktop.impl.portal.Screenshot" = "umbriel";
          };
        };
      };
    };

    services = {
      displayManager = {
        defaultSession = "umbriel";
        # umbriel's own module already adds programs.umbriel.package to
        # sessionPackages, and systemd.packages registers umbriel.service.
      };
    };

    system = {
      # Runs as the user, from the user's systemd manager (nixos-activation
      # .service), on every switch and at login. The files it writes are owned
      # by the user from the start, so nothing here needs a chown.
      userActivationScripts = {
        # Install the umbriel config to ~/.config/umbriel/.
        umbrielUserConfig = ''
          # Every logged-in user runs this script, so only the configured user
          # gets the files.
          if [ "$(id -un)" = "${cfg.username}" ]; then
            UMBRIEL_CONFIG_DIR="$HOME/.config/umbriel"
            mkdir -p "$UMBRIEL_CONFIG_DIR"

            # Always update the Nix-managed settings from the store. -f replaces
            # the read-only copy the previous generation left behind.
            cp -f ${umbrielGeneratedToml} "$UMBRIEL_CONFIG_DIR/umbriel-generated.toml"

            # config.toml is the user's personal-override file and is never
            # replaced (see the comment on umbrielSettings above for why the
            # includer/included roles run this way round); this only creates
            # it, or adds the generated file to its [include] list.
            ${ensureUmbrielInclude} "$UMBRIEL_CONFIG_DIR/config.toml"

            # Noctalia's settings live in its state directory. Create it when
            # Noctalia has not run yet.
            noctalia_state="$HOME/.local/state/noctalia"
            mkdir -p "$noctalia_state"
            ${ensureNoctaliaMru} "$noctalia_state/settings.toml"
          fi
        '';
      };
    };

    systemd = {
      user = {
        services = {
          # Make the compositor the last thing on the machine to be killed
          # for memory, not one of the first — same reasoning as niri's own
          # drop-in (see niri.nix), just re-pointed at umbriel.service.
          #
          # asDropin, because umbriel.service itself comes from
          # programs.umbriel.package via the umbriel module's
          # systemd.packages — a full unit definition here would replace it
          # and lose its ExecStart.
          umbriel = {
            overrideStrategy = "asDropin";
            # The config files are written by nixos-activation, a user service
            # that runs at login too. Start after it, so a first login does not
            # read a config that is not there yet and fall back to umbriel's
            # built-in keymap.
            after = [ "nixos-activation.service" ];
            # Restart the compositor in place when it crashes, instead of
            # ending the login session.
            #
            # start-umbriel, the greetd session command, runs `systemctl
            # --user --wait start umbriel.service` and exits when that returns;
            # greetd then ends the session and shows the greeter. With the
            # default RestartMode=normal an auto-restart still passes through
            # the failed state, which is enough to return --wait and to stop
            # everything bound to the unit, so a plain Restart= changes
            # nothing. RestartMode=direct goes straight back to activating:
            # --wait keeps waiting, graphical-session.target stays up, and
            # noctalia, the portals and fcitx5 keep running. Wayland clients
            # still lose their connection and close.
            #
            # A clean quit exits 0 and is not restarted. A compositor that
            # cannot stay up uses the start limit, the unit fails, and the
            # session ends on the greeter as before.
            #
            # UnsetEnvironment is what lets the restarted compositor start.
            # Once ready, umbriel publishes WAYLAND_DISPLAY, DISPLAY and
            # UMBRIEL_SOCKET to the user manager, and a crash leaves them
            # there; start-umbriel clears them only at login and logout.
            # umbriel runs nested whenever WAYLAND_DISPLAY, WAYLAND_SOCKET or
            # DISPLAY is set (src/main.cpp), so every restart tried the
            # wayland backend against its own dead socket ("Could not connect
            # to remote display"), used up the start limit, and the session
            # ended anyway. This removes them from the compositor's own
            # environment only; it publishes fresh values once it is ready.
            serviceConfig = {
              UnsetEnvironment = [
                "WAYLAND_DISPLAY"
                "WAYLAND_SOCKET"
                "DISPLAY"
                "UMBRIEL_SOCKET"
              ];
              CPUWeight = 200;
              IOWeight = 200;
              ManagedOOMPreference = "omit";
              MemoryLow = "512M";
              OOMScoreAdjust = -900;
              Restart = "on-failure";
              RestartMode = "direct";
              RestartSec = 1;
            };
            # Upholds brings Noctalia back after an in-place restart. When its
            # compositor goes away Noctalia shuts down cleanly and exits 0,
            # which Restart=on-failure does not restart, so the restarted
            # compositor came back to an empty session. Upholds starts it
            # again whenever umbriel.service is active, however it stopped.
            # It waits while the compositor is restarting and acts once
            # umbriel reports ready, so no start attempts are wasted on a
            # missing socket. A logout still stops Noctalia for good: the
            # shutdown target stops it as part of graphical-session.target.
            unitConfig = {
              StartLimitBurst = 5;
              StartLimitIntervalSec = 120;
              Upholds = [ "noctalia.service" ];
            };
          };

          # noctalia's upstream unit is wanted by graphical-session.target. That
          # target only pulls its wants in when it goes from inactive to
          # active, so a compositor that comes up inside a session that is
          # still running (a compositor switch without logging out) never
          # starts noctalia. umbriel-session.target does go inactive ->
          # active every time umbriel starts, so wanting noctalia from it
          # covers that case. Ordering after umbriel.service keeps noctalia
          # from starting before the Wayland socket exists.
          noctalia = {
            wantedBy = [ "umbriel-session.target" ];
            # Also after nixos-activation, so the MRU setting is seeded before
            # Noctalia reads its settings.
            after = [
              "umbriel.service"
              "nixos-activation.service"
            ];
          };

          pipewire = {
            before = [ "umbriel.service" ];
            wantedBy = [ "umbriel.service" ];
          };
        };
      };
    };
  };
}
