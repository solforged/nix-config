# Prebuilt Tern terminal binaries fetched from build.stencil.so's public CDN.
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
  version = "1.0.0";
  buildId = "20261220-103148-02e75c1";

  sources = {
    aarch64-darwin = {
      asset = "Tern-${version}-macos-arm64.zip";
      hash = "sha256-naYc+iGiufxj88HQdkcNFV+9expwKnkzAj5RZ0jqllc=";
    };
    x86_64-darwin = {
      asset = "Tern-${version}-macos-x86_64.zip";
      hash = "sha256-BXwfavuNDYIQ+GYCqhhEc7pR9tgj0e8up0NYgc6qTtI=";
    };
    x86_64-linux = {
      asset = "Tern-${version}-linux-x86_64.tar.gz";
      hash = "sha256-2TnacVwsRalZentFTJZXa5iWHPOJ9MnLTRVA/LqrlEM=";
    };
    aarch64-linux = {
      asset = "Tern-${version}-linux-arm64.tar.gz";
      hash = "sha256-gb9RYzA08ZKEs+rpwXJnWHyzspj08kaZrczXZTLBgk0=";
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
      url = "https://dl.stencil.so/builds/tern/${buildId}/${spec.asset}";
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
