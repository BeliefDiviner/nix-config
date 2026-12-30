{
  config,
  osConfig,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  # Secrets live in the 1Password vault "Hermes". On WSL the Windows CLI is
  # used through interop, so the desktop app handles unlocking.
  opCommand = if osConfig.machineSpecific.isWSL then "op.exe" else "op";

  # The upstream package has no patch hook, so it is rebuilt from a patched
  # copy of the flake source with the flake's own nixpkgs (import from
  # derivation). Drop this once the fix is in a release.
  hermesPkgs = inputs.hermes-agent.inputs.nixpkgs.legacyPackages.${pkgs.stdenv.hostPlatform.system};
  hermesSrc = hermesPkgs.applyPatches {
    name = "hermes-agent-source";
    src = inputs.hermes-agent;
    patches = [
      # Provider plugins from the read-only Nix store fail to stage (EACCES).
      # https://github.com/NousResearch/hermes-agent/issues/158800
      # https://github.com/NousResearch/hermes-agent/pull/160409
      (hermesPkgs.fetchpatch {
        url = "https://github.com/NousResearch/hermes-agent/commit/f86f44f16b03a81e01cdc20ff236cc78ceb53fc0.patch";
        hash = "sha256-JSAwvLSOw94YQpxlZ9RNP0VRN6OqNjcNExtIsI8awIs=";
        excludes = [ "tests/*" ];
      })
      # The gateway hands a session the client's launch dir or worktree only
      # for the local and docker backends, so the bubblewrap backend fell back
      # to the gateway's own cwd (the package's site-packages).
      ./patches/hermes-host-plugin-cwd.patch
    ];
  };
  # Mirrors `minimal` and `full` in nix/packages.nix of the pinned tag.
  hermesPackage = hermesPkgs.callPackage "${hermesSrc}/nix/hermes-agent.nix" {
    inherit (inputs.hermes-agent.inputs) uv2nix pyproject-nix pyproject-build-systems;
    pmPackages = lib.filterAttrs (_: lib.isDerivation) (
      hermesPkgs.callPackage "${hermesSrc}/nix/pm-packages.nix" { }
    );
    inherit (inputs.hermes-agent) rev lastModified;
    # Nix builds otherwise report 0.0.0, which plugins reject; must match
    # the tag in flake.nix. https://github.com/NousResearch/hermes-agent/issues/144616
    version = "1.0.2";
    defaultDependencyGroups = [
      "anthropic"
      "azure-identity"
      "bedrock"
      "daytona"
      "edge-tts"
      "exa"
      "fal"
      "feishu"
      "firecrawl"
      "messaging"
      "modal"
      "parallel-web"
      "tts-premium"
      "vercel"
      "voice"
      "matrix"
      "matrix-e2ee"
    ];
  };

  # Official plugins are subdirectories of one repo; extraPlugins expects
  # plugin.yaml and __init__.py at the package root.
  extractPlugin =
    name:
    pkgs.runCommand name { } ''
      cp -r ${inputs.hermes-official-plugins}/${name} $out
    '';

  # Signs commits through a dedicated agent holding only the agent key. The
  # bubblewrap backend unsets SSH_AUTH_SOCK, so the socket path is fixed here.
  sshSign = pkgs.writeShellScript "hermes-ssh-sign" ''
    SSH_AUTH_SOCK="/run/user/$(id -u)/hermes-signing/agent.sock" \
      exec ${pkgs.openssh}/bin/ssh-keygen "$@"
  '';

  # Read-only fine-grained PAT, so fetch works and push is refused by GitHub.
  gitCredential = pkgs.writeShellScript "hermes-git-credential" ''
    [ "$1" = get ] || exit 0
    echo username=x-access-token
    echo "password=$HERMES_GITHUB_TOKEN"
  '';

  # Global git config for everything Hermes runs. The user's own config is not
  # included: its ghp:// rewrite to SSH would compete with the HTTPS one, as
  # git applies a single rewrite (the longest match) and does not chain them.
  gitConfig = pkgs.writeText "hermes-gitconfig" ''
    [user]
      name = Agent
      email = 41856345+BeliefDiviner@users.noreply.github.com
    [init]
      defaultBranch = main
    [pull]
      rebase = true
    [rerere]
      enabled = true
    [gpg]
      format = ssh
    [gpg "ssh"]
      program = ${sshSign}
    [commit]
      gpgsign = true
    [url "https://github.com/"]
      insteadOf = git@github.com-personal:
      insteadOf = ghp://
      insteadOf = ghh://
    [credential "https://github.com"]
      helper =
      helper = ${gitCredential}
  '';

  # Bound in place of a repo's .git when hermes starts outside a repo, so the
  # .git binds below always have an existing source.
  noRepo = pkgs.runCommand "hermes-no-repo" { } ''
    mkdir -p $out/hooks
    touch $out/config
  '';

  # Loads secrets and the signing agent, then runs the command given.
  hermesEnv = pkgs.writeShellApplication {
    name = "hermes-env";
    runtimeInputs = [
      pkgs.openssh
      pkgs.coreutils
      pkgs.git
    ];
    text = ''
      op_read() { ${opCommand} read --no-newline "$1" </dev/null | tr -d '\r'; }

      OPENROUTER_API_KEY="$(op_read "op://Hermes/OpenRouter/credential")"
      HERMES_GITHUB_TOKEN="$(op_read "op://Hermes/hermes-read-access/credential")"
      export OPENROUTER_API_KEY HERMES_GITHUB_TOKEN

      # One agent shared by concurrent sessions; the key expires after 12h.
      dir="/run/user/$(id -u)/hermes-signing"
      sock="$dir/agent.sock"
      install -d -m 700 "$dir"
      status=0
      SSH_AUTH_SOCK="$sock" ssh-add -l >/dev/null 2>&1 || status=$?
      if [ "$status" -eq 2 ]; then
        rm -f "$sock"
        ssh-agent -a "$sock" >/dev/null
      fi
      if [ "$status" -ne 0 ]; then
        op_read "op://Hermes/hermes-commit-sign/private key?ssh-format=openssh" \
          | SSH_AUTH_SOCK="$sock" ssh-add -q -t 43200 -
      fi

      export GIT_CONFIG_GLOBAL=${gitConfig}
      export GIT_CONFIG_COUNT=1
      export GIT_CONFIG_KEY_0=user.signingkey
      GIT_CONFIG_VALUE_0="key::$(SSH_AUTH_SOCK="$sock" ssh-add -L | head -n 1)"
      export GIT_CONFIG_VALUE_0

      # The repo's shared .git, also for worktrees; used in the sandbox binds.
      HERMES_GIT_DIR="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null || echo ${noRepo})"
      export HERMES_GIT_DIR

      exec "$@"
    '';
  };

  # Upstream package with every entry point routed through hermesEnv, so the
  # CLI and ACP editors get the same environment.
  hermesWrapped = pkgs.symlinkJoin {
    name = "hermes-agent-wrapped";
    paths = [ config.services.hermes-agent.package ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      for bin in hermes hermes-acp hermes-agent; do
        [ -e "$out/bin/$bin" ] || continue
        rm "$out/bin/$bin"
        makeWrapper ${hermesEnv}/bin/hermes-env "$out/bin/$bin" \
          --add-flags ${config.services.hermes-agent.package}/bin/$bin
      done
    '';
  };

  toolsets = [
    "file"
    "terminal"
    "web"
    "memory"
    "session_search"
  ];
in
{
  imports = [ inputs.hermes-agent.homeManagerModules.default ];

  programs.hermes-agent = {
    enable = true;
    package = hermesWrapped;
  };

  services.hermes-agent = {
    # Only writes config and plugins; no gateway or backend units.
    enable = true;
    gateway.enable = false;
    backend.mode = "none";

    package = hermesPackage;

    extraPlugins = [
      (extractPlugin "bubblewrap")
      (extractPlugin "claude-subscription-directsdk")
    ];

    extraPackages = with pkgs; [
      bubblewrap
      util-linux # prlimit, used by the bubblewrap backend.
      git
      openssh
      claude-code
    ];

    settings = {
      model = {
        provider = "claude-subscription-directsdk-experimental";
        default = "claude-opus-5-5";
      };

      inherit toolsets;
      platform_toolsets = {
        cli = toolsets;
        acp = toolsets;
      };
      agent.disabled_toolsets = [
        "code_execution"
        "delegation"
        "browser"
        "skills"
        "cronjob"
        "vision"
        "image_gen"
        "video_gen"
        "tts"
        "messaging"
        "computer_use"
        "kanban"
      ];

      worktree = true;
      worktree_sync = true;

      terminal = {
        backend = "bubblewrap";
        # The module defaults this to $HOME, which the bubblewrap backend
        # would make writable. "." is a placeholder: sessions run in the
        # launch dir or worktree (needs the gateway patch above). Hermes does not
        # expand ${VAR} here, unlike in plugin settings.
        cwd = ".";
        env_passthrough = [
          "HERMES_GITHUB_TOKEN"
          "GIT_CONFIG_GLOBAL"
          "GIT_CONFIG_COUNT"
          "GIT_CONFIG_KEY_0"
          "GIT_CONFIG_VALUE_0"
        ];
      };

      approvals = {
        mode = "manual";
        deny = [
          "git push*"
          "git remote*set-url*"
          "git remote*add*"
          "git config*"
          "git credential*"
          "gh *"
        ];
      };

      display = {
        vim_mode = true;
        tool_progress = "verbose";
        tool_preview_length = 0; # No truncation (also the default).
      };

      # User-installed backends are opt-in; model providers load on their own.
      plugins.enabled = [ "bubblewrap" ];

      plugins.entries = {
        bubblewrap.settings = {
          profile = "network";
          # Hermes expands ${VAR} in config.yaml; the plugin itself does not.
          binds = [
            { src = "\${XDG_RUNTIME_DIR}/hermes-signing"; }
            # A worktree's git state lives in the repo's .git, outside the
            # writable worktree. Hooks and config stay read-only, as they run
            # unsandboxed on the next git command in the main checkout.
            {
              src = "\${HERMES_GIT_DIR}";
              readonly = false;
            }
            { src = "\${HERMES_GIT_DIR}/hooks"; }
            { src = "\${HERMES_GIT_DIR}/config"; }
          ];
          hide = lib.optionals osConfig.machineSpecific.isWSL [
            "/mnt"
            "/run/WSL"
          ];
        };
        claude-subscription-directsdk-experimental.settings = {
          # Separate login from the interactive Claude Code.
          claude_config_dir = "${config.home.homeDirectory}/.hermes/claude";
        };
      };
    };
  };
}
