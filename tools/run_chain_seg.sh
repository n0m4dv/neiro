#!/bin/bash
# run_chain_seg.sh — запуск ОДНОГО сегмента chain-прогона книг @W=32768.
# Usage: tools/run_chain_seg.sh NN   (NN = 01..10)
#
# Сегмент NN = 103 окна mix_w32768.nrw (win [103*(NN-1), 103*NN)), независимый
# прогон curr17 (epochs=1, eta=0.002, mom=0.9 — доказанный режим stage-1a),
# W=32768, op=17 attn_causal_tiled, P-пул.
# load_dir: NN=01 -> load_blk (веса ep87 + block-local Pp 32768, V*=ноль);
#           NN>01 -> chain/seg(NN-1)/best (веса + V*-momentum + Pp — полная
#           continuity; best содержит все 27 W и 27 V*).
# Отказ электричества: перезапустить ТОТ ЖЕ NN (best/ предыдущего цел;
# теряется только незавершённый сегмент ≈ ≤1 сутки).
# Лог: /tmp/opencode/chain_segNN.log (LOG=1 → пооконный progress+elapsed).
set -euo pipefail
cd /home/sen4x/neiro
NN="${1:?usage: run_chain_seg.sh NN (01..10)}"
RUN=kokan/runs/babata_w32768_v1/chain
SEGFILE=$RUN/seg${NN}.nrw
test -f "$SEGFILE" || { echo "FATAL: $SEGFILE нет"; exit 1; }
if [ "$NN" = "01" ]; then
    LOAD=kokan/runs/babata_w32768_v1/load_blk
else
    PREV=$(printf "seg%02d" "$((10#$NN - 1))")
    LOAD=$RUN/$PREV/best
    test -d "$LOAD" || { echo "FATAL: $LOAD нет — сегмент $((10#$NN - 1)) не завершён"; exit 1; }
fi
LOG=/tmp/opencode/chain_seg${NN}.log
nohup taskset -c 0,2,4,6,8,10,12,14 \
    env P_CPUS=0,2,4,6,8,10,12,14 NEIRO_NCPU=8 \
    NEIROMANTIK_SAVE_EVERY=1 NEIROMANTIK_LOG=1 \
    ./ni tools/train_babata_curr17.nr \
    "$SEGFILE" \
    kokan/ru_v02/unified_j1c_v1/ids_val.nrw \
    1 \
    "$RUN/seg${NN}" \
    "$LOAD" \
    32768 0.002 0.9 > "$LOG" 2>&1 &
echo "SEG${NN}: PID=$! LOG=$LOG LOAD=$LOAD"