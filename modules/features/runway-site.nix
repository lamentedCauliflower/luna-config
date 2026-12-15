{ inputs, ... }:
{
  # runway-site (github.com/lamentedCauliflower/runway-site): the site where
  # designers browse runway's catalogue, Like Images and Save them to Boards.
  # Rides the catalogue in features/runway.nix and adds a `runway_site`
  # database to that module's Postgres; the unit itself is a DynamicUser with
  # no state on disk.
  flake.nixosModules.runwaySite =
    { config, ... }:
    let
      inherit (config.hostConfig.lanVhosts) httpsDomain;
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
        publicUrl = "https://runway-site.${httpsDomain}";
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

      # LAN and tailnet only; the site has its own accounts, so no Shared Login.
      hostConfig.lanVhosts.services.runway-site.upstream = config.services.runway-site.listen;
    };
}
