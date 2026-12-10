{ runCommandCC }:

runCommandCC "yazi-mac-picker-arm64e-stub" { } ''
  $CC -target arm64e-apple-darwin -dynamiclib -O2 ${../src/arm64e_stub.c} -o "$out"
''
