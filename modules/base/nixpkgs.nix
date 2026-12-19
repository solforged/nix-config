{
  host,
  inputs,
  ...
}:
{
  nixpkgs = {
    hostPlatform = host.system;
    config.allowUnfree = true;
    overlays = [ inputs.self.overlays.default ];
  };
}
