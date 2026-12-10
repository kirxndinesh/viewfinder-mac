#!/bin/sh
# Runs the package tests. With only the Command Line Tools installed (no Xcode), Swift Testing
# lives outside the default search paths, so point the compiler and linker at it.
set -e
cd "$(dirname "$0")/.."
DEV="$(xcode-select -p)"
case "$DEV" in
  */CommandLineTools)
    LIB="$DEV/Library/Developer"
    exec swift test \
      -Xswiftc -F -Xswiftc "$LIB/Frameworks" \
      -Xlinker -F -Xlinker "$LIB/Frameworks" \
      -Xlinker -rpath -Xlinker "$LIB/Frameworks" \
      -Xlinker -rpath -Xlinker "$LIB/usr/lib" "$@" ;;
  *)
    exec swift test "$@" ;;
esac
