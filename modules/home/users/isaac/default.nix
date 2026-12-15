{
  self,
  inputs,
  username,
  ...
}:
{
  flake.nixosModules.isaacHomeManager =
    { config, ... }:
    {
      imports = [ self.nixosModules.chromium ];

      # System-side declarations for secrets consumed by isaac's home-manager
      # modules (anki-client, taskwarrior, pi-web-access) — the hm
      # modules read the rendered /run/secrets paths directly.
      sops.secrets.ankiSyncKey.owner = username;
      # Read by ~/.pi/agent/web-search.json via a `!cat` credential resolver.
      sops.secrets.braveSearchAPIKey.owner = username;
      sops.secrets.taskwarriorSyncEncryptionSecret = { };
      sops.templates."task-sync.rc" = {
        owner = username;
        content = ''
          sync.server.url=https://tasksync.luna.monkeymeat.xyz
          sync.server.client_id=${username}
          sync.server.encryption_secret=${config.sops.placeholder.taskwarriorSyncEncryptionSecret}
        '';
      };

      home-manager = {
        useGlobalPkgs = true;
        # On collision with an unmanaged file, rename it <file>.hm-bak
        # instead of aborting activation. Note: only one backup per ext —
        # if <file>.hm-bak already exists, activation still fails.
        backupFileExtension = "hm-bak";
        extraSpecialArgs = { inherit inputs; };
        users.isaac = self.homeModules.isaacConfiguration;
      };
    };
}
