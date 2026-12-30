# temenos: what a sandboxed session finds in its home, set up by the same modules as any
# other host. It is not in the fleet inventory, because it takes its system, user, and home
# directory from the machine it runs on: see modules/ai/sandbox/home.nix, which uses only
# the Home Manager part of it. The virtual machine itself is modules/ai/sandbox/guest.nix.
{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
{
  imports = [ ../../profiles/base.nix ];

  my = {
    # Holds credentials, or manages a machine rather than a home.
    bulla.enable = false;
    fnox.enable = false;
    fonts.enable = false;
    nh.enable = false;
    ssh.enable = false;
    sudo.enable = false;
    tailnetSsh.enable = false;

    # Follows every commit to this repository, and would rebuild this home for each.
    cli.fleetDocs = false;

    git = {
      commitMessageHook = true;
      requireSignedPush = true;
      signingKey = null; # Signing stays on the host.
    };
  };

  nixpkgs.overlays = [
    (_final: prev: {
      # Packages built for ordinary Linux need its libraries, which only uv's own Pythons
      # find here (through nix-ld). A project's flake brings its own uv and Python.
      uv = prev.symlinkJoin {
        inherit (prev.uv) name meta;
        paths = [ prev.uv ];
        nativeBuildInputs = [ prev.makeWrapper ];
        postBuild = ''
          for bin in uv uvx; do
            wrapProgram "$out/bin/$bin" --set-default UV_PYTHON_PREFERENCE only-managed
          done
        '';
      };

      # Bun as released, so that nix-ld runs it too: patched for Nix, it cannot load native
      # npm packages.
      bun = prev.bun.overrideAttrs {
        dontAutoPatchelf = true;
        postPatchelf = "cp -r ${prev.bun}/share $out/";
      };
    })
  ];

  # Sessions see every path where it is on their host.
  users.users.${host.user}.home = host.home;

  hm = {
    # The session's own cache directory, which outlives it; see guest/enter.mjs.
    xdg.cacheHome = "/cache/xdg";
    home.file."/cache/xdg/.keep".enable = false; # would land in ~/cache

    home.packages = [
      inputs.bulla.packages.${host.system}.bulla
      (pkgs.writeShellApplication {
        name = "temenos-host";
        runtimeInputs = [
          inputs.bulla.packages.${host.system}.bulla
          pkgs.nodejs
        ];
        text = ''
          exec node ${../../modules/ai/sandbox/guest/host-action.mjs} "$@"
        '';
      })
      inputs.omp.packages.${host.system}.omp
      inputs.nota.packages.${host.system}.default
      pkgs.bun
      pkgs.chromium
      pkgs.imagemagick
      pkgs.nodejs

      # Part of macOS, so agents and scripts expect them.
      pkgs.bc
      pkgs.unixtools.xxd
    ];

    # Not this commit, for the same reason as fleetDocs. The checkout may be out of sight.
    nix.registry.nix-config = lib.mkForce {
      from = {
        type = "indirect";
        id = "nix-config";
      };
      to = {
        type = "github";
        owner = "solforged";
        repo = "nix-config";
      };
    };

    programs = {
      direnv = {
        # The sandbox is the boundary here, so there is nothing left to approve.
        config.whitelist.prefix = [ "/" ];
        stdlib = builtins.readFile ../../modules/ai/sandbox/lib/direnv-layout.sh;
      };

      # The host's daemon recognizes plain requests to GitHub, sends them on encrypted, and
      # adds a token that the sandbox never sees; see lib/github.mjs.
      git = {
        signing = lib.mkIf (config.my.identity.bullaGitSignKey != null) {
          key = lib.mkForce config.my.identity.bullaGitSignKey;
          signer = lib.mkForce (
            lib.getExe (
              pkgs.writeShellApplication {
                name = "bulla-temenos-git-sign";
                runtimeInputs = [
                  inputs.bulla.packages.${host.system}.bulla
                  pkgs.openssh
                ];
                text = ''
                  export BULLA_HUB_SOCKET="/run/box/bulla.sock"
                  exec bulla git-sign "$@"
                '';
              }
            )
          );
        };

        settings = {
          safe.directory = "*";
          url."http://github.com/".insteadOf = [
            "https://github.com/"
            "git@github.com:"
            "ssh://git@github.com/"
          ];
        };
      };
    };

    xdg.configFile."gh/config.yml".text = ''
      version: "1"
      git_protocol: https
      http_unix_socket: /run/box/proxy.sock
    '';
  };

  assertions = [
    {
      assertion = !config.my.ai.enable;
      message = "temenos sessions get their agent setup from the host, at each start.";
    }
  ];
}
