# Hermetic hook and status-line wrappers linked into ~/.local/bin/nix-config-*.
{
  lib,
  pkgs,
  valePkg ? pkgs.vale,
  valeStyle ? pkgs.vale-style-llmtics,
}:
{
  diffBudget = pkgs.writeShellApplication {
    name = "nix-config-diff-budget-stop";
    runtimeInputs = [
      pkgs.git
      pkgs.nodejs
    ];
    text = ''
      exec node ${./diff-budget-stop.mjs} "$@"
    '';
  };

  statusLine = pkgs.writeShellApplication {
    name = "nix-config-agent-statusline";
    runtimeInputs = [
      pkgs.git
      pkgs.jujutsu
      pkgs.nodejs
    ];
    text = ''
      exec node ${./statusline.mjs} "$@"
    '';
  };

  valePostEdit = pkgs.writeShellApplication {
    name = "nix-config-vale-post-edit";
    runtimeInputs = [ pkgs.nodejs ];
    text = ''
      if [ -z "''${VALE_STYLES_PATH:-}" ]; then
        user_styles="''${XDG_DATA_HOME:-$HOME/.local/share}/vale/styles"
        if [ -d "$user_styles" ]; then
          export VALE_STYLES_PATH="$user_styles"
        else
          export VALE_STYLES_PATH="${valeStyle}/share/vale/styles"
        fi
      fi
      exec node ${./vale-post-edit.mjs} --vale ${lib.getExe valePkg} "$@"
    '';
  };
}
