{ username, ... }:

{
  # Transmission, confined to a network namespace whose only way out is a
  # Mullvad exit node. The netns runs its own tailscaled (its own tailnet node,
  # luna-vpn) so luna itself stays an ordinary exit node. Same idea as the
  # tailscale sidecar in arrStack, without docker.
  flake.nixosModules.transmission =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      ns = "vpn";
      subnet = "10.201.0.0/30";
      hostAddr = "10.201.0.1";
      # arrStack.nix points the arrs' `transmission` host at this too.
      nsAddr = "10.201.0.2";
      # nl-ams-wg-201.mullvad.ts.net., the exit node arrStack's sidecar uses.
      exitNode = "100.123.199.85";
      tsSocket = "/run/tailscale-vpn/tailscaled.sock";
      home = "/mnt/raidDrive/transmission";

      # luna's own resolv.conf is its tailscale's 100.100.100.100, outside
      # the tunnel. This one is reached through the exit node.
      resolvConf = pkgs.writeText "vpn-resolv.conf" "nameserver 1.1.1.1\n";

      # Fail closed: only tailscaled's own underlay leaves the netns in the
      # clear, so a down tunnel or a missing exit node drops traffic instead
      # of sending it out of luna's WAN address.
      killSwitch = pkgs.writeText "vpn-killswitch.nft" ''
        table inet killswitch {
          chain output {
            type filter hook output priority 0; policy accept;
            # tailscaled sets its bypass mark on its own sockets: control,
            # DERP, and WireGuard to the exit node.
            oifname "eth0" meta mark & 0x00ff0000 == 0x00080000 accept
            # Replies to caddy and the docker arrs, which arrive from the host
            # side of the veth (docker masquerades its bridges to it).
            oifname "eth0" ip daddr ${hostAddr} accept
            oifname "eth0" drop
          }
        }
      '';
    in
    {
      systemd.services.vpn-netns = {
        description = "Network namespace that egresses only via the Mullvad exit node";
        path = [
          pkgs.iproute2
          pkgs.nftables
        ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          # Also runs after a failed start. Deleting the netns takes the veth
          # pair with it.
          ExecStopPost = "-${pkgs.iproute2}/bin/ip netns del ${ns}";
        };
        script = ''
          ip netns add ${ns}
          ip netns exec ${ns} nft -f ${killSwitch}
          ip link add veth-${ns} type veth peer name eth0 netns ${ns}
          ip addr add ${hostAddr}/30 dev veth-${ns}
          ip link set veth-${ns} up
          ip -n ${ns} link set lo up
          ip -n ${ns} addr add ${nsAddr}/30 dev eth0
          ip -n ${ns} link set eth0 up
          ip -n ${ns} route add default via ${hostAddr}
          # Ahead of tailscale's exit-node rule (lookup 52 at 5270), which
          # would otherwise send replies to the host side into the tunnel.
          ip -n ${ns} rule add to ${subnet} lookup main priority 5000
        '';
      };

      # tailscaled's underlay reaches the internet through luna.
      networking.nat = {
        enable = true;
        internalInterfaces = [ "veth-${ns}" ];
        externalInterface = "br0";
      };

      sops.secrets.arrTailscaleAuthKey = { };

      systemd.services.tailscaled-vpn = {
        description = "tailscaled in the vpn netns, using a Mullvad exit node";
        bindsTo = [ "vpn-netns.service" ];
        after = [ "vpn-netns.service" ];
        wantedBy = [ "multi-user.target" ];
        unitConfig.RequiresMountsFor = [ "/mnt/raidDrive" ];
        serviceConfig = {
          Type = "notify";
          NetworkNamespacePath = "/run/netns/${ns}";
          # Also keeps this tailscaled away from the host's DNS config.
          BindReadOnlyPaths = [ "${resolvConf}:/etc/resolv.conf" ];
          RuntimeDirectory = "tailscale-vpn";
          ExecStart = "${config.services.tailscale.package}/bin/tailscaled --statedir=/mnt/raidDrive/tailscale-vpn --socket=${tsSocket}";
          # Logs in on first start; afterwards only reasserts these prefs.
          # The device needs Mullvad access granted in the admin console,
          # and until it has it this fails and the kill switch holds.
          ExecStartPost = lib.concatStringsSep " " [
            "${config.services.tailscale.package}/bin/tailscale --socket=${tsSocket} up --reset"
            "--auth-key=file:${config.sops.secrets.arrTailscaleAuthKey.path}"
            "--hostname=luna-vpn --exit-node=${exitNode}"
            "--accept-dns=false --shields-up --timeout=60s"
          ];
          Restart = "on-failure";
          RestartSec = 10;
        };
      };

      sops.secrets.arrStackApiKey = { };
      # The credentials the linuxserver image took from USER/PASS; the arrs
      # and cleanuparr log in with them.
      sops.templates."transmission-rpc.json" = {
        content = builtins.toJSON {
          rpc-authentication-required = true;
          rpc-username = username;
          rpc-password = config.sops.placeholder.arrStackApiKey;
        };
        restartUnits = [ "transmission.service" ];
      };

      services.transmission = {
        enable = true;
        inherit home;
        credentialsFile = config.sops.templates."transmission-rpc.json".path;
        settings = {
          # The container's paths, kept by the /downloads bind below: the
          # torrents' resume files, the arrs and cleanuparr all know the data
          # as /downloads/...
          download-dir = "/downloads/complete";
          incomplete-dir = "/downloads/incomplete";
          # Not 0.0.0.0, which would include the netns' tailnet address.
          rpc-bind-address = nsAddr;
          rpc-whitelist = "127.0.0.1,${hostAddr}";
        };
      };

      systemd.services.transmission-setup.unitConfig.RequiresMountsFor = [ "/mnt/raidDrive" ];
      systemd.services.transmission = {
        bindsTo = [ "vpn-netns.service" ];
        # Nothing in the nixpkgs module pulls transmission-setup in: with the
        # default home, StateDirectory= happens to create the settings dir it
        # makes, but under ours BindPaths= fails on it missing.
        requires = [ "transmission-setup.service" ];
        wants = [ "tailscaled-vpn.service" ];
        after = [
          "vpn-netns.service"
          "tailscaled-vpn.service"
        ];
        unitConfig.RequiresMountsFor = [ "/mnt/raidDrive" ];
        serviceConfig = {
          NetworkNamespacePath = "/run/netns/${ns}";
          # Replaces the module's list, which binds download-dir at its own
          # path and so can't express the /downloads mapping.
          BindPaths = lib.mkForce [
            "${home}/.config/transmission-daemon"
            "/mnt/raidDrive/downloads/torrent:/downloads"
            "/run"
          ];
          BindReadOnlyPaths = [ "${resolvConf}:/etc/resolv.conf" ];
          # glibc hands lookups to nscd when its socket is there, and nscd
          # resolves in the host's netns: tracker names would leak.
          InaccessiblePaths = [ "-/run/nscd" ];
        };
      };

      hostConfig.lanVhosts.services.transmission.upstream = "${nsAddr}:9091";
    };
}
