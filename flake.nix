{
  description = "NixOS Micro Desktop";

  # The project's binary cache, filled by .github/workflows/ci.yml with what
  # cache.nixos.org cannot serve (the patched fcitx5, the trimmed firmware,
  # the system derivations). Nix asks before honouring a flake's `nixConfig`
  # — `accept-flake-config`, answering yes the first time, or
  # `--accept-flake-config` — and everyone else gets a warning and a local
  # build, which is fine. That friction is the correct amount for "this flake
  # would like to add a party who can sign store paths". Same key as
  # modules/system/nix.nix; keep them equal.
  nixConfig = {
    extra-substituters = [
      "https://nixos-micro-desktop.cachix.org"
      # Determinate Nix, which cache.nixos.org does not have.
      "https://install.determinate.systems"
    ];
    extra-trusted-public-keys = [
      "nixos-micro-desktop.cachix.org-1:Azi3atXTHyECtU/pvC6nvWDoF1BeTuczu8RT3+Yt7ds="
      "cache.flakehub.com-3:hJuILl5sVK4iKm86JzgdXW12Y2Hwd5G07qKtHTOcDCM="
    ];
  };

  inputs = {
    disko = {
      inputs = {
        nixpkgs.follows = "nixpkgs";
      };
      url = "github:nix-community/disko";
    };
    nix-packagekit = {
      inputs = {
        nixpkgs.follows = "nixpkgs";
      };
      url = "github:Avunu/nix-profile-packagekit-backend";
    };
    # The shared system modules (nixosCommon.*) and the installer.
    nixos-common = {
      inputs = {
        disko.follows = "disko";
        nixpkgs.follows = "nixpkgs";
      };
      url = "github:Avunu/nixos-common/release";
    };
    nixpkgs = {
      url = "github:NixOS/nixpkgs/nixos-unstable";
    };
    # The dated nightly Olo's workspace pins (pkgs/olo). Nothing else here
    # uses it, so it adds no toolchain to a machine that doesn't pick olo.
    rust-overlay = {
      inputs = {
        nixpkgs.follows = "nixpkgs";
      };
      url = "github:oxalica/rust-overlay";
    };
  };

  outputs =
    { nixpkgs, self, ... }@inputs:
    let
      lib = nixpkgs.lib;
      system = "x86_64-linux";

      # pkgs.olo, for microDesktop.desktopShell = "olo" (pkgs/olo). The overlay
      # also brings rust-bin, the toolchain Olo builds with.
      overlays.default = final: prev: {
        olo = final.callPackage ./pkgs/olo {
          bindgenHook = final.rustPlatform.bindgenHook;
        };
      };
      pkgsWithOlo = import nixpkgs {
        inherit system;
        overlays = [
          inputs.rust-overlay.overlays.default
          overlays.default
        ];
      };

      # Public-facing installer: derives its menu from microDesktop.* and ships
      # unattended / guided ISOs plus a nixos-anywhere deploy. The whole
      # installer surface is this one call. microDesktop.desktopShell is an
      # enum, so it shows up in the wizard as a choice automatically.
      ih = inputs.nixos-common.lib.mkProject {
        diskName = "main";
        flakeStyle = "local";
        hints = {
          diskDevice = "disk-device";
        };
        installModules = [ self.nixosModules.microDesktop ];
        inherit nixpkgs self system;
        optionRoots = [ "microDesktop" ];
        upstream = "github:Avunu/nixos-micro-desktop";
      };
    in
    {
      # ── Installer (nixos-common's lib.mkProject) ─────────────────────────────────
      # install / installTemplate systems, the unattended + guided ISOs, and the
      # configure / install / deploy apps — all derived from microDesktop.*.
      apps = ih.apps;

      devShells = {
        x86_64-linux = {
          default =
            let
              pkgs = nixpkgs.legacyPackages.x86_64-linux;
            in
            pkgs.mkShell {
              nativeBuildInputs = [
                (pkgs.writeShellScriptBin "update-flake" ''
                  git pull
                  nix flake update
                  git add flake.lock
                  git commit -m "chore: update flake"
                  git push
                '')
              ];
              packages = [
                pkgs.mcp-nixos
              ];
            };
        };
      };

      # desktopOlo exists for CI: it evaluates the one option set the
      # installer does not ship, so a change that breaks it is caught before
      # merge. Nobody installs it by name; the wizard offers olo as a value of
      # microDesktop.desktopShell.
      nixosConfigurations = ih.nixosConfigurations // {
        desktopOlo = lib.nixosSystem {
          inherit system;
          modules = [
            self.nixosModules.microDesktop
            {
              microDesktop = {
                desktopShell = "olo";
                hostName = "olo-check";
                username = "user";
              };
            }
          ];
        };
      };

      # nixos-common's installer functions (mkProject, mkHost, agenixKeyPath) and its module,
      # below, for a flake built on this desktop: it then needs no nixos-common input of its
      # own, and cannot have a second copy of the modules.
      lib = inputs.nixos-common.lib;

      # The desktop itself lives in ./modules — see modules/default.nix for the
      # import list and modules/options.nix for the microDesktop.* surface.
      # Everything here is what needs flake inputs in scope.
      nixosModules = {
        inherit (inputs.nixos-common.nixosModules) installHelper;
        microDesktop = {
          imports = [
            inputs.disko.nixosModules.disko
            inputs.nix-packagekit.nixosModules.default
            inputs.nixos-common.nixosModules.default
            ./modules
            {
              nixpkgs.overlays = [
                inputs.rust-overlay.overlays.default
                overlays.default
              ];
            }
          ];
        };
      };

      packages = lib.recursiveUpdate ih.packages {
        ${system}.olo = pkgsWithOlo.olo;
      };
    };
}
