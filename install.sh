#!/usr/bin/env bash
# install.sh — install subdo binaries into PREFIX/bin (default /usr/local).
set -euo pipefail

PREFIX="${PREFIX:-/usr/local}"
SRC="$(cd "$(dirname "$0")" && pwd)/bin"

install -d "$PREFIX/bin"
for shim in subdo subdo-finger subdo-write subdo-wall subdo-w subdo-id subdo-last; do
  install -m 0755 "$SRC/$shim" "$PREFIX/bin/$shim"
  echo "installed: $PREFIX/bin/$shim"
done
echo
echo "Try: subdo --help"
