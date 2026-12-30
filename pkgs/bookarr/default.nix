{
  lib,
  stdenvNoCC,
  python3,
}:
stdenvNoCC.mkDerivation {
  pname = "bookarr";
  version = "0.1.0";

  src = ./.;

  nativeBuildInputs = [ python3 ];

  dontBuild = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 bookarr.py "$out/bin/bookarr"
    patchShebangs "$out/bin"
    runHook postInstall
  '';

  meta = {
    description = "Personal book request queue for Project Gutenberg and Many Archives";
    mainProgram = "bookarr";
    platforms = lib.platforms.linux;
  };
}
