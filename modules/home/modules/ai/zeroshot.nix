{ ... }:
{
  # Zeroshot (the-open-engine/zeroshot): runs coding agents through a
  # graph of implement/review/repair steps. A CLI on top of the agent CLIs
  # allAgents already installs; it uses their logins, no account or keys.
  flake.homeModules.zeroshot =
    { pkgs, lib, ... }:
    let
      # --- pin (bump version + every hash together) -------------------------
      # Hashes are the release's SHA256SUMS lines, converted:
      #   curl -sL ${release}/SHA256SUMS
      #   nix hash convert --hash-algo sha256 --to sri <hex>
      # Not in nixpkgs. The npm package is only a shim whose postinstall
      # downloads this same tarball and copies the skills below into ~, so we
      # take both straight from the release. `zeroshot update` can't replace a
      # store path, so bump here.
      version = "18.3.3";
      release = "https://github.com/the-open-engine/zeroshot/releases/download/v${version}";
      skillHashes = {
        zeroshot = "sha256-xBcmtvEqaVtzo6eJ1ya/lmHu/LrrZgdnGZO/uZbLtG8=";
        zeroshot-memory-init = "sha256-pioTDRuIU7mlKTDemzis+QKwmfiMia/4/jhOaU/iCrM=";
        zeroshot-graph-design = "sha256-D2CmZwnYkpf+p6I3nxMAu1newtGxy2R7D1vAfqgAPh8=";
        zeroshot-plan = "sha256-Y6D+TNC39VaciXNRRUdCvoU5koFtH53vlJJXVpfUiv4=";
      };

      zeroshot = pkgs.stdenvNoCC.mkDerivation {
        pname = "zeroshot";
        inherit version;
        src = pkgs.fetchurl {
          url = "${release}/zeroshot-v${version}-x86_64-unknown-linux-musl.tar.gz";
          hash = "sha256-2zkUcGZoj/12tY2M5Vy5AkyxOBj7V8y5w78znk+NA2I=";
        };
        sourceRoot = ".";
        # Static musl binaries: nothing to patch, and keep upstream's bytes.
        dontStrip = true;
        # zeroshot looks for its restic sidecar beside its own (resolved)
        # executable before PATH, so restic stays off isaac's PATH.
        installPhase = ''
          install -Dm755 -t $out/libexec/zeroshot zeroshot restic
          mkdir -p $out/bin
          ln -s $out/libexec/zeroshot/zeroshot $out/bin/zeroshot
        '';
        meta = {
          description = "Graph-enforced QA loops for coding agents";
          homepage = "https://github.com/the-open-engine/zeroshot";
          license = lib.licenses.mit;
          mainProgram = "zeroshot";
          platforms = [ "x86_64-linux" ];
        };
      };
    in
    {
      home.packages = [ zeroshot ];

      # Where upstream's installer puts them: ~/.claude for Claude Code,
      # ~/.agents for Codex and Pi.
      home.file = lib.concatMapAttrs (
        name: hash:
        let
          skill = pkgs.fetchurl {
            url = "${release}/${name}-skill.md";
            inherit hash;
          };
        in
        {
          ".claude/skills/${name}/SKILL.md".source = skill;
          ".agents/skills/${name}/SKILL.md".source = skill;
        }
      ) skillHashes;
    };
}
