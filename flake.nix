{
  description = "Makes macOS use Yazi as the file picker";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
  };

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "aarch64-darwin"
        "x86_64-darwin"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      packages = forAllSystems (pkgs: rec {
        yazi-mac-picker = pkgs.callPackage ./nix/package.nix { };
        default = yazi-mac-picker;
      });

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          packages = with pkgs; [
            cargo
            rustc
            rust-analyzer
            clippy
            rustfmt
          ];
        };
      });

      homeManagerModules = rec {
        yazi-mac-picker = import ./nix/modules/home-manager.nix { inherit self; };
        default = yazi-mac-picker;
      };

      darwinModules = rec {
        yazi-mac-picker = import ./nix/modules/darwin.nix { inherit self; };
        default = yazi-mac-picker;
      };
    };
}
