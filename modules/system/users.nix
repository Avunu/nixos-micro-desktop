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
    environment = {
      shells = with pkgs; [
        bash
        fish
      ];
    };

    i18n = {
      defaultLocale = cfg.locale;
    };

    programs = {
      git = {
        config = {
          safe = {
            directory = [ "/etc/nixos" ];
          };
        };
        enable = true;
        # git is enabled for exactly one reason — the safe.directory line above,
        # so that root-owned /etc/nixos does not trip git's ownership check
        # during nixos-rebuild. The full package is 384 MB and carries Perl
        # (send-email, svn, cvsimport), Tcl/Tk for gitk and git-gui, and ~16 MB
        # of HTML documentation, none of which anything here invokes.
        #
        # nix.nix names git in three more places (the upgrade script's
        # runtimeInputs and two unit `path`s); those use gitMinimal too, or the
        # full package comes back in through the closure and this saves nothing.
        package = mkDefault pkgs.gitMinimal;
      };
    };

    security = {
      pam = {
        services = {
          login = {
            enableGnomeKeyring = mkDefault true;
          };
        };
      };
      polkit = {
        enable = mkDefault true;
        enablePkexecWrapper = mkDefault true;
      };
      rtkit = {
        enable = mkDefault true;
      };
      tpm2 = {
        enable = mkDefault true;
      };
    };

    time = {
      timeZone = cfg.timeZone;
    };

    users = {
      defaultUserShell = pkgs.fish;
      users = {
        ${cfg.username} = {
          extraGroups = [
            "input"
            "networkmanager"
            "wheel"
          ];
          initialPassword = cfg.initialPassword;
          isNormalUser = true;
          useDefaultShell = true;
        };
      };
    };
  };
}
