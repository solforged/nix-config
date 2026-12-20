{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.fnox;
  hmCfg = config.home-manager.users.${host.user};
  hmLib = inputs.home-manager.lib.hm;
  mkMutableConfig = import ../../../lib/mkMutableConfig.nix { inherit hmLib lib pkgs; };
  fnoxOverrides = builtins.fromTOML (builtins.readFile ./fnox.toml);
in
{
  options.my.fnox = {
    enable = lib.mkEnableOption "fnox secrets manager, age, and macOS Secure Enclave plugin";
  };

  config = lib.mkIf cfg.enable {
    home-manager.users.${host.user}.home = {
      packages = [
        pkgs.age
        pkgs.nix-config-fnox
      ]
      ++ lib.optional host.isDarwin pkgs.age-plugin-se;

      # Preserve host-local age-se providers and OP_SERVICE_ACCOUNT_TOKEN (env = false)
      # while keeping audit, MCP tool allowlist, and Agents vault wiring authoritative.
      activation.fnoxConfig = mkMutableConfig {
        path = "${hmCfg.xdg.configHome}/fnox/config.toml";
        format = "toml";
        overrides = fnoxOverrides;
        mode = "600";
      };
    };
  };
}
