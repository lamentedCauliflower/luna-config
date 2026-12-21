{ username, ... }:
{
  flake.nixosModules.loopforgeContainer =
    { pkgs, ... }:
    let
      # Upstream's own compose.yaml, run as is: it pins the matching image tag
      # and ships the schema/seed SQL the installer replays. Bump the tag and
      # hash together.
      src = pkgs.fetchFromGitHub {
        owner = "Tencent";
        repo = "LoopForge";
        tag = "v0.4.6";
        hash = "sha256-TBOVin87OevqCVG86IeUDGH4YGzr1jzdP8fLfQNOBPM=";
      };

      port = 8090;
      url = "http://127.0.0.1:${toString port}";

      # Docker sandboxes bind workspace paths through the host daemon, so the
      # platform sees this dir at the same absolute path. Changing it orphans
      # every workspace.
      dataDir = "/var/lib/loopforge";

      # Generated once by preStart, never by Nix. Losing it locks the platform
      # out of its own database (the mysql volume keeps the old password).
      envFile = "${dataDir}/.env";

      runnerHome = "/home/${username}/.agentflow-runner";
    in
    {
      virtualisation.docker.enable = true;

      # Workspace sandboxes reach the runner's per-turn gateway (approval hook,
      # MCP) at host.docker.internal:<random port>. The firewall drops that by
      # default, and every tool call then fails after 120 s with "平台网关长时间
      # 不可用". Sandboxes can now reach every 0.0.0.0 listener on cleo, but not
      # loopback-only ones like the platform itself.
      networking.firewall.trustedInterfaces = [ "docker0" ];

      systemd.tmpfiles.rules = [ "d ${dataDir} 0700 root root -" ];

      # Platform (web UI + API) and its MySQL. The docker socket is mounted, as
      # upstream requires for its sandboxes: anyone with a LoopForge account
      # can run code as root here, so it stays on loopback.
      systemd.services.loopforge = {
        wantedBy = [ "multi-user.target" ];
        after = [
          "docker.service"
          "docker.socket"
        ];
        path = [
          pkgs.docker
          pkgs.openssl
          pkgs.curl
          # install-schema-extensions.sh
          pkgs.bash
          pkgs.python3
        ];

        # Read by every compose call below, including the ones upstream's
        # schema script makes on its own.
        environment = {
          COMPOSE_PROFILES = "platform";
          LOOPFORGE_BIND = "127.0.0.1";
          AGENTFLOW_HTTP_PORT = toString port;
          LOOPFORGE_DATA_DIR = dataDir;
        };

        # The same secrets upstream's configure.sh generates.
        preStart = ''
          [ -s ${envFile} ] && exit 0
          umask 077
          cat > ${envFile}.tmp <<EOF
          LOOPFORGE_DB_PASSWORD=$(openssl rand -hex 24)
          LOOPFORGE_DB_ROOT_PASSWORD=$(openssl rand -hex 24)
          AGENTFLOW_SESSION_SECRET=$(openssl rand -hex 32)
          AGENTFLOW_PROJECT_CREDENTIAL_KEY=$(openssl rand -base64 32)
          AGENTFLOW_CREDENTIAL_KEYS=k$(date +%Y%m):$(openssl rand -base64 32)
          EOF
          mv ${envFile}.tmp ${envFile}
        '';

        script = "docker compose -f ${src}/compose.yaml up --remove-orphans";
        preStop = "docker compose -f ${src}/compose.yaml down";

        # Starter LOOPs and the columns gorm cannot create. Idempotent; upstream
        # replays it after every upgrade too.
        postStart = ''
          for _ in $(seq 300); do
            curl -fsS -o /dev/null '${url}/api/health?ready=1' && break
            sleep 2
          done
          bash ${src}/scripts/install-schema-extensions.sh
        '';

        serviceConfig = {
          # "-": the file only exists once preStart has run. systemd re-reads
          # it for each later command.
          EnvironmentFile = "-${envFile}";
          Restart = "always";
          # First start pulls the images and waits for the health check.
          TimeoutStartSec = "20min";
        };
      };

      # Executes LOOPs and conversations as ${username}, so Claude Code runs on
      # ${username}'s own `claude` login (subscription), which the platform
      # container can't use: it only takes an API key.
      #
      # DeepSeek Harness is API-key only, so it has no reason to be here: it is
      # bundled in the platform image and runs there. Don't add it to this
      # PATH: npm's dsh answers --version under nixpkgs node (22 and 24) but
      # dies at boot (its addon patches node internals), so the runner would
      # advertise it and then fail every task.
      #
      # Bind once: Settings -> Execution machines -> connect a new machine, then
      #   mkdir -p ${runnerHome}
      #   echo AGENTFLOW_RUNNER_BOOTSTRAP_TOKEN=bind-... > ${runnerHome}/.env
      #   sudo systemctl start loopforge-runner
      # and set Claude Code to the machine's local login on its card.
      systemd.services.loopforge-runner = {
        wantedBy = [ "multi-user.target" ];
        requires = [ "loopforge.service" ];
        after = [ "loopforge.service" ];
        # Skipped, not crash-looping, until bound.
        unitConfig.ConditionPathExists = [
          "|${runnerHome}/state.json"
          "|${runnerHome}/.env"
        ];
        path = [
          pkgs.docker
          pkgs.git
          pkgs.bash
          pkgs.curl
          # Workspaces run in bwrap; without it every workspace_open fails
          # with 'exec: "bwrap": executable file not found in $PATH'.
          pkgs.bubblewrap
          "/home/${username}/.nix-profile" # claude
          # Everything in systemPackages, for sandboxes. A PATH set in
          # LoopForge's sandbox settings replaces this one rather than
          # extending it, and the store paths above change on every rebuild.
          "/run/current-system/sw"
        ];

        # Always the build the platform bundles; the runner self-updates from
        # the same place.
        preStart = ''
          curl -fsSL -o agentflow-runner '${url}/runners/agentflow-runner?os=linux&arch=amd64'
          chmod 755 agentflow-runner
        '';
        script = "exec ./agentflow-runner -server ${url}";

        serviceConfig = {
          User = username;
          # The runner reads its bootstrap token from .env here.
          WorkingDirectory = runnerHome;
          Restart = "always";
          RestartSec = 10;
        };
      };
    };
}
