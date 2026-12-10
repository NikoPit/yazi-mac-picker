{
  lib,
  stdenv,
  callPackage,
  rustPlatform,
}:

let
  arm64eStub = callPackage ./arm64e-stub.nix { };
in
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
    mkdir -p "$out/lib"
    ${
      if stdenv.hostPlatform.isAarch64 then
        ''
          # Combine the Rust arm64 slice with a no-op arm64e stub so Apple
          # system processes (e.g. Dock, Finder) load cleanly without aborting.
          lipo -create target/*/release/libyazi_mac_picker.dylib "${arm64eStub}" \
            -output "$out/lib/libyazi_mac_picker.dylib"
        ''
      else
        ''
          cp target/*/release/libyazi_mac_picker.dylib "$out/lib/"
        ''
    }
    runHook postInstall
  '';

  meta = {
    description = "Makes macOS use Yazi as the file picker";
    platforms = lib.platforms.darwin;
  };
}
