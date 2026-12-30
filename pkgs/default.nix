# Custom packages overlay applied to every host via modules/base/nixpkgs.nix.
final: prev:
let
  prose = import ../lib/vale.nix { pkgs = final; };

  # TPM 2.0 Part 3 requires TPM2_Create Parameter 1 (TPM2B_SENSITIVE_CREATE)
  # to wrap a valid TPMS_SENSITIVE_CREATE (minimum 4 bytes) even with an empty
  # auth/PIN. Spec-strict AMD fTPMs reject a 0-byte InSensitive with
  # TPM_RC_SIZE (parameter 1).
  patchAgePluginTpm =
    pkg:
    pkg.overrideAttrs (old: {
      postPatch = (old.postPatch or "") + ''
        substituteInPlace plugin/plugin.go \
          --replace-fail \
            '	pinstatus := NoPIN' \
            '	eccKey.InSensitive = tpm2.TPM2BSensitiveCreate{Sensitive: &tpm2.TPMSSensitiveCreate{UserAuth: tpm2.TPM2BAuth{Buffer: []byte(nil)}}}
        	pinstatus := NoPIN'
      '';
    });

  # Hyprlock 0.9.8 scans continuously until libfprint's thermal guard disables
  # the reader, keeps the stale fingerprint proxy after verify-disconnected
  # (crashing on exit, so the lock service restarts over an unlocked session),
  # and does not restart verification on wake. Pause scanning while idle,
  # recover on input/wake, and reset the proxy unconditionally on exit. The retry
  # with backoff covers every claim error, so it replaces 0.9.8's own for a busy reader.
  patchHyprlock =
    pkg:
    pkg.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [ ./hyprlock-fingerprint.patch ];
    });

  patchSshTpmAgent =
    pkg:
    pkg.overrideAttrs (old: {
      nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ final.unzip ];
      preBuild = (old.preBuild or "") + ''
        mkdir -p .patched-keyfiles
        unzip -q "$goModules"/github.com/foxboron/go-tpm-keyfiles/@v/*.zip -d .patched-keyfiles
        kf_dir="$(echo .patched-keyfiles/github.com/foxboron/go-tpm-keyfiles@*)"
        substituteInPlace "$kf_dir/tpm.go" \
          --replace-fail \
            '	createKey := tpm2.Create{
        		ParentHandle: parent,
        		InPublic:     keyPublic,
        	}' \
            '	createKey := tpm2.Create{
        		ParentHandle: parent,
        		InSensitive: tpm2.TPM2BSensitiveCreate{
        			Sensitive: &tpm2.TPMSSensitiveCreate{
        				UserAuth: tpm2.TPM2BAuth{Buffer: []byte(nil)},
        			},
        		},
        		InPublic:     keyPublic,
        	}'
        go mod edit -replace "github.com/foxboron/go-tpm-keyfiles=./$kf_dir"
      '';
    });
in
{
  hermes-mobile-app-connector = final.callPackage ./hermes-mobile-app-connector { };
  nix-config-bookarr = final.callPackage ./bookarr { };
  nix-config-fnox = final.callPackage ./fnox.nix { };
  nix-config-ovnfs = final.callPackage ./ovnfs.nix { };
  nix-config-tern = final.callPackage ./tern.nix { };
  nix-config-vale = prose.vale;
  vale-style-llmtics = prose.style;
  age-plugin-tpm = patchAgePluginTpm prev.age-plugin-tpm;
}
// prev.lib.optionalAttrs prev.stdenv.hostPlatform.isLinux {
  hyprlock = patchHyprlock prev.hyprlock;
  ssh-tpm-agent = patchSshTpmAgent prev.ssh-tpm-agent;
}
