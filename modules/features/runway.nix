{ inputs, username, ... }:
{
  # Runway (github.com/lamentedCauliflower/runway): the runway photography
  # catalogue, the Worker that crawls firstVIEW into it, and runway-api, which
  # serves it. The upstream module brings luna's only Postgres (18) and a RustFS
  # on 127.0.0.1:9000; both keep their state on the RAID.
  flake.nixosModules.runway =
    { config, ... }:
    let
      pgDataDir = "/mnt/raidDrive/postgresql/${config.services.postgresql.package.psqlSchema}";
    in
    {
      imports = [ inputs.runway.nixosModules.default ];

      sops.secrets = {
        runwayS3SecretKey = { };
        runwayAdminPassword = { };
      };

      services.runway = {
        worker.enable = true;
        api = {
          enable = true;
          # Public: Renditions are served on runway-site's vhost under this
          # name (features/runway-site.nix), so designers outside the LAN
          # load them. Every other /v1 path stays on the LAN vhost below.
          publicUrl = "https://runway.monkeymeat.xyz";
          # The default, 8081, is ferromancer's.
          adminListen = "127.0.0.1:8082";
        };
        s3.secretAccessKeyFile = config.sops.secrets.runwayS3SecretKey.path;
        admins.${username}.passwordFile = config.sops.secrets.runwayAdminPassword.path;
      };

      # postgresql.service already requires the mount of its dataDir.
      services.postgresql.dataDir = pgDataDir;
      services.rustfs.settings.RUSTFS_VOLUMES = "/mnt/raidDrive/runway/rustfs";
      systemd.tmpfiles.rules = [ "d ${pgDataDir} 0700 postgres postgres -" ];
      systemd.services.rustfs.unitConfig.RequiresMountsFor = [ "/mnt/raidDrive" ];

      # Admin Console has its own sign-in; the remote_ip gate keeps both off the WAN.
      hostConfig.lanVhosts.services = {
        runway.upstream = config.services.runway.api.listen;
        runway-admin.upstream = config.services.runway.api.adminListen;
      };
    };
}
