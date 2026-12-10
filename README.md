# yazi-mac-picker

Makes macOS use [Yazi](https://yazi-rs.github.io/) as the file picker.

## Prerequisites

macOS blocks `DYLD_INSERT_LIBRARIES` for hardened/signed apps by default. To enable it system-wide on Apple Silicon:

1. Disable SIP in Recovery Mode (`csrutil disable`).
2. Relax AMFI and reboot:
   ```sh
   sudo nvram boot-args="-arm64e_preview_abi amfi_get_out_of_my_way=1"
   ```

Hold **`Option`** when opening a file picker to fall back to the native macOS dialog. Sandboxed apps and `NSSavePanel` always fall back automatically.

## Installation

Add `yazi-mac-picker` to your flake inputs:

```nix
{
  inputs.yazi-mac-picker.url = "github:NikoPit/yazi-mac-picker";
}
```

### Home Manager

Import `inputs.yazi-mac-picker.homeManagerModules.default` and enable the service:

```nix
{
  services.yazi-mac-picker = {
    enable = true;

    # Optional settings
    settings = {
      terminal = "auto"; # "auto" | "ghostty" | "kitty" | "alacritty" | "wezterm" | "rio" | "iterm2" | "terminal"

      # Optional custom argv list overriding `terminal`. Must stay in the foreground until Yazi exits.
      # Placeholders: {yazi} (yazi binary), {chooser_file} (temp output file), {start_dir} (initial directory).
      # terminal_cmd = [
      #   "/usr/bin/open" "-W" "-n" "-a" "Ghostty"
      #   "--args" "--quit-after-last-window-closed=true"
      #   "-e" "{yazi}" "--chooser-file={chooser_file}" "{start_dir}"
      # ];

      # blocklist = [ "com.mitchellh.ghostty" ];
      # debug = false; # logs to /tmp/yazi-mac-picker.log
    };
  };
}
```

### nix-darwin

Import `inputs.yazi-mac-picker.darwinModules.default` and enable `services.yazi-mac-picker.enable = true;`.
