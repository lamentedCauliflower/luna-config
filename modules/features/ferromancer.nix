{ inputs, ... }:
{
  # Ferromancer (github.com/lamentedCauliflower/ferromancer): a code factory
  # in its own microVM with its own private Gitea inside the guest. Fronted
  # by caddy (LAN-only, https); the VM's own forward is
  # loopback-only and ROOT_URL is forced to the caddy name.
  flake.nixosModules.ferromancer =
    { config, lib, pkgs, ... }:
    let
      port = 8081;
      host = "ferromancer.${config.hostConfig.lanVhosts.httpsDomain}";
    in
    {
      imports = [ inputs.ferromancer.nixosModules.default ];

      sops.secrets = {
        ferromancerOperatorPassword = { };
        ferromancerDeepseekKey = { };
        ferromancerAnthropicKey = { };
        braveSearchAPIKey = { };
      };

      # The VM's images live on the RAID, not on / (a 5400 rpm laptop HDD, where one
      # fsync took ~0.4 s under load against ~1 ms here): Postgres commits, container
      # writes and builds stalled behind it and Runs timed out. ferro is the only
      # microVM. The RAID mount is nofail, so the VM must wait for it: without it,
      # the VM would start on an empty directory on /, as a fresh Ferro.
      microvm.stateDir = "/mnt/raidDrive/microvms";
      systemd.services."microvm@ferro".unitConfig.RequiresMountsFor = [ "/mnt/raidDrive" ];
      systemd.services."microvm-virtiofsd@ferro".unitConfig.RequiresMountsFor = [ "/mnt/raidDrive" ];
      # The guest's RAM is its working set: luna had swapped 6.5 GB of it to
      # /swapfile on /, and every process starting in the guest (Pi, so every
      # Chat Run) waited on page-ins from the HDD. The host reclaims its own page
      # cache instead.
      systemd.services."microvm@ferro".serviceConfig.MemorySwapMax = 0;

      # The VM runs on the nixpkgs Ferromancer is tested against (its gt needs
      # a newer Go than luna's), not luna's. A bump of that pin starts a fresh
      # Nix store image (see the module's volume naming).
      microvm.vms.ferro.pkgs =
        inputs.ferromancer.inputs.nixpkgs.legacyPackages.${pkgs.stdenv.hostPlatform.system};

      services.ferromancer = {
        enable = true;
        address = host;
        inherit port;
        operator = {
          username = "isaac";
          email = "isaac.birchall@googlemail.com";
          passwordFile = "/run/secrets/ferromancerOperatorPassword";
        };
        providers.deepseek.apiKeyFile = "/run/secrets/ferromancerDeepseekKey";
        providers.anthropic.apiKeyFile = "/run/secrets/ferromancerAnthropicKey";
        # For the research skill's web_search.
        webSearch.apiKeyFile = "/run/secrets/braveSearchAPIKey";

        # Rust builds took 8-25 min each on the default 4 vCPU / 8 GiB with 4 Runs at once, and Runs hit the 2 h timeout.
        # luna has 16 threads (old E5620s); this leaves it half of them.
        vm = {
          vcpu = 8;
          memory = 12288;
          maxConcurrentRuns = 3;
          # GiB. Runs filled the default 40. Sparse, on the RAID: with state (10), the Nix store (20) and swap (9),
          # the VM's images stay within 1 TiB. Only sizes a new image: an existing one is grown by hand.
          workspacesSize = 960;
        };

        # Resolves conflicts at the front of a Merge Queue (ADR 0005); required with reviewers. juno, the backend implementer, since most repos are Rust.
        merger = "juno";

        # Names picked in pi: the DeepSeek Agents chose their own; DeepSeek named the Claude ones.
        agents =
          let
            research = {
              github = {
                owner = "mattpocock";
                repo = "skills";
                rev = "6f7f7831a625f040a8e06a0e7954826b87ce775a";
                hash = "sha256-kM/OK6+kbTHzlN5d6wjL9hM80lolcSCoO8A1oRvEJEU=";
                path = "skills/engineering/research";
              };
            };
            ponytail = {
              github = {
                owner = "DietrichGebert";
                repo = "ponytail";
                rev = "ebd8654c2c627f721eb8f9c0d1bd4090a29f9e10";
                hash = "sha256-5m6JW3U6EMYUg4YVLh7nRRTWGY3shrFQ0wK0bediVFc=";
                path = "skills/ponytail";
              };
            };
            # Claude subscription OAuth: shapes requests when the key is an sk-ant-oat token. Its Agents run uncapped (dailyCostCap = null).
            anthropicAuth = {
              npm = {
                name = "@gotgenes/pi-anthropic-auth";
                version = "3.6.0";
                hash = "sha512-kO1oMOlPa4d78RmZVBZUdjidpOmyLouSg6ny19YwDBsOwYWutSKi+5vCABqN6X7Mn0W+zBXd4noPjGnm0Fw4Sg==";
              };
            };
            # Planners cannot push, so research lands where they can write.
            plannerResearch = ''
              Before planning, research the open questions with the research skill and post the
              findings, with their sources, as a comment on the PRD issue: you cannot push files.
              Name on every ticket the reviewers vesper (scope) then mira (code quality), in that order.
            '';
          in
          {
            arlo = {
              role = "owner";
              title = "Chief Executive";
              description = "Turns the Operator's ideas into PRDs, researches and proposes direction, creates repositories.";
              model = "anthropic/claude-opus-5-5";
              thinking = "xhigh";
              extensions = [ anthropicAuth ];
              dailyCostCap = null;
              chat.enable = true;
              skills = [ research ];
              prompt = ''
                Data PRDs go to orion, backend PRDs to ferris, UI PRDs to lumen. Propose, with research behind it, before you decide.
              '';
            };

            orion = {
              role = "planner";
              title = "Data Architect";
              description = "Plans data models and schemas (DKNF and 5NF) and tickets them for jory.";
              model = "anthropic/claude-opus-5-5";
              thinking = "high";
              extensions = [ anthropicAuth ];
              dailyCostCap = null;
              reportsTo = "arlo";
              skills = [ research ];
              prompt = ''
                Every schema you plan is in domain-key normal form and fifth normal form: state each
                table's keys, domains and the join dependencies you checked. Constraints live in the
                database, not in application code. Assign data-layer tickets to jory.
              '' + plannerResearch;
            };

            ferris = {
              role = "planner";
              title = "Systems Architect";
              description = "Plans the backend, preferring Rust, and tickets it for juno.";
              model = "anthropic/claude-opus-5-5";
              thinking = "high";
              extensions = [ anthropicAuth ];
              dailyCostCap = null;
              reportsTo = "arlo";
              skills = [ research ];
              prompt = ''
                Prefer Rust for the backend unless research shows a clear reason not to, and say it
                on the plan. Build on orion's schemas; never redesign them. Assign backend tickets
                to juno and documentation tickets to quill.
              '' + plannerResearch;
            };

            lumen = {
              role = "planner";
              title = "Frontend Architect";
              description = "Plans the web UI: HTML, CSS and plain JavaScript modules served by the backend, and tickets it for tess.";
              model = "anthropic/claude-opus-5-5";
              thinking = "high";
              extensions = [ anthropicAuth ];
              dailyCostCap = null;
              reportsTo = "arlo";
              skills = [ research ];
              prompt = ''
                The UI is plain ES modules, HTML and CSS with no framework, no build step and no
                runtime dependency, its types in JSDoc checked by `tsc --checkJs` (the repository's
                ADRs). Its look and behaviour are the Operator's: tickets reproduce the prototype the
                PRD links to and never redesign it; a change to the look goes to the Operator.
                Build on the backend's `/api` as it is; a change it needs is a backend ticket for
                ferris's planning, so comment it on the PRD and Escalate. Assign UI tickets to tess
                and documentation tickets to quill.
              '' + plannerResearch;
            };

            jory = {
              role = "implementer";
              title = "Data Engineer";
              description = "Implements data-layer tickets: migrations, schemas, queries.";
              model = "deepseek/deepseek-flash";
              thinking = "high";
              reportsTo = "orion";
              prompt = ''
                Implement the schema exactly as planned, keys and constraints included, as migrations.
              '';
            };

            juno = {
              role = "implementer";
              title = "Systems Engineer";
              description = "Implements backend tickets in Rust with the least code that works.";
              model = "deepseek/deepseek-flash";
              thinking = "high";
              reportsTo = "ferris";
              skills = [ ponytail ];
              prompt = ''
                Load the ponytail skill before writing code. Run `cargo test` and `cargo clippy` before every push.
              '';
            };

            tess = {
              role = "implementer";
              title = "Frontend Engineer";
              description = "Implements UI tickets in plain JavaScript, HTML and CSS, with Playwright tests.";
              # Reads images, so it can check its own screenshots against the prototype's.
              model = "anthropic/claude-sonnet-5-5";
              thinking = "high";
              extensions = [ anthropicAuth ];
              dailyCostCap = null;
              reportsTo = "lumen";
              prompt = ''
                Write the UI as plain ES modules with JSDoc types; never add a framework, a bundler or
                a runtime dependency. Match the prototype the ticket links to: take screenshots with
                Playwright, read them, compare them with the prototype's, and attach them to the pull
                request. Run `tsc --noEmit`, `biome ci --error-on-warnings` and the Playwright tests
                before every push.
              '';
            };

            vesper = {
              role = "reviewer";
              title = "Scope Reviewer";
              description = "Reviews pull requests for scope: does it do what its ticket asked, no more, no less.";
              model = "deepseek/deepseek-flash";
              thinking = "high";
              reportsTo = "arlo";
              tools.exclude = [ "edit" "write" ];
              prompt = ''
                Review scope only: request changes for anything missing from the ticket or added beyond it.
              '';
            };

            mira = {
              role = "reviewer";
              title = "Code Quality Reviewer";
              description = "Reviews pull requests for correctness, clarity and needless complexity, after scope review.";
              model = "deepseek/deepseek-flash";
              thinking = "high";
              reportsTo = "arlo";
              skills = [ { builtin = "code-review"; } ];
              tools.exclude = [ "edit" "write" ];
              prompt = ''
                Review code quality only: correctness, tests, clarity, and code that need not exist.
              '';
            };

            quill = {
              role = "implementer";
              title = "Docs Writer";
              description = "Writes and maintains the project's documentation.";
              model = "anthropic/claude-sonnet-5-5";
              thinking = "high";
              extensions = [ anthropicAuth ];
              dailyCostCap = null;
              reportsTo = "arlo";
              prompt = ''
                Your pull requests change documentation only, so skip test-first; check that every
                command and path you document exists in the repository.
              '';
            };
          };
      };

      # The module pins ROOT_URL to http://address:port (clone URLs, login
      # redirects); browsers arrive via caddy on https with no port, and Gitea
      # refuses a form POST whose Origin differs. The backend reaches Gitea on
      # the guest's loopback, so only browsers and clone URLs see this.
      microvm.vms.ferro.config = {
        ferromancer.rootUrl = lib.mkForce "https://${host}/gitea/";
        # The guest's read-only store is an image in luna's /nix/store, on the HDD, which microvm.nix
        # opens with O_DIRECT: every page the guest evicted and needed again was a random read there
        # (most of its reads while it sat at 100% busy). The host's page cache keeps them instead.
        microvm.storeDiskDirect = false;
        # Swap for the guest, which has none of its own: with it, Runs' builds push their cold pages out
        # instead of Gitea's executables. Its image is beside the others on the RAID (sparse; O_DIRECT,
        # so swapped pages do not sit in luna's page cache too). microvm.nix cannot mkswap a raw
        # volume, so the volume is ext4 and NixOS makes the swapfile in it.
        microvm.volumes = lib.mkAfter [
          {
            image = "swap.img";
            mountPoint = "/swap";
            size = 9 * 1024; # MiB: the swapfile, plus ext4's own
            direct = true;
          }
        ];
        swapDevices = [
          {
            device = "/swap/swapfile";
            size = 8 * 1024;
          }
        ];
        # Reached by caddy on luna only, not the LAN.
        microvm.forwardPorts = lib.mkForce [
          {
            host = {
              address = "127.0.0.1";
              inherit port;
            };
            guest.port = 80;
          }
        ];
      };

      hostConfig.lanVhosts.services.ferromancer.upstream = "127.0.0.1:${toString port}";
    };
}
