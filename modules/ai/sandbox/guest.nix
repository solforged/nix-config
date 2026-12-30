# Declarative NixOS microVM guest image for temenos.
# Evaluated for the target Linux guest architecture (aarch64-linux on Apple
# Silicon hosts, x86_64-linux on x86_64 Linux hosts).
{
  inputs,
  lib,
  guestSystem,
  hostIsDarwin,
  vcpu ? 4,
  mem ? 4096,
  # virtiofs keeps host ownership, so the guest user needs the host user's uid.
  agentUid ? if hostIsDarwin then 501 else 1000,
}:
let
  guestPkgs = inputs.nixpkgs.legacyPackages.${guestSystem};
  ompPkg = inputs.llm-agents.packages.${guestSystem}.omp;
  memoPkg = inputs.memory-wiki.packages.${guestSystem}.default;
  prose = import ../../../lib/vale.nix { pkgs = guestPkgs; };

  wrappedMemo = guestPkgs.symlinkJoin {
    name = "temenos-memo";
    paths = [ memoPkg ];
    nativeBuildInputs = [ guestPkgs.makeWrapper ];
    postBuild = ''
      wrapProgram "$out/bin/memo" \
        --suffix PATH : ${
          lib.escapeShellArg (
            lib.makeBinPath [
              prose.vale
              guestPkgs.rumdl
              guestPkgs.typos
            ]
          )
        } \
        --set-default MEMO_RUMDL_CONFIG ${lib.escapeShellArg "${../memory/rumdl.toml}"} \
        --set-default MEMO_VALE_CONFIG ${lib.escapeShellArg "${../memory/vale.ini}"} \
        --set-default MEMO_TYPOS_CONFIG ${lib.escapeShellArg "${../../../.typos.toml}"}
    '';
    meta.mainProgram = "memo";
  };

  # Packages built for ordinary Linux need its libraries, which only uv's own Pythons
  # find here (through nix-ld). A project's flake brings its own uv and Python.
  wrappedUv = guestPkgs.symlinkJoin {
    name = "temenos-uv";
    paths = [ guestPkgs.uv ];
    nativeBuildInputs = [ guestPkgs.makeWrapper ];
    postBuild = ''
      for bin in uv uvx; do
        wrapProgram "$out/bin/$bin" --set-default UV_PYTHON_PREFERENCE only-managed
      done
    '';
  };

  # Bun as released, so that nix-ld runs it too: patched for Nix, it cannot load native
  # npm packages.
  unpatchedBun = guestPkgs.bun.overrideAttrs {
    dontAutoPatchelf = true;
    postPatchelf = "cp -r ${guestPkgs.bun}/share $out/";
  };

  guestdPkg = guestPkgs.writeShellApplication {
    name = "temenos-guestd";
    runtimeInputs = [
      guestPkgs.nodejs
      guestPkgs.socat
    ];
    runtimeEnv = {
      SOCAT_BIN = lib.getExe guestPkgs.socat;
    };
    text = ''
      exec node ${./guest}/guestd.mjs "$@"
    '';
  };

  enterPkg = guestPkgs.writeShellApplication {
    name = "temenos-enter";
    runtimeInputs = [
      guestPkgs.bashInteractive
      guestPkgs.bubblewrap
      guestPkgs.coreutils
      guestPkgs.nodejs
      guestPkgs.socat
      ompPkg
    ];
    runtimeEnv = {
      BWRAP_BIN = lib.getExe guestPkgs.bubblewrap;
      SOCAT_BIN = lib.getExe guestPkgs.socat;
      OMP_BIN = lib.getExe ompPkg;
    };
    text = ''
      exec node ${./guest}/enter.mjs "$@"
    '';
  };

  mountSharesScript = guestPkgs.writeShellApplication {
    name = "temenos-mount-shares";
    runtimeInputs = [
      guestPkgs.coreutils
      guestPkgs.util-linux
    ];
    text = ''
      mkdir -p /host/{config,portal,sessions,shared-sessions,src,checkouts,wiki,ovnfs-git,ovnfs-bases,work,fonts,system-fonts}
      mkdir -p /run/temenos
      chown root:users /run/temenos
      chmod 0755 /run/temenos
      install -d -m 0700 -o agent -g users /run/temenos/s
      # Cache disks outlive images, and images have changed the agent's uid.
      [ "$(stat -c %u /cache)" = "$(id -u agent)" ] || chown -R agent:users /cache
      install -d -m 0755 -o agent -g users /cache /cache/projects /cache/uv /cache/bun /cache/npm
      # Build output from before /cache/projects held it.
      rm -rf /cache/cargo /cache/xdg

      mount -t virtiofs -o ro config /host/config
      mount -t virtiofs portal /host/portal
      mount -t virtiofs sessions /host/sessions

      # Copy authorized_keys to a root-owned path so sshd StrictModes is happy
      # regardless of virtiofs UID mapping between macOS and Linux.
      if [ -f /host/config/authorized_keys ]; then
        install -m 0644 -o root -g root /host/config/authorized_keys /run/temenos/authorized_keys
      fi

      # The rest depend on whether this is the warm VM or an isolated one ("work" only),
      # and on what exists on the host.
      for tag in shared-sessions src checkouts wiki ovnfs-git ovnfs-bases work; do
        mount -t virtiofs "$tag" "/host/$tag" 2>/dev/null || true
      done
      for tag in fonts system-fonts; do
        mount -t virtiofs -o ro "$tag" "/host/$tag" 2>/dev/null || true
      done
    '';
  };

  linuxTarget =
    guestPkgs.linux.target or (if guestSystem == "aarch64-linux" then "Image" else "bzImage");

  vm = inputs.nixpkgs.lib.nixosSystem {
    system = guestSystem;
    modules = [
      inputs.microvm.nixosModules.microvm
      # Every session shares this VM, so one heavy command must not stall the others.
      {
        # Compressed, so that idle memory makes room.
        zramSwap.enable = true;
        systemd = {
          # When what ran in the last second no longer fits in memory, the kernel ends the
          # largest process. Otherwise everything crawls, and sessions lose their models.
          tmpfiles.rules = [ "w /sys/kernel/mm/lru_gen/min_ttl_ms - - - - 1000" ];
          # Nix builds run outside the sessions that ask for them.
          services.nix-daemon.serviceConfig.Slice = "nix.slice";
          slices.nix.sliceConfig = {
            CPUWeight = 20; # sessions have 100
            MemoryMax = "60%";
          };
        };
      }
      {
        system.stateVersion = "26.11";
        networking = {
          hostName = "temenos";
          useDHCP = false;
          firewall.enable = false;
        };

        microvm = {
          hypervisor = if hostIsDarwin then "vfkit" else "cloud-hypervisor";
          inherit vcpu mem;
          interfaces = [ ];
          # On Linux hosts, mount the host /nix/store read-only via virtiofs
          # instead of copying it. On macOS, package the guest closure into a
          # read-only erofs store disk and layer a persistent ext4 overlay.
          storeOnDisk = hostIsDarwin;
          registerClosure = hostIsDarwin;
          writableStoreOverlay = "/nix/.rw-store";

          shares = lib.optionals (!hostIsDarwin) [
            {
              proto = "virtiofs";
              source = "/nix/store";
              mountPoint = "/nix/.ro-store";
              tag = "ro-store";
            }
          ];

          volumes = [
            {
              mountPoint = "/nix/.rw-store";
              image = "nix-rw.img";
              label = "nix-rw";
              size = if hostIsDarwin then 16384 else 4096;
            }
            {
              mountPoint = "/cache";
              image = "cache.img";
              label = "temenos-cache";
              size = 131072;
            }
          ];
        };
        # The host enlarges this disk's file when its size above goes up.
        fileSystems."/cache".autoResize = true;

        boot = {
          kernelModules = [
            "vmw_vsock_virtio_transport"
            "virtiofs"
            "overlay"
          ];
          initrd.availableKernelModules = [
            "vmw_vsock_virtio_transport"
            "ext4"
            "virtio_blk"
          ];
        };

        nix = {
          enable = true;
          settings = {
            auto-optimise-store = false;
            experimental-features = [
              "nix-command"
              "flakes"
            ];
            # A trusted user, or an unsandboxed build, would run outside the session's
            # namespace, where every project and the wiki are mounted.
            sandbox = true;
            trusted-users = [ "root" ];
            substituters = [
              "https://cache.nixos.org"
              "https://cache.numtide.com"
            ];
            trusted-public-keys = [
              "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
              "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
            ];
          };
        };

        users.users.agent = {
          # NixOS allows uids below 1000, such as a Mac's 501, only for system users.
          isSystemUser = true;
          createHome = true;
          uid = agentUid;
          group = "users";
          home = "/home/agent";
          shell = guestPkgs.zsh;
          hashedPassword = "*"; # no password, but not locked: sshd accepts the key
        };

        # Runs programs built for ordinary Linux, which uv, npm, and bun download.
        programs.nix-ld.enable = true;

        programs.zsh = {
          enable = true;
          # A session's home starts empty, which zsh takes for a new user to set up.
          shellInit = "zsh-newuser-install() { :; }";
        };

        # Sessions see the host's own fonts at their usual paths. These stand in for the ones
        # a Mac or a web page takes for granted; Liberation has the metrics of Arial, Times
        # New Roman, and Courier New.
        fonts = {
          packages = with guestPkgs; [
            liberation_ttf
            noto-fonts
            noto-fonts-cjk-sans
            noto-fonts-cjk-serif
            noto-fonts-color-emoji
          ];
          fontconfig = {
            defaultFonts = {
              sansSerif = [
                "Liberation Sans"
                "Noto Sans"
              ];
              serif = [
                "Liberation Serif"
                "Noto Serif"
              ];
              monospace = [ "Liberation Mono" ];
              emoji = [ "Noto Color Emoji" ];
            };
            localConf = ''
              <?xml version="1.0"?>
              <!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
              <fontconfig>
                <dir>~/Library/Fonts</dir>
                <dir>/Library/Fonts</dir>
              </fontconfig>
            '';
          };
        };

        # Enable OpenSSH so NixOS provisions the sshd privilege-separation user,
        # /var/empty, and host keys; disable TCP sshd and serve exclusively over
        # vsock port 2222 via socket activation below.
        services.openssh = {
          enable = true;
          openFirewall = false;
          ports = [ ];
          settings = {
            PasswordAuthentication = false;
            KbdInteractiveAuthentication = false;
            PermitRootLogin = "no";
          };
        };

        environment = {
          etc."ssh/temenos_sshd_config".text = ''
            HostKey /etc/ssh/ssh_host_ed25519_key
            AuthorizedKeysFile /run/temenos/authorized_keys
            AllowUsers agent
            PasswordAuthentication no
            KbdInteractiveAuthentication no
            ChallengeResponseAuthentication no
            PermitRootLogin no
            AllowTcpForwarding no
            AllowAgentForwarding no
            X11Forwarding no
            PermitTunnel no
            UsePAM yes
            PrintMotd no
            AcceptEnv TERM COLORTERM LANG LC_*
            # The hypervisor does not report a host side that vanished; sending to it
            # does. Check often, so an agent never works on unattended, but give a
            # stalled terminal 45 seconds.
            ClientAliveInterval 5
            ClientAliveCountMax 9
          '';

          systemPackages = with guestPkgs; [
            bashInteractive
            bubblewrap
            cacert
            chromium
            coreutils
            curl
            diffutils
            direnv
            e2fsprogs
            enterPkg
            fd
            file
            findutils
            gawk
            git
            gnugrep
            gnused
            gnutar
            guestdPkg
            gzip
            imagemagick
            jq
            less
            nix-direnv
            nodejs
            ompPkg
            openssh
            procps
            python3
            ripgrep
            socat
            unpatchedBun
            unzip
            util-linux
            which
            wrappedMemo
            wrappedUv
            xz
            zsh
            # Definitions of the terminals sessions run in: Ghostty, and Tern, which
            # calls itself xterm-kitty.
            ghostty.terminfo
            kitty.terminfo
          ];
        };

        systemd.services = {
          nix-daemon.environment = {
            HTTP_PROXY = "http://127.0.0.1:3129";
            HTTPS_PROXY = "http://127.0.0.1:3129";
            NO_PROXY = "127.0.0.1,localhost";
          };

          temenos-mounts = {
            description = "Mount host virtiofs shares for temenos";
            wantedBy = [ "multi-user.target" ];
            before = [
              "temenos-guestd.service"
              "temenos-sshd-vsock.socket"
            ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              ExecStart = lib.getExe mountSharesScript;
            };
          };

          temenos-guestd = {
            description = "Temenos per-session vsock bridge daemon";
            wantedBy = [ "multi-user.target" ];
            after = [ "temenos-mounts.service" ];
            requires = [ "temenos-mounts.service" ];
            serviceConfig = {
              Group = "users";
              ExecStart = lib.getExe guestdPkg;
              Restart = "always";
              RestartSec = 1;
            };
          };

          sshd.enable = lib.mkForce false;

          "temenos-sshd-vsock@" = {
            description = "Temenos per-connection SSH server over virtio-vsock";
            after = [
              "temenos-mounts.service"
              "temenos-guestd.service"
              "sshd-keygen.service"
            ];
            requires = [
              "temenos-mounts.service"
              "sshd-keygen.service"
            ];
            serviceConfig = {
              ExecStart = "-${lib.getExe' guestPkgs.openssh "sshd"} -i -f /etc/ssh/temenos_sshd_config";
              StandardInput = "socket";
              StandardError = "journal";
            };
          };
        };

        systemd.sockets.temenos-sshd-vsock = {
          description = "Temenos virtio-vsock SSH socket (port 2222)";
          wantedBy = [ "multi-user.target" ];
          after = [
            "basic.target"
            "temenos-mounts.service"
            "temenos-guestd.service"
            "sshd-keygen.service"
          ];
          requires = [
            "temenos-mounts.service"
            "sshd-keygen.service"
          ];
          conflicts = [ "shutdown.target" ];
          before = [ "shutdown.target" ];
          unitConfig.DefaultDependencies = false;
          socketConfig = {
            ListenStream = "vsock::2222";
            Accept = true;
          };
        };
      }
    ];
  };

  cfg = vm.config.microvm;

  kernelPath =
    if guestSystem == "x86_64-linux" && !hostIsDarwin then
      "${cfg.kernel.dev}/vmlinux"
    else
      "${cfg.kernel.out}/${linuxTarget}";

  consoleArg =
    if hostIsDarwin then
      "console=hvc0"
    else if guestSystem == "x86_64-linux" then
      "earlyprintk=ttyS0 console=ttyS0"
    else
      "console=ttyAMA0";

  cmdline = builtins.concatStringsSep " " (
    [
      consoleArg
      "reboot=t"
      "panic=-1"
    ]
    ++ cfg.kernelParams
  );

  manifest = builtins.toJSON {
    system = guestSystem;
    inherit hostIsDarwin;
    inherit (cfg) hypervisor storeOnDisk;
    inherit
      vcpu
      mem
      cmdline
      ;
    kernel = kernelPath;
    initrd = cfg.initrdPath;
    storeDisk = if cfg.storeOnDisk then "${cfg.storeDisk}" else null;
    toplevel = builtins.unsafeDiscardStringContext vm.config.system.build.toplevel;
  };

  # Bundle symlinks + manifest.json into a single GC-rootable output directory.
  bundle = guestPkgs.runCommand "temenos-guest-${guestSystem}" { } (
    ''
      mkdir -p "$out"
      ln -s ${lib.escapeShellArg kernelPath} "$out/kernel"
      ln -s ${lib.escapeShellArg cfg.initrdPath} "$out/initrd"
      cat > "$out/manifest.json" <<'EOF'
      ${manifest}
      EOF
    ''
    + lib.optionalString cfg.storeOnDisk ''
      ln -s ${lib.escapeShellArg "${cfg.storeDisk}"} "$out/store.disk"
    ''
    + lib.optionalString (!cfg.storeOnDisk) ''
      ln -s ${lib.escapeShellArg "${vm.config.system.build.toplevel}"} "$out/toplevel"
    ''
  );
in
{
  inherit
    vm
    bundle
    manifest
    ;
}
