{ username, ... }:
{
  # Login passwords for isaac and root. The yescrypt hashes (mkpasswd) live in
  # sops; neededForUsers decrypts them to /run/secrets-for-users before the
  # accounts are created.
  flake.nixosModules.userPasswords =
    { config, ... }:
    {
      # With mutable users NixOS applies a declared password only when it
      # creates the account, so existing hosts would keep their old ones.
      # Immutable also means `passwd` changes revert on the next switch, and
      # any user not declared in this flake is dropped.
      users.mutableUsers = false;

      sops.secrets.isaacPasswordHash.neededForUsers = true;
      sops.secrets.rootPasswordHash.neededForUsers = true;

      users.users.${username}.hashedPasswordFile = config.sops.secrets.isaacPasswordHash.path;
      users.users.root.hashedPasswordFile = config.sops.secrets.rootPasswordHash.path;
    };
}
