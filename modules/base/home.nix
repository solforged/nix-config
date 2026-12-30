{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
{
  hm = {
    config = {
      xdg = {
        enable = true;
      }
      // lib.optionalAttrs host.isNixos {
        # Freedesktop standard dirs (~/Desktop, ~/Documents, ~/Downloads, …).
        # `xdg.enable` only sets the XDG base directories; nothing else
        # creates these (Hyprland has no first-run setup, unlike GNOME/KDE).
        # Darwin already has them natively.
        userDirs = {
          enable = true;
          createDirectories = true;
        };
      };

      home = {
        username = host.user;
        homeDirectory = host.home;
        stateVersion = host.homeStateVersion;

        sessionPath = [ "$HOME/.local/bin" ];

        sessionVariables = {
          CARGO_HOME = "${config.hm.xdg.dataHome}/cargo";
          DOCKER_CONFIG = "${config.hm.xdg.configHome}/docker";
          GNUPGHOME = "${config.hm.xdg.dataHome}/gnupg";
          GOMODCACHE = "${config.hm.xdg.cacheHome}/go/mod";
          GOPATH = "${config.hm.xdg.dataHome}/go";
          KUBECACHEDIR = "${config.hm.xdg.cacheHome}/kube";
          KUBECONFIG = "${config.hm.xdg.configHome}/kube/config";
          LESSHISTFILE = "${config.hm.xdg.stateHome}/less_history";
          NODE_REPL_HISTORY = "${config.hm.xdg.stateHome}/node_repl_history";
          NPM_CONFIG_CACHE = "${config.hm.xdg.cacheHome}/npm";
          NPM_CONFIG_USERCONFIG = "${config.hm.xdg.configHome}/npm/npmrc";
          PYTHON_HISTORY = "${config.hm.xdg.stateHome}/python_history";
          RUSTUP_HOME = "${config.hm.xdg.dataHome}/rustup";
          SQLITE_HISTORY = "${config.hm.xdg.stateHome}/sqlite_history";
        };
      };

      # Pin `nix-config` in the user flake registry so `nix flake init -t nix-config#<template>`
      # resolves offline against this generation.
      nix.registry.nix-config.flake = inputs.self;
    };
  }
  // lib.optionalAttrs host.isDarwin {
    # Show Home Manager launchd agents under recognizable nix-config-<name> entries
    # in macOS Login Items & Extensions instead of anonymous "/bin/sh" wrappers.
    options.launchd.agents = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule (
          { name, ... }:
          {
            waitForNixStore = lib.mkDefault false;
            launcher = {
              name = lib.mkDefault "nix-config-${name}";
              shell = lib.mkDefault pkgs.runtimeShell;
            };
          }
        )
      );
    };
  };
}
