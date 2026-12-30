# Fleet Nix binary cache (Attic) backed by shared PostgreSQL and ZFS chunk storage.
# Stays dormant until /etc/nix-config/atticd.env is seeded with
# ATTIC_SERVER_TOKEN_RS256_SECRET_BASE64.
{
  lib,
  ...
}:
{
  users = {
    groups.atticd = { };
    users.atticd = {
      isSystemUser = true;
      group = "atticd";
      description = "Attic Nix binary cache server";
    };
  };

  services = {
    postgresql = {
      ensureDatabases = [ "atticd" ];
      ensureUsers = [
        {
          name = "atticd";
          ensureDBOwnership = true;
        }
      ];
    };

    atticd = {
      enable = true;
      environmentFile = "/etc/nix-config/atticd.env";
      settings = {
        listen = "127.0.0.1:8082";
        api-endpoint = "https://cache.ostrich-rigel.ts.net/";
        database.url = "postgresql:///atticd?host=/run/postgresql&user=atticd";
        storage = {
          type = "local";
          path = "/tank/apps/cache/attic";
        };
        garbage-collection = {
          interval = "12 hours";
          default-retention-period = "3 months";
        };
      };
    };
  };

  systemd = {
    tmpfiles.rules = [
      "d /tank/apps/cache/attic 0750 atticd atticd -"
    ];

    services.atticd = {
      unitConfig = {
        ConditionPathExists = "/etc/nix-config/atticd.env";
        RequiresMountsFor = [
          "/tank/apps/cache"
          "/tank/apps/postgres"
        ];
      };
      serviceConfig.DynamicUser = lib.mkForce false;
    };
  };

  my.tailscaleServices.services.cache.target = "http://127.0.0.1:8082";
}
