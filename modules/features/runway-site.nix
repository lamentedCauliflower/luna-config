{ inputs, ... }:
{
  # runway-site (github.com/lamentedCauliflower/runway-site): the site where
  # designers browse runway's catalogue, Like Images and Save them to Boards.
  # Rides the catalogue in features/runway.nix and adds a `runway_site`
  # database to that module's Postgres; the unit itself is a DynamicUser with
  # no state on disk. Public, sign-up By invitation.
  flake.nixosModules.runwaySite =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.services.runway-site;
    in
    {
      imports = [ inputs.runway-site.nixosModules.default ];

      sops.secrets = {
        # One key, named on both sides: runway issues it to the Client, the
        # site sends it. `runway-api generate-key` format, 43 chars base64url.
        runwaySiteCatalogueKey = { };
        # Password of the runway@monkeymeat.xyz mailbox on Purelymail, which
        # already hosts the domain's mail (MX, SPF, DKIM, DMARC p=reject), so
        # mail sent through it passes alignment and luna runs no mail server.
        runwaySiteSmtpPassword = { };
      };

      services.runway.clients.runway-site.keyFiles = [ config.sops.secrets.runwaySiteCatalogueKey.path ];

      services.runway-site = {
        enable = true;
        # 8080 is runway's Catalogue API, 8081 ferromancer, 8082 runway's Admin Console.
        listen = "127.0.0.1:8083";
        # One public origin for the site and runway's Renditions: the vhost
        # below sends /v1/renditions/* to runway-api.
        publicUrl = config.services.runway.api.publicUrl;
        signUp = "invitation";
        catalogue = {
          url = "http://${config.services.runway.api.listen}";
          # Rendition URLs carry runway's public URL, not the loopback above.
          renditionOrigin = config.services.runway.api.publicUrl;
          keyFile = config.sops.secrets.runwaySiteCatalogueKey.path;
        };
        smtp = {
          host = "smtp.purelymail.com";
          port = 465;
          tls = "implicit";
          user = "runway@monkeymeat.xyz";
          passwordFile = config.sops.secrets.runwaySiteSmtpPassword.path;
          from = "Runway <runway@monkeymeat.xyz>";
        };
      };

      # Internet-facing. Renditions need no key and never change; the rest of
      # runway's /v1 is not routed here. Caddy, on loopback, appends
      # X-Forwarded-For, which the site trusts for its per-IP rate limits.
      services.caddy.virtualHosts.${lib.removePrefix "https://" cfg.publicUrl}.extraConfig = ''
        handle /v1/renditions/* {
          reverse_proxy ${config.services.runway.api.listen}
        }
        handle {
          reverse_proxy ${cfg.listen}
        }
      '';

      # `runway-site-op invite`, `invitees`, `disable-user <email>`, ...: the
      # Operator's commands, as postgres over peer auth against the local
      # database, with the public URL `invite` prints links under.
      environment.systemPackages = [
        (pkgs.writeShellScriptBin "runway-site-op" ''
          exec sudo -u postgres env \
            RUNWAY_SITE_DATABASE_URL='postgres:///runway_site?host=/run/postgresql' \
            RUNWAY_SITE_PUBLIC_URL=${lib.escapeShellArg cfg.publicUrl} \
            ${lib.getExe' cfg.package "runway-site"} "$@"
        '')
      ];
    };
}
