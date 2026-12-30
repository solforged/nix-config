{
  config,
  host,
  lib,
  ...
}:
let
  cfg = config.my.lanRestoreSsh;
in
{
  imports = lib.optional host.isDarwin ./darwin.nix;

  options.my.lanRestoreSsh = {
    enable = lib.mkEnableOption ''
      LAN-only OpenSSH listener used by nineveh to pull staged restore data
      with an ephemeral key
    '';

    port = lib.mkOption {
      type = lib.types.port;
      default = 2222;
      description = "TCP port for the LAN-only restore listener.";
    };
  };

  config.assertions = [
    {
      assertion = !cfg.enable || host.isDarwin;
      message = "my.lanRestoreSsh is only implemented for macOS hosts.";
    }
  ];
}
