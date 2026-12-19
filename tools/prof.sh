#!/bin/sh
# tools/prof.sh — профиль фаз обучения neiromantik (make prof).
#
# Запускает train.nr с NEIROMANTIK_PROF=1 и печатает разбивку времени:
#   data   — сборка one-hot X/Y по окну (at(ids,...) + setat)
#   fwd    — прямой проход (matmul/softmax/crossentropy)
#   bwd    — backward() + grad_of() всех весов (лента автограда)
#   norm   — global grad clip (mulm+sum по всем весам)
#   upd    — SGD+momentum: scalem/addm/subm по всем весам
#   metric — accuracy (argmaxrow по строкам) на train
#   val    — валидация целиком (forward + metric, без backward)
#   other  — не покрытое таймерами (tape_start/gc/учёт loss)
#
# Usage: sh tools/prof.sh [data] [epochs] [D] [Dff] [T] [NEIRO_NCPU]
# По умолчанию: data.txt, 2 эпохи, D/Dff/T из `make profile` (nano_safe),
# NEIRO_NCPU=1 — стабильный замер без spawn-шума.
# Ничего не пишет в kokan/: выход во временный каталог и удаляется.

LC_ALL=C
export LC_ALL

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT" || exit 1

if [ ! -x ./ni ]; then
    make ni >/dev/null 2>&1 || { echo "ПРОВАЛ: не собрать ./ni"; exit 1; }
fi

data=${1:-models/neiromantik/data.txt}
epochs=${2:-2}

safe=$(sh tools/profile.sh 2>/dev/null | sed -n 's/^nano_safe: D=\([0-9]*\) Dff=\([0-9]*\) T=\([0-9]*\).*/\1 \2 \3/p' | head -1)
set -- $safe
sD=${1:-128}; sF=${2:-512}; sT=${3:-128}
D=${3:-$sD}
F=${4:-$sF}
T=${5:-$sT}
ncpu=${6:-${NEIRO_NCPU:-1}}

[ -f "$data" ] || { echo "ПРОВАЛ: нет данных: $data"; exit 1; }

out=$(mktemp -d "${TMPDIR:-/tmp}/neiro_prof.XXXXXX") || exit 1
trap 'rm -rf "$out"' EXIT INT TERM

echo "prof: data=$data epochs=$epochs D=$D Dff=$F T=$T NCPU=$ncpu"
NEIROMANTIK_PROF=1 NEIRO_NCPU="$ncpu" \
    ./ni models/neiromantik/train.nr "$data" "$epochs" "$out" new "$D" "$F" "$T" \
    > "$out/log" 2>&1
rc=$?
grep -E '^neiromantik: (chars|windows)|^RESULT ' "$out/log" || true
if [ "$rc" -ne 0 ]; then
    echo "ПРОВАЛ: train rc=$rc"
    tail -20 "$out/log"
    exit "$rc"
fi

line=$(grep '^PROFILE ' "$out/log" | tail -1)
if [ -z "$line" ]; then
    echo "ПРОВАЛ: нет PROFILE (NEIROMANTIK_PROF=1 не сработал)"
    tail -20 "$out/log"
    exit 1
fi

printf '%s\n' "$line" | awk '
function val(k,   i, a) {
    for (i = 2; i <= NF; i++) {
        if ($i == k "=") return $(i + 1) + 0
        if (index($i, k "=") == 1) {
            split($i, a, "=")
            return a[2] + 0
        }
    }
    return 0
}
{
    names[1] = "data";   names[2] = "fwd";   names[3] = "bwd"
    names[4] = "norm";   names[5] = "upd";   names[6] = "metric"
    names[7] = "val"
    total = val("total")
    acc = val("accounted")
    if (total <= 0) total = 1
    printf "\n%-8s %10s %8s\n", "phase", "sec", "share"
    for (i = 1; i <= 7; i++) {
        v = val(names[i])
        printf "%-8s %10.3f %7.1f%%\n", names[i], v, 100 * v / total
    }
    other = total - acc
    if (other < 0) other = 0
    printf "%-8s %10.3f %7.1f%%\n", "other", other, 100 * other / total
    printf "%-8s %10.3f %7.1f%%\n", "total", total, 100
    if (val("metric") + val("val") + val("data") > 0.5 * total)
        printf "\nвывод: >50%% — интерпретируемые циклы (data/metric/val); сначала ids/argmaxrow, не matmul.\n"
    else if (val("fwd") + val("bwd") > 0.5 * total)
        printf "\nвывод: >50%% — matmul/лента; смотреть NEIRO_NCPU и порог параллелизма.\n"
}
'
