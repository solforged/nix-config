{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.nixos.secureBoot;
in
{
  options.my.nixos.secureBoot = {
    enable = lib.mkEnableOption ''
      Secure Boot through Lanzaboote with systemd initrd and TPM2 support.
      Keys are generated on first boot and, with the firmware in setup mode,
      enrolled on the next; see docs/secure-boot.md'';

    tpm2Pin = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Require a PIN when unlocking the LUKS volume with the TPM2 slot.
        Disable on headless hosts so they boot unattended; the token remains
        sealed to Secure Boot state (PCR 7) and PCR 15 = 0.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # Lanzaboote installs its own signed systemd-boot, inheriting
    # configurationLimit, consoleMode, and editor = false from systemd-boot.
    # NixOS uses systemd stage-1 initrd unconditionally for crypttabExtraOpts TPM2/FIDO2 unlock.
    boot = {
      loader.systemd-boot.enable = lib.mkForce false;

      lanzaboote = {
        enable = true;
        pkiBundle = "/var/lib/sbctl";
        autoGenerateKeys.enable = true;
        # Microsoft's keys are included by default; NVIDIA option ROMs need them.
        autoEnrollKeys = {
          enable = true;
          autoReboot = true;
        };
      };
    };

    security.tpm2 = {
      enable = lib.mkDefault true;
      pkcs11.enable = lib.mkDefault true;
      tctiEnvironment.enable = lib.mkDefault true;
    };

    environment.systemPackages = [ pkgs.sbctl ];
  };
}
