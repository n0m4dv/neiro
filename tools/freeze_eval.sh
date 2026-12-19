#!/bin/sh
# tools/freeze_eval.sh — зафиксировать eval-набор из существующего корпуса.
#
# Замораживает val-хвост корпуса (ровно окна, по которым train.nr выбирает
# best/) в отдельный файл и пишет manifest с происхождением/хэшами. Никаких
# новых текстов не добавляется — это подмножество уже имеющегося корпуса.
# Оценка замороженного файла: eval.nr <ckpt> <out>/eval.txt all
# (окна выровнены по T, поэтому это ровно val-метрика исходного корпуса).
#
# Usage: sh tools/freeze_eval.sh [--data FILE] [--out DIR] [--T N]
#   --data F : корпус (по умолчанию models/neiromantik/data.txt)
#   --out D  : каталог eval-набора (по умолчанию kokan/eval)
#   --T N    : длина окна, должна совпадать с чекпоинтом (по умолчанию 32)
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NI="$ROOT/ni"
DATA="$ROOT/models/neiromantik/data.txt"
OUT="$ROOT/kokan/eval"
T=32

while [ $# -gt 0 ]; do
  case "$1" in
    --data) [ $# -ge 2 ] || { echo "freeze_eval: --data требует файл" >&2; exit 1; }; DATA="$2"; shift 2 ;;
    --out) [ $# -ge 2 ] || { echo "freeze_eval: --out требует каталог" >&2; exit 1; }; OUT="$2"; shift 2 ;;
    --T) [ $# -ge 2 ] || { echo "freeze_eval: --T требует N" >&2; exit 1; }; T="$2"; shift 2 ;;
    -*) echo "freeze_eval: неизвестный флаг $1" >&2; exit 1 ;;
    *) echo "freeze_eval: лишний аргумент $1" >&2; exit 1 ;;
  esac
done

[ -x "$NI" ] || { echo "freeze_eval: нет $NI (соберите make)" >&2; exit 1; }
[ -f "$DATA" ] || { echo "freeze_eval: нет корпуса $DATA" >&2; exit 1; }
case "$T" in ''|*[!0-9]*) echo "freeze_eval: --T должно быть числом" >&2; exit 1 ;; esac
mkdir -p "$OUT"

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    cksum "$1" | awk '{print $1 "-" $2}'
  fi
}

line="$("$NI" "$ROOT/models/neiromantik/evalset.nr" "$DATA" "$OUT" "$T")" || {
  printf '%s\n' "$line" >&2
  exit 1
}
printf '%s\n' "$line" | grep -q '^FROZEN neiromantik ' || { printf '%s\n' "$line" >&2; exit 1; }

[ -s "$OUT/eval.txt" ] || { echo "freeze_eval: пустой $OUT/eval.txt" >&2; exit 1; }
data_sha="$(sha256 "$DATA")"
eval_sha="$(sha256 "$OUT/eval.txt")"
echo "source=$DATA" > "$OUT/eval.manifest"
echo "sha256=$data_sha" >> "$OUT/eval.manifest"
printf '%s\n' "$line" | awk '
  {
    for (i = 1; i <= NF; i++) {
      if ($i ~ /=$/) { m[substr($i, 1, length($i)-1)] = $(i+1); i++; continue }
      p = index($i, "=")
      if (p > 0) m[substr($i, 1, p-1)] = substr($i, p+1)
    }
  }
  END {
    print "T=" m["T"]; print "chars=" m["chars"]; print "windows=" m["windows"]
    print "train=" m["train"]; print "val=" m["val"]
    print "offset=" m["offset"]; print "hold_chars=" m["hold_chars"]
  }' >> "$OUT/eval.manifest"
echo "eval_sha256=$eval_sha" >> "$OUT/eval.manifest"

printf 'freeze_eval: %s -> %s/eval.txt (sha256=%s, T=%s)\n' "$DATA" "$OUT" "$data_sha" "$T"
cat "$OUT/eval.manifest"
