#!/bin/bash
# run_rope_seg.sh — запуск ОДНОГО сегмента RoPE-chain Фазы 1 (B12/B14, 17.12).
# Usage: tools/run_rope_seg.sh NN   (NN = 01..14)
#
# Отличие от run_chain_seg.sh (оригинал сохранён как есть):
#   - трейнер tools/train_babata_rope.nr (RoPE вместо additive Pp, B14);
#   - данные chain_rope/segNN.nrw = сегменты mix_p1.nrw (stage2 book + replay
#     ×4, 31.4%) — 13×103 + 9 = 1348 окон @W=32768;
#   - каталог kokan/runs/babata_w32768_v1/chain_rope (старый chain не трогаем).
# Сегмент NN = epochs=1, eta=0.002, mom=0.9 (доказанный режим ep87), P-пул.
# load_dir: NN=01 -> load_blk (веса ep87; Pp инертен при RoPE);
#           NN>01 -> chain_rope/seg(NN-1)/best (веса + V*-momentum).
# Отказ электричества: перезапустить ТОТ ЖЕ NN (best/ предыдущего цел).
# Лог: /tmp/opencode/rope_segNN.log (LOG=1 → пооконный progress).
set -euo pipefail
cd /home/sen4x/neiro
NN="${1:?usage: run_rope_seg.sh NN (01..14)}"
RUN=kokan/runs/babata_w32768_v1/chain_rope
SEGFILE=$RUN/seg${NN}.nrw
test -f "$SEGFILE" || { echo "FATAL: $SEGFILE нет"; exit 1; }
if [ "$NN" = "01" ]; then
    LOAD=kokan/runs/babata_w32768_v1/load_blk
else
    PREV=$(printf "seg%02d" "$((10#$NN - 1))")
    LOAD=$RUN/$PREV/best
    test -d "$LOAD" || { echo "FATAL: $LOAD нет — сегмент $((10#$NN - 1)) не завершён"; exit 1; }
fi
LOG=/tmp/opencode/rope_seg${NN}.log
nohup taskset -c 0,2,4,6,8,10,12,14 \
    env P_CPUS=0,2,4,6,8,10,12,14 NEIRO_NCPU=8 \
    NEIROMANTIK_SAVE_EVERY=1 NEIROMANTIK_LOG=1 \
    ./ni tools/train_babata_rope.nr \
    "$SEGFILE" \
    kokan/ru_v02/unified_j1c_v1/ids_val.nrw \
    1 \
    "$RUN/seg${NN}" \
    "$LOAD" \
    32768 0.002 0.9 > "$LOG" 2>&1 &
echo "ROPE_SEG${NN}: PID=$! LOG=$LOG LOAD=$LOAD"
