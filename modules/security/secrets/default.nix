{
  config,
  host,
  lib,
  mkMutableConfig,
  pkgs,
  ...
}:
let
  cfg = config.my.fnox;
  identity = config.my.identity;
  allAgeRecipients = identity.fleetAgeRecipients ++ identity.yubikeyAgeRecipients;

  legacyOpOverrides = builtins.fromTOML (builtins.readFile ./fnox.toml);

  ageFleetOverrides = {
    audit.enabled = true;
    mcp.tools = [
      "exec"
      "request_secret"
    ];
    providers.fleet = {
      type = "age";
      recipients = allAgeRecipients;
    };
  };

  fnoxOverrides = if cfg.useAgeFleetProvider then ageFleetOverrides else legacyOpOverrides;
in
{
  options.my.fnox = {
    enable = lib.mkEnableOption "fnox secrets manager, age, and hardware age plugins";

    useAgeFleetProvider = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Replace the 1Password Agents vault provider in fnox with a multi-recipient
        age provider encrypted to every host's hardware recipient (age-plugin-se /
        age-plugin-tpm) plus YubiKey PIV recovery recipients.
      '';
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        assertions = [
          {
            assertion = !cfg.useAgeFleetProvider || allAgeRecipients != [ ];
            message = "my.fnox.useAgeFleetProvider requires at least one recipient in my.identity.fleetAgeRecipients or yubikeyAgeRecipients.";
          }
        ];

        hm.home = {
          packages = [
            pkgs.age
            pkgs.nix-config-fnox
          ]
          ++ lib.optional host.isDarwin pkgs.age-plugin-se
          ++ lib.optional host.isNixos pkgs.age-plugin-tpm;

          # Preserve host-local providers and encrypted secrets while keeping audit,
          # MCP tool allowlist, and fleet provider wiring authoritative.
          activation.fnoxConfig = mkMutableConfig {
            path = "${config.hm.xdg.configHome}/fnox/config.toml";
            format = "toml";
            overrides = fnoxOverrides;
            mode = "600";
          };
        };
      }
      (lib.optionalAttrs host.isNixos {
        users.users.${host.user}.extraGroups =
          lib.optional config.security.tpm2.enable config.security.tpm2.tssGroup;
      })
    ]
  );
}
