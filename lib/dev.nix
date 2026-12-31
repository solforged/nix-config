{
  self,
  nixpkgs,
  pkgs,
  nota,
  prose ? import ./vale.nix { inherit pkgs; },
}:
let
  inherit (pkgs) lib;
  vale = lib.getExe prose.vale;
  selfPrefix = "${self}/";

  # `nix flake check` skips host configurations built for other systems, so
  # instantiate every host's toplevel here. Evaluates only; builds nothing.
  hostEvals =
    lib.mapAttrs' (
      name: host:
      lib.nameValuePair "eval-${name}" (
        pkgs.writeText "eval-${name}" (
          builtins.unsafeDiscardStringContext host.config.system.build.toplevel.drvPath
        )
      )
    ) (self.nixosConfigurations // self.darwinConfigurations)
    // {
      eval-installer-iso = pkgs.writeText "eval-installer-iso" (
        builtins.unsafeDiscardStringContext self.packages.x86_64-linux.installer-iso.drvPath
      );
      eval-temenos-guest-darwin = pkgs.writeText "eval-temenos-guest-darwin" (
        builtins.unsafeDiscardStringContext self.packages.aarch64-darwin.temenos-guest.drvPath
      );
      eval-temenos-guest-linux = pkgs.writeText "eval-temenos-guest-linux" (
        builtins.unsafeDiscardStringContext self.packages.x86_64-linux.temenos-guest.drvPath
      );
      eval-temenos-home-darwin = pkgs.writeText "eval-temenos-home-darwin" (
        builtins.unsafeDiscardStringContext self.packages.aarch64-darwin.temenos-home.drvPath
      );
      eval-temenos-home-linux = pkgs.writeText "eval-temenos-home-linux" (
        builtins.unsafeDiscardStringContext self.packages.x86_64-linux.temenos-home.drvPath
      );
    };

  # Evaluate every project template devShell offline against our pinned nixpkgs.
  templateEvals = lib.mapAttrs' (
    name: tpl:
    let
      out = (import (tpl.path + "/flake.nix")).outputs { inherit nixpkgs; };
      shell = out.devShells.${pkgs.stdenv.hostPlatform.system}.default;
    in
    lib.nameValuePair "eval-template-${name}" (
      pkgs.writeText "eval-template-${name}" (builtins.unsafeDiscardStringContext shell.drvPath)
    )
  ) (self.templates or { });

  # Each directory holding `test_*.py` or `*_test.py` runs them under its own
  # python.nix. Keyed by relative path to avoid basename collisions.
  pythonTestDirs = lib.unique (
    map dirOf (
      lib.filter (
        file:
        let
          base = baseNameOf (toString file);
        in
        lib.hasSuffix ".py" base && (lib.hasPrefix "test_" base || lib.hasSuffix "_test.py" base)
      ) (lib.filesystem.listFilesRecursive self)
    )
  );
  pythonTests = lib.listToAttrs (
    map (
      dir:
      let
        # Attribute names can't carry the flake's store reference. Keep it on
        # dir itself for importing the interpreter and running the tests.
        relDir = builtins.unsafeDiscardStringContext (lib.removePrefix selfPrefix (toString dir));
        name = "python-${lib.replaceStrings [ "/" ] [ "-" ] relDir}";
        python = import (dir + "/python.nix") { inherit pkgs; };
      in
      lib.nameValuePair name (
        pkgs.runCommand "check-${name}" { } ''
          cd ${dir}
          PYTHONDONTWRITEBYTECODE=1 ${lib.getExe python} -m unittest discover --pattern '*test*.py'
          touch "$out"
        ''
      )
    ) pythonTestDirs
  );

  lintScript = pkgs.writeShellApplication {
    name = "lint";
    runtimeInputs = [
      prose.vale
      pkgs.coreutils
      pkgs.deadnix
      pkgs.git
      pkgs.nixfmt
      pkgs.rumdl
      pkgs.shellcheck
      pkgs.shfmt
      pkgs.statix
      pkgs.typos
      pkgs.zsh
    ];
    text = builtins.readFile ./lint.sh;
  };

  checkHostsScript = pkgs.writeShellApplication {
    name = "check-hosts";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gawk
      pkgs.git
      pkgs.jq
    ];
    text = builtins.readFile ./check-hosts.sh;
  };
in
{
  devShell = pkgs.mkShellNoCC {
    packages = [
      checkHostsScript
      lintScript
      prose.vale
      pkgs.deadnix
      pkgs.gitleaks
      pkgs.nixd
      pkgs.nixfmt
      pkgs.nixfmt-tree
      pkgs.rumdl
      pkgs.shellcheck
      pkgs.shfmt
      pkgs.statix
      pkgs.typos
    ];
  };

  checks = {
    # The dev shell's `lint` rules (nixfmt, statix, deadnix, rumdl, Vale,
    # shellcheck, shfmt, zsh -n, typos) over the whole tree; lib/lint.sh owns them.
    lint = pkgs.runCommand "check-lint" { } ''
      export HOME="$TMPDIR"
      cd ${self}
      ${lib.getExe lintScript} --all
      touch "$out"
    '';

    secrets = pkgs.runCommand "check-secrets" { } ''
      ${lib.getExe pkgs.gitleaks} dir --no-banner --redact --verbose --log-level=warn ${self}
      touch "$out"
    '';

    # Every LLMTics rule fires on its fixtures; clean.md stays silent.
    vale-style = pkgs.runCommand "check-vale-style" { nativeBuildInputs = [ pkgs.jq ]; } ''
      export HOME="$TMPDIR"
      cd "$TMPDIR"
      cp ${self}/styles/tests/*.md .
      for _ in $(seq 200); do echo 'Plain words fill this line of prose.'; done > long.md
      printf '[*.md]\nBasedOnStyles = LLMTics\n' > .vale.ini
      ${vale} --output=JSON --minAlertLevel=suggestion --no-exit \
        tics.md headings.md long.md clean.md > alerts.json

      if jq -e 'has("clean.md")' alerts.json > /dev/null; then
        echo "clean.md raised alerts:"; jq '."clean.md"' alerts.json; exit 1
      fi
      ls ${prose.style}/share/vale/styles/LLMTics | sed 's/\.yml$//; s/^/LLMTics./' | sort > expected
      jq -r '[.[][] | .Check] | unique[]' alerts.json > fired
      diff -u expected fired
      touch "$out"
    '';

    # Runs every file matching node's default test patterns when present.
    node-tests =
      pkgs.runCommand "check-node-tests"
        {
          nativeBuildInputs = [
            pkgs.git
            pkgs.nodejs
          ];
        }
        ''
          cd ${self}
          mapfile -t tests < <(find . -type f \( -name '*.test.mjs' -o -name '*.test.js' -o -name '*.test.cjs' \) | sort)
          if [ "''${#tests[@]}" -gt 0 ]; then
            node --test "''${tests[@]}"
          fi
          touch "$out"
        '';

    zsh-tests =
      pkgs.runCommand "check-zsh-tests"
        {
          nativeBuildInputs = [
            pkgs.git
            pkgs.jujutsu
            pkgs.zsh
          ];
        }
        ''
          cd ${self}
          find . -name '*.test.zsh' -print0 | sort -z | while IFS= read -r -d "" file; do
            echo "Running $file"
            zsh -f "$file"
          done
          touch "$out"
        '';

    sh-tests =
      pkgs.runCommand "check-sh-tests"
        {
          nativeBuildInputs = [
            pkgs.bash
            pkgs.coreutils
            pkgs.git
            pkgs.gitleaks
            pkgs.openssh
          ];
        }
        ''
          cd ${self}
          find . -name '*.test.sh' -print0 | sort -z | while IFS= read -r -d "" file; do
            echo "Running $file"
            bash "$file"
          done
          touch "$out"
        '';

    memory-tests = nota.checks.${pkgs.stdenv.hostPlatform.system}.conform;
  }
  // lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "x86_64-linux") {
    vm-security = pkgs.testers.runNixOSTest {
      name = "nix-config-vm-security";
      node.specialArgs = {
        inputs = {
          inherit self;
        };
        host = {
          name = "vm-security";
          platform = "nixos";
          inherit (pkgs.stdenv.hostPlatform) system;
          user = "admin";
          stateVersion = "26.11";
          homeStateVersion = "26.11";
          isDarwin = false;
          isNixos = true;
          home = "/home/admin";
        };
      };
      nodes.machine = {
        imports = [
          ../profiles/identity.nix
          ../modules/services
          ../modules/security/sudo
          ../modules/system/nixos/hardening.nix
        ];

        virtualisation.memorySize = 512;

        networking = {
          nftables.enable = true;
          firewall.enable = true;
        };

        users.users.admin = {
          isNormalUser = true;
          extraGroups = [ "wheel" ];
        };

        my = {
          identity.bullaAuthKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGhXWCktQhqqE45khB0/hXWndhi/vAEnlqriadvVTeNe bulla-auth-test";
          sudo.enable = true;
          tailscale.mode = "daemon";
          tailnetSsh.enable = true;
          autoUpdate = {
            enable = true;
            allowedSigners = [ ];
          };
        };
      };
      testScript = ''
        machine.wait_for_unit("sshd.service")
        machine.wait_for_unit("nftables.service")
        machine.wait_for_unit("nix-config-auto-update.timer")

        # Verify OpenSSH enforces user, forwarding, and root-owned authorized-keys policy.
        # Lowercase sshd -T output because OpenSSH 10+ prints canonical MixedCase keys.
        sshd = machine.succeed(
            "sshd -T -f /etc/ssh/sshd_config -C user=admin -C host=localhost -C addr=127.0.0.1"
        ).lower()
        assert "allowusers admin" in sshd, sshd
        assert "passwordauthentication no" in sshd, sshd
        assert "allowtcpforwarding no" in sshd, sshd
        assert "allowagentforwarding no" in sshd, sshd
        assert "x11forwarding no" in sshd, sshd
        assert "permittunnel no" in sshd, sshd
        assert "authorizedkeysfile /etc/nix-config/tailnet-ssh-authorized-keys" in sshd, sshd

        # Verify Tailscale client mode configures loose reverse-path filtering in nftables.
        rpf = machine.succeed("nft list chain inet nixos-fw rpfilter")
        assert "fib saddr . mark" in rpf and "exists accept" in rpf, rpf
        assert ". iif" not in rpf, rpf

        # Verify auto-update fails closed when allowed_signers contains no keys.
        # Redirect stderr because QemuMachine.execute only captures stdout.
        status, out = machine.execute("nix-config-auto-update --check-only 2>&1")
        assert status != 0, f"expected fail-closed on empty allowed_signers, got: {out}"
        assert "allowed_signers" in out, out

        # Verify sudo PAM skips pam_u2f on remote sessions and enables pam_rssh
        # against the root-owned Bulla auth key file.
        pam_sudo = machine.succeed("cat /etc/pam.d/sudo")
        idx_gate = pam_sudo.index("nix-config-pam-is-remote")
        idx_u2f = pam_sudo.index("pam_u2f.so")
        idx_rssh = pam_sudo.index("libpam_rssh.so")
        assert idx_gate < idx_u2f < idx_rssh, pam_sudo
        assert "/etc/nix-config/sudo-authorized-keys" in pam_sudo, pam_sudo
        assert "bulla-auth-test" in machine.succeed("cat /etc/nix-config/sudo-authorized-keys")

        # Verify kernel hardening defaults are active in the booted kernel.
        assert machine.succeed("cat /proc/sys/kernel/dmesg_restrict").strip() == "1"
        assert machine.succeed("cat /proc/sys/kernel/kptr_restrict").strip() == "2"
        assert machine.succeed("cat /proc/sys/kernel/kexec_load_disabled").strip() == "1"
      '';
    };
  }
  // hostEvals
  // templateEvals
  // pythonTests;
}
