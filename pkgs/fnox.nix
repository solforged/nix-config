# Prebuilt release binary for fnox (secrets manager with audit, MCP, and age-se support).
# nixpkgs currently ships 1.42.1, which predates [audit], named age recipients, and MCP request_secret.
{
  fetchurl,
  lib,
  stdenvNoCC,
}:
let
  version = "1.54.0";

  sources = {
    aarch64-darwin = {
      asset = "fnox-aarch64-apple-darwin.tar.gz";
      hash = "sha256-bBU0aGfkQb8OjKwgg+iXsIwHX0bOn7gWK60wjlOxUh0=";
    };
    x86_64-darwin = {
      asset = "fnox-x86_64-apple-darwin.tar.gz";
      hash = "sha256-O/zuVxZs0ZW0mF7hKEzmP7YVWarC8pYgv6/3zZSHuQM=";
    };
    x86_64-linux = {
      asset = "fnox-x86_64-unknown-linux-musl.tar.gz";
      hash = "sha256-pD8udVZtWRy6JAZisaHBZdD1cYPh6H32lkCLXjW48jg=";
    };
    aarch64-linux = {
      asset = "fnox-aarch64-unknown-linux-musl.tar.gz";
      hash = "sha256-+dtNC5dimmc0b6kKY0ImaX/ta/0h4+EJqmkcpa9r51A=";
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
