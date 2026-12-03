{ inputs, ... }:

{
  # Runway (gitea.luna.monkeymeat.xyz/isaac/runway, a mirror of ferro/runway
  # on Ferromancer): the Worker crawls firstVIEW into a Postgres catalogue and
  # stores the Renditions in RustFS (S3); runway-api serves that catalogue as
  # the Catalogue API and the Admin Console. The repo's own docker-compose.yml
  # carries test defaults; this is its production shape (README, "Production
  # settings"): oldest Season first, real secrets, a Storage Budget. Only the
  # api publishes ports, on loopback for caddy; the rest stay on the compose
  # network.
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
      # Not upstream's 8080/8081: ferromancer holds 8081 on luna.
      apiPort = 18080;
      adminPort = 18081;
      apiHost = "runway.${config.hostConfig.lanVhosts.httpsDomain}";
      # The Dockerfile's `cargo clean -p` only cleans the dev profile, and the
      # store's mtime-1 sources look older than its stub build, so the release
      # build kept the stub `fn main() {}` binaries: both services exited 0 at
      # once. --replace-fail: this fails the build once upstream fixes it.
      src = pkgs.applyPatches {
        name = "runway-source";
        src = inputs.runway;
        postPatch = ''
          substituteInPlace Dockerfile --replace-fail 'cargo clean -p' 'cargo clean --release -p'
        '';
      };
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
            build: ${src}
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

          api:
            # The Worker's image with runway-api as entrypoint. Starts and
            # upgrades with the Worker in the same `up` (README, "Upgrading the
            # deployed stack": the first release with it must not start alone).
            build: ${src}
            image: runway-api:local
            pull_policy: build
            restart: always
            entrypoint: ["/usr/local/bin/runway-api"]
            depends_on:
              - postgres
              - rustfs
            env_file:
              - ${db}
              - ${s3}
            ports:
              - "127.0.0.1:${toString apiPort}:8080"
              - "127.0.0.1:${toString adminPort}:8081"
            environment:
              - RUNWAY_S3_ENDPOINT=http://rustfs:9000
              - RUNWAY_S3_ACCESS_KEY_ID=runway
              # 0.0.0.0 inside the container so the published ports reach it.
              - RUNWAY_API_LISTEN=0.0.0.0:8080
              - RUNWAY_ADMIN_LISTEN=0.0.0.0:8081
              # Clients load Renditions from URLs built on this.
              - RUNWAY_API_PUBLIC_URL=https://${apiHost}
      '';

      # Both LAN-only. Caddy sets X-Forwarded-Proto (the Console's Secure
      # cookie) and passes Sec-Fetch-Site through, as the README asks.
      hostConfig.lanVhosts.services = {
        runway.upstream = "127.0.0.1:${toString apiPort}";
        runway-admin.upstream = "127.0.0.1:${toString adminPort}";
      };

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
