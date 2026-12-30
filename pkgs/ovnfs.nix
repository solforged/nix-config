# Prebuilt release binary for ovnfs (isolated copy-on-write checkouts for agents).
{
  fetchurl,
  lib,
  stdenvNoCC,
}:
let
  version = "0.13.6";

  sources = {
    aarch64-darwin = {
      asset = "ovnfs_${version}_darwin_arm64.tar.gz";
      hash = "sha256-vAmDrSL72idbXGcoldBmUQLxwYFqFUFJSR1aD2ahDFQ=";
    };
    x86_64-darwin = {
      asset = "ovnfs_${version}_darwin_amd64.tar.gz";
      hash = "sha256-iUDknxi63b5hgDVZ45WWe8EeDTFnqaukovhQsnW4YmQ=";
    };
    x86_64-linux = {
      asset = "ovnfs_${version}_linux_amd64.tar.gz";
      hash = "sha256-X1gJLPGCBecVJaXL21YuG5htq7qhalvDuGA2mIqrPlg=";
    };
    aarch64-linux = {
      asset = "ovnfs_${version}_linux_arm64.tar.gz";
      hash = "sha256-sPIq1XNBfvA2Kcc8bUXiHUIXCZ7K4B4szMU8wRwYOxA=";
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
