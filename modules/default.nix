# Domain modules imported across all hosts. Platform-only modules live under
# modules/system/{darwin,nixos} and are imported by lib/mkSystem.nix.
{
  imports = [
    ./ai
    ./apps
    ./base
    ./editors
    ./security
    ./services
    ./shell
  ];
}
