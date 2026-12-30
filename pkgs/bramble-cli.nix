# Prebuilt release binary for the Bramble command-line app (clients/cli upstream).
{
  autoPatchelfHook,
  fetchurl,
  lib,
  stdenv,
  stdenvNoCC,
}:
let
  version = "0.3.0";

  sources = {
    aarch64-darwin = {
      asset = "bramble-cli_${version}_macos_universal.tar.gz";
      hash = "sha256-kBj7U7taP8QID8obSNqrARcRJe6/QG32IZFef+Y8Tzs=";
    };
    x86_64-darwin = {
      asset = "bramble-cli_${version}_macos_universal.tar.gz";
      hash = "sha256-kBj7U7taP8QID8obSNqrARcRJe6/QG32IZFef+Y8Tzs=";
    };
    x86_64-linux = {
      asset = "bramble-cli_${version}_linux_amd64.tar.gz";
      hash = "sha256-94t4tMy2XeQ4pJDHxVihFyAiILszRRqVDOJcN4tkEp4=";
    };
    aarch64-linux = {
      asset = "bramble-cli_${version}_linux_arm64.tar.gz";
      hash = "sha256-Uk2vGYHP4RtXj+nUVzvdnju6gqvCpaN7NSQwjzLIdt8=";
    };
  };

  inherit (stdenvNoCC.hostPlatform) isDarwin isLinux system;
  spec = sources.${system} or (throw "bramble-cli: unsupported platform ${system}");
in
stdenvNoCC.mkDerivation {
  pname = "bramble-cli";
  inherit version;

  src = fetchurl {
    url = "https://github.com/bramble-sh/bramble/releases/download/${version}-cli/${spec.asset}";
    inherit (spec) hash;
  };

  sourceRoot = "bramble-cli-${version}";

  # Linux builds are dynamically linked against glibc; macOS ships a signed binary.
  nativeBuildInputs = lib.optionals isLinux [ autoPatchelfHook ];
  buildInputs = lib.optionals isLinux [ stdenv.cc.cc.lib ];

  dontStrip = true;
  dontFixup = isDarwin;

  installPhase = ''
    runHook preInstall
    install -Dm755 bramble "$out/bin/bramble"
    install -Dm644 completions/_bramble "$out/share/zsh/site-functions/_bramble"
    install -Dm644 completions/bramble.bash "$out/share/bash-completion/completions/bramble"
    install -Dm644 completions/bramble.fish "$out/share/fish/vendor_completions.d/bramble.fish"
    runHook postInstall
  '';

  meta = {
    description = "Command-line Bramble password manager";
    homepage = "https://github.com/bramble-sh/bramble";
    license = lib.licenses.gpl3Only;
    mainProgram = "bramble";
    platforms = builtins.attrNames sources;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
