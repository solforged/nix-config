{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  hmCfg = config.home-manager.users.${host.user};
in
{
  home-manager.users.${host.user} = {
    config = {
      xdg.enable = true;

      home = {
        username = host.user;
        homeDirectory = host.home;
        stateVersion = host.homeStateVersion;

        sessionPath = [ "$HOME/.local/bin" ];

        sessionVariables = {
          CARGO_HOME = "${hmCfg.xdg.dataHome}/cargo";
          DOCKER_CONFIG = "${hmCfg.xdg.configHome}/docker";
          GNUPGHOME = "${hmCfg.xdg.dataHome}/gnupg";
          GOMODCACHE = "${hmCfg.xdg.cacheHome}/go/mod";
          GOPATH = "${hmCfg.xdg.dataHome}/go";
          KUBECACHEDIR = "${hmCfg.xdg.cacheHome}/kube";
          KUBECONFIG = "${hmCfg.xdg.configHome}/kube/config";
          LESSHISTFILE = "${hmCfg.xdg.stateHome}/less_history";
          NODE_REPL_HISTORY = "${hmCfg.xdg.stateHome}/node_repl_history";
          NPM_CONFIG_CACHE = "${hmCfg.xdg.cacheHome}/npm";
          NPM_CONFIG_USERCONFIG = "${hmCfg.xdg.configHome}/npm/npmrc";
          PYTHON_HISTORY = "${hmCfg.xdg.stateHome}/python_history";
          RUSTUP_HOME = "${hmCfg.xdg.dataHome}/rustup";
          SQLITE_HISTORY = "${hmCfg.xdg.stateHome}/sqlite_history";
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
