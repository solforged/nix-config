{
  config,
  host,
  inputs,
  lib,
  mkMutableConfig,
  ...
}:
let
  aiCfg = config.my.ai;
  cfg = aiCfg.antigravity;
in
{
  options.my.ai.antigravity = {
    enable = lib.mkEnableOption "Antigravity CLI (agy), settings, hooks, instructions, and skills";

    package = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = inputs.llm-agents.packages.${host.system}.antigravity-cli;
      defaultText = lib.literalExpression "inputs.llm-agents.packages.\${host.system}.antigravity-cli";
      description = "Antigravity CLI package to install, or null to use an externally managed agy.";
    };
  };

  config = lib.mkIf cfg.enable {
    hm.home = {
      packages = lib.optional (cfg.package != null) cfg.package;

      # Compact at 500K tokens, capped by each model's context window.
      sessionVariables.AGY_CLI_AUTO_COMPACT_OVERRIDE = "500K";

      file =
        lib.mapAttrs' (
          name: source:
          lib.nameValuePair ".gemini/antigravity-cli/skills/${name}" {
            inherit source;
            recursive = true;
          }
        ) aiCfg.skills
        // lib.optionalAttrs (aiCfg.renderedInstructions != null) {
          ".gemini/AGENTS.md".source = aiCfg.renderedInstructions;
        };

      activation = {
        antigravitySettings = mkMutableConfig {
          path = "${config.hm.home.homeDirectory}/.gemini/antigravity-cli/settings.json";
          format = "json";
          defaultsFiles = [ ./defaults.json ];
          overridesFiles = [ ./settings.json ];
          mode = "600";
        };

        antigravityHooks = mkMutableConfig {
          path = "${config.hm.home.homeDirectory}/.gemini/config/hooks.json";
          format = "json";
          overridesFiles = [ ./hooks.json ];
          overrides = lib.optionalAttrs aiCfg.memory.enable {
            memory-wake = {
              SessionStart = [
                {
                  type = "command";
                  command =
                    if aiCfg.memory.tool == "hy" then
                      "~/.local/bin/hy rules --harness agy"
                    else
                      "~/.local/bin/nix-config-memory-wake --harness agy";
                  timeout = 10;
                }
              ];
            }
            // lib.optionalAttrs (aiCfg.memory.tool == "memo") {
              PreInvocation = [
                {
                  type = "command";
                  command = "~/.local/bin/nix-config-memory-wake --event prompt --harness agy";
                  timeout = 5;
                }
              ];
            };
          };
          pruneKeys = [
            "memory-wiki"
            "tessera"
          ]
          ++ lib.optional (!aiCfg.memory.enable) "memory-wake"
          ++ lib.optional (aiCfg.memory.tool == "hy") "memory-wake.PreInvocation";
          mode = "600";
        };

        antigravityMcp = lib.mkIf (aiCfg.mcpServers != { }) (mkMutableConfig {
          path = "${config.hm.home.homeDirectory}/.gemini/config/mcp_config.json";
          format = "json";
          overrides.mcpServers = aiCfg.mcpServers;
          mode = "600";
        });
      };
    };
  };
}
