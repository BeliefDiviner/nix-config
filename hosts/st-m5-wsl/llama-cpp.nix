{
  config,
  lib,
  pkgs,
  ...
}:
let
  modelsDir = config.home-manager.users.${config.machineSpecific.userName}.llm.modelsDir;
in
{
  services.llama-cpp = {
    enable = true;
    package = pkgs.llama-cpp.override { cudaSupport = true; };
    # TODO: set cache-disk to a RuntimeDirectory, to keep the KV cache across
    # unloads, once nixpkgs ships it. https://github.com/ggml-org/llama.cpp/pull/32303
    settings = {
      models-dir = modelsDir;
      models-max = 1;
    };
  };

  systemd.services.llama-cpp.serviceConfig = {
    ProtectHome = lib.mkForce "tmpfs";
    BindReadOnlyPaths = [ "-${modelsDir}" ];
  };
}
