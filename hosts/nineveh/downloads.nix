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
          # Defaults (max_active_uploads=3, max_active_torrents=5) queued
          # finished torrents behind stalledUP ones with no peers, so they
          # never announced as seeding. Library is small; allow all active.
          MaxActiveUploads = 10;
          MaxActiveTorrents = 10;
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
          quality_definition = {
            type = "series";
            # Same per-minute 2160p cap as Radarr (66 MB/min): ~1.5 GiB
            # for a 22-min episode, ~4.0 GiB for 60 min, ~10.0 GiB for a
            # 150-min special. Both WEB profiles only allow WEB 2160p, so
            # this mostly trims oversized x264 2160p releases; the codec
            # scores below are the main preference. min is lowered to the
            # WEB 2160p guide value (25) so it stays below max.
            qualities = [
              {
                name = "HDTV-2160p";
                min = 25;
                preferred = 66;
                max = 66;
              }
              {
                name = "WEBRip-2160p";
                min = 25;
                preferred = 66;
                max = 66;
              }
              {
                name = "WEBDL-2160p";
                min = 25;
                preferred = 66;
                max = 66;
              }
              {
                name = "Bluray-2160p";
                min = 25;
                preferred = 66;
                max = 66;
              }
              {
                name = "Bluray-2160p Remux";
                min = 25;
                preferred = 66;
                max = 66;
              }
            ];
          };
          # Codec preference mirroring Radarr: AV1 first, then x265.
          # TRaSH scores Sonarr AV1 at -10000 by default, so override.
          # Scores are additive with tier bonuses (max ~1800), so AV1
          # needs to clear tier + x265 (3700) to dominate; x265 at 1900
          # clears the top tier on its own. WEB-1080p (Seerr default)
          # uses the 1080p-only x265 (HD) format; WEB-2160p uses the
          # all-resolution x265 format.
          custom_formats = [
            {
              trash_ids = [ "15a05bc7c1a36e2b57fd628f8977e2fc" ]; # AV1
              score = 4000;
              assign_scores_to = [
                { trash_id = "72dae194fc92bf828f32cde7744e51a1"; } # WEB-1080p
                { trash_id = "d1498e7d189fbe6c7110ceaabb7473e6"; } # WEB-2160p
              ];
            }
            {
              trash_ids = [ "47435ece6b99a0b477caf360e79ba0bb" ]; # x265 (HD)
              score = 1900;
              assign_scores_to = [
                { trash_id = "72dae194fc92bf828f32cde7744e51a1"; } # WEB-1080p
              ];
            }
            {
              trash_ids = [ "c9eafd50846d299b862ca9bb6ea91950" ]; # x265
              score = 1900;
              assign_scores_to = [
                { trash_id = "d1498e7d189fbe6c7110ceaabb7473e6"; } # WEB-2160p
              ];
            }
          ];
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
          quality_definition = {
            type = "movie";
            # Radarr sizes are MB per minute of runtime, not absolute GB.
            # 66 MB/min ≈ 7.9 GiB for a 120-min film and 10.0 GiB for a
            # 150-min film, so every 2160p quality stays under ~10 GiB.
            # min is lowered to the WEB 2160p guide value (34.5) so it
            # stays below max; preferred = max prefers the largest file
            # still under the cap.
            qualities = [
              {
                name = "HDTV-2160p";
                min = 34.5;
                preferred = 66;
                max = 66;
              }
              {
                name = "WEBDL-2160p";
                min = 34.5;
                preferred = 66;
                max = 66;
              }
              {
                name = "WEBRip-2160p";
                min = 34.5;
                preferred = 66;
                max = 66;
              }
              {
                name = "Bluray-2160p";
                min = 34.5;
                preferred = 66;
                max = 66;
              }
              {
                name = "Remux-2160p";
                min = 34.5;
                preferred = 66;
                max = 66;
              }
            ];
          };
          # Codec preference, applied on top of the guide scores: AV1
          # first, then x265. TRaSH scores both at -10000 by default, so
          # these override that. Scores are additive with tier bonuses
          # (max ~1800), so AV1 needs to clear tier + x265 (3700) to
          # dominate; x265 at 1900 clears the top tier on its own.
          # HD uses the 1080p-only x265 (HD) format; UHD uses the
          # all-resolution x265 format (which excludes remuxes).
          custom_formats = [
            {
              trash_ids = [ "cae4ca30163749b891686f95532519bd" ]; # AV1
              score = 4000;
              assign_scores_to = [
                { trash_id = "d1d67249d3890e49bc12e275d989a7e9"; } # HD Bluray + WEB
                { trash_id = "64fb5f9858489bdac2af690e27c8f42f"; } # UHD Bluray + WEB
              ];
            }
            {
              trash_ids = [ "dc98083864ea246d05a42df0d05f81cc" ]; # x265 (HD)
              score = 1900;
              assign_scores_to = [
                { trash_id = "d1d67249d3890e49bc12e275d989a7e9"; } # HD Bluray + WEB
              ];
            }
            {
              trash_ids = [ "9170d55c319f4fe40da8711ba9d8050d" ]; # x265
              score = 1900;
              assign_scores_to = [
                { trash_id = "64fb5f9858489bdac2af690e27c8f42f"; } # UHD Bluray + WEB
              ];
            }
          ];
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
