# Login screen from the solforge-theme source tree. greetd runs it in a Hyprland of its own,
# as a user that cannot read the home directory. If it breaks, a text login takes its place.
{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.nixos.workstation;
  themeCfg = config.my.theme;

  shell = pkgs.callPackage "${themeCfg.source}/shell/package.nix" { };

  command = [
    (lib.getExe config.programs.uwsm.package)
    "start"
    "-e"
    "-D"
    "Hyprland"
    "hyprland.desktop"
  ];

  settings = pkgs.writeText "solforge-greeter.json" (
    builtins.toJSON {
      inherit command;
      inherit (host) user;
      inherit (themeCfg) look wallpapers;
      family = themeCfg.name;
      environment = [
        "DESKTOP_SESSION=hyprland-uwsm"
        "XDG_CURRENT_DESKTOP=Hyprland"
        "XDG_SESSION_DESKTOP=Hyprland"
        "XDG_SESSION_TYPE=wayland"
      ];
    }
  );

  # It quits by itself only once somebody is logged in. Hyprland drops what it prints.
  show = pkgs.writeShellScript "solforge-greeter-show" ''
    systemd-cat --identifier=solforge-greeter ${lib.getExe' shell "solforge-greeter"} \
      && touch "$SOLFORGE_GREETER_DONE"
    hyprctl dispatch 'hl.dsp.exit()'
  '';

  # Scale 1, because the greeter measures in device pixels like hyprlock. The keyboard is
  # set up as in hyprland.lua, or a password could come out differently.
  hyprlandConfig = pkgs.writeText "solforge-greeter.lua" ''
    hl.monitor({ output = "", mode = "highrr", position = "auto", scale = 1 })
    hl.config({
      input = {
        kb_layout = "us",
        kb_options = "caps:none,compose:ralt,shift:both_capslock_cancel",
        numlock_by_default = true,
      },
      misc = {
        force_default_wallpaper = 0,
        disable_hyprland_logo = true,
        disable_splash_rendering = true,
        disable_watchdog_warning = true,
      },
      animations = { enabled = false },
      cursor = { invisible = true },
      ecosystem = { no_update_news = true, no_donation_nag = true },
    })
    hl.on("hyprland.start", function()
      hl.exec_cmd("${show}")
    end)
  '';

  start = pkgs.writeShellApplication {
    name = "solforge-greeter-start";
    runtimeInputs = [
      config.programs.hyprland.package
      config.services.greetd.package
      config.systemd.package
      pkgs.coreutils
    ];
    text = ''
      scratch=$(mktemp -d)
      export SOLFORGE_GREETER=${settings} SOLFORGE_GREETER_DONE=$scratch/done
      systemd-cat --identifier=solforge-greeter Hyprland --config ${hyprlandConfig} || true
      if [ ! -e "$SOLFORGE_GREETER_DONE" ]; then
        exec agreety --cmd ${lib.escapeShellArg (lib.concatStringsSep " " command)}
      fi
    '';
  };
in
{
  config = lib.mkIf cfg.enable {
    services.greetd = {
      enable = true;
      settings.default_session.command = lib.getExe start;
    };

    # Hyprland and Qt want somewhere to write.
    users.users.greeter = {
      home = "/var/lib/greeter";
      createHome = true;
    };
  };
}
