{ ... }:
{
  # Shared shape for every caddy vhost that is meant to stay on the LAN.
  #
  # Caddy matches a vhost on hostname alone. lunaServer forwards 80/443 from
  # the WAN (homeassistant.monkeymeat.xyz holds a real Let's Encrypt cert, so
  # inbound ACME validation reaches it), and this repo is public, so every
  # service name here is already known to anyone who reads it. Declaring a
  # bare `services.caddy.virtualHosts."sonarr.luna.monkeymeat.xyz"` therefore publishes
  # Sonarr to the internet to anyone willing to send that Host header at the
  # WAN IP. The remote_ip gate below is what makes these LAN-only in fact and
  # not merely by naming convention.
  flake.nixosModules.lanVhosts = {
    # Imported from more than one place: nixosModules.caddy pulls it in on
    # lunaServer, nixosModules.syncthing on the desktops that run no caddy. An
    # explicit key is what makes that idempotent — without one the module
    # system keys an anonymous function module by its import site, sees two
    # distinct modules, and fails with "hostConfig.lanVhosts.services is
    # already declared".
    key = "luna-config/lan-vhosts";

    imports = [
      (
        {
          config,
          lib,
          dnsName,
          ...
        }:
        let
          cfg = config.hostConfig.lanVhosts;
        in
        {
          options.hostConfig.lanVhosts = {
            domain = lib.mkOption {
              type = lib.types.str;
              default = "${dnsName}.local";
              description = ''
                Legacy suffix, kept only as plain-http redirects to `httpsDomain`
                so old bookmarks and clients still land. RFC 6762 reserves
                `.local` for mDNS, so no public CA will ever issue for it.
              '';
            };

            httpsDomain = lib.mkOption {
              type = lib.types.str;
              default = "${dnsName}.monkeymeat.xyz";
              description = ''
                Real-zone suffix every LAN vhost is served on. The names get no
                public DNS record — luna's dnsmasq (lan-dns.nix) answers them for the LAN and the
                tailnet — so Let's Encrypt can't reach them for an HTTP challenge.
                One wildcard cert, issued over Cloudflare DNS-01 by
                nixosModules.caddy, covers them all.
              '';
            };

            allowedRanges = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [
                "127.0.0.1/8"
                "::1/128"
                "192.168.0.0/24"
                "172.16.0.0/12"
                "100.64.0.0/10"
                "fd7a:115c:a1e0::/48"
              ];
              description = ''
                Source ranges allowed to reach a LAN vhost; everything else gets a
                403. Covers loopback, the LAN itself, docker's bridge networks
                (containers resolve these names through luna's dnsmasq and so arrive from
                172.16/12, not from loopback) and the tailnet's addresses, v4 and v6.
              '';
            };

            services = lib.mkOption {
              default = { };
              description = "LAN-only reverse proxies fronted by caddy.";
              type = lib.types.attrsOf (
                lib.types.submodule (
                  { name, ... }:
                  {
                    options = {
                      subdomain = lib.mkOption {
                        type = lib.types.str;
                        default = name;
                        description = "Label in front of `httpsDomain`; defaults to the attribute name.";
                      };

                      upstream = lib.mkOption {
                        type = lib.types.str;
                        example = "127.0.0.1:8989";
                        description = "host:port caddy reverse-proxies to.";
                      };

                      sharedLogin = lib.mkOption {
                        type = lib.types.bool;
                        default = false;
                        description = ''
                          Make this a Gated App (CONTEXT.md): visitors from
                          `sharedLogin.trustedRanges` and requests carrying an arr
                          API key go straight through, every other allowed visitor
                          signs in to the Shared Login first.
                        '';
                      };
                    };
                  }
                )
              );
            };
          };

          options.hostConfig.lanVhosts.sharedLogin = {
            upstream = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "host:port of the Shared Login's forward-auth server; set by nixosModules.sharedLogin.";
            };

            trustedRanges = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [
                "100.64.0.0/10"
                "fd7a:115c:a1e0::/48"
              ];
              description = ''
                Sources that skip the Shared Login: the tailnet (both its v4 and v6
                addresses), which holds only Isaac's own devices, while the LAN is
                shared (docs/adr/0010). Tailnet traffic routed to luna's LAN address
                keeps its tailnet source: luna is the subnet router and delivers it
                locally, without the SNAT it applies to forwarded traffic.
              '';
            };
          };

          config.assertions = [
            {
              assertion = lib.all (svc: !svc.sharedLogin) (builtins.attrValues cfg.services) || cfg.sharedLogin.upstream != null;
              message = "A lanVhost sets sharedLogin but nixosModules.sharedLogin is not imported.";
            }
          ];

          config.services.caddy.virtualHosts = lib.concatMapAttrs (
            _: svc:
            let
              local = "http://${svc.subdomain}.${cfg.domain}";
              secure = "${svc.subdomain}.${cfg.httpsDomain}";

              # `route` keeps forward_auth ahead of reverse_proxy as written,
              # instead of leaving it to caddy's directive order. An arr checks
              # an API key itself, so a request carrying one needs no login and
              # LAN API clients (Home Assistant, phone apps) keep working.
              proxy =
                if svc.sharedLogin then
                  ''
                    @login {
                      not remote_ip ${lib.concatStringsSep " " cfg.sharedLogin.trustedRanges}
                      not header X-Api-Key *
                      not query apikey=*
                    }
                    route {
                      forward_auth @login ${cfg.sharedLogin.upstream} {
                        uri /api/auth/caddy
                      }
                      reverse_proxy ${svc.upstream}
                    }
                  ''
                else
                  "reverse_proxy ${svc.upstream}";

              # Two mutually exclusive `handle` blocks rather than a trailing bare
              # `respond`: caddy sorts directives by its own table, and handle/handle
              # states the precedence outright instead of depending on that order.
              #
              # `remote_ip` reads the actual peer address. Do not add `forwarded` —
              # that switches it to X-Forwarded-For, which is attacker-controlled on
              # a request arriving from the WAN and would undo the whole gate.
              gated = ''
                @lan remote_ip ${lib.concatStringsSep " " cfg.allowedRanges}
                handle @lan {
                  ${proxy}
                }
                handle {
                  respond "Not available outside the LAN" 403
                }
              '';
            in
            {
              ${secure} = {
                useACMEHost = cfg.httpsDomain;
                extraConfig = gated;
              };
              # 308, not 301: an API client still pointed at the old name (an
              # arr app, a subsonic player) keeps its method and body across
              # the hop instead of having a POST turned into a GET.
              ${local}.extraConfig = "redir https://${secure}{uri} 308";
            }
          ) cfg.services;
        }
      )
    ];
  };
}
