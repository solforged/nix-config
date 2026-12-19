# Prebuilt Linux x86_64 Tern terminal binary staged locally with `nix-store --add-fixed`.
# Tern is invite-only, so the tarball is kept out of the public flake until public releases ship.
{
  autoPatchelfHook,
  copyDesktopItems,
  lib,
  libglvnd,
  libpulseaudio,
  libxcb,
  libxkbcommon,
  linux-pam,
  makeDesktopItem,
  requireFile,
  stdenv,
  stdenvNoCC,
  vulkan-loader,
  wayland,
  webkitgtk_4_1,
}:
let
  version = "0.9.53";
  tarball = "Tern-${version}-linux-x86_64.tar.gz";
in
stdenvNoCC.mkDerivation {
  pname = "tern";
  inherit version;

  src = requireFile {
    name = tarball;
    hash = "sha256-iLKeXxsBcy1SotTjKrf4/fREqhFShepuzXWLNtCo1vM=";
    message = ''
      Tern ${version} is invite-only and cannot be fetched automatically.
      Stage the Linux tarball locally, then add it to the Nix store with:

        nix-store --add-fixed sha256 /path/to/${tarball}
    '';
  };

  # The tarball holds one stripped executable linking only libc and libstdc++;
  # everything graphical is loaded dynamically at runtime, so it goes on RUNPATH.
  nativeBuildInputs = [
    autoPatchelfHook
    copyDesktopItems
  ];

  buildInputs = [ stdenv.cc.cc.lib ];

  runtimeDependencies = [
    libglvnd
    libpulseaudio
    libxcb
    libxkbcommon
    linux-pam
    vulkan-loader
    wayland
    # Tern prefers WPE WebKit, which nixpkgs lacks; this is its fallback.
    webkitgtk_4_1
  ];

  dontStrip = true;

  # Tern run from the store leaves desktop entries to its package.
  desktopItems = [
    (makeDesktopItem {
      name = "so.stencil.tern";
      desktopName = "Tern";
      exec = "tern";
      icon = "utilities-terminal";
      categories = [
        "System"
        "TerminalEmulator"
      ];
    })
  ];

  installPhase = ''
    runHook preInstall
    install -Dm755 tern $out/bin/tern
    runHook postInstall
  '';

  meta = {
    description = "Tern terminal emulator (Linux x86_64 prebuilt binary)";
    mainProgram = "tern";
    platforms = [ "x86_64-linux" ];
    license = lib.licenses.unfree;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
