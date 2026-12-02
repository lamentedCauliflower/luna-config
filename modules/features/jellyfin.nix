{ ... }:

{
  flake.nixosModules.jellyfin =
    { config, ... }:
    let
      lan = config.hostConfig.lanVhosts;
      host = "jellyfin.${lan.httpsDomain}";
    in
    {
      services.jellyfin = {
        enable = true;
        # Same layout the container's /config had: the data dir, with config/
        # and log/ inside it. The module gates the unit on these mounts.
        dataDir = "/mnt/raidDrive/jellyfin";
        cacheDir = "/mnt/raidDrive/jellyfin/cache";
      };

      systemd.services.jellyfin = {
        environment.JELLYFIN_PublishedServerUrl = "https://${host}";
        # Library paths in Jellyfin's DB (and its .mblink files) are the
        # container's /media/...; keep them valid rather than rescan everything.
        serviceConfig.BindReadOnlyPaths = [ "/mnt/raidDrive/media:/media" ];
      };

      # Public on purpose, so not a lanVhost. Its Cloudflare record is DNS-only
      # at the WAN IP and caddy gets the cert over the forwarded 80/443, like
      # homeassistant.monkeymeat.xyz. Proxying it through Cloudflare would break
      # TLS (the free edge cert covers one subdomain level, not jellyfin.luna)
      # and Cloudflare's terms bar serving video through their proxy anyway.
      services.caddy.virtualHosts = {
        ${host}.extraConfig = "reverse_proxy 127.0.0.1:8096";
        "http://jellyfin.${lan.domain}".extraConfig = "redir https://${host}{uri} 308";
      };
    };
}
