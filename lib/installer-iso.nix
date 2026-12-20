# Custom x86_64 NixOS minimal installer ISO tailored for amarna:
# Linux 7.3+ (MediaTek MT7927 Wi-Fi 7 and Zen 5), Nouveau blacklisted for a
# clean RTX PRO 6000 Blackwell UEFI GOP console, preinstalled `provision`,
# and fleet SSH keys authorized on root for LAN-driven installs.
{
  inputs,
  self,
  system,
}:
let
  inherit (inputs) nixpkgs;
  pkgs = nixpkgs.legacyPackages.${system};
  provision = import ./provision.nix {
    inherit pkgs self;
    disko = inputs.disko.packages.${system}.disko;
  };
  installerSystem = nixpkgs.lib.nixosSystem {
    inherit system;
    specialArgs = {
      inherit inputs;
      host = {
        name = "amarna-installer";
        platform = "nixos";
        inherit system;
        user = "admin";
        stateVersion = "26.11";
        homeStateVersion = "26.11";
        isDarwin = false;
        isNixos = true;
        home = "/home/admin";
      };
    };
    modules = [
      (nixpkgs + "/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix")
      ../profiles/identity.nix
      (
        {
          config,
          lib,
          pkgs,
          ...
        }:
        {
          # Linux 7.2+ carries mainline MediaTek MT7927 Wi-Fi 7 (ProArt X870E)
          # and Zen 5 improvements. Disable ZFS so linuxPackages_latest stays
          # on the NixOS binary cache.
          boot = {
            kernelPackages = pkgs.linuxPackages_latest;
            loader.timeout = lib.mkDefault 3;
            # Keep RTX PRO 6000 Blackwell on the UEFI GOP / simpledrm console,
            # while enabling ttyS0 for headless VM verification (tty0 stays last
            # as /dev/console on physical displays).
            blacklistedKernelModules = [ "nouveau" ];
            kernelParams = [
              "modprobe.blacklist=nouveau"
              "console=ttyS0,115200n8"
              "console=tty0"
            ];
            supportedFilesystems = {
              exfat = true;
              zfs = lib.mkForce false;
            };
          };

          hardware.enableRedistributableFirmware = true;

          # Readable console font on a 32" 4K display.
          console = {
            earlySetup = true;
            font = "ter-v16n";
          };

          # Fast squashfs builds on CI and quick Ventoy Memdisk loads.
          isoImage = {
            edition = lib.mkForce "amarna";
            squashfsCompression = "zstd -Xcompression-level 6";
          };

          networking.hostName = "amarna-installer";

          # Publish amarna-installer.local over LAN mDNS so controllers can SSH
          # without looking up DHCP leases.
          services = {
            avahi = {
              enable = true;
              nssmdns4 = true;
              settings.publish = {
                disable-publishing = false;
                publish-addresses = true;
              };
            };

            openssh = {
              enable = true;
              openFirewall = true;
              settings = {
                PermitRootLogin = lib.mkForce "prohibit-password";
                PasswordAuthentication = lib.mkForce false;
              };
            };
          };

          users.users.root.openssh.authorizedKeys.keys =
            config.my.identity.fleetSshKeys ++ config.my.identity.yubikeySshKeys;

          nix.settings = {
            experimental-features = [
              "nix-command"
              "flakes"
            ];
            extra-substituters = [ "https://cache.numtide.com" ];
            extra-trusted-public-keys = [
              "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
            ];
          };

          environment.systemPackages = [
            provision
            pkgs.curl
            pkgs.exfatprogs
            pkgs.git
            pkgs.jq
            pkgs.nvme-cli
            pkgs.pciutils
            pkgs.sbctl
            pkgs.usbutils
            pkgs.vim
            pkgs.zstd
          ];

          system.stateVersion = "26.11";
        }
      )
    ];
  };
in
installerSystem.config.system.build.isoImage
