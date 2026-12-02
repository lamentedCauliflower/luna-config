{ self, ... }:

{
  flake.nixosModules.dockerFullStack =
    {
      ...
    }:
    {
      imports = [
        self.nixosModules.arrStackContainer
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
        self.nixosModules.runwayContainer
      ];

    };

}
