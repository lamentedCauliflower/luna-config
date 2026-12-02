{ ... }:

{
  flake.nixosModules.navidrome =
    { ... }:
    {
      services.navidrome = {
        enable = true;
        settings = {
          # All interfaces, as the container's published port was: LAN
          # subsonic clients may still point at luna:4533 directly.
          Address = "0.0.0.0";
          DataFolder = "/mnt/raidDrive/navidrome";
          # The container saw this as /music. Navidrome rewrites its default
          # library's path to MusicFolder at startup (StoreMusicFolder), and
          # file paths are stored relative to it, so the DB carries over.
          MusicFolder = "/mnt/raidDrive/media/Music";
          Scanner.Schedule = "@every 1h";
        };
      };

      systemd.services.navidrome.unitConfig.RequiresMountsFor = [ "/mnt/raidDrive" ];

      hostConfig.lanVhosts.services.navidrome.upstream = "127.0.0.1:4533";
    };
}
