{ self, username, ... }:
{
  flake.nixosModules.lunaServerConfiguration =
    { config, pkgs, ... }:
    let
      flakePath = "github:lamentedCauliflower/luna-config";
    in
    {

      _module.args.dnsName = "luna";

      imports = [
        self.nixosModules.lunaServerHardware

        self.nixosModules.sopsBase
        self.nixosModules.userPasswords
        self.nixosModules.nixGc

        self.nixosModules.autoUpdate

        self.nixosModules.dockerFullStack
        self.nixosModules.mediaVm
        self.nixosModules.sharedLogin

        self.nixosModules.lunaNFSServer
        self.nixosModules.lunaSambaServer

        self.nixosModules.sshServer
        self.nixosModules.caddy
        self.nixosModules.tailscale
        self.nixosModules.lanDns

        self.nixosModules.ukLocalisation
        self.nixosModules.basicUtils
        self.nixosModules.nixDev
        self.nixosModules.libVirt
        # Deprecated: the Hermes Agent moved to nixosModules.hermesContainer,
        # pulled in by dockerFullStack above. See docs/adr/0007.
        # self.nixosModules.hermesVm

        self.nixosModules.ankiServer
        self.nixosModules.syncthing

        self.nixosModules.honcho
        self.nixosModules.ferromancer
        self.nixosModules.taskchampionSyncServer
        self.nixosModules.runway
        self.nixosModules.runwaySite

      ];

      nixpkgs.config = {
        allowUnfree = true;
      };

      hostConfig.autoUpdate.flakePath = flakePath;

      environment.sessionVariables = {
        NH_FLAKE = flakePath;
      };

      programs.nix-index-database.comma.enable = true;

      networking.hostName = "lunaserver";

      # Whenever luna's tailscaled is logged out or stopped, it logs itself
      # back in with this key and the flags in features/tailscale.nix (exit
      # node, LAN routes, ssh). Same reusable key as the Media VM's node.
      sops.secrets.arrTailscaleAuthKey = { };
      services.tailscale.authKeyFile = config.sops.secrets.arrTailscaleAuthKey.path;
      # luna resolves through networking.nameservers, not MagicDNS: the tailnet's
      # global resolvers are Mullvad's, which this ISP routes nowhere (!N), and
      # with them every lookup on luna failed, auto-upgrade included. `set`, not
      # an up flag, so it also lands on a node that is already logged in.
      services.tailscale.extraSetFlags = [ "--accept-dns=false" ];

      nix.settings.experimental-features = [
        "nix-command"
        "flakes"
      ];

      boot.loader = {
        grub = {
          enable = true;
          device = "nodev";
          efiSupport = true;
          # /boot (ESP) is only 549M and each kernel generation costs ~57M of
          # bzImage + initrd, so an unbounded menu fills it and every
          # bootloader install then fails. Bound the retained generations.
          configurationLimit = 10;
          # GRUB sits at the ESP's fallback path (EFI/BOOT/BOOTX64.EFI), so the
          # disk boots with no NVRAM entry: luna's root was installed from
          # another machine, whose firmware this must not touch.
          efiInstallAsRemovable = true;
        };
        efi.efiSysMountPoint = "/boot";
      };

      networking.networkmanager = {
        enable = true;
        dns = "none";
      };
      users.users.${username} = {
        isNormalUser = true;
        extraGroups = [ "wheel" ];
        shell = pkgs.zsh;
      };
      nix.settings.trusted-users = [ username ];

      system.stateVersion = "25.11";

      networking = {
        interfaces.eno1.useDHCP = false;

        bridges."br0".interfaces = [ "eno1" ];

        interfaces.br0 = {
          ipv4.addresses = [
            {
              address = "192.168.0.12";
              prefixLength = 24;
            }
          ];
          useDHCP = false;
        };

        defaultGateway = {
          address = "192.168.0.1";
          interface = "br0";
        };

        useDHCP = false;
        dhcpcd.enable = false;
        nameservers = [
          "1.1.1.1"
          "8.8.8.8"
        ];

        firewall.trustedInterfaces = [ "br0" ];
      };

      hostConfig.lanVhosts.services.homeassistant.upstream = "192.168.0.10:8123";

      services.caddy.virtualHosts."homeassistant.monkeymeat.xyz".extraConfig = ''
        reverse_proxy 192.168.0.10:8123
      '';

      # Docker's data root (images, containers, named volumes) on the RAID too.
      # Every compose stack runs through this daemon, so gating it on the mount
      # keeps all of them off an empty directory on / when the RAID is missing.
      virtualisation.docker.daemon.settings.data-root = "/mnt/raidDrive/docker";
      systemd.services.docker.unitConfig.RequiresMountsFor = [ "/mnt/raidDrive" ];

      # On the RAID, not / (see AGENTS.md, Storage on lunaServer): page-ins from
      # the HDD stalled everything swapped. The RAID is nofail; without it this
      # swap just fails to activate.
      swapDevices = [
        {
          device = "/mnt/raidDrive/swapfile";
          size = 16 * 1024;
        }
      ];
    };

}
