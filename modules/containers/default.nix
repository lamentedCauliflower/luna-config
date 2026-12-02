{ self, ... }:

{
  flake.nixosModules.dockerFullStack =
    {
      ...
    }:
    {
      imports = [
        self.nixosModules.dockerMediaStack
        self.nixosModules.docker
        self.nixosModules.dockerAutoUpdate
        # Obselete
        # self.nixosModules.frigateContainer
        # self.nixosModules.rommContainer
        # self.nixosModules.litellmContainer
        # self.nixosModules.fourgetContainer # 4get dead, back to google
        # self.nixosModules.octoprintContainer # unused on luna
        self.nixosModules.giteaContainer
        self.nixosModules.hermesContainer
        self.nixosModules.minecraftContainer
        # Temporarily disabled. Data stays in /mnt/raidDrive/runway.
        # self.nixosModules.runwayContainer
      ];

    };

}
