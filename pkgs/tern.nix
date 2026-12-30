# Prebuilt Tern terminal binaries fetched from stencil-hq/tern GitHub Releases.
{
  autoPatchelfHook,
  copyDesktopItems,
  fetchurl,
  lib,
  libglvnd,
  libpulseaudio,
  libxcb,
  libxkbcommon,
  linux-pam,
  makeDesktopItem,
  stdenv,
  stdenvNoCC,
  unzip,
  vulkan-loader,
  wayland,
  webkitgtk_4_1,
}:
let
  version = "1.0.6";

  sources = {
    aarch64-darwin = {
      asset = "Tern-${version}-macos-arm64.zip";
      hash = "sha256-gNQnpl3Ase03F6DwQAQ9XaGOQMSpJtWiKFGY8Gt9JIQ=";
    };
    x86_64-darwin = {
      asset = "Tern-${version}-macos-x86_64.zip";
      hash = "sha256-yLFO5CgPpahKhEOLv4FI8JGloXMP/MdvJo+SYV3GYso=";
    };
    x86_64-linux = {
      asset = "Tern-${version}-linux-x86_64.tar.gz";
      hash = "sha256-f8yho0RAT8ktccT6MmWPC/2yqGMHGTrukiwvLpYdKvs=";
    };
    aarch64-linux = {
      asset = "Tern-${version}-linux-arm64.tar.gz";
      hash = "sha256-HNh6Zi6EsqPaIFR/8qndx6199c4/DrvV2hl5KvnNhXY=";
    };
  };

  inherit (stdenvNoCC.hostPlatform) isDarwin isLinux system;
  spec = sources.${system} or (throw "tern: unsupported platform ${system}");
in
stdenvNoCC.mkDerivation (
  {
    pname = "tern";
    inherit version;

    src = fetchurl {
      url = "https://github.com/stencil-hq/tern/releases/download/v${version}/${spec.asset}";
      inherit (spec) hash;
    };

    # On Linux the tarball holds one stripped executable linking only libc and
    # libstdc++; everything graphical is loaded dynamically at runtime, so it
    # goes on RUNPATH. On macOS the zip holds a signed, notarized Tern.app bundle.
    nativeBuildInputs =
      lib.optionals isDarwin [ unzip ]
      ++ lib.optionals isLinux [
        autoPatchelfHook
        copyDesktopItems
      ];

    buildInputs = lib.optionals isLinux [ stdenv.cc.cc.lib ];

    runtimeDependencies = lib.optionals isLinux [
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
    dontFixup = isDarwin;

    # Tern run from the store leaves desktop entries to its package.
    desktopItems = lib.optionals isLinux [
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

    installPhase =
      if isDarwin then
        ''
          runHook preInstall
          mkdir -p "$out/Applications" "$out/bin"
          cp -R Tern.app "$out/Applications/Tern.app"
          ln -s ../Applications/Tern.app/Contents/MacOS/tern "$out/bin/tern"
          runHook postInstall
        ''
      else
        ''
          runHook preInstall
          install -Dm755 tern "$out/bin/tern"
          runHook postInstall
        '';

    meta = {
      description = "Tern terminal emulator and multiplexer";
      homepage = "https://github.com/stencil-hq/tern";
      license = lib.licenses.mit;
      mainProgram = "tern";
      platforms = builtins.attrNames sources;
      sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    };
  }
  // lib.optionalAttrs isDarwin {
    sourceRoot = ".";
  }
)
