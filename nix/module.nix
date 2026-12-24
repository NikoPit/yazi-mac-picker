{ self }:
{
  config,
  lib,
  pkgs,
  ...
}:

let
  jsonFormat = pkgs.formats.json { };
  cfg = config.services.yazi-mac-picker;

  configJson =
    let
      raw = cfg.settings // {
        yazi_path =
          if cfg.settings.yazi_path != null then cfg.settings.yazi_path else lib.getExe cfg.yaziPackage;
      };
      filtered = lib.filterAttrs (_: v: v != null) raw;
    in
    jsonFormat.generate "yazi-mac-picker-config.json" filtered;
in
{
  options.services.yazi-mac-picker = {
    enable = lib.mkEnableOption "yazi-mac-picker (replace macOS NSOpenPanel with Yazi)";

    package = lib.mkOption {
      type = lib.types.package;
      default = self.packages.${pkgs.stdenv.hostPlatform.system}.default;
      description = "The yazi-mac-picker package providing libyazi_mac_picker.dylib.";
    };

    yaziPackage = lib.mkOption {
      type = lib.types.package;
      default = pkgs.yazi;
      description = "The yazi package to launch inside the picker terminal.";
    };

    settings = lib.mkOption {
      default = { };
      description = "Configuration written to `~/.config/yazi-mac-picker/config.json`.";
      type = lib.types.submodule {
        freeformType = jsonFormat.type;

        options = {
          terminal = lib.mkOption {
            type = lib.types.enum [
              "auto"
              "ghostty"
              "kitty"
              "alacritty"
              "wezterm"
              "rio"
              "iterm2"
              "terminal"
            ];
            default = "auto";
            description = "Built-in terminal backend to launch Yazi in.";
          };

          terminal_cmd = lib.mkOption {
            type = lib.types.nullOr (lib.types.listOf lib.types.str);
            default = null;
            example = [
              "/usr/bin/open"
              "-W"
              "-n"
              "-a"
              "Ghostty"
              "--args"
              "--quit-after-last-window-closed=true"
              "-e"
              "{yazi}"
              "--chooser-file={chooser_file}"
              "{start_dir}"
            ];
            description = ''
              Optional custom command (`argv` list: executable followed by arguments)
              that overrides `settings.terminal` when set.

              The command must stay in the foreground and exit only after Yazi closes.

              Supported placeholders inside any argument:
              - `{yazi}`: resolved path to the `yazi` executable
              - `{chooser_file}`: temporary file path passed to `yazi --chooser-file`
              - `{start_dir}`: initial directory requested by the application
            '';
          };

          yazi_path = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            defaultText = lib.literalExpression "lib.getExe config.services.yazi-mac-picker.yaziPackage";
            description = "Explicit path to the `yazi` executable.";
          };

          blocklist = lib.mkOption {
            type = lib.types.nullOr (lib.types.listOf lib.types.str);
            default = null;
            description = "Optional list of bundle IDs to skip (uses built-in terminal blocklist when null).";
          };

          debug = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = "Enable debug logging to /tmp/yazi-mac-picker.log.";
          };
        };
      };
    };
  };

  config = lib.mkIf cfg.enable {
    xdg.configFile."yazi-mac-picker/config.json".source = configJson;

    launchd.agents.yazi-mac-picker = {
      enable = true;
      config = {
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
