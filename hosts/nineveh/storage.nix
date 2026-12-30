# Storage, ZFS pool maintenance, Sanoid snapshots, and Samba shares for nineveh.
{
  host,
  ...
}:
let
  macosFruitOptions = {
    "vfs objects" = [
      "catia"
      "fruit"
      "streams_xattr"
    ];
    "fruit:metadata" = "stream";
    "fruit:resource" = "stream";
    "fruit:encoding" = "native";
  };
in
{
  boot = {
    supportedFilesystems = [ "zfs" ];
    zfs.extraPools = [ "tank" ];
  };

  # Shared media group lets Samba, Jellyfin, Navidrome, Audiobookshelf, and the
  # *arr stack operate cleanly on /tank/media without access to /tank/data.
  users = {
    groups = {
      media = { };
      ha_backup = { };
    };

    users = {
      ${host.user}.extraGroups = [ "media" ];

      ha_backup = {
        isSystemUser = true;
        group = "ha_backup";
        description = "Home Assistant SMB backup user";
      };
    };
  };

  # SMB is exposed only on the tailnet, like SSH and Tern remote.
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 445 ];

  # Samba's Unix account is `admin`; map the legacy Codex SMB username `sol`
  # to it so existing clients and the amarna credential file keep working.
  environment.etc."samba/smbusers" = {
    mode = "0644";
    text = "admin = sol\n";
  };

  services = {
    smartd.enable = true;

    zfs = {
      autoScrub.enable = true;
      # The data pool is spinning disks, where periodic TRIM does nothing.
      trim.enable = false;
    };

    sanoid = {
      enable = true;
      templates = {
        important = {
          hourly = 24;
          daily = 30;
          monthly = 6;
          yearly = 0;
          autosnap = true;
          autoprune = true;
        };
        media-curated = {
          hourly = 0;
          daily = 14;
          monthly = 6;
          yearly = 0;
          autosnap = true;
          autoprune = true;
        };
      };
      # Leave tank/media root (Movies/Shows/Downloads) and tank/apps/cache
      # unsnapshotted so torrent churn and thumbnails never bloat ZFS space.
      datasets = {
        "tank/data".useTemplate = [ "important" ];
        "tank/photos".useTemplate = [ "important" ];
        "tank/backups/homeassistant".useTemplate = [ "important" ];
        "tank/backups/bramble".useTemplate = [ "important" ];
        "tank/backups/postgres".useTemplate = [ "important" ];
        "tank/apps/postgres".useTemplate = [ "important" ];
        "tank/apps/state".useTemplate = [ "important" ];
        "tank/media/music".useTemplate = [ "media-curated" ];
        "tank/media/audiobooks".useTemplate = [ "media-curated" ];
        "tank/media/podcasts".useTemplate = [ "media-curated" ];
      };
    };

    samba = {
      enable = true;
      nmbd.enable = false;
      winbindd.enable = false;
      settings = {
        global = {
          workgroup = "WORKGROUP";
          "server string" = "nineveh NAS";
          "server min protocol" = "SMB2";
          "server max protocol" = "SMB3";
          "smb ports" = "445";
          "map to guest" = "Never";
          "username map" = "/etc/samba/smbusers";
          "ea support" = "yes";
          "load printers" = "no";
          "printing" = "bsd";
          "printcap name" = "/dev/null";
          "disable spoolss" = "yes";
          "usershare max shares" = "0";
        };
        data = {
          path = "/tank/data";
          comment = "nineveh personal data";
          "browsable" = "yes";
          "read only" = "no";
          "valid users" = [
            "admin"
            "sol"
          ];
          "force user" = "admin";
          "force group" = "users";
          "create mask" = "0664";
          "directory mask" = "0775";
        }
        // macosFruitOptions;
        media = {
          path = "/tank/media";
          comment = "nineveh media library";
          "browsable" = "yes";
          "read only" = "no";
          "valid users" = [
            "admin"
            "sol"
          ];
          "force user" = "admin";
          "force group" = "media";
          "create mask" = "0664";
          "directory mask" = "2775";
        }
        // macosFruitOptions;
        ha-backups = {
          path = "/tank/backups/homeassistant";
          comment = "Home Assistant backups";
          "browsable" = "no";
          "read only" = "no";
          "valid users" = [ "ha_backup" ];
          "force user" = "ha_backup";
          "force group" = "ha_backup";
          "create mask" = "0640";
          "directory mask" = "0750";
        };
      };
    };
  };

  # ZFS mounts run before local-fs.target, and systemd-tmpfiles runs after.
  systemd.tmpfiles.rules = [
    "d /tank/data 0755 ${host.user} users -"
    "d /tank/data/Sync 0755 ${host.user} users -"
    "d /tank/media 2775 ${host.user} media -"
    "d /tank/media/Anime 2775 ${host.user} media -"
    "d /tank/media/Audiobooks 2775 ${host.user} media -"
    "d /tank/media/Books 2775 ${host.user} media -"
    "d /tank/media/Design 2775 ${host.user} media -"
    "d /tank/media/Downloads 2775 ${host.user} media -"
    "d /tank/media/Downloads/complete 2775 ${host.user} media -"
    "d /tank/media/Downloads/incomplete 2775 ${host.user} media -"
    "d /tank/media/Games 2775 ${host.user} media -"
    "d /tank/media/Movies 2775 ${host.user} media -"
    "d /tank/media/Music 2775 ${host.user} media -"
    "d /tank/media/Podcasts 2775 ${host.user} media -"
    "d /tank/media/Shows 2775 ${host.user} media -"
    "d /tank/media/Videos 2775 ${host.user} media -"
    "d /tank/backups/homeassistant 0750 ha_backup ha_backup -"
    "d /tank/apps/state 0755 root root -"
    "d /tank/apps/cache 0755 root root -"
  ];
}
