{ lib, rustPlatform }:

rustPlatform.buildRustPackage {
  pname = "yazi-mac-picker";
  version = "0.1.0";
  src = ../.;

  cargoLock = {
    lockFile = ../Cargo.lock;
  };

  # cdylib-only crate has no unit test binary
  doCheck = false;

  installPhase = ''
    runHook preInstall
    mkdir -p $out/lib
    cp target/*/release/libyazi_mac_picker.dylib $out/lib/
    runHook postInstall
  '';

  meta = {
    description = "Makes macOS use Yazi as the file picker";
    platforms = lib.platforms.darwin;
  };
}
