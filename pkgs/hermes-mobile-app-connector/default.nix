# Official Hermes Mobile connector plugin, pinned to the Hermes catalog's entry.
{
  fetchFromGitHub,
  lib,
  stdenvNoCC,
}:
stdenvNoCC.mkDerivation {
  pname = "hermes-mobile-app-connector";
  version = "2.0.4";

  src = fetchFromGitHub {
    owner = "NousResearch";
    repo = "hermes-official-plugins";
    rev = "104633dfa7e0f3a8e9fe20462ddc7dd3f16c0060";
    hash = "sha256-WxZpnCg/JB0vYRdTt9ApMKxvHQ6d4g6FyDLwe2CIXk8=";
  };

  dontBuild = true;

  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    cp -R hermes-mobile-app-connector/. "$out/"
    runHook postInstall
  '';

  meta = {
    description = "Official Hermes Mobile connector plugin for Hermes Agent";
    homepage = "https://github.com/NousResearch/hermes-official-plugins";
    license = lib.licenses.mit;
    platforms = lib.platforms.all;
  };
}
