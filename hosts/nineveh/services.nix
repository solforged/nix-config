# Core tailnet-only user services for nineveh:
#   - Shared PostgreSQL (+ nightly logical backups)
#   - Jellyfin (Radeon 890M VA-API + RAM tmpfs transcode scratch)
#   - Audiobookshelf, Kavita, Navidrome, Immich, Seerr, FileBrowser, Syncthing
# All web backends bind strictly to 127.0.0.1 and publish via Tailscale Services (svc:*).
{
  config,
  host,
  lib,
  pkgs,
  ...
}:
{
  # Enable Mesa RadeonSI VA-API drivers for Radeon 890M (/dev/dri/renderD128).
  hardware.graphics.enable = true;

  environment.systemPackages = [ pkgs.libva-utils ];

  users = {
    groups.seerr = { };

    users = {
      jellyfin.extraGroups = [
        "render"
        "video"
      ];
      kavita.extraGroups = [ "media" ];
      immich.extraGroups = [
        "render"
        "video"
      ];
      seerr = {
        isSystemUser = true;
        group = "seerr";
        description = "Seerr media request manager";
      };
    };
  };

  # Bind-mount only /tank/data and /tank/media under /srv/filebrowser so
  # FileBrowser never sees /tank/apps, /tank/photos, /tank/backups, or /var/lib/bulla.
  # Mount a RAM tmpfs directly on Jellyfin's transcode scratch directory.
  fileSystems = {
    "/srv/filebrowser/data" = {
      device = "/tank/data";
      fsType = "none";
      options = [
        "bind"
        "x-systemd.requires-mounts-for=/tank/data"
      ];
    };
    "/srv/filebrowser/media" = {
      device = "/tank/media";
      fsType = "none";
      options = [
        "bind"
        "x-systemd.requires-mounts-for=/tank/media"
      ];
    };
    "/tank/apps/cache/jellyfin/transcodes" = {
      device = "tmpfs";
      fsType = "tmpfs";
      options = [
        "size=16G"
        "mode=1777"
        "noexec"
        "nosuid"
        "nodev"
        "x-systemd.requires-mounts-for=/tank/apps/cache"
      ];
    };
  };

  # Syncthing peer sync protocol stays strictly on tailscale0; web UI stays on 127.0.0.1.
  networking.firewall.interfaces.tailscale0 = {
    allowedTCPPorts = [ 22000 ];
    allowedUDPPorts = [ 22000 ];
  };

  services = {
    postgresql = {
      enable = true;
      dataDir = "/tank/apps/postgres/${config.services.postgresql.package.psqlSchema}";
      enableTCPIP = false;
    };

    postgresqlBackup = {
      enable = true;
      location = "/tank/backups/postgres";
      backupAll = true;
      compression = "zstd";
      startAt = "*-*-* 03:30:00";
    };

    jellyfin = {
      enable = true;
      group = "media";
      openFirewall = false;
      dataDir = "/tank/apps/state/jellyfin";
      configDir = "/tank/apps/state/jellyfin/config";
      cacheDir = "/tank/apps/cache/jellyfin";
      logDir = "/tank/apps/state/jellyfin/log";
      hardwareAcceleration = {
        enable = true;
        type = "vaapi";
        device = "/dev/dri/renderD128";
      };
      transcoding = {
        enableHardwareEncoding = true;
        throttleTranscoding = true;
        deleteSegments = true;
        hardwareDecodingCodecs = {
          h264 = true;
          hevc = true;
          hevc10bit = true;
          vp9 = true;
          av1 = true;
        };
        hardwareEncodingCodecs = {
          hevc = true;
          av1 = true;
        };
      };
    };

    audiobookshelf = {
      enable = true;
      host = "127.0.0.1";
      port = 8000;
      group = "media";
      openFirewall = false;
    };

    kavita = {
      enable = true;
      dataDir = "/tank/apps/state/kavita";
      settings = {
        Port = 5000;
        IpAddresses = "127.0.0.1";
      };
      credentials.token_key = "/etc/nix-config/kavita-token-key";
    };

    navidrome = {
      enable = true;
      group = "media";
      openFirewall = false;
      settings = {
        Address = "127.0.0.1";
        Port = 4533;
        MusicFolder = "/tank/media/Music";
        DataFolder = "/tank/apps/state/navidrome";
        CacheFolder = "/tank/apps/cache/navidrome";
        BaseUrl = "https://music.ostrich-rigel.ts.net";
        EnableSharing = false;
        EnableTranscodingConfig = true;
        AutoImportPlaylists = true;
        ScanSchedule = "@every 1h";
      };
    };

    immich = {
      enable = true;
      host = "127.0.0.1";
      port = 2283;
      openFirewall = false;
      mediaLocation = "/tank/photos";
      accelerationDevices = [ "/dev/dri/renderD128" ];
      machine-learning = {
        enable = true;
        host = "127.0.0.1";
        port = 3003;
        environment = {
          MACHINE_LEARNING_CACHE_FOLDER = lib.mkForce "/tank/apps/cache/immich-ml";
          XDG_CACHE_HOME = lib.mkForce "/tank/apps/cache/immich-ml";
        };
      };
    };

    seerr = {
      enable = true;
      port = 5055;
      openFirewall = false;
      configDir = "/tank/apps/state/seerr";
    };

    filebrowser = {
      enable = true;
      inherit (host) user;
      group = "media";
      openFirewall = false;
      settings = {
        address = "127.0.0.1";
        port = 8085;
        root = "/srv/filebrowser";
        database = "/tank/apps/state/filebrowser/database.db";
      };
    };

    syncthing = {
      enable = true;
      inherit (host) user;
      group = "users";
      dataDir = "/tank/data/Sync";
      configDir = "/tank/apps/state/syncthing";
      databaseDir = "/tank/apps/state/syncthing/db";
      guiAddress = "127.0.0.1:8384";
      openDefaultPorts = false;
      overrideDevices = false;
      overrideFolders = false;
      settings = {
        gui.insecureSkipHostcheck = true;
        options = {
          globalAnnounceEnabled = false;
          localAnnounceEnabled = false;
          relaysEnabled = false;
          natEnabled = false;
          urAccepted = -1;
        };
        folders.sync = {
          id = "nineveh-sync";
          label = "Sync";
          path = "/tank/data/Sync";
        };
      };
    };
  };

  systemd = {
    tmpfiles.rules = [
      "d /tank/apps/postgres 0750 postgres postgres -"
      "d ${config.services.postgresql.dataDir} 0700 postgres postgres -"
      "d /tank/backups/postgres 0750 postgres postgres -"
      "d /tank/apps/state/audiobookshelf 0750 audiobookshelf media -"
      "d /tank/apps/state/navidrome 0750 navidrome media -"
      "d /tank/apps/cache/navidrome 0750 navidrome media -"
      "d /tank/apps/cache/immich-ml 0750 immich immich -"
      "d /tank/apps/state/seerr 0750 seerr seerr -"
      "d /tank/apps/state/syncthing 0700 ${host.user} users -"
    ];

    services = {
      postgresql.unitConfig.RequiresMountsFor = [ "/tank/apps/postgres" ];

      jellyfin = {
        unitConfig.RequiresMountsFor = [
          "/tank/apps/state"
          "/tank/apps/cache"
          "/tank/apps/cache/jellyfin/transcodes"
          "/tank/media"
        ];
        serviceConfig = {
          ReadOnlyPaths = [ "/tank/media" ];
          ReadWritePaths = [ "/tank/apps/cache/jellyfin/transcodes" ];
        };
      };

      audiobookshelf = {
        unitConfig.RequiresMountsFor = [
          "/tank/apps/state"
          "/tank/media"
        ];
        serviceConfig = {
          StateDirectory = lib.mkForce null;
          WorkingDirectory = lib.mkForce "/tank/apps/state/audiobookshelf";
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateTmp = true;
          NoNewPrivileges = true;
          ReadWritePaths = [
            "/tank/apps/state/audiobookshelf"
            "/tank/media/Audiobooks"
            "/tank/media/Podcasts"
          ];
        };
      };

      navidrome.unitConfig.RequiresMountsFor = [
        "/tank/apps/state"
        "/tank/apps/cache"
        "/tank/media/Music"
      ];

      immich-server.unitConfig.RequiresMountsFor = [
        "/tank/photos"
        "/tank/apps/postgres"
      ];

      immich-machine-learning = {
        unitConfig.RequiresMountsFor = [ "/tank/apps/cache" ];
        serviceConfig.ReadWritePaths = [ "/tank/apps/cache/immich-ml" ];
      };

      seerr = {
        environment.HOST = "127.0.0.1";
        unitConfig.RequiresMountsFor = [ "/tank/apps/state" ];
        serviceConfig = {
          DynamicUser = lib.mkForce false;
          StateDirectory = lib.mkForce null;
          User = "seerr";
          Group = "seerr";
          ReadWritePaths = [ "/tank/apps/state/seerr" ];
        };
      };

      filebrowser = {
        unitConfig.RequiresMountsFor = [
          "/srv/filebrowser/data"
          "/srv/filebrowser/media"
          "/tank/apps/state"
        ];
        serviceConfig = {
          UMask = lib.mkForce "0002";
          ProtectHome = true;
          ProtectSystem = "strict";
          ReadWritePaths = [
            "/srv/filebrowser"
            "/tank/data"
            "/tank/media"
            "/tank/apps/state/filebrowser"
            "/var/cache/filebrowser"
          ];
        };
      };

      kavita = {
        unitConfig = {
          RequiresMountsFor = [
            "/tank/apps/state"
            "/tank/media"
          ];
          ConditionPathExists = [ "/etc/nix-config/kavita-token-key" ];
        };
        serviceConfig.UMask = lib.mkForce "0002";
      };

      syncthing.unitConfig.RequiresMountsFor = [
        "/tank/data"
        "/tank/apps/state"
      ];
    };
  };

  my.tailscaleServices = {
    enable = true;
    services = {
      jellyfin.target = "http://127.0.0.1:8096";
      audiobooks.target = "http://127.0.0.1:8000";
      music.target = "http://127.0.0.1:4533";
      photos.target = "http://127.0.0.1:2283";
      requests.target = "http://127.0.0.1:5055";
      files.target = "http://127.0.0.1:8085";
      syncthing.target = "http://127.0.0.1:8384";
      books.target = "http://127.0.0.1:5000";
    };
  };
}
