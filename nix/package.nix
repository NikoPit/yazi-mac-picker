{
  lib,
  stdenv,
}:

stdenv.mkDerivation {
  pname = "yazi-mac-picker";
  version = "0.1.0";
  src = ../src;

  buildPhase = ''
    runHook preBuild
    flags=(
      -dynamiclib
      -fobjc-arc
      -O2
      -Wall
      -Wextra
      -Werror
      -framework Foundation
      -install_name "$out/lib/libyazi_mac_picker.dylib"
    )
    srcs=(config.m main.m picker.m swizzle.m terminal.m)

    ${
      if stdenv.hostPlatform.isAarch64 then
        ''
          $CC -target arm64-apple-darwin "''${flags[@]}" "''${srcs[@]}" -o libyazi_mac_picker_arm64.dylib
          $CC -target arm64e-apple-darwin "''${flags[@]}" "''${srcs[@]}" -o libyazi_mac_picker_arm64e.dylib
          lipo -create libyazi_mac_picker_arm64.dylib libyazi_mac_picker_arm64e.dylib \
            -output libyazi_mac_picker.dylib
        ''
      else
        ''
          $CC "''${flags[@]}" "''${srcs[@]}" -o libyazi_mac_picker.dylib
        ''
    }
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/lib"
    cp libyazi_mac_picker.dylib "$out/lib/"
    runHook postInstall
  '';

  meta = {
    description = "Makes macOS use Yazi as the file picker";
    platforms = lib.platforms.darwin;
  };
}
