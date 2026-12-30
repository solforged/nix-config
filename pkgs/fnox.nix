# Prebuilt release binary for fnox (secrets manager with audit, MCP, and age-se support).
# nixpkgs ships an older source build; the prebuilt musl binary tracks upstream releases.
{
  fetchurl,
  lib,
  stdenvNoCC,
}:
let
  version = "1.58.0";

  sources = {
    aarch64-darwin = {
      asset = "fnox-aarch64-apple-darwin.tar.gz";
      hash = "sha256-TpwSk9bFkBByg5oUdZMlUdd8nGhGAqXJY9P3gaUT370=";
    };
    x86_64-darwin = {
      asset = "fnox-x86_64-apple-darwin.tar.gz";
      hash = "sha256-jZ6vuG2Ayn5GZwSf3MwZ+WW7oTsYlHB+LgmiNcoxli8=";
    };
    x86_64-linux = {
      asset = "fnox-x86_64-unknown-linux-musl.tar.gz";
      hash = "sha256-7eVY5cgFjEm0F1vZk4TSAFQ+4iN0ugyKo3bB6n/JL68=";
    };
    aarch64-linux = {
      asset = "fnox-aarch64-unknown-linux-musl.tar.gz";
      hash = "sha256-/WmI+Gd/jt2pGef4W/DJEmgR42d7yoKtbzO4EnOZ1S0=";
    };
  };

  inherit (stdenvNoCC.hostPlatform) system;
  spec = sources.${system} or (throw "fnox: unsupported platform ${system}");
in
stdenvNoCC.mkDerivation {
  pname = "fnox";
  inherit version;

  src = fetchurl {
    url = "https://github.com/jdx/fnox/releases/download/v${version}/${spec.asset}";
    inherit (spec) hash;
  };

  sourceRoot = ".";

  # Linux binaries are statically linked musl binaries; preserve macOS signatures too.
  dontStrip = true;
  dontFixup = stdenvNoCC.hostPlatform.isDarwin;

  installPhase = ''
    runHook preInstall
    install -Dm755 fnox "$out/bin/fnox"
    runHook postInstall
  '';

  meta = {
    description = "Encrypted and remote secrets manager";
    homepage = "https://fnox.jdx.dev";
    license = lib.licenses.mit;
    mainProgram = "fnox";
    platforms = builtins.attrNames sources;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
