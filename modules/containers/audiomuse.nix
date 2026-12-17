{ ... }:
{
  # AudioMuse AI: sonic analysis behind the Jellyfin plugin of the same name
  # (media-vm.nix). Flask serves the UI and API, the worker analyses tracks it
  # streams from Jellyfin. Everything but Postgres and TZ is set in its Setup
  # Wizard and kept in the database.
  flake.nixosModules.audiomuseContainer =
    { pkgs, config, ... }:
    let
      dir = "stacks/audiomuse";
      composeFile = "/etc/${dir}/compose.yaml";
      dataDir = "/mnt/raidDrive/audiomuse";
      port = 8000;
      jellyfin = "jellyfin.${config.hostConfig.lanVhosts.httpsDomain}";
    in
    {
      virtualisation.docker.enable = true;

      # Postgres reads it only when it initialises an empty data dir: changing
      # it later also needs an ALTER USER inside the database.
      sops.secrets.audiomusePostgresPassword = { };
      sops.templates."audiomuse.env" = {
        content = ''
          POSTGRES_PASSWORD=${config.sops.placeholder.audiomusePostgresPassword}
        '';
        restartUnits = [ "audiomuse.service" ];
      };

      environment.etc."${dir}/compose.yaml".text = /* yaml */ ''
        name: audiomuse

        x-app: &app
          # luna's Xeon E5620 has no AVX at all; the regular image needs AVX2.
          image: ghcr.io/neptunehub/audiomuse-ai:latest-noavx2
          restart: unless-stopped
          depends_on: [postgres]
          env_file: ${config.sops.templates."audiomuse.env".path}
          # Its Jellyfin URL in the Setup Wizard is https://${jellyfin}. luna
          # resolves through public DNS, which answers with the WAN address;
          # this sends it straight to caddy on the host instead.
          extra_hosts:
            - "${jellyfin}:host-gateway"
          environment: &appEnv
            TZ: ${config.time.timeZone}
            POSTGRES_USER: audiomuse
            POSTGRES_DB: audiomusedb
            POSTGRES_HOST: postgres
            POSTGRES_PORT: "5432"
            TEMP_DIR: /app/temp_audio
            # First-boot seed only: the database wins afterwards. A Gated App,
            # so the Shared Login stands in for its own, and the Jellyfin
            # plugin needs no API token.
            AUTH_ENABLED: "false"

        services:
          postgres:
            # Pinned major: a new one can't open the old data dir.
            image: postgres:15-alpine
            restart: unless-stopped
            env_file: ${config.sops.templates."audiomuse.env".path}
            environment:
              TZ: ${config.time.timeZone}
              POSTGRES_USER: audiomuse
              POSTGRES_DB: audiomusedb
            volumes:
              - ${dataDir}/postgres:/var/lib/postgresql/data

          flask:
            <<: *app
            environment:
              <<: *appEnv
              SERVICE_TYPE: flask
            # Loopback only: caddy fronts the UI, and the Media VM's Jellyfin
            # reaches it through SLiRP's gateway, 10.0.2.2.
            ports:
              - "127.0.0.1:${toString port}:8000"
            volumes:
              - temp-flask:/app/temp_audio
              - plugins-flask:/app/plugin/installed

          worker:
            <<: *app
            environment:
              <<: *appEnv
              SERVICE_TYPE: worker
            volumes:
              - temp-worker:/app/temp_audio
              - plugins-worker:/app/plugin/installed
            # luna's RAM is mostly the VMs', which can't swap: past this the
            # worker is killed, not one of them. Raise it if analysis keeps
            # getting OOM-killed.
            deploy:
              resources:
                limits:
                  memory: 4G

        # In docker's data root, which is on the RAID too.
        volumes:
          temp-flask:
          temp-worker:
          plugins-flask:
          plugins-worker:
      '';

      systemd.services.audiomuse = {
        wantedBy = [ "multi-user.target" ];
        after = [
          "docker.service"
          "docker.socket"
        ];
        unitConfig.RequiresMountsFor = [ "/mnt/raidDrive" ];
        path = [ pkgs.docker ];
        script = "docker compose -f ${composeFile} up --remove-orphans";
        preStop = "docker compose -f ${composeFile} down";
        serviceConfig.Restart = "always";
        restartTriggers = [ config.environment.etc."${dir}/compose.yaml".source ];
      };

      hostConfig.lanVhosts.services.audiomuse = {
        upstream = "127.0.0.1:${toString port}";
        sharedLogin = true;
      };
    };
}
