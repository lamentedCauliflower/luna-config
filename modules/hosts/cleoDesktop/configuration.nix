{ self, username, ... }:
{
  flake.nixosModules.cleoDesktopConfiguration =
    { pkgs, ... }:
    {

      _module.args.dnsName = "cleo";
      imports = [
        self.nixosModules.cleoDesktopHardware

        self.nixosModules.sopsBase
        self.nixosModules.userPasswords
        self.nixosModules.nixGc

        self.nixosModules.docker
        self.nixosModules.libVirt

        self.nixosModules.sshServer
        self.nixosModules.tailscale

        self.nixosModules.ukLocalisation
        self.nixosModules.fonts
        self.nixosModules.basicUtils

        self.nixosModules.pipewire
        self.nixosModules.pipewire-5_1-to-4_1

        self.nixosModules.printing
        self.nixosModules.scanning

        self.nixosModules.steam
        self.nixosModules.steamShortcuts
        self.nixosModules.steamGamescopeSession
        self.nixosModules.gameStreaming
        self.nixosModules.monado
        self.nixosModules.minecraft
        self.nixosModules.votv
        self.nixosModules.starsector
        self.nixosModules.creamapi

        self.nixosModules.nfsMount
        self.nixosModules.hyprland
        self.nixosModules.bluetooth
        self.nixosModules.isaacHomeManager

        self.nixosModules.nixDev
        self.nixosModules.nvim
        self.nixosModules.syncthing

        self.nixosModules.voxtype

        self.nixosModules.bootUpdate
        self.nixosModules.rustDev
        self.nixosModules.rebootWindows

        self.nixosModules.allEmulators
      ];

      # The Stream Session (nixosModules.gameStreaming) needs an audio graph
      # that is not isaac's. System-wide PipeWire gives every user one shared
      # graph, so streamed game audio would come out of the desk speakers and
      # Sunshine would capture whatever the desk is playing. Per-user PipeWire
      # restores the isolation structurally: `streamer` is lingering and has no
      # logind seat, so it gets no /dev/snd ACLs and its graph contains only the
      # null sink declared for it — nothing it plays can reach the speakers.
      # isaac keeps the /etc/pipewire config (including the 5.1->4.1 filter
      # chain) and gains device access through its seat ACLs as before.
      # See docs/adr/0006.
      services.pipewire.systemWide = false;

      hostConfig.bootUpdate = {
        enable = true;
        flakePath = "github:lamentedCauliflower/luna-config";
      };

      home-manager.users.${username} = {
        imports = [ self.homeModules.zeroshot ];

        monitors = {
          left = "HDMI-A-1";
          middle = "desc:AOC AG276QZD2 RK2RAJA006244";
          right = "desc:Dell Inc. DELL U2414H 9TG464CU50PL";
        };
        monitorModes = {
          left = "1920x1080@60";
          middle = "2560x1440@240";
          right = "1920x1080@60";
        };
        hdrMonitors = [ "middle" ];
      };

      nixpkgs.config = {
        allowUnfree = true;
      };

      environment.sessionVariables = {
        NH_FLAKE = "github:lamentedCauliflower/luna-config";
      };

      programs.nix-index-database.comma.enable = true;

      networking.hostName = "cleodesktop";

      nix.settings.experimental-features = [
        "nix-command"
        "flakes"
      ];

      boot.loader = {
        limine = {
          enable = true;
          extraEntries = ''
            /Windows Boot Manager
                comment: Chainload the EFI loader on the SATA disk (sda1)
                protocol: efi
                path: guid(4923f58f-dc88-4d4b-b0d4-86842066deba):/EFI/Microsoft/Boot/bootmgfw.efi
          '';
          force = true;
          efiSupport = true;
        };
        efi = {
          canTouchEfiVariables = true;
        };
        grub.enable = false;

      };

      networking.networkmanager = {
        enable = true;
        dns = "none";
      };

      users.users.isaac = {
        isNormalUser = true;
        extraGroups = [
          "wheel"
          "pipewire"
          # nixosModules.gameStreaming drops the uaccess tag from /dev/uinput so
          # the headless Stream Session can create virtual input devices at all
          # (see docs/adr/0006). That also ends the per-seat ACL isaac relied on
          # for Steam Input, so isaac takes the group instead.
          "uinput"
        ];
        shell = pkgs.zsh;
      };
      nix.settings.trusted-users = [ username ];

      system.stateVersion = "25.11";

      networking = {
        interfaces.enp35s0.useDHCP = false;

        bridges."br0".interfaces = [ "enp35s0" ];

        interfaces.br0 = {
          ipv4.addresses = [
            {
              address = "192.168.0.251";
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
          "192.168.0.12"
          "8.8.8.8"
        ];

        firewall.trustedInterfaces = [ "br0" ];
      };

      swapDevices = [
        {
          device = "/swapfile";
          size = 48 * 1024;
        }
      ];

    };

}
