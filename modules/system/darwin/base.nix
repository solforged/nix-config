{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  linuxBuilder = config.determinateNix.nixosVmBasedLinuxBuilder;
  linuxBuilderDiskMiB = 64 * 1024;
in
{
  # Determinate Nix manages the Nix daemon, /etc/nix/nix.conf, and nix.enable.
  determinateNix = {
    enable = true;
    customSettings.use-xdg-base-directories = true;
    # Use the unauthenticated Nixpkgs Linux builder VM (fetched prebuilt from
    # cache.nixos.org) so Darwin hosts can build the aarch64-linux temenos
    # guest image without requiring a FlakeHub login.
    nixosVmBasedLinuxBuilder = {
      enable = lib.mkIf config.my.ai.sandbox.enable (lib.mkDefault true);
      # Sandbox images take over 2 GB each, and a full builder cleans up in the middle of a
      # build. The file only takes the space that is used. Keep other settings out of here:
      # the disk size is one of the few that leave the prebuilt VM as it is.
      config.virtualisation.darwin-builder.diskSize = linuxBuilderDiskMiB;
    };
  };

  system = {
    primaryUser = host.user;
    inherit (host) stateVersion;
    configurationRevision = inputs.self.rev or inputs.self.dirtyRev or null;

    # The builder only sizes its disk when it creates one. The disk is a cache of builds, so
    # drop a smaller one; the builder restarts with its new configuration and creates another.
    activationScripts.preActivation.text = lib.mkIf linuxBuilder.enable (
      lib.mkAfter ''
        builderDisk=${linuxBuilder.workingDirectory}/nixos.qcow2
        # Bytes 24 to 31 of a qcow2 file are its size.
        if [ -e "$builderDisk" ] &&
          [ "$((16#$(/usr/bin/xxd -s 24 -l 8 -p "$builderDisk")))" -lt ${
            toString (linuxBuilderDiskMiB * 1024 * 1024)
          } ]; then
          echo "replacing the Linux builder's disk with a larger one..." >&2
          rm "$builderDisk"
        fi
      ''
    );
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
