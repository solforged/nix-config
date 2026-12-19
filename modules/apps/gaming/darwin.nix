{
  config,
  lib,
  ...
}:
let
  cfg = config.my.gaming;
in
{
  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.my.darwin.homebrew.enable;
        message = "my.gaming on macOS requires my.darwin.homebrew.enable = true.";
      }
    ];

    my.darwin.homebrew.casks = [ "steam" ];
  };
}
