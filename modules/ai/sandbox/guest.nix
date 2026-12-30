# The virtual machine that sandboxed sessions run in: kernel, Nix, and the bridges to the
# host. The programs and dotfiles sessions use come from home.nix instead.
{
  inputs,
  lib,
  # The machine the sandbox runs on.
  host,
  vcpu ? 4,
  mem ? 4096,
}:
let
  hostIsDarwin = host.isDarwin;
  guestSystem = if hostIsDarwin then "aarch64-linux" else host.system;
  # virtiofs keeps host ownership, so the guest user needs the host user's uid.
  agentUid = if hostIsDarwin then 501 else 1000;
  guestPkgs = inputs.nixpkgs.legacyPackages.${guestSystem};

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
    ];
    runtimeEnv = {
      BWRAP_BIN = lib.getExe guestPkgs.bubblewrap;
      SESSION_PROFILE = "/etc/profiles/per-user/${host.user}";
      SOCAT_BIN = lib.getExe guestPkgs.socat;
    };
    text = ''
      exec node ${./guest}/enter.mjs "$@"
    '';
  };

  # Runs as root over vsock SSH. Only the host holds the authorized key.
  rootSshScript = guestPkgs.writeShellApplication {
    name = "temenos-root-ssh";
    runtimeInputs = [
      vm.config.nix.package
      guestPkgs.coreutils
    ];
    text = ''
      case "''${SSH_ORIGINAL_COMMAND:-}" in
        "" | "nix-daemon --stdio")
          exec nix-daemon --stdio
          ;;
        ${lib.optionalString (!hostIsDarwin) ''
          "register-ro-paths")
            # Linux hosts share /nix/store read-only at /nix/.ro-store, so registering
            # paths in the guest DB avoids copying multi-gigabyte closures into nix-rw.img.
            [ -d /nix/.ro-store ] || { echo "temenos-root-ssh: missing /nix/.ro-store" >&2; exit 1; }
            exec nix-store --load-db
            ;;
        ''}
        *)
          echo "temenos-root-ssh: refused command" >&2
          exit 1
          ;;
      esac
    '';
  };

  nixRwSizeMb = 49152;
  cacheSizeMb = 131072;

  mountSharesScript = guestPkgs.writeShellApplication {
    name = "temenos-mount-shares";
    runtimeInputs = [
      guestPkgs.coreutils
      guestPkgs.util-linux
    ];
    text = ''
      mkdir -p /host/{config,portal,sessions,shared-sessions,src,checkouts,wiki,ovnfs-git,ovnfs-bases,git-objects,work,fonts,system-fonts,user-fonts}
      mkdir -p /run/temenos
      chown root:users /run/temenos
      chmod 0755 /run/temenos
      install -d -m 0700 -o agent -g users /run/temenos/s
      # Cache disks outlive images, and images have changed the agent's uid.
      [ "$(stat -c %u /cache)" = "$(id -u agent)" ] || chown -R agent:users /cache
      install -d -m 0755 -o agent -g users /cache /cache/projects /cache/homes
      # From before /cache/projects held them.
      rm -rf /cache/cargo /cache/xdg /cache/uv /cache/bun /cache/npm

      mount -t virtiofs -o ro config /host/config
      mount -t virtiofs portal /host/portal
      mount -t virtiofs sessions /host/sessions

      # Copy authorized_keys to a root-owned path so sshd StrictModes is happy
      # regardless of virtiofs UID mapping between macOS and Linux.
      if [ -f /host/config/authorized_keys ]; then
        install -m 0644 -o root -g root /host/config/authorized_keys /run/temenos/authorized_keys
      fi

      # The rest depend on whether this is the warm VM or an isolated one (only "work", and
      # where that keeps its Git data), and on what exists on the host.
      for tag in shared-sessions src checkouts wiki ovnfs-git ovnfs-bases git-objects work; do
        mount -t virtiofs "$tag" "/host/$tag" 2>/dev/null || true
      done
      for tag in fonts system-fonts user-fonts; do
        mount -t virtiofs -o ro "$tag" "/host/$tag" 2>/dev/null || true
      done
    '';
  };

  keepNixRecordsScript = guestPkgs.writeShellApplication {
    name = "temenos-keep-nix-records";
    runtimeInputs = [
      vm.config.nix.package
      guestPkgs.coreutils
      guestPkgs.findutils
      guestPkgs.util-linux
    ];
    text = ''
      mkdir -p /nix/.rw-store/var /nix/var
      mount --bind /nix/.rw-store/var /nix/var
      [ -e /nix/var/nix/db/db.sqlite ] || exit 0

      # Paths that came with an earlier image are gone. Forget them, and whatever was built
      # on them: Nix would take it for complete.
      work=$(mktemp -d)
      nix --extra-experimental-features nix-command --offline path-info --all > "$work/all"
      while read -r path; do
        [ -e "$path" ] || [ -L "$path" ] || echo "$path"
      done < "$work/all" > "$work/gone"
      if [ -s "$work/gone" ]; then
        xargs nix-store --query --referrers-closure < "$work/gone" | sort -u > "$work/broken"
        sort "$work/all" | comm -23 - "$work/broken" > "$work/whole"
        xargs nix-store --dump-db < "$work/whole" > "$work/records"
        rm -rf /nix/var/nix/db
        nix-store --load-db < "$work/records"
      fi
      rm -rf "$work"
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
            CPUWeight = 50; # sessions have 100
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
              # Sparse image with enough headroom for temenos-profile plus multiple
              # Linux project devShells without triggering Nix auto-GC loops.
              size = nixRwSizeMb;
            }
            {
              mountPoint = "/cache";
              image = "cache.img";
              label = "temenos-cache";
              size = cacheSizeMb;
            }
          ];
        };
        # The host enlarges these disks' files when their sizes above go up.
        fileSystems."/cache".autoResize = true;
        fileSystems."/nix/.rw-store".autoResize = true;

        boot = {
          # Nix's records live beside the store paths they describe, so that both outlast a
          # restart. This runs before microvm.nix registers what came with the image.
          postBootCommands = lib.mkBefore ''
            ${lib.getExe keepNixRecordsScript}
          '';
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
            # Stopping a VM is like a power cut, and Nix's records now outlast it.
            fsync-store-paths = true;
            # When space runs low, drop what no project or session uses.
            min-free = 3 * 1024 * 1024 * 1024;
            max-free = 6 * 1024 * 1024 * 1024;
            experimental-features = [
              "nix-command"
              "flakes"
            ];
            # A trusted user, or an unsandboxed build, would run outside the session's
            # namespace, where every project and the wiki are mounted.
            sandbox = true;
            trusted-users = [ "root" ];
            connect-timeout = 5;
            fallback = true;
            substituters = [
              "https://cache.ostrich-rigel.ts.net/fleet"
              "https://cache.nixos.org"
              "https://cache.numtide.com"
            ];
            trusted-public-keys = [
              "fleet:essECmO3gV9XuCHsAGQOMJ+dmy6cfPX2/6uORqvgFxU="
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
        users.users.root.hashedPassword = "*";

        # Runs programs built for ordinary Linux, which uv, npm, and bun download.
        programs.nix-ld.enable = true;

        # Set up by the session's home, as on every host.
        programs.zsh = {
          enable = true;
          enableGlobalCompInit = false;
          promptInit = "";
        };

        # Sessions see workstation fonts plus dereferenced copies of the host's own
        # installed fonts at /run/temenos-fonts, so headless Chromium screenshots match
        # the workstation without dangling host /nix/store symlinks.
        fonts = {
          packages = with guestPkgs; [
            dejavu_fonts
            geist-font
            inter
            ioskeley-mono.term
            liberation_ttf
            nerd-fonts.symbols-only
            noto-fonts
            noto-fonts-cjk-sans
            noto-fonts-cjk-serif
            noto-fonts-color-emoji
          ];
          fontconfig = {
            defaultFonts = {
              sansSerif = [
                "Geist"
                "Inter"
                "Liberation Sans"
                "Noto Sans"
              ];
              serif = [
                "Liberation Serif"
                "Noto Serif"
              ];
              monospace = [
                "Ioskeley Mono Term"
                "Symbols Nerd Font"
                "Liberation Mono"
              ];
              emoji = [ "Noto Color Emoji" ];
            };
            localConf = ''
              <?xml version="1.0"?>
              <!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
              <fontconfig>
                <dir>/run/temenos-fonts</dir>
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
          # Where Home Manager expects a user's programs. Each session has its own there.
          etc."profiles/per-user/${host.user}".source = "/run/box-home/profile";

          etc."ssh/temenos_sshd_config".text = ''
            HostKey /etc/ssh/ssh_host_ed25519_key
            AuthorizedKeysFile /run/temenos/authorized_keys
            AllowUsers agent root
            PasswordAuthentication no
            KbdInteractiveAuthentication no
            ChallengeResponseAuthentication no
            PermitRootLogin prohibit-password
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

            # The host delivers or registers store paths. Only it has the key.
            Match User root
              ForceCommand ${lib.getExe rootSshScript}
              PermitTTY no
          '';

          systemPackages = with guestPkgs; [
            bashInteractive
            bubblewrap
            cacert
            coreutils
            curl
            diffutils
            e2fsprogs
            enterPkg
            file
            findutils
            gawk
            git
            gnugrep
            gnused
            gnutar
            guestdPkg
            gzip
            less
            openssh
            procps
            socat
            unzip
            util-linux
            which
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
            http_proxy = "http://127.0.0.1:3129";
            https_proxy = "http://127.0.0.1:3129";
            no_proxy = "127.0.0.1,localhost";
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
    disks = {
      nixRwMb = nixRwSizeMb;
      cacheMb = cacheSizeMb;
    };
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
