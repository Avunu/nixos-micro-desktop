{
  config,
  lib,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.microDesktop;

  # Olo's programs, data and system files (pkgs/olo). Its login screen, its
  # PAM stacks and its unit come from data/ in the same package, with the
  # paths written out here for NixOS.
  olo = pkgs.olo;
in
{
  config = mkIf (cfg.desktopShell == "olo") {
    environment.systemPackages = [ olo ];

    # Olo's session entry, for the login screen's session list.
    services = {
      displayManager.sessionPackages = [ olo ];

      # Olo's own udev rules: slow disks, NVMe scheduler, displays, presence,
      # security keys, Thunderbolt and USB, and input.
      udev.packages = [ olo ];
    };

    # Olo's polkit agent needs the polkit daemon. Other desktops get it from
    # their own modules; this one has none.
    security.polkit.enable = mkDefault true;

    # The login screen (olo-login, data/systemd/olo-login.service). It owns the
    # first virtual terminal the way GDM does, so getty and plymouth let go of
    # it. Olo's screen and the session it starts run as olo-greeter, never as
    # root. It is wanted by graphical.target and answers to display-manager.service,
    # the name a display manager takes.
    systemd.services.olo-login = {
      description = "Olo's login screen";
      documentation = [ "https://github.com/benmyles/olo/blob/main/docs/HACKING.md" ];
      wantedBy = [ "graphical.target" ];
      aliases = [ "display-manager.service" ];
      conflicts = [
        "getty@tty1.service"
        "kmsconvt@tty1.service"
        "plymouth-quit.service"
      ];
      after = [
        "getty@tty1.service"
        "kmsconvt@tty1.service"
        "plymouth-quit.service"
        "plymouth-start.service"
        "rc-local.service"
        "systemd-user-sessions.service"
      ];
      serviceConfig = {
        ExecStart = "${olo}/bin/olo-login --daemon --programs ${olo}/bin --vt 1";
        KillMode = "mixed";
        Restart = "always";
        # Handed to another login screen for this boot: not started again.
        RestartPreventExitStatus = 75;
        IgnoreSIGPIPE = false;
        EnvironmentFile = "-/etc/locale.conf";
        KeyringMode = "shared";
      };
    };

    # The login screen's own user, as data/sysusers and data/tmpfiles say.
    users = {
      groups.olo-greeter = { };
      users.olo-greeter = {
        isSystemUser = true;
        group = "olo-greeter";
        home = "/var/lib/olo-greeter";
        description = "Olo's login screen";
      };
    };

    systemd.tmpfiles.settings."10-olo" = {
      # The login screen's home: its settings, the person it last saw.
      "/var/lib/olo-greeter" = {
        d = {
          group = "olo-greeter";
          mode = "0750";
          user = "olo-greeter";
        };
      };
      # The daemon's socket folder.
      "/run/olo-login" = {
        d = {
          group = "root";
          mode = "0755";
          user = "root";
        };
      };
      # Olo's login screen reads session entries from /usr/share, as other
      # distributions lay them out. NixOS keeps them under
      # /run/current-system/sw, so the one path it reads is pointed there.
      "/usr" = {
        d = {
          group = "root";
          mode = "0755";
          user = "root";
        };
      };
      "/usr/share" = {
        d = {
          group = "root";
          mode = "0755";
          user = "root";
        };
      };
      "/usr/share/wayland-sessions" = {
        "L+" = {
          argument = "/run/current-system/sw/share/wayland-sessions";
        };
      };
    };

    security.pam.services = {
      # The password. As the login stack's own password is, with the password
      # also unlocking Olo's keyring (pam_olo_keyring), not GNOME Keyring's.
      # Each rule goes after the login service's own, so the password is
      # checked before the keyring asks for it.
      olo-login = {
        unixAuth = true;
        startSession = true;
        rules = {
          auth.olo_keyring = {
            control = "optional";
            modulePath = "${olo}/lib/security/pam_olo_keyring.so";
            order = config.security.pam.services.login.rules.auth.unix.order + 10;
          };
          session.olo_keyring = {
            control = "optional";
            modulePath = "${olo}/lib/security/pam_olo_keyring.so";
            order = config.security.pam.services.login.rules.session.systemd.order + 10;
          };
        };
      };

      # The login screen's own session, as olo-greeter, in without a question
      # (as GDM's gdm-launch-environment is). Nothing is checked here: its
      # user has no password.
      olo-login-greeter.text = ''
        auth     required pam_permit.so
        account  required pam_permit.so
        password required pam_deny.so
        session  required pam_permit.so
      '';
    };
  };
}
