# Olo: a BeOS-style Wayland desktop in Rust (https://github.com/benmyles/olo),
# built from source at one pinned commit, for microDesktop.desktopShell = "olo".
#
# What is built and what is installed are different lists. The whole workspace
# is compiled, but only the programs in `desktopPrograms` are copied into $out.
# A derivation's closure is what its output references, so the build products
# nobody installs never reach the cache or a machine.
#
# Left out of $out, and why:
#   * the agent fleet (olo-armada, olo-armadad, olo-rex*, olo-termd, olo-pool,
#     olo-screen): Agent Armada and Rex are for other computers, and their
#     helpers are built with zig, which this derivation does not provide.
#   * the kernel modules and their services (olo-bbr3, olo-ec-storm,
#     olo-gpu-memory, olo-gpu-pages, olo-nvidia): each builds a module against
#     the running kernel. On NixOS those belong in boot.extraModulePackages.
#   * olo-installer, olo-updates, olo-kache, olo-release, olo-fuzz and the
#     *-fake stand-ins: installers, release tooling and test helpers.
#
# The revision is pinned, so the output changes when this file does, or when
# nixpkgs' toolchain or libraries move. Bump `rev` and `hash` together.
{
  lib,
  stdenv,
  rust-bin,
  makeRustPlatform,
  fetchFromGitHub,
  bindgenHook,
  cmake,
  makeWrapper,
  patchelf,
  perl,
  pkg-config,
  mold,
  nasm,
  llvmPackages,
  addDriverRunpath,
  # What tools/needs.txt says Olo links (its "build" section), and the libraries
  # it loads at run time: PAM for the login screen, Vulkan and VA-API for the
  # apps, libglvnd for app_server's EGL.
  wayland,
  libxkbcommon,
  libinput,
  systemdLibs,
  libglvnd,
  mesa,
  libgbm,
  libdrm,
  seatd,
  pixman,
  libdisplay-info_0_3,
  freetype,
  harfbuzz,
  fontconfig,
  zlib,
  zstd,
  libgit2,
  sqlite,
  xz,
  bzip2,
  pipewire,
  elfutils,
  pam,
  vulkan-loader,
  libva,
}:
let
  # rust-toolchain.toml pins this nightly: the workspace uses -Zthreads and
  # cargo's feature unification (.cargo/config.toml), which stable lacks.
  toolchain = rust-bin.nightly."2026-11-14".minimal;

  platform = makeRustPlatform {
    cargo = toolchain;
    rustc = toolchain;
  };

  rev = "f3057ec0927011662c77e6381f42d05d33920a90";

  src = fetchFromGitHub {
    owner = "benmyles";
    repo = "olo";
    inherit rev;
    # Olo keeps some files in Git LFS, and the build needs them: ghostty-vt's
    # static libraries, the OCR and face models, the themes' icons. The
    # wallpapers are LFS too and come along with them; they are not installed.
    fetchLFS = true;
    hash = "sha256-t5VmdLWr0XZ+9KVZHJi1fv+k7gbkdl2Zq/ItNa8hSho=";
  };

  # Installed into $out/bin, as the release bundle lays out bin/. Olo finds its
  # helper programs beside itself, and its data at ../share/olo.
  desktopPrograms = [
    # session, shell and login
    "olo-session"
    "olo-app-server"
    "olo-wlproxy"
    "olo-bus"
    "olo-deskbar"
    "olo-login"
    "olo-greeter"
    "olo-lock"
    "olo-screensaver"
    "olo-notifications"
    "olo-palette"
    "olo-polkit-agent"
    "olo-portal"
    "olo-supervisor"
    "olo-dconf"
    "olo-doctor"
    "olo-faced"
    "olo-sudo"
    "olo-net-admin"
    "olo-wifi-heal"
    "olo-chime"
    "olo-fans"
    "olo-gpu-tune"
    "olo-emoji-picker"
    "olo-op"
    "olo-open"
    "olo-pbcopy"
    "olo-pbpaste"
    "olo-secrets"
    "olo-passwords"
    # applications
    "olo-activity"
    "olo-airplay"
    "olo-airpods"
    "olo-brush"
    "olo-calendar"
    "olo-chrome"
    "olo-complete"
    "olo-deskcalc"
    "olo-disk-usage"
    "olo-diskbackup"
    "olo-drive-setup"
    "olo-logs"
    "olo-mail"
    "olo-phone"
    "olo-phoned"
    "olo-preferences"
    "olo-rescue"
    "olo-screenshot"
    "olo-slack"
    "olo-speedtest"
    "olo-styled-edit"
    "olo-telegram"
    "olo-terminal"
    "olo-todo"
    "olo-tracker"
    "olo-viewer"
    "olo-voice"
    "olo-weather"
  ];

  # Packages (not binaries) the build leaves out as roots. Cargo still compiles
  # any of them that a kept package depends on.
  excludedPackages = [
    "olo-armada"
    "olo-armadad"
    "olo-rex"
    "olo-rex-link"
    "olo-pool"
    "olo-screen"
    "olo-bbr3"
    "olo-ec-storm"
    "olo-gpu-memory"
    "olo-gpu-pages"
    "olo-nvidia"
    "olo-installer"
    "olo-kache"
    "olo-release"
    "olo-fuzz"
  ];

  # Libraries that Olo's programs open by name at run time, so they are put in
  # each binary's RUNPATH: dlopen() searches the RUNPATH of the program calling
  # it, and NixOS keeps no libraries in /lib.
  runtimeLibraries = lib.makeLibraryPath [
    pam
    vulkan-loader
    libva
    libglvnd
  ];
in
platform.buildRustPackage {
  pname = "olo";
  version = "0.1.0-unstable-${builtins.substring 0 9 rev}";

  inherit src;

  cargoLock.lockFile = "${src}/Cargo.lock";

  cargoBuildFlags = [
    "--workspace"
  ]
  ++ lib.concatMap (p: [
    "--exclude"
    p
  ]) excludedPackages;

  # Olo's tests need a display and take their own tooling (tools/dev/
  # test-changed). They are not run in this build.
  doCheck = false;

  # nixpkgs wraps rustc in cargo-auditable, which runs `cargo metadata` and
  # fails on this workspace: .cargo/config.toml unifies features across it, and
  # that call then reports that app_server has no feature `input`. Nothing
  # here reads the audit data, so the wrapper is off.
  auditable = false;

  # Symbols stay in: a crash report names each frame's function
  # (crates/crash), and tools/release.sh ships the same binaries.
  dontStrip = true;

  nativeBuildInputs = [
    addDriverRunpath
    bindgenHook
    cmake
    llvmPackages.clang
    makeWrapper
    mold
    nasm
    patchelf
    perl
    pkg-config
  ];

  # nixpkgs' cargo hook sets AWS_LC_SYS_USE_SYSTEM=1, which asks aws-lc-sys for
  # a system AWS-LC that nixpkgs does not provide here. Olo's upstream builds
  # aws-lc from source, so do the same. The hook runs before buildPhase, so the
  # override goes in preBuild.
  preBuild = ''
    export AWS_LC_SYS_USE_SYSTEM=0
  '';

  buildInputs = [
    bzip2
    elfutils
    fontconfig
    freetype
    harfbuzz
    # libdisplay-info-sys 0.3 (smithay's display-info feature) needs a 0.3
    # library: nixpkgs' default is 0.4, which its build script refuses.
    libdisplay-info_0_3
    libdrm
    libgbm
    libglvnd
    libinput
    libva
    libxkbcommon
    mesa
    pam
    pipewire
    pixman
    seatd
    systemdLibs
    vulkan-loader
    wayland
    xz
    zlib
    # Found through pkg-config by build scripts in the lock, which stop the build
    # when they find nothing: zstd-sys (its pkg-config feature is on here) and
    # libgit2-sys (through git2, asking for 1.9.x; nixpkgs has 1.9.7).
    zstd
    libgit2
    # olo-onepassword's onepassword-fake links sqlite3 from the system:
    # libsqlite3-sys is built there without its bundled copy, and rusqlite's
    # bundled feature does not reach that link. Without this, mold stops.
    sqlite
  ];

  installPhase = ''
    runHook preInstall

    # cargoBuildHook builds for the platform's rustc target, so the binaries
    # are under target/<triple>/release, not target/release.
    rel=target/${stdenv.hostPlatform.rust.rustcTarget}/release

    mkdir -p $out/bin $out/lib/security $out/lib/udev/rules.d $out/share/wayland-sessions

    for b in ${lib.escapeShellArgs desktopPrograms}; do
      install -Dm755 $rel/$b $out/bin/$b
      # Debug info out, symbols in: what tools/release.sh does.
      strip --strip-debug $out/bin/$b
    done

    # Olo's two PAM modules: the password unlocks its keyring, and face unlock.
    install -Dm755 $rel/libpam_olo_keyring.so $out/lib/security/pam_olo_keyring.so
    install -Dm755 $rel/libpam_olo_face.so $out/lib/security/pam_olo_face.so

    # Data, laid out as tools/release.sh's bundle has it (share/olo/...). Not
    # here: the icon sources (not in the repository) and the wallpaper pack
    # (1.6 GB, a separate download upstream).
    share=$out/share/olo
    mkdir -p $share/icons $share/themes
    cp -r data/brand data/fonts data/ocr data/face $share/
    if [ -d data/icons/svg ]; then cp -r data/icons/svg $share/icons/; fi
    if [ -f data/icons/recolour.txt ]; then cp data/icons/recolour.txt $share/icons/; fi
    for theme in data/themes/*/; do
      name=$(basename "$theme")
      if [ -d "$theme/icons/svg" ]; then
        mkdir -p "$share/themes/$name/icons"
        cp -r "$theme/icons/svg" "$share/themes/$name/icons/"
        if [ -f "$theme/icons/recolour.txt" ]; then cp "$theme/icons/recolour.txt" "$share/themes/$name/icons/"; fi
      fi
    done

    # The system's files, as the bundle keeps them. The NixOS module reads the
    # unit, PAM services, sysusers and tmpfiles from here.
    mkdir -p $share/system
    cp -r data/session data/udev data/pam data/systemd data/sysusers data/tmpfiles $share/system/

    cp data/udev/*.rules $out/lib/udev/rules.d/

    # The session entry, pointed at this build's olo-session, with TryExec
    # dropped as tools/install-session.sh drops it.
    sed -e "s|^Exec=.*|Exec=$out/bin/olo-session|" -e '/^TryExec=/d' \
      data/session/olo.desktop > $out/share/wayland-sessions/olo.desktop

    cp LICENSE $share/LICENSE

    runHook postInstall
  '';

  # Before any wrapper goes on: the wrappers are shell scripts, and the real
  # programs are hidden under a dotted name that the loop below would skip.
  postFixup = ''
    for b in $out/bin/* $out/lib/security/*.so; do
      addDriverRunpath "$b"
      patchelf --add-rpath ${runtimeLibraries} "$b"
    done

    # Olo's upgrade watcher would offer Olo's GitHub releases. On NixOS an
    # upgrade is a rebuild of the flake, so the watcher is switched off here.
    for b in olo-session olo-login olo-greeter; do
      wrapProgram $out/bin/$b --set OLO_UPGRADE_RELEASES 0
    done
  '';

  # The session names this package provides, for services.displayManager.
  # sessionPackages (its entry is share/wayland-sessions/olo.desktop).
  passthru.providedSessions = [ "olo" ];

  meta = {
    description = "A BeOS-style Wayland desktop in Rust";
    homepage = "https://github.com/benmyles/olo";
    license = lib.licenses.mit;
    platforms = [ "x86_64-linux" ];
    mainProgram = "olo-session";
  };
}
