#!/usr/bin/env bash
# «шаги скармливания»: пошаговое обучение по кускам книг, по одному шагу за раз.
# Каждый шаг — вызов neiro train_v4.nr; состояние (веса + optimizer V) и курсор
# сохраняются, поэтому можно добавлять новые части книг и продолжать с места.
#
# Usage:
#   BASE=kokan/weights/neiromantik-v0.2-ru/best \
#   STREAM_DIR=kokan/book_stream \
#   NEIRO_NCPU=8 EPOCHS=1 ETA=0.01 MAX_STEPS=0 \
#   tools/feed_book.sh kokan/weights/neiromantik-stream
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

OUT_DIR="${1:-kokan/weights/neiromantik-stream}"
STREAM_DIR="${STREAM_DIR:-kokan/book_stream}"
BASE="${BASE:-kokan/weights/neiromantik-v0.2-ru/best}"
EPOCHS="${EPOCHS:-1}"
ETA="${ETA:-0.01}"
MOM="${MOM:-0.9}"
W="${W:-128}"
MAX_STEPS="${MAX_STEPS:-0}"
NEIRO_NCPU="${NEIRO_NCPU:-8}"
export NEIRO_NCPU

MANIFEST="$STREAM_DIR/manifest.tsv"
VAL="$STREAM_DIR/val_ids.nrw"
CURSOR="$OUT_DIR/cursor.txt"
CHECKPOINT="$OUT_DIR/checkpoint"
mkdir -p "$OUT_DIR"

if [ ! -f "$MANIFEST" ]; then
    echo "feed_book: нет $MANIFEST — сначала tools/prep_book_stream.py" >&2
    exit 1
fi
if [ ! -f "$VAL" ]; then
    echo "feed_book: нет $VAL" >&2
    exit 1
fi

last_done=0
if [ -f "$CURSOR" ]; then
    last_done=$(tr -cd '0-9' < "$CURSOR")
    [ -n "$last_done" ] || last_done=0
fi

fed=0
while IFS=$'\t' read -r step book_id part_index char_start char_end digest n_ids path val; do
    case "$step" in ''|\#*) continue;; esac
    [ "$val" = "1" ] && continue
    if [ "$step" -le "$last_done" ]; then
        continue
    fi
    if [ "$MAX_STEPS" -gt 0 ] && [ "$fed" -ge "$MAX_STEPS" ]; then
        break
    fi

    src="$STREAM_DIR/$path"
    if [ ! -f "$src" ]; then
        echo "feed_book: нет куска $src" >&2
        exit 1
    fi
    load="$BASE"
    if [ -f "$CHECKPOINT/We.nrw" ]; then
        load="$CHECKPOINT"
    fi
    tmp="$OUT_DIR/step_${step}_tmp"
    rm -rf "$tmp"
    echo "FEED step=$step book=$book_id part=$part_index tokens=$n_ids load=$load"
    ./ni models/neiromantik/train_v4.nr "$src" "$VAL" "$EPOCHS" "$tmp" \
        "$load" "$W" "$ETA" "$MOM" >> "$OUT_DIR/feed.log" 2>&1 || {
            echo "feed_book: шаг $step провалился, курсор не сдвинут" >&2
            exit 1
        }
    if [ ! -f "$tmp/best/We.nrw" ]; then
        echo "feed_book: шаг $step не сохранил веса" >&2
        exit 1
    fi
    if [ -d "$CHECKPOINT" ]; then
        rm -rf "$CHECKPOINT.old"
        mv "$CHECKPOINT" "$CHECKPOINT.old"
    fi
    mv "$tmp/best" "$CHECKPOINT"
    rm -rf "$tmp" "$CHECKPOINT.old"
    echo "$step" > "$CURSOR"
    fed=$((fed + 1))
done < <(tail -n +2 "$MANIFEST")

echo "FEED DONE fed=$fed cursor=$last_done -> $(cat "$CURSOR" 2>/dev/null || echo 0)"
