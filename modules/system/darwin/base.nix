{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
{
  # Determinate Nix manages the Nix daemon, /etc/nix/nix.conf, and nix.enable.
  determinateNix = {
    enable = true;
    customSettings.use-xdg-base-directories = true;
    # Use the unauthenticated Nixpkgs Linux builder VM (fetched prebuilt from
    # cache.nixos.org) so Darwin hosts can build the aarch64-linux temenos
    # guest image without requiring a FlakeHub login.
    nixosVmBasedLinuxBuilder.enable = lib.mkIf config.my.ai.sandbox.enable (lib.mkDefault true);
  };

  system = {
    primaryUser = host.user;
    inherit (host) stateVersion;
    configurationRevision = inputs.self.rev or inputs.self.dirtyRev or null;
  };

  environment = {
    shells = [ pkgs.zsh ];
    etc.shells = {
      # Also adopt the stock macOS allowlist with a trailing Homebrew Bash entry.
      knownSha256Hashes = [ "9febbff123b4ca23b33d5a97fc962046d271795009323e8c740137313be5660f" ];
    };
  };

  users.users.${host.user} = {
    name = host.user;
    inherit (host) home;
  };
}
