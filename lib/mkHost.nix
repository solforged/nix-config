# Validates one hosts/default.nix entry and derives the `host` specialArg.
# flake.nix validates every host before partitioning them by platform, so a
# bad entry fails evaluation instead of silently dropping out of the outputs.
{ lib }:

name: spec:
let
  allowedKeys = [
    "platform"
    "system"
    "user"
    "stateVersion"
    "homeStateVersion"
  ];
  unknownKeys = lib.filter (k: !(builtins.elem k allowedKeys)) (builtins.attrNames spec);
  missingKeys = lib.filter (k: !(spec ? ${k})) allowedKeys;

  validated =
    if unknownKeys != [ ] then
      throw "nix-config: host '${name}' has unknown keys: ${lib.concatStringsSep ", " unknownKeys}"
    else if missingKeys != [ ] then
      throw "nix-config: host '${name}' is missing required keys: ${lib.concatStringsSep ", " missingKeys}"
    else if spec.platform != "darwin" && spec.platform != "nixos" then
      throw "nix-config: host '${name}' has unsupported platform '${toString spec.platform}' (expected \"darwin\" or \"nixos\")"
    else if !(builtins.isString spec.system) || spec.system == "" then
      throw "nix-config: host '${name}' must set a non-empty string 'system'"
    else if !(builtins.isString spec.user) || spec.user == "" then
      throw "nix-config: host '${name}' must set a non-empty string 'user'"
    else if spec.platform == "darwin" && !(builtins.isInt spec.stateVersion) then
      throw "nix-config: darwin host '${name}' must set an integer 'stateVersion'"
    else if
      spec.platform == "nixos" && (!(builtins.isString spec.stateVersion) || spec.stateVersion == "")
    then
      throw "nix-config: nixos host '${name}' must set a non-empty string 'stateVersion'"
    else if !(builtins.isString spec.homeStateVersion) || spec.homeStateVersion == "" then
      throw "nix-config: host '${name}' must set a non-empty string 'homeStateVersion'"
    else
      spec;

  isDarwin = validated.platform == "darwin";
  isNixos = validated.platform == "nixos";
in
{
  inherit name isDarwin isNixos;
  inherit (validated)
    platform
    system
    user
    stateVersion
    homeStateVersion
    ;
  home = if isDarwin then "/Users/${validated.user}" else "/home/${validated.user}";
}
