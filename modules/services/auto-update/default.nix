{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.autoUpdate;
  identity = config.my.identity;

  allowedSignersFile = pkgs.writeText "nix-config-auto-update-allowed-signers" (
    lib.concatMapStrings (key: "${identity.gitEmail} namespaces=\"git\" ${key}\n") cfg.allowedSigners
  );

  autoUpdateBin = pkgs.writeShellApplication {
    name = "nix-config-auto-update";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.git
      pkgs.gnugrep
      pkgs.openssh
    ];
    text = ''
      export NIX_CONFIG_AUTO_UPDATE_REPO=${lib.escapeShellArg cfg.repoUrl}
      export NIX_CONFIG_AUTO_UPDATE_BRANCH=${lib.escapeShellArg cfg.branch}
      export NIX_CONFIG_AUTO_UPDATE_HOST=${lib.escapeShellArg cfg.hostName}
      export NIX_CONFIG_AUTO_UPDATE_PLATFORM=${lib.escapeShellArg host.platform}
      export NIX_CONFIG_AUTO_UPDATE_STATE_DIR=${lib.escapeShellArg cfg.stateDir}
      export NIX_CONFIG_AUTO_UPDATE_ALLOWED_SIGNERS=${lib.escapeShellArg "${allowedSignersFile}"}
      exec ${lib.getExe pkgs.bash} ${./nix-config-auto-update} "$@"
    '';
  };
in
{
  imports = lib.optional host.isDarwin ./darwin.nix ++ lib.optional host.isNixos ./nixos.nix;

  options.my.autoUpdate = {
    enable = lib.mkEnableOption "native Nix signed-pull daemon (verifies fast-forward and trusted G SSH signatures)";

    repoUrl = lib.mkOption {
      type = lib.types.str;
      default = "https://github.com/solforged/nix-config.git";
      description = "Public Git repository URL polled by the signed-pull daemon.";
    };

    branch = lib.mkOption {
      type = lib.types.str;
      default = "main";
      description = "Git branch tracked for fast-forward signed updates.";
    };

    hostName = lib.mkOption {
      type = lib.types.str;
      default = host.name;
      description = "Flake host configuration attribute activated by the updater.";
    };

    intervalSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 1800;
      description = "Polling interval in seconds (default: 30 minutes).";
    };

    stateDir = lib.mkOption {
      type = lib.types.str;
      default =
        if host.isDarwin then "/var/db/nix-config-auto-update" else "/var/lib/nix-config-auto-update";
      description = "Root-owned directory storing the managed checkout and last applied revision.";
    };

    allowedSigners = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default =
        lib.optional (identity.bullaGitSignKey != null) identity.bullaGitSignKey
        ++ identity.gitSigningKeys
        ++ identity.phoneSigningKeys;
      defaultText = lib.literalExpression ''
        lib.optional (config.my.identity.bullaGitSignKey != null) config.my.identity.bullaGitSignKey
        ++ config.my.identity.gitSigningKeys
        ++ config.my.identity.phoneSigningKeys
      '';
      description = ''
        SSH public keys trusted to sign commits applied automatically. When
        empty, evaluation succeeds and the updater fails closed at runtime.
      '';
    };

    _package = lib.mkOption {
      type = lib.types.package;
      internal = true;
      readOnly = true;
      default = autoUpdateBin;
      description = "Internal configured nix-config-auto-update wrapper package.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ autoUpdateBin ];
  };
}
