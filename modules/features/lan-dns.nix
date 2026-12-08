{ self, ... }:
{
  # luna's LAN resolver. Its one job: answer the caddy vhost names
  # (<svc>.luna.monkeymeat.xyz, legacy <svc>.luna.local) with luna's address
  # and forward everything else. luna.monkeymeat.xyz is answered here too:
  # its LAN-only names have no public record at all, and jellyfin's public one
  # would otherwise send LAN clients out to the WAN IP and back through the
  # router.
  flake.nixosModules.lanDns =
    { config, ... }:
    let
      ip = "192.168.0.12";
      vhosts = config.hostConfig.lanVhosts;
    in
    {
      imports = [ self.nixosModules.lanVhosts ];

      services.dnsmasq = {
        enable = true;
        # luna itself keeps resolving through networking.nameservers.
        resolveLocalQueries = false;
        settings = {
          # Name the upstreams rather than read resolv.conf: on a node that takes
          # tailnet DNS it is 100.100.100.100, which forwards the tailnet's
          # queries back here, a loop.
          no-resolv = true;
          server = [
            "1.1.1.1"
            "8.8.8.8"
          ];
          # One address, not the wildcard: libvirt's own dnsmasq holds
          # 192.168.122.1:53 on virbr0. bind-dynamic coexists with it and binds
          # once br0 has its address, so boot order doesn't matter.
          listen-address = ip;
          bind-dynamic = true;
          # Leading dot: the bare domain and every subdomain. `luna.local`
          # itself relies on this (docs/adr/0005).
          address = map (d: "/.${d}/${ip}") [
            vhosts.domain
            vhosts.httpsDomain
          ];
        };
      };

      # luna itself resolves through public DNS, where these names
      # don't exist. /etc/hosts lets luna's own processes reach them anyway,
      # independent of any resolver being up.
      networking.hosts.${ip} = map (s: "${s.subdomain}.${vhosts.httpsDomain}") (
        builtins.attrValues vhosts.services
      );

      # Route every container on this host through it too, so they reach the
      # LAN vhosts. Strict single entry (no fallback): same as the LAN gets.
      virtualisation.docker.daemon.settings.dns = [ ip ];

      # br0 and tailscale0 are trusted already; docker's bridges are not.
      networking.firewall = {
        allowedTCPPorts = [ 53 ];
        allowedUDPPorts = [ 53 ];
      };
    };
}
