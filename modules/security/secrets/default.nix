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
  fnoxOverrides = builtins.fromTOML (builtins.readFile ./fnox.toml);
in
{
  options.my.fnox = {
    enable = lib.mkEnableOption "fnox secrets manager, age, and macOS Secure Enclave plugin";
  };

  config = lib.mkIf cfg.enable {
    hm.home = {
      packages = [
        pkgs.age
        pkgs.nix-config-fnox
      ]
      ++ lib.optional host.isDarwin pkgs.age-plugin-se;

      # Preserve host-local age-se providers and OP_SERVICE_ACCOUNT_TOKEN (env = false)
      # while keeping audit, MCP tool allowlist, and Agents vault wiring authoritative.
      activation.fnoxConfig = mkMutableConfig {
        path = "${config.hm.xdg.configHome}/fnox/config.toml";
        format = "toml";
        overrides = fnoxOverrides;
        mode = "600";
      };
    };
  };
}
