{
  config,
  lib,
  ...
}:
let
  cfg = config.my.nixos.nvidia;
in
{
  options.my.nixos.nvidia = {
    enable = lib.mkEnableOption "NVIDIA kernel driver and graphics support";

    open = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Use NVIDIA open kernel modules (Turing / RTX 20xx and newer; set false for older GPUs).";
    };
  };

  config = lib.mkIf cfg.enable {
    services.xserver.videoDrivers = [ "nvidia" ];

    hardware = {
      graphics = {
        enable = true;
        enable32Bit = lib.mkDefault (config.my.gaming.enable || config.my.nixos.workstation.enable);
      };

      nvidia = {
        modesetting.enable = true;
        inherit (cfg) open;
        nvidiaPersistenced = true;
      };
    };
  };
}
