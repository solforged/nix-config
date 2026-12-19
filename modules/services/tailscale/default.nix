{
  config,
  host,
  lib,
  ...
}:
let
  cfg = config.my.tailscale;
in
{
  imports = lib.optional host.isDarwin ./darwin.nix ++ lib.optional host.isNixos ./nixos.nix;

  options.my.tailscale = {
    mode = lib.mkOption {
      type = lib.types.enum [
        "off"
        "daemon"
        "app"
      ];
      default = "off";
      description = ''
        Tailscale installation mode:
        - "off": do not manage Tailscale
        - "daemon": system tailscaled service (services.tailscale on macOS and NixOS)
        - "app": macOS Tailscale menu bar app via Homebrew cask (tailscale-app) plus CLI shim
      '';
    };

    ssh = lib.mkEnableOption "Tailscale SSH server support on NixOS (kept off by default in favor of OpenSSH)";
  };

  config.assertions = [
    {
      assertion = cfg.mode != "app" || host.isDarwin;
      message = "my.tailscale.mode = \"app\" is only supported on macOS (use \"daemon\" on NixOS).";
    }
    {
      assertion = !cfg.ssh || (host.isNixos && cfg.mode == "daemon");
      message = "my.tailscale.ssh requires NixOS with my.tailscale.mode = \"daemon\".";
    }
  ];
}
