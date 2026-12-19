#!/bin/sh
# self: компилятор neiro->x86-64 (self/nc.nr) и проверка self-hosting (T1)
#
#   make self
#   tools/self.sh [файл.nr]
#
# 1. собирает ni из asm;
# 2. компилирует пример компилятором на neiro и запускает его;
# 3. nc.nr компилирует сам себя: nc1 -> nc2 -> nc3;
# 4. требует побайтового совпадения nc2 и nc3 (fixed point).
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

TMP=${TMPDIR:-/tmp}/neiro-self-$$
trap 'rm -rf "$TMP"' EXIT INT TERM
mkdir -p "$TMP"

# По умолчанию — минимальная программа: examples/*.nr теперь используют
# assert-хелперы (streq и т.п.), которых ещё нет в self/nc.nr.
if [ -n "${1:-}" ]; then
    SRC=$1
else
    SRC="$TMP/hello.nr"
    cat >"$SRC" <<'NR'
print "self-hello"
let x = 6
let y = 7
print "x * y =", x * y
NR
fi

echo "[self] сборка ni из asm"
make >/dev/null

echo "[self] nc.nr -> $SRC"
./ni self/nc.nr "$SRC" "$TMP/prog"
"$TMP/prog"

echo "[self] fixed point: nc1 = ni(nc.nr), nc2 = nc1(nc.nr), nc3 = nc2(nc.nr)"
./ni self/nc.nr self/nc.nr "$TMP/nc1"
"$TMP/nc1" self/nc.nr "$TMP/nc2"
"$TMP/nc2" self/nc.nr "$TMP/nc3"

H2=$(sha256sum "$TMP/nc2" | cut -d' ' -f1)
H3=$(sha256sum "$TMP/nc3" | cut -d' ' -f1)
if [ "$H2" != "$H3" ]; then
    echo "[self] ПРОВАЛ: nc2 != nc3" >&2
    echo "  nc2=$H2" >&2
    echo "  nc3=$H3" >&2
    exit 1
fi
echo "[self] OK: nc2 = nc3 = $H2"
