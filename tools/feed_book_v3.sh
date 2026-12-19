#!/usr/bin/env bash
# «Шаги скармливания» книг для длиннооконной линии train_v3 (T=61440, W=4096).
# Отличается от feed_book.sh тем, что использует train_v3b.nr с явным
# NEIROMANTIK_V: кусок книги может не содержать все BPE-ID, а resume требует
# фиксированного V=2304 и сохраняет веса + optimizer-state (V*/S*).
#
# Usage:
#   BASE=kokan/weights/neiromantik-1.5/best \
#   STREAM_DIR=kokan/book_stream NEIRO_NCPU=8 MAX_STEPS=0 \
#   tools/feed_book_v3.sh kokan/weights/neiromantik-1.5-book
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

OUT_DIR="${1:-kokan/weights/neiromantik-stream-v3}"
STREAM_DIR="${STREAM_DIR:-kokan/book_stream}"
BASE="${BASE:-kokan/weights/neiromantik-1.5/best}"
EPOCHS="${EPOCHS:-1}"
ETA="${ETA:-0.0003}"
MOM="${MOM:-0.9}"
W="${W:-4096}"
ACCUM="${ACCUM:-3}"
BOOK_V="${BOOK_V:-2304}"
D="${D:-256}"
DFF="${DFF:-512}"
NEIRO_NCPU="${NEIRO_NCPU:-8}"
export NEIRO_NCPU NEIROMANTIK_V="$BOOK_V" NEIROMANTIK_OPT=adamw
export NEIROMANTIK_SCHED=cosine NEIROMANTIK_WARMUP=1 NEIROMANTIK_METRIC_RESET=1

MANIFEST="$STREAM_DIR/manifest.tsv"
CURSOR="$OUT_DIR/cursor.txt"
CHECKPOINT="$OUT_DIR/checkpoint"
mkdir -p "$OUT_DIR"

if [ ! -f "$MANIFEST" ]; then
    echo "feed_book_v3: нет $MANIFEST — сначала tools/prep_book_stream.py" >&2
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
    if [ "${MAX_STEPS:-0}" -gt 0 ] && [ "$fed" -ge "$MAX_STEPS" ]; then
        break
    fi

    src="$STREAM_DIR/$path"
    if [ ! -f "$src" ]; then
        echo "feed_book_v3: нет куска $src" >&2
        exit 1
    fi
    # train_v3 умеет W=Pp-строки только если токенов в куске > W. Последний
    # короткий кусок досылаем повтором последнего ID (офлайн-подготовка).
    ids_for_step="$src"
    if [ "$n_ids" -le "$W" ]; then
        ids_for_step="$OUT_DIR/step_${step}_padded.nrw"
        python3 - "$src" "$ids_for_step" "$W" <<'PY'
import array, struct, sys
src, dst, w = sys.argv[1], sys.argv[2], int(sys.argv[3])
with open(src, "rb") as f:
    assert f.read(4) == b"NRW1"
    r, c = struct.unpack("<QQ", f.read(16))
    vals = array.array("d")
    vals.fromfile(f, r * c)
while len(vals) <= w:
    vals.append(vals[-1])
with open(dst, "wb") as f:
    f.write(b"NRW1")
    f.write(struct.pack("<QQ", len(vals), 1))
    vals.tofile(f)
PY
        [ $? -eq 0 ] || { echo "feed_book_v3: не удалось дописать кусок" >&2; exit 1; }
    fi
    load="$BASE"
    if [ -f "$CHECKPOINT/We.nrw" ]; then
        load="$CHECKPOINT"
    fi

    # T кратно W: иначе train_v3 пересчитывает W=floor(T/nchunks) и ломает
    # форму позиционного Pp, сохранённого в чекпоинте.
    t_len="$(( n_ids / W * W ))"
    if [ "$t_len" -lt "$W" ]; then
        t_len="$W"
    fi

    # ВАЖНО: в train_v3 load_dir инициализируется ДО разбора аргументов,
    # поэтому режим "resume" ignores out_dir и грузит путь по умолчанию.
    # Режим "best" явно берёт веса+оптимизатор из <out_dir>/best — копируем
    # туда prev-чекпоинт перед шагом.
    tmp="$OUT_DIR/step_${step}_tmp"
    rm -rf "$tmp"
    mkdir -p "$tmp/best"
    if [ -d "$load" ]; then
        cp -a "$load/." "$tmp/best/"
    fi
    echo "FEED3 step=$step book=$book_id part=$part_index tokens=$n_ids T=$t_len load=$load"
    ./ni models/neiromantik/train_v3b.nr "$ids_for_step" "$EPOCHS" "$tmp" best \
        "$D" "$DFF" "$t_len" "$ETA" "$MOM" "$W" "$ACCUM" \
        >> "$OUT_DIR/feed.log" 2>&1 || {
            echo "feed_book_v3: шаг $step провалился, курсор не сдвинут" >&2
            exit 1
        }
    if [ ! -f "$tmp/best/We.nrw" ]; then
        echo "feed_book_v3: шаг $step не сохранил веса" >&2
        exit 1
    fi
    rm -rf "$CHECKPOINT.old"
    if [ -d "$CHECKPOINT" ]; then
        mv "$CHECKPOINT" "$CHECKPOINT.old"
    fi
    mv "$tmp/best" "$CHECKPOINT"
    rm -rf "$tmp" "$CHECKPOINT.old"
    echo "$step" > "$CURSOR"
    fed=$((fed + 1))
done < <(tail -n +2 "$MANIFEST")

echo "FEED3 DONE fed=$fed cursor=$(cat "$CURSOR" 2>/dev/null || echo 0)"
