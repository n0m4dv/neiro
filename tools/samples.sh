#!/bin/sh
# tools/samples.sh — детерминированные примеры генерации для сравнения чекпоинтов.
#
# Печатает для каждого промпта из фиксированного набора продолжение, сгенерированное
# с одним и тем же seed/параметрами. Это качественная (не числовая) проверка:
# один и тот же набор промптов на разных чекпоинтах показывает, как меняется
# связность/язык. Корпус и веса не меняются.
#
# Usage: sh tools/samples.sh [--out DIR] [--steps N] [--temp T] [--topk K]
#                             [--topp P] [--rep R] [--win W] [--seed S]
#                             [--prompts "a|b|c"]
#   --out DIR   : каталог чекпоинта (по умолчанию kokan/weights/neiromantik)
#   --steps N   : сколько символов генерировать (по умолчанию 60)
#   --temp T    : температура (0 = greedy; по умолчанию 0.7)
#   --topk K    : top-k (0 = без ограничения; по умолчанию 16)
#   --topp P    : top-p/nucleus (0 = выкл; по умолчанию 0.9)
#   --rep R     : штраф за повтор символов (0 = выкл; по умолчанию 0.5)
#   --win W     : окно штрафа (по умолчанию 8)
#   --seed S    : seed RNG для воспроизводимости (по умолчанию 42)
#   --prompts S : список промптов через `|` (по умолчанию RU+EN набор)
#
# Примеры:
#   sh tools/samples.sh
#   sh tools/samples.sh --out kokan/weights/neiromantik-x1-wd1e-3-1800/best
#   sh tools/samples.sh --temp 0 --steps 40 --prompts "Привет|Hello"
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NI="$ROOT/ni"
GEN="$ROOT/models/neiromantik/generate.nr"
OUT="$ROOT/kokan/weights/neiromantik"
STEPS=60
TEMP=0.7
TOPK=16
TOPP=0.9
REP=0.5
WIN=8
SEED=42
PROMPTS="Привет|Hello|Привет, мир|Hello world|Как дела?|The"

while [ $# -gt 0 ]; do
  case "$1" in
    --out) [ $# -ge 2 ] || { echo "samples: --out требует DIR" >&2; exit 1; }; OUT="$2"; shift 2 ;;
    --steps) [ $# -ge 2 ] || { echo "samples: --steps требует N" >&2; exit 1; }; STEPS="$2"; shift 2 ;;
    --temp) [ $# -ge 2 ] || { echo "samples: --temp требует T" >&2; exit 1; }; TEMP="$2"; shift 2 ;;
    --topk) [ $# -ge 2 ] || { echo "samples: --topk требует K" >&2; exit 1; }; TOPK="$2"; shift 2 ;;
    --topp) [ $# -ge 2 ] || { echo "samples: --topp требует P" >&2; exit 1; }; TOPP="$2"; shift 2 ;;
    --rep) [ $# -ge 2 ] || { echo "samples: --rep требует R" >&2; exit 1; }; REP="$2"; shift 2 ;;
    --win) [ $# -ge 2 ] || { echo "samples: --win требует W" >&2; exit 1; }; WIN="$2"; shift 2 ;;
    --seed) [ $# -ge 2 ] || { echo "samples: --seed требует S" >&2; exit 1; }; SEED="$2"; shift 2 ;;
    --prompts) [ $# -ge 2 ] || { echo "samples: --prompts требует строку" >&2; exit 1; }; PROMPTS="$2"; shift 2 ;;
    -*) echo "samples: неизвестный флаг $1" >&2; exit 1 ;;
    *) echo "samples: лишний аргумент $1" >&2; exit 1 ;;
  esac
done

[ -x "$NI" ] || { echo "samples: нет $NI (соберите make)" >&2; exit 1; }
[ -f "$OUT/vocab.txt" ] || { echo "samples: нет чекпоинта $OUT/vocab.txt" >&2; exit 1; }

printf 'samples: out=%s steps=%s temp=%s topk=%s topp=%s rep=%s win=%s seed=%s\n' \
  "$OUT" "$STEPS" "$TEMP" "$TOPK" "$TOPP" "$REP" "$WIN" "$SEED"

printf '%s\n' "$PROMPTS" | tr '|' '\n' | while IFS= read -r p; do
  [ -n "$p" ] || continue
  printf '\n--- prompt: %s\n' "$p"
  "$NI" "$GEN" "$OUT" "$p" "$STEPS" "$TEMP" "$TOPK" "$TOPP" "$SEED" "$REP" "$WIN"
done
