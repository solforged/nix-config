# Hermetic hook and status-line wrappers linked into ~/.local/bin/nix-config-*.
{
  lib,
  pkgs,
  valePkg ? pkgs.vale,
  valeStyle ? pkgs.vale-style-llmtics,
  memoryDir ? null,
  memoryValeConfig ? null,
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
      ${lib.optionalString (memoryDir != null && memoryValeConfig != null) ''
        default_memory_dir=${lib.escapeShellArg memoryDir}
        default_memory_vale=${lib.escapeShellArg "${memoryValeConfig}"}
        export MEMORY_DIR="''${MEMORY_DIR:-$default_memory_dir}"
        export MEMO_VALE_CONFIG="''${MEMO_VALE_CONFIG:-$default_memory_vale}"
      ''}
      exec node ${./vale-post-edit.mjs} --vale ${lib.getExe valePkg} "$@"
    '';
  };
}
