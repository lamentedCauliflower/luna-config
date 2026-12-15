{
  inputs = {
    nixpkgs = {
      url = "github:NixOS/nixpkgs/nixos-unstable";
    };
    flake-parts.url = "github:hercules-ci/flake-parts";
    import-tree.url = "github:vic/import-tree";

    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    stylix = {
      url = "github:nix-community/stylix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Pinned firefox/librewolf extensions (rycee.firefox-addons).
    nur = {
      url = "github:nix-community/NUR";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    millennium = {
      url = "github:SteamClientHomebrew/Millennium?dir=packages/nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    jovian = {
      url = "github:Jovian-Experiments/Jovian-NixOS";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nvf = {
      url = "github:notashelf/nvf";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    claude-code = {
      url = "github:sadjow/claude-code-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    open-code = {
      url = "github:gytkk/opencode-flake";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    meridian.url = "github:rynfar/meridian";

    hermes-agent.url = "github:NousResearch/hermes-agent";

    nixvirt = {
      url = "https://flakehub.com/f/AshleyYakeley/NixVirt/*.tar.gz";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    microvm = {
      url = "github:microvm-nix/microvm.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    ferromancer = {
      url = "github:lamentedCauliflower/ferromancer";
      # nixpkgs not followed: the VM runs on Ferromancer's own pin (see
      # features/ferromancer.nix). microvm is, so there is one host module.
      inputs.microvm.follows = "microvm";
    };

    # Declares the Media VM's apps and the connections between them
    # (features/media-vm.nix, docs/adr/0010).
    nixflix = {
      url = "github:kiriwalawren/nixflix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Runway catalogue and its firstVIEW Worker (features/runway.nix).
    runway = {
      url = "github:lamentedCauliflower/runway";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # The site designers browse the runway catalogue on (features/runway-site.nix).
    # Its own runway input points at ferro's LAN gitea; follow ours instead.
    runway-site = {
      url = "github:lamentedCauliflower/runway-site";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.runway.follows = "runway";
    };

    # CreamLinux ships default.nix/package.nix, not a flake, so it is consumed
    # with `import` (see features/games/creamapi.nix).
    creamlinux = {
      url = "github:Novattz/creamlinux-installer";
      flake = false;
    };

  };

  outputs =
    inputs:
    let
      username = "isaac";
    in
    inputs.flake-parts.lib.mkFlake
      {
        inherit inputs;
      }
      {
        systems = [ "x86_64-linux" ];
        imports = [
          inputs.home-manager.flakeModules.home-manager
          (inputs.import-tree ./modules)
        ];
        _module.args = { inherit username; };
      };
}
