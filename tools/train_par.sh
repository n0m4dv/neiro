#!/usr/bin/env bash
# Шардированное обучение: по одному процессу на каждое P-ядро.
# Каждый шард считает только свои окна (wi % N == shard) и НЕ форкает
# внутренних matmul-воркеров (NEIRO_NCPU=1) — ядро целиком занято одним
# интерпретатором. Это убирает главную узкую точку train_v3: однопоточный
# интерпретатор (fwd/bwd/softmax/лента), который доминировал над matmul.
# После завершения веса и optimizer-state шардов усредняются офлайн.
#
# Usage:
#   NSHARDS=8 tools/train_par.sh OUT_DIR IDS EPOCHS D DFF T ETA MOM W ACCUM
#   NSHARDS=8 BASE=kokan/weights/neiromantik-1.5/best tools/train_par.sh \
#     OUT_DIR IDS EPOCHS D DFF T ETA MOM W ACCUM best
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

OUT_DIR="${1:?нужен OUT_DIR}"
IDS="${2:-kokan/ru_v02/ids/ids.nrw}"
EPOCHS="${3:-3}"
D="${4:-256}"
DFF="${5:-512}"
T="${6:-61440}"
ETA="${7:-0.0003}"
MOM="${8:-0.9}"
W="${9:-4096}"
ACCUM="${10:-3}"
MODE="${11:-fresh}"
NSHARDS="${NSHARDS:-8}"

CPU_LIST="${P_CPUS:-$(sh tools/profile.sh | sed -n 's/^profile_p: cpus=\([^ ]*\).*/\1/p' | head -1)}"
[ -n "$CPU_LIST" ] || CPU_LIST=0
IFS=',' read -r -a CPUS <<< "$CPU_LIST"
if [ "$NSHARDS" -gt "${#CPUS[@]}" ]; then
    echo "train_par: NSHARDS=$NSHARDS > P-ядер ${#CPUS[@]}, уменьшаю" >&2
    NSHARDS=${#CPUS[@]}
fi
[ "$NSHARDS" -ge 1 ] || NSHARDS=1

mkdir -p "$OUT_DIR"
echo "PAR train: shards=$NSHARDS cpus=${CPUS[*]:0:$NSHARDS} ids=$IDS T=$T W=$W D=$D Dff=$DFF epoch=$EPOCHS"
printf 'shards=%s\ncpus=%s\n' "$NSHARDS" "${CPUS[*]:0:$NSHARDS}" > "$OUT_DIR/parallel.txt"

export NEIRO_NCPU=1 NEIROMANTIK_OPT=adamw NEIROMANTIK_SCHED=cosine
export NEIROMANTIK_WARMUP=1 NEIROMANTIK_WD=0.01 NEIROMANTIK_CLIP=1.0
export NEIROMANTIK_SEED=1337 NEIROMANTIK_METRIC_RESET=1
export NEIROMANTIK_NSHARDS="$NSHARDS"

pids=()
t0=$SECONDS
for ((i = 0; i < NSHARDS; i++)); do
    cpu="${CPUS[$i]}"
    sdir="$OUT_DIR/shard_$i"
    mkdir -p "$sdir"
    if [ "$MODE" != "fresh" ]; then
        base="${BASE:-$OUT_DIR/base}"
        [ -d "$base/best" ] && base="$base/best"
        if [ -d "$base" ]; then
            cp -a "$base/." "$sdir/best/" 2>/dev/null || { mkdir -p "$sdir/best"; cp -a "$base/." "$sdir/best/"; }
        fi
    fi
    echo "PAR shard=$i cpu=$cpu log=$sdir/train.log"
    taskset -c "$cpu" env NEIROMANTIK_SHARD="$i" \
        ./ni models/neiromantik/train_v3s.nr "$IDS" "$EPOCHS" "$sdir" "$MODE" \
        "$D" "$DFF" "$T" "$ETA" "$MOM" "$W" "$ACCUM" \
        > "$sdir/train.log" 2>&1 &
    pids+=($!)
done

rc=0
for i in "${!pids[@]}"; do
    if ! wait "${pids[$i]}"; then
        echo "PAR shard=$i ПРОВАЛ (log: $OUT_DIR/shard_$i/train.log)" >&2
        rc=1
    fi
done
[ "$rc" -eq 0 ] || exit "$rc"

# Усреднение весов и optimizer-state всех шардов.
python3 tools/soup_weights.py --with-opt "$OUT_DIR/best" \
    "$OUT_DIR"/shard_*/best >> "$OUT_DIR/parallel.log" 2>&1 || {
        echo "PAR: не удалось усреднить шарды" >&2
        tail -20 "$OUT_DIR/parallel.log" >&2
        exit 1
    }
printf 'elapsed_s=%s\n' "$((SECONDS - t0))" >> "$OUT_DIR/parallel.txt"
echo "PAR DONE $OUT_DIR/best elapsed_s=$((SECONDS - t0)) metric=$(cat "$OUT_DIR/best/metric.txt" 2>/dev/null || echo '?')"
