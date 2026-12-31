# Pi (the CLI) and Pi Roam (Earendil's Mac app). They share no state: Pi keeps
# its files in ~/.pi/agent, Roam reads ~/.config/pi and has its own plugins.
{
  config,
  hmLib,
  host,
  inputs,
  lib,
  mkMutableConfig,
  pkgs,
  ...
}:
let
  aiCfg = config.my.ai;
  cfg = aiCfg.pi;

  # Extensions load from the live checkout, so edits need only /reload.
  checkout = "${host.home}/src/pi-mono";

  harnessFiles =
    dir:
    lib.mapAttrs' (
      name: source:
      lib.nameValuePair "${dir}/skills/${name}" {
        inherit source;
        recursive = true;
      }
    ) aiCfg.skills
    // {
      "${dir}/AGENTS.md".source = aiCfg.instructions;
      "${dir}/prompts/grill-me.md".source = ../omp/commands/grill-me.md;
    };

  # Merged rather than linked: `pi mcp add` writes to the same file.
  mcpConfig =
    dir:
    lib.mkIf (aiCfg.mcpServers != { }) (mkMutableConfig {
      path = "${host.home}/${dir}/mcp.json";
      format = "json";
      overrides.mcpServers = aiCfg.mcpServers;
      mode = "600";
    });
in
{
  options.my.ai.pi = {
    enable = lib.mkEnableOption "Pi coding agent with the extensions from ~/src/pi-mono";

    package = lib.mkOption {
      type = lib.types.package;
      default = inputs.llm-agents.packages.${host.system}.pi;
      defaultText = lib.literalExpression "inputs.llm-agents.packages.\${host.system}.pi";
      description = "Pi package to install.";
    };

    roam = {
      enable = lib.mkEnableOption "Pi Roam, the desktop workspace for Pi agents (macOS only)";

      agentFiles.enable = lib.mkEnableOption "Pi Roam agent files in ~/.config/pi for local or remote SSH sessions";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      hm.home = {
        packages = [ cfg.package ];
        file = harnessFiles ".pi/agent";

        activation = {
          piMcp = mcpConfig ".pi/agent";

          # The checkout's own installer owns the links. It leaves paths it does
          # not recognize alone and exits nonzero, which must not stop a switch.
          # /usr/bin has the osacompile and codesign it builds Pi Open.app with.
          piExtensions = hmLib.dag.entryAfter [ "linkGeneration" ] ''
            if [[ -e ${lib.escapeShellArg checkout}/scripts/install.ts ]]; then
              PATH="$PATH:/usr/bin" run ${lib.getExe pkgs.nodejs} ${lib.escapeShellArg checkout}/scripts/install.ts \
                || echo "Pi extensions were not all linked; see the paths above." >&2
            else
              echo "No Pi extensions linked: clone solforged/pi-mono to ${checkout}, then switch again." >&2
            fi
          '';
        };
      };
    })

    (lib.mkIf (cfg.roam.enable || cfg.roam.agentFiles.enable) {
      hm.home = {
        file = harnessFiles ".config/pi";
        activation.piRoamMcp = mcpConfig ".config/pi";
      };
    })

    (lib.mkIf cfg.roam.enable {
      assertions = [
        {
          assertion = host.isDarwin;
          message = "my.ai.pi.roam is a macOS app; disable it on this host.";
        }
      ];
    })

    (lib.optionalAttrs host.isDarwin (
      lib.mkIf cfg.roam.enable {
        assertions = [
          {
            assertion = config.my.darwin.homebrew.enable;
            message = "my.ai.pi.roam requires my.darwin.homebrew.enable = true.";
          }
        ];

        my.darwin.homebrew.casks = [ "pi-roam" ];
      }
    ))
  ];
}
