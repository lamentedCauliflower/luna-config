{ inputs, ... }:
{
  # The Media VM (CONTEXT.md): Jellyfin, the arrs, Prowlarr, the download
  # clients and the request apps in one NixOS microVM. Everything it
  # sends to the internet leaves through a Mullvad exit node, and nixflix
  # declares how its apps reach each other. Why: docs/adr/0010.
  flake.nixosModules.mediaVm =
    { config, lib, ... }:
    let
      name = "media";
      lan = config.hostConfig.lanVhosts;
      hostConfig = config;

      # The guest port, forwarded from the same port on luna's 127.0.0.1.
      ports = {
        sonarr = 8989;
        radarr = 7878;
        lidarr = 8686;
        prowlarr = 9696;
        qbittorrent = 8282;
        slskd = 5030;
        cleanuparr = 11011;
        seerr = 5055;
        jellyfin = 8096;
      };
      # Gated Apps: their own login is off, the Shared Login stands in for it.
      gated = [
        "sonarr"
        "radarr"
        "lidarr"
        "prowlarr"
        "qbittorrent"
        "slskd"
        "cleanuparr"
      ];
      # Ungated Apps keep their own login. Jellyfin is public instead.
      ungated = [ "seerr" ];

      # Host sops secret for each guest credential. They reach the guest over
      # fw_cfg as systemd system credentials (as in docs/adr/0009), so they
      # never enter its store image. Every consumer reads them as root.
      credentials = {
        arr-api-key = "arrStackApiKey";
        tailscale-auth-key = "arrTailscaleAuthKey";
        jellyfin-api-key = "mediaJellyfinApiKey";
        jellyfin-password = "mediaJellyfinPassword";
        seerr-api-key = "mediaSeerrApiKey";
        slskd-password = "mediaSlskdPassword";
        slskd-api-key = "mediaSlskdApiKey";
        soulseek-username = "soulseekUsername";
        soulseek-password = "soulseekPassword";
      };
      secret = credential: { _secret = "/run/credentials/@system/${credential}"; };

      # The Mullvad node the guest prefers. Picked by name from the netmap
      # (tailscale-exit-node below), never by a pinned tailnet IP: Tailscale
      # renumbers them, and a stale IP is no exit node at all.
      exitNode = "nl-ams-wg-201";

      # The owner the linuxserver images (PUID/PGID 1000) wrote the library
      # and downloads with, so no chown: every app that writes them runs as it.
      mediaUid = 1000;

      media = "/data/media";
      downloads = "/data/downloads";
    in
    {
      imports = [ inputs.microvm.nixosModules.host ];

      sops.secrets = lib.mapAttrs' (
        _: secret:
        lib.nameValuePair secret {
          # qemu reads them at start, as the microvm user.
          owner = "microvm";
          restartUnits = [ "microvm@${name}.service" ];
        }
      ) credentials;

      # Same value ferromancer.nix sets: images on the RAID, never on /.
      microvm.stateDir = "/mnt/raidDrive/microvms";
      systemd.services."microvm@${name}" = {
        unitConfig.RequiresMountsFor = [ "/mnt/raidDrive" ];
        serviceConfig.MemorySwapMax = 0;
      };
      systemd.services."microvm-virtiofsd@${name}".unitConfig.RequiresMountsFor = [ "/mnt/raidDrive" ];

      microvm.vms.${name}.config =
        { pkgs, config, ... }:
        {
          imports = [ inputs.nixflix.nixosModules.default ];

          system.stateVersion = "25.11";
          networking.hostName = name;

          microvm = {
            # Jellyfin transcodes on the CPU: luna has no GPU.
            vcpu = 8;
            mem = 6144;
            # Idle guest memory goes back to luna: mem is a ceiling.
            balloon = true;

            shares = [
              {
                proto = "virtiofs";
                tag = "media";
                source = "/mnt/raidDrive/media";
                mountPoint = media;
              }
              {
                proto = "virtiofs";
                tag = "downloads";
                source = "/mnt/raidDrive/downloads";
                mountPoint = downloads;
              }
              # The guest's journal, kept across restarts and readable on luna:
              # journalctl -D /mnt/raidDrive/microvms/media/journal
              {
                proto = "virtiofs";
                tag = "journal";
                source = "journal";
                mountPoint = "/var/log/journal";
              }
            ];
            # Every app's database, on its own block device: SQLite over
            # virtiofs is the risky case. Sparse, so 64 GiB is a ceiling.
            volumes = [
              {
                image = "var-lib.img";
                mountPoint = "/var/lib";
                size = 64 * 1024;
              }
            ];

            credentialFiles = lib.mapAttrs (_: s: hostConfig.sops.secrets.${s}.path) credentials;

            # SLiRP: the guest is on no network but its own, and its only way
            # in is these forwards on luna's loopback. caddy is the one door,
            # which is what lets the Gated Apps run without their own login.
            interfaces = [
              {
                type = "user";
                id = "media";
                mac = "02:00:00:00:0d:01";
              }
            ];
            forwardPorts = lib.mapAttrsToList (_: port: {
              from = "host";
              host = {
                address = "127.0.0.1";
                inherit port;
              };
              guest.port = port;
            }) ports;
          };

          networking.firewall.allowedTCPPorts = builtins.attrValues ports;

          # Out through Mullvad, the way the arr stack's sidecar and the vpn
          # netns did it, but for the whole guest. --exit-node-allow-lan-access
          # keeps SLiRP's own subnet (caddy's forwards) off the tunnel;
          # shields-up keeps tailnet peers from reaching the apps around caddy.
          services.tailscale = {
            enable = true;
            authKeyFile = "/run/credentials/@system/tailscale-auth-key";
            # Login can't name the exit node (no netmap yet); tailscale-exit-node
            # picks it once logged in. --reset lets a re-login drop a stale one.
            extraUpFlags = [
              "--reset"
              "--hostname=luna-media"
              "--accept-dns=false"
              "--shields-up"
            ];
          };
          # Resolved through the tunnel. SLiRP's resolver would ask luna's,
          # outside it.
          networking.nameservers = [ "1.1.1.1" ];
          systemd.network.networks."99-ethernet-default-dhcp".dhcpV4Config.UseDNS = false;

          # Fail closed: until the exit node carries it, nothing but tailscaled's
          # own underlay leaves the guest. Same rules as the old vpn netns.
          networking.nftables.enable = true;
          networking.nftables.tables.killswitch = {
            family = "inet";
            content = ''
              chain output {
                type filter hook output priority 0; policy drop;
                oifname "lo" accept
                oifname "tailscale0" accept
                # tailscaled's bypass mark: control, DERP, WireGuard to the exit node.
                meta mark & 0x00ff0000 == 0x00080000 accept
                # SLiRP's subnet: replies to caddy's forwards.
                ip daddr 10.0.2.0/24 accept
              }
            '';
          };

          users.users.media = {
            uid = mediaUid;
            group = "media";
            isSystemUser = true;
            # nixflix points each app's user at its own data dir; they share one.
            home = lib.mkForce "/var/empty";
          };
          users.groups.media.gid = lib.mkForce mediaUid;

          nixflix =
            let
              arr = {
                enable = true;
                config = {
                  apiKey = secret "arr-api-key";
                  hostConfig = {
                    bindAddress = "0.0.0.0";
                    authenticationMethod = "external";
                    username = null;
                    password = null;
                  };
                };
              };
              writer = {
                user = "media";
                group = "media";
              };
            in
            {
              enable = true;
              mediaDir = media;
              downloadsDir = downloads;

              sonarr = arr // writer // { mediaDirs = [ "${media}/Shows" "${media}/Anime" ]; };
              radarr = arr // writer // { mediaDirs = [ "${media}/Movies" ]; };
              lidarr = arr // writer // { mediaDirs = [ "${media}/Music" ]; };
              prowlarr = arr;
              flaresolverr.enable = true;

              # The Unique Singles plugin's Connect entry. Declared, because
              # lidarr-notifications deletes every entry the flake does not.
              notif.extraNotifications = [
                {
                  name = "Unique Singles";
                  implementationName = "Unique Singles";
                  lidarr = {
                    enable = true;
                    onReleaseImport = true;
                    onUpgrade = true;
                  };
                }
              ];

              # nixflix also adds it to the arrs and Prowlarr as their download client.
              torrentClients.qbittorrent = writer // {
                enable = true;
                webuiPort = ports.qbittorrent;
                serverConfig = {
                  LegalNotice.Accepted = true;
                  # No cap on active torrents, connections or upload slots.
                  BitTorrent.Session = {
                    QueueingSystemEnabled = false;
                    MaxConnections = -1;
                    MaxConnectionsPerTorrent = -1;
                    MaxUploads = -1;
                    MaxUploadsPerTorrent = -1;
                  };
                  # A Gated App: no login for caddy (through SLiRP's subnet) or
                  # for the arrs (on loopback).
                  Preferences.WebUI = {
                    Address = "*";
                    LocalHostAuth = false;
                    AuthSubnetWhitelistEnabled = true;
                    AuthSubnetWhitelist = "10.0.2.0/24";
                  };
                };
              };

              slskd = writer // {
                enable = true;
                # nixflix's own WireGuard VPN; the whole guest is on Mullvad instead.
                vpn.enable = false;
                username = "isaac";
                password = secret "slskd-password";
                apiKey = secret "slskd-api-key";
                settings = {
                  web.ip_address = "0.0.0.0";
                  web.authentication.disabled = true;
                  # Lidarr's Slskd plugin deletes imported downloads through
                  # slskd's API.
                  remote_file_management = true;
                  # slskd applies the mode to folders too: they need x bits.
                  transfers.download.destination.permissions.mode = "775";
                  soulseek = {
                    username = secret "soulseek-username";
                    password = secret "soulseek-password";
                  };
                };
              };

              seerr = {
                enable = true;
                apiKey = secret "seerr-api-key";
                bindAddress = "0.0.0.0";
              };

              jellyfin = {
                enable = true;
                apiKey = secret "jellyfin-api-key";
                # Transcodes go here, not to the tmpfs root.
                cacheDir = "/var/lib/jellyfin-cache";
                # caddy arrives through SLiRP's gateway, at the guest's own
                # address: nixflix's default binds 127.0.0.1 only, which
                # SLiRP's forward can't reach. Empty binds every address.
                network.knownProxies = [ "10.0.2.2" ];
                network.localNetworkAddresses = [ ];
                users.isaac = {
                  password = secret "jellyfin-password";
                  policy.isAdministrator = true;
                };
                # Anime as its own library, not folded into Shows.
                libraries.Shows.paths = lib.mkForce [ "${media}/Shows" ];
                libraries.Anime = {
                  collectionType = "tvshows";
                  paths = [ "${media}/Anime" ];
                };
                # Its backend is containers/audiomuse.nix on luna's 127.0.0.1,
                # which SLiRP's gateway address reaches. Only BackendUrl is
                # declared; the rest of its settings stay the UI's.
                plugins."AudioMuse AI" = {
                  enable = true;
                  config.BackendUrl = "http://10.0.2.2:8000";
                };
              };
            };

          # nixflix's API sync deletes whatever the flake does not declare. These
          # areas belong to the apps' UIs instead (docs/adr/0010), so their sync
          # units are off. jellyfin-system stays: jellyfin-plugins, and
          # through it the users and libraries, require it.
          systemd.services = lib.genAttrs [
            "prowlarr-indexers"
            "sonarr-delayprofiles"
            "radarr-delayprofiles"
            "lidarr-delayprofiles"
            "sonarr-mediamanagement"
            "radarr-mediamanagement"
            "lidarr-mediamanagement"
            "sonarr-metadata"
            "radarr-metadata"
            "lidarr-metadata"
            "lidarr-qualityprofiles"
            "lidarr-metadataprofiles"
            "lidarr-metadataprovider"
            "lidarr-naming"
            # Lidarr's clients include the Slskd plugin's, which downloadarr
            # can't declare: its clients go to every arr, and only Lidarr has it.
            "lidarr-downloadclients"
            "jellyfin-metadata"
            "jellyfin-branding"
            "prowlarr-notifications"
            "seerr-network"
            "seerr-metadata"
          ] (_: { enable = lib.mkForce false; }) // {
            jellyfin.environment.JELLYFIN_PublishedServerUrl = "https://jellyfin.${lan.httpsDomain}";

            # qBittorrent killed uncleanly (the guest not shut down) leaves its
            # config/lockfile behind, naming its PID and no boot id. Next boot
            # that PID is some other process, which the unit's sandbox hides,
            # so qBittorrent takes it for a running instance and exits before
            # its WebUI starts. systemd runs one at most: the lock guards nothing.
            qbittorrent.preStart = lib.mkBefore ''
              rm -f ${config.services.qbittorrent.profileDir}/qBittorrent/config/lockfile
            '';

            # Lidarr plugins, pinned here instead of installed from System >
            # Plugins: Lidarr loads <dataDir>/plugins/<owner>/<repo>/
            # Lidarr.Plugin.*.dll at start. net8.0 builds, Lidarr's runtime.
            # To bump one: new URL, hash = "", build, paste the hash printed.
            # Linked by Lidarr itself (as media), not tmpfiles: root-owned dirs
            # under its media-owned dataDir are an unsafe path transition, which
            # fails nixflix-setup-dirs and with it every nixflix app.
            lidarr.preStart = lib.concatStrings (
              lib.mapAttrsToList
                (repo: src: ''
                  mkdir -p ${config.nixflix.lidarr.dataDir}/plugins/${dirOf repo}
                  ln -sfn ${src} ${config.nixflix.lidarr.dataDir}/plugins/${repo}
                '')
                {
                  "jtstothard/lidarr-plugin-uniquesingles" = pkgs.fetchzip {
                    url = "https://github.com/jtstothard/lidarr-plugin-uniquesingles/releases/download/1.0.2.200/Lidarr.Plugin.UniqueSingles.net8.0.zip";
                    stripRoot = false;
                    hash = "sha256-6OKeaPDX68WiNlL4vJBl9c4BXzuGRfqbt9d3CJtGUKo=";
                  };
                  # Its indexer, download client and delay profile protocol
                  # are set in Lidarr's UI.
                  "allquiet-hub/Lidarr.Plugin.Slskd" = pkgs.fetchzip {
                    url = "https://github.com/allquiet-hub/Lidarr.Plugin.Slskd/releases/download/v1.1.7.0/Lidarr.Plugin.Slskd.net8.0.zip";
                    stripRoot = false;
                    hash = "sha256-NBqMBsoborbads22+54O14UMgKDRLjBG0YGnN1mhXLQ=";
                  };
                }
            );

            # Picks the exit node from the netmap on every tailscaled start:
            # ${exitNode}, else its city, else its country, else any Mullvad
            # node. Only ever a *.mullvad.ts.net node, so it can't route the
            # guest out through luna or another device. Retries (backing off to
            # 5 min) while the netmap has no Mullvad node: tailscaled reports
            # Running before its peers arrive, and luna-media may not have
            # Mullvad access. The kill switch holds traffic meanwhile.
            tailscale-exit-node = {
              description = "Point tailscaled at a Mullvad exit node";
              after = [
                "tailscaled.service"
                "tailscaled-autoconnect.service"
              ];
              wants = [ "tailscaled.service" ];
              wantedBy = [ "tailscaled.service" ];
              path = [
                pkgs.tailscale
                pkgs.jq
              ];
              serviceConfig = {
                Type = "oneshot";
                Restart = "on-failure";
                RestartSec = 5;
                RestartSteps = 6;
                RestartMaxDelaySec = 300;
              };
              unitConfig.StartLimitIntervalSec = 0;
              script =
                let
                  parts = lib.splitString "-" exitNode;
                in
                ''
                  st=$(tailscale status --json)
                  pick=$(jq -r \
                    --arg want "${exitNode}.mullvad.ts.net." \
                    --arg city "${lib.concatStringsSep "-" (lib.take 2 parts)}-" \
                    --arg country "${builtins.head parts}-" '
                      [(.Peer // {})[]
                        | select(.ExitNodeOption == true and ((.DNSName // "") | endswith(".mullvad.ts.net.")))]
                      | sort_by(-(.Location.Priority // 0)) as $m
                      | [$m[] | select(.DNSName == $want)]
                        + [$m[] | select(.DNSName | startswith($city))]
                        + [$m[] | select(.DNSName | startswith($country))]
                        + $m
                      | (first // empty)
                      | "\(.TailscaleIPs[0]) \(.DNSName)"' <<<"$st")
                  if [ -z "$pick" ]; then
                    jq -r '"no Mullvad exit node in the netmap (\((.Peer // {}) | length) peers, \([(.Peer // {})[] | select((.DNSName // "") | endswith(".mullvad.ts.net."))] | length) Mullvad)"' <<<"$st" >&2
                    exit 1
                  fi
                  tailscale set --exit-node="''${pick%% *}" --exit-node-allow-lan-access
                  echo "exit node: ''${pick#* } (''${pick%% *})"
                '';
            };

            # Once per boot, logs whether traffic actually leaves through the
            # exit node: there is no shell in the guest, and this is what you'd
            # type into one. Read it on luna with
            # journalctl -D /mnt/raidDrive/microvms/media/journal -b -u tailscale-egress-check
            tailscale-egress-check = {
              description = "Log whether traffic leaves through the exit node";
              after = [ "tailscale-exit-node.service" ];
              wantedBy = [ "tailscale-exit-node.service" ];
              path = [
                pkgs.tailscale
                pkgs.jq
                pkgs.iproute2
                pkgs.iputils
                pkgs.curl
              ];
              serviceConfig.Type = "oneshot";
              script = ''
                sleep 15
                echo "== netcheck"; tailscale netcheck 2>&1 | head -12 || true
                st=$(tailscale status --json)
                echo "== exit node status"; jq -c '.ExitNodeStatus' <<<"$st" || true
                echo "== exit node peer"
                jq -c '(.ExitNodeStatus.TailscaleIPs[0] // "" | split("/")[0]) as $ip
                  | (.Peer // {})[] | select(.TailscaleIPs[0] == $ip)
                  | {DNSName, Online, CurAddr, Relay, RxBytes, TxBytes, LastHandshake}' <<<"$st" || true
                echo "== ip rule"; ip rule || true
                echo "== table 52"; ip route show table 52 | grep -v '^100\.' | head || true
                echo "== ping 1.1.1.1"; ping -c 2 -W 3 1.1.1.1 2>&1 | tail -2 || true
                echo "== https 1.1.1.1"; curl -sS -m 10 https://1.1.1.1/cdn-cgi/trace 2>&1 | grep -E '^(ip|loc|warp)=|curl' || true
              '';
            };

            # No NixOS module for it. Its links to qBittorrent and the arrs,
            # and its own login, are set in its UI.
            cleanuparr = {
              wantedBy = [ "multi-user.target" ];
              after = [ "network.target" ];
              environment = {
                CLEANUPARR_CONFIG_PATH = "/var/lib/cleanuparr";
                PORT = toString ports.cleanuparr;
              };
              serviceConfig = {
                ExecStart = lib.getExe pkgs.cleanuparr;
                User = "media";
                Group = "media";
                StateDirectory = "cleanuparr";
                Restart = "on-failure";
              };
            };
          };

          # nixflix makes the library roots root:media; luna's Samba and NFS
          # users write there as uid 1000, so keep that owner.
          systemd.tmpfiles.settings =
            let
              own = path: { ${path}.d.user = lib.mkForce "media"; };
            in
            {
              "10-nixflix" = own media // own downloads;
              "10-sonarr" = own "${media}/Shows" // own "${media}/Anime";
              "10-radarr" = own "${media}/Movies";
              "10-lidarr" = own "${media}/Music";
            };
        };

      hostConfig.lanVhosts.services =
        lib.genAttrs gated (svc: {
          upstream = "127.0.0.1:${toString ports.${svc}}";
          sharedLogin = true;
          # The name slskd always had here.
          subdomain = lib.mkIf (svc == "slskd") "soulseek";
        })
        // lib.genAttrs ungated (svc: {
          upstream = "127.0.0.1:${toString ports.${svc}}";
        });

      # Public on purpose, so not a lanVhost. Its Cloudflare record is DNS-only
      # at the WAN IP and caddy gets the cert over the forwarded 80/443, like
      # homeassistant.monkeymeat.xyz. Proxying it through Cloudflare would break
      # TLS (the free edge cert covers one subdomain level, not jellyfin.luna)
      # and Cloudflare's terms bar serving video through their proxy anyway.
      services.caddy.virtualHosts = {
        "jellyfin.${lan.httpsDomain}".extraConfig = "reverse_proxy 127.0.0.1:${toString ports.jellyfin}";
        "http://jellyfin.${lan.domain}".extraConfig = "redir https://jellyfin.${lan.httpsDomain}{uri} 308";
      };
    };
}
