{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.ai;
  skillsDir = ./skills;
  bundledSkills = lib.mapAttrs (name: _type: skillsDir + "/${name}") (
    lib.filterAttrs (_name: type: type == "directory") (builtins.readDir skillsDir)
  );
  hooks = import ./hooks { inherit lib pkgs; };
in
{
  imports = [
    ./antigravity
    ./claude-code
    ./omp
    ./ovnfs
    ./vale
  ];

  options.my.ai = {
    enable = lib.mkEnableOption "shared AI coding agent instructions, skills, hooks, and harnesses";

    instructions = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = ./AGENTS.md;
      description = "Global agent instructions file wired to all enabled harnesses.";
    };

    skills = lib.mkOption {
      type = lib.types.attrsOf lib.types.path;
      default = { };
      description = "Skill directories or store paths wired to all enabled harnesses.";
    };

    mcpServers = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = { };
      description = "Shared MCP server entries merged into enabled harnesses.";
    };
  };

  config = lib.mkMerge [
    {
      my.ai.skills = lib.mapAttrs (_: lib.mkDefault) bundledSkills;

      my.ai.mcpServers = lib.mkIf config.my.fnox.enable {
        fnox = {
          command = "fnox";
          args = [ "mcp" ];
        };
      };
    }
    (lib.mkIf cfg.enable {
      my.ai = {
        antigravity.enable = lib.mkDefault true;
        claudeCode.enable = lib.mkDefault true;
        omp.enable = lib.mkDefault true;
        ovnfs.enable = lib.mkDefault true;
        vale.enable = lib.mkDefault true;
      };

      home-manager.users.${host.user}.home = {
        packages = [ pkgs.nodejs ];

        file = {
          ".local/bin/nix-config-diff-budget-stop".source = lib.getExe hooks.diffBudget;
          ".local/bin/nix-config-agent-statusline".source = lib.getExe hooks.statusLine;
          ".local/bin/nix-config-vale-post-edit".source = lib.getExe hooks.valePostEdit;
        }
        // lib.optionalAttrs (cfg.instructions != null) {
          ".agents/AGENTS.md".source = cfg.instructions;
        };
      };
    })
  ];
}
