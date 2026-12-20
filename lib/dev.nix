{
  self,
  nixpkgs,
  pkgs,
  memory-wiki,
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
        relDir = lib.removePrefix selfPrefix (toString dir);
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

  # Fast inner-loop linter for changed or explicitly passed files without
  # copying the whole checkout into /nix/store.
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
    text = ''
      repo_root="$(git rev-parse --show-toplevel)"

      files=()
      if [ "$#" -gt 0 ]; then
        for arg in "$@"; do
          if [ -e "$arg" ]; then
            files+=("$(realpath --relative-to="$repo_root" "$arg")")
          else
            files+=("$arg")
          fi
        done
        cd "$repo_root"
      else
        cd "$repo_root"
        mapfile -t files < <(
          {
            git diff --name-only --diff-filter=ACMR HEAD 2>/dev/null \
              || git diff --name-only --cached --diff-filter=ACMR
            git ls-files --others --exclude-standard
          } | sort -u
        )
      fi

      existing=()
      nix_files=()
      nix_lint_files=()
      md_files=()
      prose_files=()
      zsh_files=()
      sh_files=()

      for f in "''${files[@]}"; do
        [ -f "$f" ] || continue
        existing+=("$f")
        case "$f" in
          *.nix)
            nix_files+=("$f")
            case "$f" in
              hosts/*/hardware-configuration.nix) ;;
              *) nix_lint_files+=("$f") ;;
            esac
            ;;
          *.md)
            md_files+=("$f")
            case "$f" in
              styles/tests/*) ;;
              *) prose_files+=("$f") ;;
            esac
            ;;
          *.zsh)
            zsh_files+=("$f")
            ;;
          *)
            if [ -n "$(shfmt -f "$f")" ]; then
              sh_files+=("$f")
            fi
            ;;
        esac
      done

      if [ "''${#existing[@]}" -eq 0 ]; then
        echo "lint: no matching files to check"
        exit 0
      fi

      status=0
      if [ "''${#nix_files[@]}" -gt 0 ]; then
        nixfmt --check "''${nix_files[@]}" || status=1
      fi
      if [ "''${#nix_lint_files[@]}" -gt 0 ]; then
        for f in "''${nix_lint_files[@]}"; do
          statix check "$f" || status=1
        done
        deadnix --fail "''${nix_lint_files[@]}" || status=1
      fi
      if [ "''${#md_files[@]}" -gt 0 ]; then
        rumdl check --config .rumdl.toml --no-cache "''${md_files[@]}" || status=1
      fi
      if [ "''${#prose_files[@]}" -gt 0 ]; then
        vale --config=.vale.ini --no-wrap "''${prose_files[@]}" || status=1
      fi
      for f in "''${zsh_files[@]}"; do
        zsh -n "$f" || status=1
      done
      for f in "''${sh_files[@]}"; do
        shellcheck "$f" || status=1
        shfmt -i 4 -ci -d "$f" || status=1
      done
      typos --isolated --config .typos.toml "''${existing[@]}" || status=1

      exit "$status"
    '';
  };
in
{
  devShell = pkgs.mkShellNoCC {
    packages = [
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
    formatting = pkgs.nixfmt-tree.check self;

    # nixos-generate-config writes hosts/*/hardware-configuration.nix. `nix fmt`
    # formats it; regenerating it shouldn't mean hand-fixing lints.
    statix = pkgs.runCommand "check-statix" { } ''
      cd ${self}
      ${lib.getExe pkgs.statix} check --ignore 'hosts/*/hardware-configuration.nix' .
      touch "$out"
    '';

    deadnix = pkgs.runCommand "check-deadnix" { } ''
      cd ${self}
      ${lib.getExe pkgs.deadnix} --fail . --exclude hosts/*/hardware-configuration.nix
      touch "$out"
    '';

    secrets = pkgs.runCommand "check-secrets" { } ''
      ${lib.getExe pkgs.gitleaks} dir --no-banner --redact --verbose --log-level=warn ${self}
      touch "$out"
    '';

    spelling = pkgs.runCommand "check-spelling" { nativeBuildInputs = [ pkgs.typos ]; } ''
      cd ${self}
      typos --isolated --config .typos.toml
      touch "$out"
    '';

    # Fails only on error-level alerts (chat residue); warnings print.
    prose = pkgs.runCommand "check-prose" { } ''
      export HOME="$TMPDIR"
      cd ${self}
      mapfile -d "" files < <(find . -name '*.md' -not -path './styles/tests/*' -print0)
      if [ "''${#files[@]}" -gt 0 ]; then
        ${vale} --config=${self}/.vale.ini --no-wrap "''${files[@]}"
      fi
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

    markdown = pkgs.runCommand "check-markdown" { } ''
      ${lib.getExe pkgs.rumdl} check --config ${self}/.rumdl.toml --no-cache ${self}
      touch "$out"
    '';

    # shfmt -f finds shell files by extension and shebang.
    shell-scripts =
      pkgs.runCommand "check-shell-scripts"
        {
          nativeBuildInputs = [
            pkgs.shellcheck
            pkgs.shfmt
            pkgs.zsh
          ];
        }
        ''
          cd ${self}
          shfmt -f . | while IFS= read -r script; do
            case "$script" in
              *.zsh) zsh -n "$script" ;;
              *)
                shellcheck "$script"
                shfmt -i 4 -ci -d "$script"
                ;;
            esac
          done
          touch "$out"
        '';

    # Runs every file matching node's default test patterns when present.
    node-tests = pkgs.runCommand "check-node-tests" { nativeBuildInputs = [ pkgs.nodejs ]; } ''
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

    memory-tests = memory-wiki.packages.${pkgs.stdenv.hostPlatform.system}.default;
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
