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
  # The builder's read-only store image is rebuilt from this closure at every start.
  builderClosure = linuxBuilder.package.nixosConfig.system.build.toplevel;
  builderDisk = "${linuxBuilder.workingDirectory}/${linuxBuilder.package.nixosConfig.networking.hostName}.qcow2";
  # Someone sits at this Mac. An always-on headless Mac keeps its hand-set
  # firewall and update settings: nobody is at its console to answer a firewall
  # prompt or to unlock the disk after an update restarts it.
  attended = config.my.darwin.power.alwaysOn != "all";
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

  # The builder's store image is rebuilt from its system closure at every start, while the
  # Nix database and writable store layer stay on the disk. When the closure changes, the
  # database still lists paths from the old image as valid; Nix then copies and substitutes
  # nothing, and a build that needs one fails setting up its environment ("getting
  # attributes of path ...: No such file or directory"). Drop the disk with the closure: it
  # holds only cached builds. create-builder does not return, so this runs before it.
  launchd.daemons.${linuxBuilder.hostName}.script = lib.mkIf linuxBuilder.enable (
    lib.mkBefore ''
      builderClosure=${builderClosure}
      builderStamp=${linuxBuilder.workingDirectory}/store-closure
      if [ "$(cat "$builderStamp" 2>/dev/null)" != "$builderClosure" ]; then
        rm -f ${builderDisk}
        echo "$builderClosure" > "$builderStamp"
      fi
    ''
  );

  system = {
    primaryUser = host.user;
    inherit (host) stateVersion;
    configurationRevision = inputs.self.rev or inputs.self.dirtyRev or null;

    defaults = {
      SoftwareUpdate.AutomaticallyInstallMacOSUpdates = lib.mkIf attended true;
      # Checks, downloads, and XProtect data need no restart; security
      # responses can.
      CustomSystemPreferences."/Library/Preferences/com.apple.SoftwareUpdate" = {
        AutomaticCheckEnabled = true;
        AutomaticDownload = true;
        ConfigDataInstall = true;
      }
      // lib.optionalAttrs attended { CriticalUpdateInstall = true; };
    };

    # The builder only sizes its disk when it creates one. The disk is a cache of builds, so
    # drop a smaller one; the builder restarts with its new configuration and creates another.
    activationScripts.preActivation.text = lib.mkIf linuxBuilder.enable (
      lib.mkAfter ''
        builderDisk=${builderDisk}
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

  # Inbound connections reach only programs that macOS trusts or the user allowed.
  networking.applicationFirewall = lib.mkIf attended {
    enable = true;
    enableStealthMode = true;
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
