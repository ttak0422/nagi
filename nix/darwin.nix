{ bundle, defaultNeovim }:
{ config, lib, ... }:
let
  cfg = config.programs.nagi;
in
{
  options.programs.nagi = {
    enable = lib.mkEnableOption "Nagi";
    neovim = lib.mkOption {
      type = lib.types.package;
      default = defaultNeovim;
      description = "Neovim package used by both Nagi.app and the nagi command.";
    };
  };
  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ (bundle cfg.neovim) ];
  };
}
