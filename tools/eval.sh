#!/bin/sh
# tools/eval.sh — сравнить несколько чекпоинтов nano на одном корпусе.
#
# Для каждого каталога запускает models/neiromantik/eval.nr тем же forward'ом,
# что и train.nr, и печатает таблицу, отсортированную по loss (меньше — лучше).
# Для split=val это ровно val_loss, с которым train сохраняет best/.
#
# Usage: sh tools/eval.sh [--split val|train|all] [--max N] [--data FILE] DIR...
#   DIR...     : каталоги чекпоинтов; для честного сравнения с metric.txt
#                используйте <dir>/best
#   --split    : val (по умолчанию), train или all
#   --max N    : ограничить число окон на чекпоинт (0 = все)
#   --data F   : корпус (по умолчанию models/neiromantik/data.txt)
#
# Пример:
#   sh tools/eval.sh kokan/weights/neiromantik-x1-wd1e-3-{900,1800,2700}/best
#   sh tools/eval.sh --split all --data /tmp/heldout.txt DIR1 DIR2
#
# Если DIR не задан, проверяется kokan/weights/neiromantik.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NI="$ROOT/ni"
EVAL="$ROOT/models/neiromantik/eval.nr"
SPLIT="val"
MAX=0
DATA="$ROOT/models/neiromantik/data.txt"

while [ $# -gt 0 ]; do
  case "$1" in
    --split) [ $# -ge 2 ] || { echo "eval: --split требует значение" >&2; exit 1; }; SPLIT="$2"; shift 2 ;;
    --max) [ $# -ge 2 ] || { echo "eval: --max требует N" >&2; exit 1; }; MAX="$2"; shift 2 ;;
    --data) [ $# -ge 2 ] || { echo "eval: --data требует файл" >&2; exit 1; }; DATA="$2"; shift 2 ;;
    -*) echo "eval: неизвестный флаг $1" >&2; exit 1 ;;
    *) break ;;
  esac
done

[ -x "$NI" ] || { echo "eval: нет $NI (соберите make)" >&2; exit 1; }
case "$SPLIT" in val|train|all) ;; *) echo "eval: split должен быть val|train|all" >&2; exit 1 ;; esac
case "$MAX" in ''|*[!0-9]*) echo "eval: --max должно быть числом" >&2; exit 1 ;; esac

if [ $# -eq 0 ]; then
  set -- "$ROOT/kokan/weights/neiromantik"
fi

tmp="${TMPDIR:-/tmp}/neiro_eval_$$.txt"
trap 'rm -f "$tmp"' EXIT INT TERM

for d in "$@"; do
  out="$("$NI" "$EVAL" "$d" "$DATA" "$SPLIT" "$MAX" 2>&1)" || {
    echo "eval: $d — FAIL" >&2
    printf '%s\n' "$out" >&2
    continue
  }
  printf '%s\n' "$out" | awk -v d="$d" '
    /^EVAL neiromantik / {
      for (i = 1; i <= NF; i++) {
        if ($i == "split=") sp = $(i+1)
        else if ($i == "val_loss=") vl = $(i+1)
        else if ($i == "ppl=") ppl = $(i+1)
        else if ($i == "acc=") acc = $(i+1)
        else if ($i == "wins=") wins = $(i+1)
        else if ($i == "T=") t = $(i+1)
        else if ($i == "D=") dd = $(i+1)
        else if ($i == "V=") v = $(i+1)
        else if ($i == "oov=") oov = $(i+1)
      }
      print d "|" vl "|" ppl "|" acc "|" sp "|" wins "|" t "|" dd "|" v "|" oov
    }' >> "$tmp"
done

if [ ! -s "$tmp" ]; then
  echo "eval: ни один чекпоинт не оценён" >&2
  exit 1
fi

sort -t'|' -k2,2g "$tmp" | awk -F'|' '
BEGIN {
  printf "%-44s %10s %8s %8s %6s %6s %4s %4s %4s %5s\n",
         "checkpoint", "loss", "ppl", "acc", "split", "wins", "T", "D", "V", "oov"
}
{
  printf "%-44s %10s %8.3f %8.4f %6s %6s %4s %4s %4s %5s\n",
         $1, $2, $3, $4, $5, $6, $7, $8, $9, $10
}'
