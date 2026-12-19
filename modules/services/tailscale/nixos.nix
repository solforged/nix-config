{
  config,
  lib,
  ...
}:
let
  cfg = config.my.tailscale;
in
{
  config = lib.mkIf (cfg.mode == "daemon") {
    services.tailscale = {
      enable = true;
      openFirewall = true;
      # Enables loose reverse-path filtering so Tailscale exit nodes and
      # asymmetric WireGuard traffic are not dropped by the firewall.
      useRoutingFeatures = lib.mkDefault "client";
      extraSetFlags = [ (if cfg.ssh then "--ssh" else "--ssh=false") ];
    };
  };
}
