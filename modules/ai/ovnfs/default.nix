{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.ai.ovnfs;

  createBin = pkgs.writeShellApplication {
    name = "nix-config-ovnfs-worktree-create";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.git
      pkgs.jq
    ];
    text = ''
      input=$(cat)
      cwd=$(jq -er .cwd <<<"$input")
      name=$(jq -er .name <<<"$input")
      top=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null || printf '%s' "$cwd")
      # stdout must be only the checkout path; ovnfs prints it last.
      ovnfs new --name "$(basename "$top")-$name" "$top" | tail -n 1
    '';
  };

  removeBin = pkgs.writeShellApplication {
    name = "nix-config-ovnfs-worktree-remove";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      # Plain `ovnfs rm` refuses checkouts holding commits nothing else keeps.
      path=$(jq -er .worktree_path)
      ovnfs rm "$(basename "$path")" >&2
    '';
  };
in
{
  options.my.ai.ovnfs = {
    enable = lib.mkEnableOption "ovnfs copy-on-write checkouts and agent worktree hooks";

    package = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = pkgs.nix-config-ovnfs or null;
      defaultText = lib.literalExpression "pkgs.nix-config-ovnfs or null";
      description = ''
        ovnfs package to install, or null to use an ovnfs binary installed
        elsewhere (for example, managed by Tern).
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    home-manager.users.${host.user}.home = {
      packages = lib.optional (cfg.package != null) cfg.package;

      file = {
        ".local/bin/nix-config-ovnfs-worktree-create".source = lib.getExe createBin;
        ".local/bin/nix-config-ovnfs-worktree-remove".source = lib.getExe removeBin;
      };
    };
  };
}
