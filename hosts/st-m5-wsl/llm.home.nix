{ config, lib, ... }:
{
  options.llm.modelsDir = lib.mkOption {
    type = lib.types.str;
    default = "${config.home.homeDirectory}/generative/models/llm";
    readOnly = true;
  };

  config.systemd.user.tmpfiles.rules = [ "d ${config.llm.modelsDir} 0755 - - -" ];
}
