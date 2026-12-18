#!/bin/sh
# Buduje wren-console (https://github.com/joshgoebel/wren-console) z przypietego
# commita - BEZ zadnych lat - i instaluje go jako `wren`.
# Wren-console ma Process.exec/exit/chdir, ktorych nie ma oficjalny wren-cli.
#   Wymaga: git, make, gcc.   Zmienna PREFIX (domyslnie /usr/local).
set -eu
PREFIX="${PREFIX:-/usr/local}"
CONSOLE_COMMIT=86264afa     # wren-console, main z 2024-07-08
ESSENTIALS_TAG=v0.2.1       # wymagane przez ten commit (plik WREN_ESSENTIALS)
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
git clone -q https://github.com/joshgoebel/wren-console.git "$TMP/wren-console"
cd "$TMP/wren-console"
git checkout -q "$CONSOLE_COMMIT"
git clone -q https://github.com/joshgoebel/wren-essentials.git deps/wren-essentials
git -C deps/wren-essentials checkout -q "$ESSENTIALS_TAG"
make -C projects/make -j"$(nproc)" config=release_64bit >/dev/null
if [ -w "$PREFIX/bin" ] || [ -w "$PREFIX" ]; then SUDO=""; else SUDO="sudo"; fi
$SUDO install -Dm755 bin/wrenc "$PREFIX/bin/wren"
echo "Zainstalowano: $PREFIX/bin/wren"
