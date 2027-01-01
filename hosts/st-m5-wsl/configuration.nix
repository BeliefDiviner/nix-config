{
  config,
  lib,
  pkgs,
  ...
}:

{
  imports = [ ./llama-cpp.nix ];

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  nixpkgs.config = {
    allowUnfreePredicate =
      pkg:
      builtins.elem (lib.getName pkg) [ "claude-code" ] || pkgs._cuda.lib.allowUnfreeCudaPredicate pkg;
    cudaCapabilities = [ "12.0" ];
  };

  networking.hostName = config.machineSpecific.hostName;

  security.polkit.enable = true;
  services.automatic-timezoned.enable = true;
  services.timesyncd.enable = !config.machineSpecific.isWSL;

  programs.zsh.enable = true;
  users.users = {
    ${config.machineSpecific.userName} = {
      isNormalUser = true;
      extraGroups = [ "wheel" ];
      shell = pkgs.zsh;
    };
  };

  programs.ssh.startAgent = true;

  programs.nix-ld = {
    enable = true;
    libraries = with pkgs; [
    ];
  };

  wsl = {
    enable = config.machineSpecific.isWSL;
    defaultUser = config.machineSpecific.userName;
    useWindowsDriver = true;
    ssh-agent = {
      enable = true;
      users = [ config.machineSpecific.userName ];
    };
  };
  environment.extraInit = ''
    export NIX_LD_LIBRARY_PATH="/usr/lib/wsl/lib:$NIX_LD_LIBRARY_PATH"
  ''; # wsl/lib is in path, but not when using nix-ld

  environment.etc."claude-code/managed-settings.json".text = builtins.toJSON {
    disableRemoteControl = true;
    disableClaudeAiConnectors = true;

    permissions = {
      disableBypassPermissionsMode = "disable";
      deny = [
        "Bash(sudo *)"
        "Bash(wsl.exe *)"
        "Read(//mnt/c/**)"
        "Edit(~/.claude/settings.json)"
        "Edit(~/.claude/settings.local.json)"
      ];
    };

    sandbox = {
      enabled = true;
      failIfUnavailable = true;
      allowUnsandboxedCommands = false;
      enableWeakerNestedSandbox = false;
      enableWeakerNetworkIsolation = false;
      network = {
        allowAllUnixSockets = false;
        allowLocalBinding = false;
      };
    };
  };

  system.stateVersion = "25.05";
}
