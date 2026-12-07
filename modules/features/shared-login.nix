{ self, username, ... }:
{
  # The Shared Login (CONTEXT.md): one account, one sign-in per browser, in
  # front of every Gated App for LAN visitors. caddy asks tinyauth through
  # forward_auth (features/lan-vhosts.nix); tailnet visitors never reach it.
  # Why: docs/adr/0010-media-server-in-a-nixos-microvm.md.
  flake.nixosModules.sharedLogin =
    { config, ... }:
    let
      inherit (config.hostConfig.lanVhosts) httpsDomain;
      port = 3009;
      dataDir = "/mnt/raidDrive/tinyauth";
    in
    {
      imports = [ self.nixosModules.lanVhosts ];

      # A bcrypt hash (`caddy hash-password`). The plaintext sits next to it in
      # secrets.yaml as sharedLoginPassword, for reading, not for any unit.
      sops.secrets.sharedLoginPasswordHash = { };
      sops.templates."tinyauth.env" = {
        content = "TINYAUTH_AUTH_USERS=${username}:${config.sops.placeholder.sharedLoginPasswordHash}\n";
        restartUnits = [ "tinyauth.service" ];
      };

      services.tinyauth = {
        enable = true;
        inherit dataDir;
        environmentFile = config.sops.templates."tinyauth.env".path;
        settings = {
          # The login page's own name. Its parent, luna.monkeymeat.xyz, is
          # where the session cookie lives, so it covers every Gated App.
          APPURL = "https://auth.${httpsDomain}";
          SERVER_ADDRESS = "127.0.0.1";
          SERVER_PORT = port;
          AUTH_SECURECOOKIE = true;
          AUTH_TRUSTEDPROXIES = "127.0.0.1";
        };
      };
      systemd.services.tinyauth.unitConfig.RequiresMountsFor = [ "/mnt/raidDrive" ];

      hostConfig.lanVhosts.sharedLogin.upstream = "127.0.0.1:${toString port}";
      # The login page itself, so never behind the login.
      hostConfig.lanVhosts.services.auth.upstream = "127.0.0.1:${toString port}";
    };
}
