{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    nixpkgs-stable.url = "github:NixOS/nixpkgs/nixos-26.05";
    nixos-wsl.url = "github:nix-community/NixOS-WSL/main";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    git-hooks.url = "github:cachix/git-hooks.nix";
    # Pinned to a release: Nix builds report version 0.0.0, so hermes.nix
    # overrides the version and it must match this tag.
    # https://github.com/NousResearch/hermes-agent/issues/144616
    hermes-agent.url = "github:NousResearch/hermes-agent/v1.0.2";
    hermes-official-plugins = {
      url = "github:NousResearch/hermes-official-plugins";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      nixpkgs-stable,
      nixos-wsl,
      home-manager,
      git-hooks,
      ...
    }@inputs:
    let
      machineSpecificValue = {
        userName = "bd00ff";
        hostName = "st-m5-wsl";
        systemArch = "x86_64-linux";
        isWSL = true;
      };

      mkNixosConfiguration =
        machineSpecific:
        nixpkgs.lib.nixosSystem {
          system = machineSpecific.systemArch;
          modules = [
            nixos-wsl.nixosModules.default
            ./hosts/${machineSpecific.hostName}/configuration.nix
            home-manager.nixosModules.home-manager
            {
              home-manager.useGlobalPkgs = true;
              home-manager.useUserPackages = true;
              home-manager.users.${machineSpecific.userName} = (
                ./hosts/${machineSpecific.hostName}/${machineSpecific.userName}.home.nix
              );
              home-manager.backupFileExtension = "old";
              home-manager.extraSpecialArgs = { inherit inputs; };
            }
            (
              { lib, ... }:
              {
                options.machineSpecific = lib.mkOption {
                  type = lib.types.attrs;
                  default = machineSpecific;
                };
              }
            )
          ];
        };

    in
    {
      nixosConfigurations.${machineSpecificValue.hostName} = mkNixosConfiguration (machineSpecificValue);
      checks.${machineSpecificValue.systemArch}.pre-commit-check =
        git-hooks.lib.${machineSpecificValue.systemArch}.run
          {
            src = ./.;
            default_stages = [ "pre-push" ];
            hooks = {
              nixfmt.enable = true;
              stylua.enable = true;
              taplo.enable = true;
              prettier.enable = true;
              end-of-file-fixer.enable = true;
              trim-trailing-whitespace = {
                enable = true;
                stages = [ "pre-push" ];
              };
            };
          };
      devShells.${machineSpecificValue.systemArch}.default =
        nixpkgs.legacyPackages.${machineSpecificValue.systemArch}.mkShell
          {
            inherit (self.checks.${machineSpecificValue.systemArch}.pre-commit-check) shellHook;
          };
    };
}
