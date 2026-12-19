# Prebuilt release binary for ovnfs (isolated copy-on-write checkouts for agents).
{
  fetchurl,
  lib,
  stdenvNoCC,
}:
let
  version = "0.13.2";

  sources = {
    aarch64-darwin = {
      asset = "ovnfs_${version}_darwin_arm64.tar.gz";
      hash = "sha256-S7i6yuyAap33kAT4nHYPvrTpp467ThgphhGiy7Bnq8Q=";
    };
    x86_64-darwin = {
      asset = "ovnfs_${version}_darwin_amd64.tar.gz";
      hash = "sha256-lfMsWwhioxtoLgCguH+vob1fkrk2y5HAvzSr8Qzl1ww=";
    };
    x86_64-linux = {
      asset = "ovnfs_${version}_linux_amd64.tar.gz";
      hash = "sha256-y9ltk3gipbLFe72jo9NIy8DEl0LOppU3WnoKH6KyzGM=";
    };
    aarch64-linux = {
      asset = "ovnfs_${version}_linux_arm64.tar.gz";
      hash = "sha256-GtKsaSjssufFLaw96+KfZtUWdj9I15z91Pk/qMfCbSg=";
    };
  };

  inherit (stdenvNoCC.hostPlatform) system;
  spec = sources.${system} or (throw "ovnfs: unsupported platform ${system}");
in
stdenvNoCC.mkDerivation {
  pname = "ovnfs";
  inherit version;

  src = fetchurl {
    url = "https://github.com/stencil-hq/ovnfs/releases/download/v${version}/${spec.asset}";
    inherit (spec) hash;
  };

  sourceRoot = ".";

  # Linux binaries are statically linked Go binaries; preserve macOS signatures too.
  dontStrip = true;
  dontFixup = stdenvNoCC.hostPlatform.isDarwin;

  installPhase = ''
    runHook preInstall
    install -Dm755 ovnfs "$out/bin/ovnfs"
    runHook postInstall
  '';

  meta = {
    description = "Checkouts for agents: isolated, copy-on-write copies of any folder";
    homepage = "https://github.com/stencil-hq/ovnfs";
    license = lib.licenses.mit;
    mainProgram = "ovnfs";
    platforms = builtins.attrNames sources;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
