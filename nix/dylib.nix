{
  stdenv,
  runCommandCC,
}:

let
  src = ../src;
in
runCommandCC "libyazi_mac_picker.dylib" { } ''
  flags=(
    -dynamiclib
    -fobjc-arc
    -O2
    -Wall
    -Wextra
    -Werror
    -framework Foundation
    -install_name "$out"
  )
  srcs=(
    ${src}/config.m
    ${src}/main.m
    ${src}/picker.m
    ${src}/swizzle.m
    ${src}/terminal.m
  )

  ${
    if stdenv.hostPlatform.isAarch64 then
      ''
        $CC -target arm64-apple-darwin "''${flags[@]}" "''${srcs[@]}" -o arm64.dylib
        $CC -target arm64e-apple-darwin "''${flags[@]}" "''${srcs[@]}" -o arm64e.dylib
        lipo -create arm64.dylib arm64e.dylib -output "$out"
      ''
    else
      ''
        $CC "''${flags[@]}" "''${srcs[@]}" -o "$out"
      ''
  }
''
