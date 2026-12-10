{ self }:
{
  config,
  lib,
  pkgs,
  ...
}:

let
  common = import ./common.nix { inherit self; } { inherit lib pkgs; };
  cfg = config.services.yazi-mac-picker;
in
{
  options.services.yazi-mac-picker = common.options;

  config = lib.mkIf cfg.enable {
    launchd.user.agents.yazi-mac-picker = {
      serviceConfig = {
        ProgramArguments = [
          "/bin/launchctl"
          "setenv"
          "DYLD_INSERT_LIBRARIES"
          "${cfg.package}/lib/libyazi_mac_picker.dylib"
        ];
        RunAtLoad = true;
      };
    };
  };
}
