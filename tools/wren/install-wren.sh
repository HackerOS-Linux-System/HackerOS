#!/bin/sh
# Buduje interpreter Wren (wren-cli) z latka HackerOS i instaluje go jako `wren`.
# Oficjalny wren-cli nie potrafi uruchamiac polecen, czytac zmiennych srodowiskowych
# ani konczyc z kodem wyjscia - dodaje to hackeros-shell.patch.
#   Wymaga: git, make, gcc, python3.   Zmienna PREFIX (domyslnie /usr/local).
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
PREFIX="${PREFIX:-/usr/local}"
COMMIT=18553636618a4d33f10af9b5ab92da6431784a8c
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
git clone -q https://github.com/wren-lang/wren-cli.git "$TMP/wren-cli"
cd "$TMP/wren-cli"
git checkout -q "$COMMIT"
git apply "$HERE/hackeros-shell.patch"
python3 util/wren_to_c_string.py src/module/os.wren.inc src/module/os.wren
make -C projects/make -j"$(nproc)" config=release_64bit >/dev/null
if [ -w "$PREFIX/bin" ]; then SUDO=""; else SUDO="sudo"; fi
$SUDO install -Dm755 bin/wren_cli "$PREFIX/bin/wren"
echo "Zainstalowano: $PREFIX/bin/wren ($("$PREFIX/bin/wren" --version))"
