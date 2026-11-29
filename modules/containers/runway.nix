{ inputs, ... }:

{
  # Runway (gitea.luna.monkeymeat.xyz/isaac/runway, a mirror of ferro/runway
  # on Ferromancer): the Worker crawls firstVIEW into a Postgres catalogue and
  # stores the Renditions in RustFS (S3). The repo's own docker-compose.yml
  # carries test defaults; this is its production shape (README, "Production
  # settings"): oldest Season first, real secrets, a Storage Budget. No port is
  # published: the three reach each other on the compose network.
  flake.nixosModules.runwayContainer =
    {
      pkgs,
      config,
      ...
    }:
    let
      dir = "stacks/runway";
      dataDir = "/mnt/raidDrive/runway";
      db = config.sops.templates."runway-db.env".path;
      s3 = config.sops.templates."runway-s3.env".path;
    in
    {

      virtualisation.docker.enable = true;

      # Hex, so the password needs no escaping inside DATABASE_URL. Postgres and
      # RustFS keep the credentials they first started with in their data dirs:
      # rotating one means changing it inside the service too.
      sops.secrets = {
        runwayPostgresPassword = { };
        runwayRustfsSecretKey = { };
      };
      sops.templates."runway-db.env" = {
        content = ''
          POSTGRES_PASSWORD=${config.sops.placeholder.runwayPostgresPassword}
          DATABASE_URL=postgres://runway:${config.sops.placeholder.runwayPostgresPassword}@postgres:5432/runway
        '';
        restartUnits = [ "runway.service" ];
      };
      sops.templates."runway-s3.env" = {
        content = ''
          RUSTFS_SECRET_KEY=${config.sops.placeholder.runwayRustfsSecretKey}
          RUNWAY_S3_SECRET_ACCESS_KEY=${config.sops.placeholder.runwayRustfsSecretKey}
        '';
        restartUnits = [ "runway.service" ];
      };

      environment.etc."${dir}/compose.yaml".text = /* yaml */ ''
        name: runway

        services:
          postgres:
            image: docker.io/library/postgres:18
            restart: always
            env_file:
              - ${db}
            environment:
              - POSTGRES_USER=runway
              - POSTGRES_DB=runway
            volumes:
              # Postgres 18 keeps PGDATA under /var/lib/postgresql/18/docker.
              - ${dataDir}/postgres:/var/lib/postgresql

          rustfs:
            image: docker.io/rustfs/rustfs:1.0.7
            restart: always
            env_file:
              - ${s3}
            environment:
              - RUSTFS_ACCESS_KEY=runway
            volumes:
              - ${dataDir}/rustfs:/data

          worker:
            # Built from the pinned source on every start (`pull_policy: build`):
            # cached layers make that quick, and a bump of the runway input
            # changes this file, so the unit restarts and rebuilds. The nightly
            # docker-auto-update fails to pull this tag and skips it.
            build: ${inputs.runway}
            image: runway-worker:local
            pull_policy: build
            restart: always
            # Only start order: the Worker waits for both services itself.
            depends_on:
              - postgres
              - rustfs
            env_file:
              - ${db}
              - ${s3}
            environment:
              - RUNWAY_S3_ENDPOINT=http://rustfs:9000
              - RUNWAY_S3_ACCESS_KEY_ID=runway
              - RUNWAY_CRAWL_ORDER=oldest
              # firstVIEW's whole archive would fill the RAID. At the budget the
              # Worker stops downloading and keeps discovering; raise it here.
              - RUNWAY_STORAGE_BUDGET=3TB
      '';

      systemd.services.runway = {
        wantedBy = [ "multi-user.target" ];
        after = [
          "docker.service"
          "docker.socket"
        ];
        # The RAID mount is nofail: without this, a missing RAID would start
        # Postgres on an empty directory on /, as a fresh catalogue.
        unitConfig.RequiresMountsFor = [ "/mnt/raidDrive" ];
        path = [ pkgs.docker ];
        # The images' own users: postgres is 999, rustfs 10001.
        preStart = ''
          install -d -m 0755 ${dataDir}
          install -d -m 0700 -o 999 -g 999 ${dataDir}/postgres
          install -d -m 0700 -o 10001 -g 10001 ${dataDir}/rustfs
        '';
        script = ''
          docker compose -f /etc/${dir}/compose.yaml up
        '';
        restartTriggers = [
          config.environment.etc."${dir}/compose.yaml".source
        ];
      };

    };

}
