# The programs and dotfiles of sandboxed sessions: hosts/temenos, evaluated for the guest's
# system with this machine's user and home directory. It is delivered into running VMs, so
# changing it needs no new guest image.
{
  inputs,
  lib,
  # The machine the sandbox runs on.
  host,
}:
let
  mkHost = import ../../../lib/mkHost.nix { inherit lib; };
  mkSystem = import ../../../lib/mkSystem.nix { inherit inputs; };

  guestHost =
    mkHost "temenos" {
      platform = "nixos";
      system = if host.isDarwin then "aarch64-linux" else host.system;
      inherit (host) user homeStateVersion;
      stateVersion = "26.11";
    }
    // {
      inherit (host) home;
    };

  guest = mkSystem "temenos" guestHost;
  home = guest.config.hm;
  inherit (guest) pkgs;

  # The dotfiles of a --blind session: what makes direnv, git, and gh work in the sandbox, and
  # nothing about the user.
  blindFiles = pkgs.runCommand "temenos-blind-files" { } ''
    mkdir -p "$out/.config/git"
    cp -rP ${home.home-files}/.config/{direnv,gh} "$out/.config/"
    cp ${
      pkgs.writeText "gitconfig" (
        lib.generators.toGitINI {
          user = {
            name = "agent";
            email = "agent@localhost";
          };
          init.defaultBranch = "main";
          inherit (home.programs.git.settings) safe url;
        }
      )
    } "$out/.config/git/config"
    touch "$out/.zshrc"
  '';

  mkHome =
    name: files: more:
    pkgs.linkFarm name (
      {
        inherit files;
        profile = home.home.path;
      }
      // more
    );
in
mkHome "temenos-home" home.home-files {
  blind = mkHome "temenos-blind-home" blindFiles { };
}
