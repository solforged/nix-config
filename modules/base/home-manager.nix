{
  host,
  inputs,
  ...
}:
{
  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    backupFileExtension = "nix-config-backup";
    extraSpecialArgs = {
      inherit host inputs;
    };
  };
}
