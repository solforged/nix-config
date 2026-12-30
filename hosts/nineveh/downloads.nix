# Media download & *arr automation stack for nineveh:
#   - Tailscale Mullvad exit node (--exit-node=auto:any, LAN access preserved)
#   - qBittorrent on host loopback WebUI :8080, bound to tailscale0 with a
#     kernel-level nftables kill-switch (meta skuid) so torrent traffic never
#     leaves over WAN/LAN if the exit node or tailscaled drops
#   - Prowlarr, Sonarr, Radarr, Lidarr, Bazarr on host loopback
#   - Recyclarr declarative TRaSH Guides profiles (dormant until API keys exist)
{
  lib,
  ...
}:
let
  # Matches nineveh's existing userborn UID so nftables checkRuleset can validate
  # the numeric UID inside the Nix build sandbox without /etc/passwd lookups.
  qbitUid = 982;
in
{
  my.tailscaleServices.services = {
    qbit.target = "http://127.0.0.1:8080";
    prowlarr.target = "http://127.0.0.1:9696";
    sonarr.target = "http://127.0.0.1:8989";
    radarr.target = "http://127.0.0.1:7878";
    bazarr.target = "http://127.0.0.1:6767";
    lidarr.target = "http://127.0.0.1:8686";
  };

  users.users.qbittorrent.uid = qbitUid;

  networking.nftables.tables.qbittorrent-killswitch = {
    family = "inet";
    content = ''
      chain output {
        type filter hook output priority 0; policy accept;
        meta skuid ${toString qbitUid} oifname "lo" accept
        meta skuid ${toString qbitUid} oifname "tailscale0" ip daddr 100.100.100.100 accept
        meta skuid ${toString qbitUid} oifname "tailscale0" ip6 daddr fd7a:115c:a1e0::53 accept
        meta skuid ${toString qbitUid} ip daddr 100.64.0.0/10 drop
        meta skuid ${toString qbitUid} ip6 daddr fd7a:115c:a1e0::/48 drop
        meta skuid ${toString qbitUid} oifname "tailscale0" accept
        meta skuid ${toString qbitUid} drop
      }
    '';
  };

  services = {
    # Route public internet egress through Tailscale's Mullvad exit nodes while
    # keeping direct LAN and tailnet paths intact. Requires Tailnet Lock signing
    # on Mullvad exit nodes plus mullvad nodeAttr + autogroup:internet grant.
    tailscale.extraSetFlags = [
      "--exit-node=auto:any"
      "--exit-node-allow-lan-access=true"
    ];

    qbittorrent = {
      enable = true;
      group = "media";
      openFirewall = false;
      profileDir = "/tank/apps/state/qbittorrent";
      webuiPort = 8080;
      serverConfig = {
        LegalNotice.Accepted = true;
        Preferences.WebUI = {
          Address = "127.0.0.1";
          Port = 8080;
          HostHeaderValidation = false;
          CSRFProtection = true;
          LocalHostAuth = true;
        };
        BitTorrent.Session = {
          DefaultSavePath = "/tank/media/Downloads/complete";
          TempPath = "/tank/media/Downloads/incomplete";
          TempPathEnabled = true;
          Interface = "tailscale0";
          InterfaceName = "tailscale0";
          DisableAutoTMMByDefault = false;
        };
      };
    };

    prowlarr = {
      enable = true;
      openFirewall = false;
      dataDir = "/tank/apps/state/prowlarr";
      settings.server = {
        bindaddress = "127.0.0.1";
        port = 9696;
      };
    };

    sonarr = {
      enable = true;
      group = "media";
      openFirewall = false;
      dataDir = "/tank/apps/state/sonarr";
      settings.server = {
        bindaddress = "127.0.0.1";
        port = 8989;
      };
    };

    radarr = {
      enable = true;
      group = "media";
      openFirewall = false;
      dataDir = "/tank/apps/state/radarr";
      settings.server = {
        bindaddress = "127.0.0.1";
        port = 7878;
      };
    };

    bazarr = {
      enable = true;
      group = "media";
      openFirewall = false;
      dataDir = "/tank/apps/state/bazarr";
      settings.general = {
        ip = "127.0.0.1";
        port = 6767;
      };
    };

    lidarr = {
      enable = true;
      group = "media";
      openFirewall = false;
      dataDir = "/tank/apps/state/lidarr";
      settings.server = {
        bindaddress = "127.0.0.1";
        port = 8686;
      };
    };

    recyclarr = {
      enable = true;
      schedule = "daily";
      configuration = {
        sonarr.sonarr-main = {
          base_url = "http://127.0.0.1:8989";
          api_key._secret = "/etc/nix-config/sonarr-api-key";
          quality_definition.type = "series";
          quality_profiles = [
            {
              # TRaSH Guides: WEB-1080p
              trash_id = "72dae194fc92bf828f32cde7744e51a1";
              reset_unmatched_scores.enabled = true;
            }
            {
              # TRaSH Guides: WEB-2160p
              trash_id = "d1498e7d189fbe6c7110ceaabb7473e6";
              reset_unmatched_scores.enabled = true;
            }
          ];
        };
        radarr.radarr-main = {
          base_url = "http://127.0.0.1:7878";
          api_key._secret = "/etc/nix-config/radarr-api-key";
          quality_definition.type = "movie";
          quality_profiles = [
            {
              # TRaSH Guides: HD Bluray + WEB
              trash_id = "d1d67249d3890e49bc12e275d989a7e9";
              reset_unmatched_scores.enabled = true;
            }
            {
              # TRaSH Guides: UHD Bluray + WEB
              trash_id = "64fb5f9858489bdac2af690e27c8f42f";
              reset_unmatched_scores.enabled = true;
            }
          ];
        };
      };
    };
  };

  systemd = {
    tmpfiles.rules = [
      # Create only if absent; leave ownership/mode untouched so systemd's
      # DynamicUser StateDirectory keeps control across switches.
      "d /tank/apps/state/prowlarr - - - -"
      "d /tank/apps/state/sonarr 0750 sonarr media -"
    ];

    services = {
      qbittorrent = {
        requires = [ "tailscaled.service" ];
        wants = [ "tailscaled-set.service" ];
        after = [
          "tailscaled.service"
          "tailscaled-set.service"
        ];
        unitConfig.RequiresMountsFor = [
          "/tank/apps/state"
          "/tank/media"
        ];
        serviceConfig.UMask = lib.mkForce "0002";
      };

      prowlarr.unitConfig.RequiresMountsFor = [ "/tank/apps/state" ];

      sonarr.serviceConfig.UMask = lib.mkForce "0002";
      radarr.serviceConfig.UMask = lib.mkForce "0002";
      bazarr.serviceConfig.UMask = lib.mkForce "0002";
      lidarr = {
        unitConfig.RequiresMountsFor = [
          "/tank/apps/state"
          "/tank/media"
        ];
        serviceConfig.UMask = lib.mkForce "0002";
      };

      recyclarr.unitConfig.ConditionPathExists = [
        "/etc/nix-config/sonarr-api-key"
        "/etc/nix-config/radarr-api-key"
      ];
    };
  };
}
